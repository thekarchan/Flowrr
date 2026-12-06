import Foundation

public enum FlowchartImportFormat: CaseIterable, Hashable {
    case drawio, mermaid

    public var filenameExtensions: [String] {
        switch self {
        case .drawio: ["drawio", "dio", "xml"]
        case .mermaid: ["mmd", "mermaid", "md", "markdown"]
        }
    }

    public init?(filenameExtension: String) {
        let suffix = filenameExtension.lowercased()
        guard let format = Self.allCases.first(where: { $0.filenameExtensions.contains(suffix) }) else { return nil }
        self = format
    }

    public func read(_ data: Data, sourceName: String?) throws -> ImportedDocument {
        switch self {
        case .drawio:
            return try DrawioImporter.importDocument(from: data, sourceName: sourceName)
        case .mermaid:
            guard let source = String(data: data, encoding: .utf8) else { throw FlowchartImportError.invalidUTF8 }
            let parsed = try MermaidSource.parse(source)
            var document = try MermaidCode.applying(source, parsed: parsed, to: FlowDocument())
            if let sourceName {
                let name = (sourceName as NSString).lastPathComponent
                document.meta = Meta(title: (name as NSString).deletingPathExtension)
                document.importInfo = ImportInfo(format: "mermaid", sourceName: name)
            }
            return ImportedDocument(document: document, report: ImportReport(
                format: "Mermaid", nodeCount: document.graph.nodes.count, edgeCount: document.graph.edges.count,
                groupCount: document.graph.groups.count, notices: [], issues: []
            ))
        }
    }
}

public enum FlowchartImportError: LocalizedError {
    case invalidUTF8

    public var errorDescription: String? {
        FlowrrStrings.text("Mermaid 或 Markdown 文件须使用 UTF-8 编码。")
    }
}
