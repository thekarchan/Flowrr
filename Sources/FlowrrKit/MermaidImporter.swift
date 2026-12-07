import Foundation

/// 解析 Mermaid `flowchart` / `graph` 文本为可编辑的 Flowrr 图并自动布局。
public enum MermaidImporter {
    public static func parse(_ raw: String) -> FlowDocument? {
        guard let source = try? MermaidSource.parse(raw), !source.graph.nodes.isEmpty else { return nil }
        return source.document()
    }

    static let nodeShapes: [(open: String, close: String, type: NodeType, shape: NodeShape?)] = [
        ("[/", "/]", .process, .data),
        ("([", "])", .actor, .stadium),
        ("((", "))", .actor, .ellipse),
        ("[[", "]]", .system, .predefinedProcess),
        ("[(", ")]", .system, .database),
        ("{{", "}}", .decision, .preparation),
        ("[", "]", .process, .rect),
        ("(", ")", .actor, .stadium),
        ("{", "}", .decision, .diamond)
    ]

    static func stripQuotes(_ text: String) -> String {
        if text.count >= 2, (text.hasPrefix("\"") && text.hasSuffix("\"")) || (text.hasPrefix("'") && text.hasSuffix("'")) {
            return String(text.dropFirst().dropLast())
        }
        return text
    }
}
