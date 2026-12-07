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
        let source: [String: JSONValue]
        do {
            guard case .object(let root) = try JSONValue.parse(data) else {
                throw FlowdocError.notADocument("Root JSON value must be an object")
            }
            source = root
        } catch let error as FlowdocError {
            throw error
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
            document = try decodeDocument(from: source)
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
        JSONWriter.encodeView(view)
    }

    public static func encode(_ document: FlowDocument) throws -> Data {
        JSONWriter.encode(document)
    }

    // MARK: - Single-Pass JSONValue -> FlowDocument Decoding

    private static func decodeDocument(from root: [String: JSONValue]) throws -> FlowDocument {
        let version: Int
        if let v = root["version"], v != .null {
            guard let i = v.integerValue else { throw FlowdocError.notADocument("Invalid version") }
            version = i
        } else {
            version = 1
        }
        let id: UUID
        if let raw = root["id"], raw != .null {
            guard let str = raw.stringValue, let parsed = UUID(uuidString: str) else {
                throw FlowdocError.notADocument("Invalid id")
            }
            id = parsed
        } else {
            id = UUID()
        }
        let meta: Meta? = try decodeOptionalObject(root["meta"], label: "meta") { obj in
            Meta(
                title: try decodeOptionalString(obj["title"], label: "meta.title"),
                createdAt: try decodeOptionalString(obj["createdAt"], label: "meta.createdAt")
            )
        }
        let themeId: ThemeID
        if let raw = root["themeId"], raw != .null {
            guard let str = raw.stringValue else { throw FlowdocError.notADocument("Invalid themeId") }
            themeId = ThemeID(rawValue: str) ?? .fallback
        } else {
            themeId = .fallback
        }
        let layout: LayoutSpec? = try decodeOptionalObject(root["layout"], label: "layout") { obj in
            let engine: LayoutEngine? = try decodeOptionalEnum(obj["engine"], label: "layout.engine")
            let direction: LayoutDirection? = try decodeOptionalEnum(obj["direction"], label: "layout.direction")
            let spacing: Double? = try decodeOptionalDouble(obj["spacing"], label: "layout.spacing")
            return LayoutSpec(engine: engine, direction: direction, spacing: spacing)
        }
        let graph: Graph
        if let raw = root["graph"], raw != .null {
            guard case .object(let obj) = raw else { throw FlowdocError.notADocument("Invalid graph") }
            graph = try decodeGraph(from: obj)
        } else {
            graph = Graph()
        }
        let presentation: Presentation? = try decodeOptionalObject(root["presentation"], label: "presentation") { obj in
            let order: [String]? = try decodeOptionalStringArray(obj["order"], label: "presentation.order")
            let notes: [String: String]?
            if let raw = obj["notes"], raw != .null {
                guard case .object(let dict) = raw else { throw FlowdocError.notADocument("Invalid presentation.notes") }
                var map: [String: String] = [:]
                map.reserveCapacity(dict.count)
                for (k, v) in dict {
                    guard let s = v.stringValue else { throw FlowdocError.notADocument("Invalid presentation.notes value") }
                    map[k] = s
                }
                notes = map
            } else {
                notes = nil
            }
            return Presentation(order: order, notes: notes)
        }
        let importInfo: ImportInfo? = try decodeOptionalObject(root["import"], label: "import") { obj in
            guard let format = obj["format"]?.stringValue else {
                throw FlowdocError.notADocument("Missing import.format")
            }
            return ImportInfo(
                format: format,
                sourceName: try decodeOptionalString(obj["sourceName"], label: "import.sourceName"),
                asset: try decodeOptionalString(obj["asset"], label: "import.asset")
            )
        }
        let ext: [String: JSONValue]
        if let raw = root["ext"], raw != .null {
            guard case .object(let dict) = raw else { throw FlowdocError.notADocument("Invalid ext") }
            ext = dict
        } else {
            ext = [:]
        }
        return FlowDocument(
            version: version, id: id, meta: meta, themeId: themeId, layout: layout,
            graph: graph, presentation: presentation, importInfo: importInfo, ext: ext
        )
    }

    private static func decodeGraph(from obj: [String: JSONValue]) throws -> Graph {
        guard case .array(let rawNodes)? = obj["nodes"],
              case .array(let rawEdges)? = obj["edges"],
              case .array(let rawGroups)? = obj["groups"] else {
            throw FlowdocError.notADocument("Graph requires nodes, edges, and groups arrays")
        }
        var nodes: [Node] = []
        nodes.reserveCapacity(rawNodes.count)
        for item in rawNodes {
            guard case .object(let n) = item else { throw FlowdocError.notADocument("Invalid node") }
            nodes.append(try decodeNode(from: n))
        }
        var edges: [Edge] = []
        edges.reserveCapacity(rawEdges.count)
        for item in rawEdges {
            guard case .object(let e) = item else { throw FlowdocError.notADocument("Invalid edge") }
            edges.append(try decodeEdge(from: e))
        }
        var groups: [Group] = []
        groups.reserveCapacity(rawGroups.count)
        for item in rawGroups {
            guard case .object(let g) = item else { throw FlowdocError.notADocument("Invalid group") }
            groups.append(try decodeGroup(from: g))
        }
        return Graph(nodes: nodes, edges: edges, groups: groups)
    }

    private static func decodeNode(from obj: [String: JSONValue]) throws -> Node {
        guard let id = obj["id"]?.stringValue,
              let typeRaw = obj["type"]?.stringValue,
              let type = NodeType(rawValue: typeRaw),
              let text = obj["text"]?.stringValue,
              case .object(let posObj)? = obj["pos"],
              let x = posObj["x"]?.doubleValue, let y = posObj["y"]?.doubleValue,
              case .object(let sizeObj)? = obj["size"],
              let w = sizeObj["w"]?.doubleValue, let h = sizeObj["h"]?.doubleValue else {
            throw FlowdocError.notADocument("Invalid node fields")
        }
        let legacyShape: NodeShape? = try decodeOptionalEnum(obj["shape"], label: "node.shape")
        let widthMode: WidthMode? = try decodeOptionalEnum(obj["widthMode"], label: "node.widthMode")
        let parent = try decodeOptionalString(obj["parent"], label: "node.parent")
        let pinned: Bool?
        if let raw = obj["pinned"], raw != .null {
            guard let b = raw.boolValue else { throw FlowdocError.notADocument("Invalid node.pinned") }
            pinned = b
        } else {
            pinned = nil
        }
        let style = try decodeOptionalDict(obj["style"], label: "node.style")
        let meta = try decodeOptionalDict(obj["meta"], label: "node.meta")
        var node = Node(
            id: id, type: type, shape: nil, text: text,
            pos: Vec2(x: x, y: y), size: Size2(w: w, h: h),
            widthMode: widthMode, parent: parent, pinned: pinned, style: style, meta: meta
        )
        node.legacyShape = legacyShape
        return node
    }

    private static func decodeEdge(from obj: [String: JSONValue]) throws -> Edge {
        guard let id = obj["id"]?.stringValue,
              case .object(let fromObj)? = obj["from"],
              case .object(let toObj)? = obj["to"] else {
            throw FlowdocError.notADocument("Invalid edge fields")
        }
        let from = try decodeEndpoint(from: fromObj)
        let to = try decodeEndpoint(from: toObj)
        let label = try decodeOptionalString(obj["label"], label: "edge.label")
        let kind: EdgeKind? = try decodeOptionalEnum(obj["kind"], label: "edge.kind")
        let arrow: ArrowStyle? = try decodeOptionalEnum(obj["arrow"], label: "edge.arrow")
        let style = try decodeOptionalDict(obj["style"], label: "edge.style")
        return Edge(id: id, from: from, to: to, label: label, kind: kind, arrow: arrow, style: style)
    }

    private static func decodeEndpoint(from obj: [String: JSONValue]) throws -> Endpoint {
        guard let node = obj["node"]?.stringValue else {
            throw FlowdocError.notADocument("Invalid endpoint")
        }
        let port: Port? = try decodeOptionalEnum(obj["port"], label: "endpoint.port")
        return Endpoint(node: node, port: port)
    }

    private static func decodeGroup(from obj: [String: JSONValue]) throws -> Group {
        guard let id = obj["id"]?.stringValue,
              let kindRaw = obj["kind"]?.stringValue,
              let kind = GroupKind(rawValue: kindRaw),
              let children = try decodeOptionalStringArray(obj["children"], label: "group.children") else {
            throw FlowdocError.notADocument("Invalid group fields")
        }
        let title = try decodeOptionalString(obj["title"], label: "group.title")
        let bounds: Rect2? = try decodeOptionalObject(obj["bounds"], label: "group.bounds") { b in
            guard let x = b["x"]?.doubleValue, let y = b["y"]?.doubleValue,
                  let w = b["w"]?.doubleValue, let h = b["h"]?.doubleValue else {
                throw FlowdocError.notADocument("Invalid group.bounds")
            }
            return Rect2(x: x, y: y, w: w, h: h)
        }
        return Group(id: id, kind: kind, title: title, children: children, bounds: bounds)
    }

    private static func decodeOptionalString(_ raw: JSONValue?, label: String) throws -> String? {
        guard let raw, raw != .null else { return nil }
        guard let s = raw.stringValue else { throw FlowdocError.notADocument("Invalid \(label)") }
        return s
    }

    private static func decodeOptionalDouble(_ raw: JSONValue?, label: String) throws -> Double? {
        guard let raw, raw != .null else { return nil }
        guard let d = raw.doubleValue else { throw FlowdocError.notADocument("Invalid \(label)") }
        return d
    }

    private static func decodeOptionalEnum<T: RawRepresentable>(_ raw: JSONValue?, label: String) throws -> T? where T.RawValue == String {
        guard let raw, raw != .null else { return nil }
        guard let s = raw.stringValue, let v = T(rawValue: s) else { throw FlowdocError.notADocument("Invalid \(label)") }
        return v
    }

    private static func decodeOptionalDict(_ raw: JSONValue?, label: String) throws -> [String: JSONValue]? {
        guard let raw, raw != .null else { return nil }
        guard case .object(let d) = raw else { throw FlowdocError.notADocument("Invalid \(label)") }
        return d
    }

    private static func decodeOptionalStringArray(_ raw: JSONValue?, label: String) throws -> [String]? {
        guard let raw, raw != .null else { return nil }
        guard case .array(let items) = raw else { throw FlowdocError.notADocument("Invalid \(label)") }
        var out: [String] = []
        out.reserveCapacity(items.count)
        for item in items {
            guard let s = item.stringValue else { throw FlowdocError.notADocument("Invalid \(label) element") }
            out.append(s)
        }
        return out
    }

    private static func decodeOptionalObject<T>(_ raw: JSONValue?, label: String, _ decode: ([String: JSONValue]) throws -> T) throws -> T? {
        guard let raw, raw != .null else { return nil }
        guard case .object(let obj) = raw else { throw FlowdocError.notADocument("Invalid \(label)") }
        return try decode(obj)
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
