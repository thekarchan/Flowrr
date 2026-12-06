import Foundation

public enum FlowdocError: LocalizedError, Equatable {
    case missingDocument(String)
    case unsupportedVersion(Int, supported: Int)
    case notADocument(String)

    public var errorDescription: String? {
        switch self {
        case .missingDocument(let path):
            return FlowrrStrings.format("document.missing", fallback: "找不到 document.json（%@）", path)
        case .unsupportedVersion(let version, let supported):
            return FlowrrStrings.format("document.version", fallback: "文件版本 %1$ld 高于当前支持的 %2$ld，请升级 Flowrr",
                                        version, supported)
        case .notADocument(let reason):
            return FlowrrStrings.format("document.invalid", fallback: "不是有效的 .flowdoc：%@", reason)
        }
    }
}

/// JSON 读写策略：排序键 + 2 空格缩进 + 不转义斜杠 + 量化 0.5 + 末尾换行。
public enum FlowdocJSON {
    public static let supportedVersion = 1

    public static func makeDecoder() -> JSONDecoder {
        JSONDecoder()
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        // 仅用于把模型转成 JSONValue；最终字节形态由 JSONWriter 决定。
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public static func decode(_ data: Data) throws -> FlowDocument {
        try decode(data, allowsFutureVersion: false)
    }

    fileprivate static func decode(_ data: Data, allowsFutureVersion: Bool) throws -> FlowDocument {
        let decoder = makeDecoder()
        let source: [String: JSONValue]
        do {
            source = try decoder.decode([String: JSONValue].self, from: data)
        } catch {
            throw FlowdocError.notADocument(String(describing: error))
        }
        let futureVersion = source["version"]?.integerValue.flatMap {
            $0 > supportedVersion ? $0 : nil
        }
        if let version = futureVersion, !allowsFutureVersion {
            throw FlowdocError.unsupportedVersion(version, supported: supportedVersion)
        }

        var document: FlowDocument
        do {
            document = try decoder.decode(FlowDocument.self, from: data)
            try DocumentValidator.checkStructure(of: document)
        } catch {
            if let version = futureVersion {
                var title: String?
                if case .object(let meta) = source["meta"] { title = meta["title"]?.stringValue }
                return FlowDocument(version: version, meta: Meta(title: title))
            }
            if let error = error as? FlowdocError { throw error }
            throw FlowdocError.notADocument(String(describing: error))
        }
        document.unknownFields = FlowdocUnknownFields.capture(source)
        return document
    }

    public static func encodeView(_ view: ViewState) throws -> Data {
        let raw = try makeEncoder().encode(view.clamped())
        let value = try makeDecoder().decode(JSONValue.self, from: raw)
        return Data((JSONWriter.string(from: value) + "\n").utf8)
    }

    public static func encode(_ document: FlowDocument) throws -> Data {
        let raw = try makeEncoder().encode(document.quantized())
        let value = try makeDecoder().decode([String: JSONValue].self, from: raw)
        let merged = FlowdocUnknownFields.restore(document.unknownFields, into: value)
        var text = JSONWriter.string(from: .object(merged))
        text += "\n" // 末尾换行
        return Data(text.utf8)
    }
}

/// `.flowdoc` 包读写：document.json + view.json（+ assets/，P1 启用）。
public enum FlowdocPackage {
    public static let documentFileName = "document.json"
    public static let viewFileName = "view.json"
    public static let assetsDirectoryName = "assets"
    public static let previewFileName = "preview.png"

    public struct Contents {
        public var document: FlowDocument
        public var documentData: Data
        public var view: ViewState?
        public var otherFiles: [String: FileWrapper]
    }

    // MARK: 读取

    public static func read(from url: URL) throws -> (document: FlowDocument, view: ViewState) {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw FlowdocError.missingDocument(url.path)
        }

        if isDirectory.boolValue {
            let documentURL = url.appendingPathComponent(documentFileName)
            guard let data = try? Data(contentsOf: documentURL) else {
                throw FlowdocError.missingDocument(documentURL.path)
            }
            let document = try FlowdocJSON.decode(data)
            let view = (try? Data(contentsOf: url.appendingPathComponent(viewFileName)))
                .flatMap { try? JSONDecoder().decode(ViewState.self, from: $0) } ?? .default
            return (document, view.clamped())
        }

        // 兼容：单个 document.json 文件
        let data = try Data(contentsOf: url)
        return (try FlowdocJSON.decode(data), .default)
    }

    public static func read(from wrapper: FileWrapper) throws -> (document: FlowDocument, view: ViewState) {
        let contents = try open(wrapper)
        return (contents.document, contents.view ?? .default)
    }

    public static func open(_ wrapper: FileWrapper, allowsFutureVersion: Bool = false) throws -> Contents {
        var otherFiles = wrapper.isDirectory ? wrapper.fileWrappers ?? [:] : [:]
        let documentFile = wrapper.isDirectory ? otherFiles.removeValue(forKey: documentFileName) : wrapper
        guard let documentFile, documentFile.isRegularFile, let data = documentFile.regularFileContents else {
            throw FlowdocError.missingDocument(documentFileName)
        }
        let document = try FlowdocJSON.decode(data, allowsFutureVersion: allowsFutureVersion)
        let viewFile = otherFiles.removeValue(forKey: viewFileName)
        let viewData = viewFile?.isRegularFile == true ? viewFile?.regularFileContents : nil
        let view = viewData
            .flatMap { try? JSONDecoder().decode(ViewState.self, from: $0) }?.clamped()
        return Contents(document: document, documentData: data, view: view, otherFiles: otherFiles)
    }

    // MARK: 写入

    public static func makeFileWrapper(
        _ document: FlowDocument, view: ViewState,
        preserving otherFiles: [String: FileWrapper] = [:], preview: Data? = nil
    ) throws -> FileWrapper {
        guard document.version <= FlowdocJSON.supportedVersion else {
            throw FlowdocError.unsupportedVersion(document.version, supported: FlowdocJSON.supportedVersion)
        }
        try DocumentValidator.checkStructure(of: document)
        let documentData = try FlowdocJSON.encode(document)
        let viewData = try FlowdocJSON.encodeView(view)

        var files = otherFiles
        files[documentFileName] = FileWrapper(regularFileWithContents: documentData)
        files[viewFileName] = FileWrapper(regularFileWithContents: viewData)
        if let preview { files[previewFileName] = FileWrapper(regularFileWithContents: preview) }
        let wrapper = FileWrapper(directoryWithFileWrappers: files)
        wrapper.preferredFilename = "Untitled.flowdoc"
        return wrapper
    }

    public static func write(
        _ document: FlowDocument, view: ViewState, to url: URL,
        preserving otherFiles: [String: FileWrapper]? = nil
    ) throws {
        var files = otherFiles ?? [:]
        if otherFiles == nil, FileManager.default.fileExists(atPath: url.path) {
            let existing = try FileWrapper(url: url, options: .immediate)
            if existing.isDirectory { files = existing.fileWrappers ?? [:] }
        }
        let package = try makeFileWrapper(document, view: view, preserving: files)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try package.write(to: url, options: .atomic, originalContentsURL: nil)
    }
}
