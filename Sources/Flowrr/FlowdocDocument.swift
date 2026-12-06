import Foundation
import SwiftUI
import UniformTypeIdentifiers
import FlowrrKit

extension UTType {
    /// `.flowdoc` 是包（package），Finder 中显示为单个文件。
    static let flowdoc = UTType(exportedAs: "app.flowrr.flowdoc", conformingTo: .package)
}

/// SwiftUI 文档包装：读/写 `.flowdoc` 包。
struct FlowdocDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.flowdoc] }
    static var writableContentTypes: [UTType] { [.flowdoc] }

    var flow: FlowDocument
    let viewport: DocumentViewport
    let diskState: DocumentDiskState
    let recoverySession = UUID()
    let importReport: ImportReport?
    private let otherFiles: [String: Data]

    var isFutureVersion: Bool { flow.version > FlowdocJSON.supportedVersion }
    var previewData: Data? {
        guard let data = otherFiles[FlowdocPackage.previewFileName],
              let preview = FileWrapper(serializedRepresentation: data), preview.isRegularFile else { return nil }
        return preview.regularFileContents
    }

    init(example: Bool = false) {
        var document = example ? FlowDocument.example : FlowDocument()
        if let raw = UserDefaults.standard.string(forKey: "defaultTheme"),
           let theme = ThemeID(rawValue: raw) {
            document.themeId = theme
        }
        self.init(flow: document)
    }

    private init(flow: FlowDocument, view: ViewState? = nil, source: Data? = nil, otherFiles: [String: Data] = [:],
                 importReport: ImportReport? = nil) {
        self.flow = flow
        self.otherFiles = otherFiles
        self.importReport = importReport
        viewport = DocumentViewport(view)
        diskState = DocumentDiskState(source: source)
    }

    init(imported: ImportedDocument) throws {
        try self.init(flow: imported.document, otherFiles: Self.snapshot(imported.sourceFiles()),
                      importReport: imported.report)
    }

    init(configuration: ReadConfiguration) throws {
        try self.init(wrapper: configuration.file)
    }

    init(wrapper: FileWrapper) throws {
        let contents = try FlowdocPackage.open(wrapper, allowsFutureVersion: true)
        try self.init(flow: contents.document, view: contents.view, source: contents.documentData,
                      otherFiles: Self.snapshot(contents.otherFiles))
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let package = try packageForSaving()
        if let data = package.fileWrappers?[FlowdocPackage.documentFileName]?.regularFileContents {
            try diskState.prepareWrite(data)
        }
        return package
    }

    init(copying document: FlowdocDocument, titleSuffix: String = L("（磁盘副本）")) {
        var copy = document.flow
        copy.id = UUID()
        let title = copy.meta?.title ?? L("未命名")
        if copy.meta == nil { copy.meta = Meta() }
        copy.meta?.title = title + titleSuffix
        self.init(flow: copy, view: document.viewport.state, otherFiles: document.otherFiles)
    }

    func packageForSaving(includePreview: Bool = true) throws -> FileWrapper {
        guard !isFutureVersion else {
            throw FlowdocError.unsupportedVersion(flow.version, supported: FlowdocJSON.supportedVersion)
        }
        let files = try otherFiles.mapValues { data in
            guard let file = FileWrapper(serializedRepresentation: data) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return file
        }
        return try FlowdocPackage.makeFileWrapper(
            flow, view: viewport.state ?? .default,
            preserving: files, preview: includePreview ? try? Exporter.thumbnail(document: flow) : nil
        )
    }

    func recordRecovery(original: URL?, capturedAt: Date) throws {
        let package = try packageForSaving(includePreview: false)
        try DraftRecoveryStore.applicationStore().record(
            package, session: recoverySession, title: flow.meta?.title ?? L("未命名"),
            original: original, capturedAt: capturedAt
        )
    }

    private static func snapshot(_ files: [String: FileWrapper]) throws -> [String: Data] {
        try files.mapValues { file in
            guard let data = file.serializedRepresentation else { throw CocoaError(.fileReadUnknown) }
            return data
        }
    }
}

/// Viewport changes travel with the next document save without marking the graph dirty.
final class DocumentViewport: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ViewState?

    init(_ value: ViewState?) { self.value = value }

    var state: ViewState? { lock.withLock { value } }

    func update(_ state: ViewState) {
        lock.withLock { value = state }
    }
}
