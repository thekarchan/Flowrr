import Darwin
import Foundation
import FlowrrKit

struct AutomationService {
    private let root: URL?
    private let files = FileManager.default

    init(root: URL? = nil) throws {
        self.root = root.map(AutomationIPC.canonical)
        if let root = self.root {
            var directory = ObjCBool(false)
            guard files.fileExists(atPath: root.path, isDirectory: &directory), directory.boolValue else {
                throw AutomationError("invalid_path", "The MCP root must be an existing directory.")
            }
        }
    }

    func run(_ operation: FlowrrAutomation.Operation, arguments: FlowrrAutomation.Arguments) throws -> JSONValue {
        try operation.check(arguments)
        func string(_ key: String) -> String? { arguments[key]?.stringValue }
        switch operation {
        case .version:
            return .object(["version": .string(Self.version), "flowdoc_version": .number(Double(FlowdocJSON.supportedVersion))])
        case .capabilities:
            return .object(["tools": .array(FlowrrAutomation.Operation.allCases.map(\.tool)),
                            "formats": .object(["import": .array(["mermaid", "md", "drawio"].map(JSONValue.string)),
                                               "export": .array(["png", "svg", "pdf", "mmd", "md"].map(JSONValue.string))])])
        case .create:
            let output = try documentURL(string("path"))
            guard string("source") == nil || arguments["graph"] == nil else {
                throw AutomationError("invalid_arguments", "Supply source or graph.")
            }
            var document = FlowDocument()
            if let source = string("source") {
                let parsed = try MermaidSource.parse(source)
                document = try MermaidCode.applying(source, parsed: parsed, to: document)
            } else if let graph = arguments["graph"] {
                document.graph = try FlowrrAutomation.decode(Graph.self, from: graph)
            }
            if let title = string("title") { document.meta = Meta(title: title) }
            return try create(document, to: output)
        case .importDocument:
            let input = try path(string("input"), extensions: Set(FlowchartImportFormat.allCases.flatMap(\.filenameExtensions)))
            let output = try documentURL(string("path"))
            guard let format = FlowchartImportFormat(filenameExtension: input.pathExtension) else {
                throw AutomationError("invalid_path", "Unsupported flowchart extension.")
            }
            do {
                let imported = try format.read(Data(contentsOf: input), sourceName: input.lastPathComponent)
                return try create(imported.document, to: output, preserving: imported.sourceFiles())
            } catch FlowchartImportError.invalidUTF8 {
                throw AutomationError("invalid_source", "Mermaid/Markdown source must be UTF-8.")
            }
        case .read:
            return try read(documentURL(string("path")))
        case .search:
            let document = try readDocument(documentURL(string("path")))
            return try FlowrrAutomation.search(string("query") ?? "", type: string("type"), in: document)
        case .validate:
            guard (string("path") == nil) != (string("source") == nil) else {
                throw AutomationError("invalid_arguments", "Supply exactly one of path or source.")
            }
            if let source = string("source") {
                do {
                    _ = try MermaidSource.parse(source)
                    return .object(["valid": .bool(true), "issues": .array([])])
                } catch let issue as MermaidDiagnostic {
                    return .object(["valid": .bool(false), "issues": .array([.object([
                        "code": .string("invalid_mermaid"), "message": .string(issue.message),
                        "line": .number(Double(issue.line)), "offset": .number(Double(issue.range.location)),
                        "length": .number(Double(issue.range.length))
                    ])])])
                }
            }
            return try FlowrrAutomation.validate(readDocument(documentURL(string("path"))))
        case .export:
            let input = try documentURL(string("path"))
            let output = try path(string("output"), extensions: ["png", "svg", "pdf", "mmd", "mermaid", "md", "markdown"])
            try ensureNew(output)
            let document = try readDocument(input)
            let scale = arguments["scale"]?.doubleValue ?? 2
            guard scale.isFinite, (0.1...8).contains(scale) else {
                throw AutomationError("invalid_arguments", "Scale must be between 0.1 and 8.")
            }
            let options = ExportOptions(scale: CGFloat(scale), fillBackground: arguments["transparent"] != .bool(true))
            let data: Data
            switch output.pathExtension.lowercased() {
            case "png": data = try Exporter.png(document: document, options: options)
            case "svg": data = Data(SVGExporter.svg(document: document, options: options).utf8)
            case "pdf": data = try Exporter.pdf(document: document, options: options, paginateFrames: arguments["pages"] == .bool(true))
            case "md", "markdown": data = Data(MermaidExporter.markdown(document: document).utf8)
            default: data = Data(MermaidExporter.mermaid(document: document).utf8)
            }
            try data.write(to: output, options: [.withoutOverwriting])
            return .object(["path": .string(output.path), "bytes": .number(Double(data.count))])
        case .open:
            let input = try documentURL(string("path"))
            _ = try diskSnapshot(input)
            let tool = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
            let sibling = tool.deletingLastPathComponent().appendingPathComponent("Flowrr.app")
            let enclosing = tool.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let options: [String]
            if files.fileExists(atPath: sibling.path) { options = ["-a", sibling.path] }
            else if enclosing.pathExtension == "app" { options = ["-a", enclosing.path] }
            else { options = ["-b", "app.flowrr.Flowrr"] }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = options + [input.path]
            process.standardOutput = FileHandle.standardError
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw AutomationError("open_failed", "Launch Services could not open Flowrr.") }
            return .object(["path": .string(input.path), "opened": .bool(true)])
        default:
            let input = try documentURL(string("path"))
            return try edit(operation, arguments: arguments, url: input)
        }
    }

    private func readDocument(_ url: URL) throws -> FlowDocument {
        guard case .object(let payload) = try read(url), let document = payload["document"] else {
            throw AutomationError("operation_failed", "The document read returned no graph.")
        }
        return try FlowrrAutomation.decode(FlowDocument.self, from: document)
    }

    private func read(_ url: URL) throws -> JSONValue {
        if let reply = try AutomationIPC.message(to: url, request: .init(operation: .read, arguments: [:])) {
            return try reply.value()
        }
        let snapshot = try diskSnapshot(url)
        return try FlowrrAutomation.snapshot(snapshot.document, view: snapshot.view ?? .default,
                                             revision: FlowrrAutomation.revision(of: snapshot.documentData), location: "disk")
    }

    private func diskSnapshot(_ url: URL) throws -> FlowdocPackage.Contents {
        try coordinated(url, write: false) { url in
            let wrapper = try FileWrapper(url: url, options: .immediate)
            guard wrapper.isDirectory else { throw AutomationError("invalid_path", "A .flowdoc path must be a document package.") }
            return try FlowdocPackage.open(wrapper)
        }
    }

    private func edit(_ operation: FlowrrAutomation.Operation, arguments: FlowrrAutomation.Arguments, url: URL) throws -> JSONValue {
        let graphArguments = arguments.filter { $0.key != "path" && $0.key != "expected_revision" }
        let liveRequest = AutomationIPC.Request(operation: operation, arguments: arguments.filter { $0.key != "path" })
        if let reply = try AutomationIPC.message(to: url, request: liveRequest) { return try reply.value() }
        return try coordinated(url, write: true) { url in
            // A window may have opened after the first lookup. Exit the coordinated write
            // before retrying against the app, to avoid competing with its autosave.
            if AutomationIPC.isListening(at: url) {
                throw AutomationError("revision_conflict", "The document opened in Flowrr. Read its live revision before editing.")
            }
            let wrapper = try FileWrapper(url: url, options: .immediate)
            guard wrapper.isDirectory else { throw AutomationError("invalid_path", "A .flowdoc path must be a document package.") }
            let snapshot = try FlowdocPackage.open(wrapper)
            let revision = FlowrrAutomation.revision(of: snapshot.documentData)
            guard arguments["expected_revision"] == .string(revision) else {
                throw AutomationError("revision_conflict", "The document has changed. Read its current revision before editing.")
            }
            let outcome = try FlowrrAutomation.edit(operation, arguments: graphArguments, document: snapshot.document)
            var extras = snapshot.otherFiles
            if outcome.document.graph != snapshot.document.graph { extras[FlowdocPackage.previewFileName] = nil }
            let package = try FlowdocPackage.makeFileWrapper(outcome.document, view: snapshot.view ?? .default, preserving: extras)
            guard let bytes = package.fileWrappers?[FlowdocPackage.documentFileName]?.regularFileContents else {
                throw AutomationError("write_failed", "The new package has no document data.")
            }
            try package.write(to: url, options: .atomic, originalContentsURL: nil)
            return .object(["result": outcome.result, "revision": .string(FlowrrAutomation.revision(of: bytes)), "location": .string("disk")])
        }
    }

    private func create(_ document: FlowDocument, to url: URL,
                        preserving extras: [String: FileWrapper] = [:]) throws -> JSONValue {
        try ensureNew(url)
        try FlowrrAutomation.ensureValid(document)
        let package = try FlowdocPackage.makeFileWrapper(document, view: .default, preserving: extras)
        let staging = url.deletingLastPathComponent().appendingPathComponent(".flowrr-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: staging) }
        try package.write(to: staging, options: [], originalContentsURL: nil)
        let result = staging.path.withCString { source in
            url.path.withCString { destination in renamex_np(source, destination, UInt32(RENAME_EXCL)) }
        }
        guard result == 0 else {
            let error = errno
            if error == EEXIST { throw AutomationError("destination_exists", "The destination already exists.") }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        let bytes = try FlowdocJSON.encode(document)
        return .object(["path": .string(url.path), "revision": .string(FlowrrAutomation.revision(of: bytes)),
                        "nodes": .number(Double(document.graph.nodes.count)), "edges": .number(Double(document.graph.edges.count)),
                        "groups": .number(Double(document.graph.groups.count))])
    }

    private func ensureNew(_ url: URL) throws {
        if files.fileExists(atPath: url.path) || (try? files.destinationOfSymbolicLink(atPath: url.path)) != nil {
            throw AutomationError("destination_exists", "The destination already exists: \(url.lastPathComponent).")
        }
    }

    private func documentURL(_ value: String?) throws -> URL { try path(value, extensions: ["flowdoc"]) }

    private func path(_ value: String?, extensions: Set<String>) throws -> URL {
        guard let value, !value.isEmpty, !value.utf8.contains(0) else {
            throw AutomationError("invalid_path", "Supply a local file path.")
        }
        let url = URL(fileURLWithPath: value, relativeTo: root)
        // Resolve the parent explicitly since the destination might not exist yet.
        let parent = AutomationIPC.canonical(url.deletingLastPathComponent())
        let resolved = AutomationIPC.canonical(parent.appendingPathComponent(url.lastPathComponent))
        guard extensions.contains(resolved.pathExtension.lowercased()) else {
            throw AutomationError("invalid_path", "Expected \(extensions.sorted().joined(separator: ", ")).")
        }
        if let root, !resolved.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/") {
            throw AutomationError("path_outside_root", "The path is outside the configured MCP root.")
        }
        if resolved.deletingLastPathComponent().pathComponents.contains(where: { $0.lowercased().hasSuffix(".flowdoc") }) {
            throw AutomationError("invalid_path", "Paths inside a document package cannot be accessed directly.")
        }
        return resolved
    }

    private func coordinated<T>(_ url: URL, write: Bool, _ operation: (URL) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var error: NSError?
        var result: Result<T, Error>?
        if write {
            coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &error) { coordinatedURL in
                result = Result { try operation(coordinatedURL) }
            }
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &error) { coordinatedURL in
                result = Result { try operation(coordinatedURL) }
            }
        }
        if let error { throw error }
        guard let result else { throw AutomationError("document_busy", "File coordination did not complete.") }
        return try result.get()
    }

    static var version: String {
        let tool = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let sibling = tool.deletingLastPathComponent().appendingPathComponent("Flowrr.app")
        let parent = tool.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for bundle in [Bundle.main, Bundle(url: sibling), Bundle(url: parent)].compactMap({ $0 }) {
            if let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String { return version }
        }
        return "0.1.8"
    }
}
