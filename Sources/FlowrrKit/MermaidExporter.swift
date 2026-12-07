import Foundation

public enum MermaidExporter {
    public static func markdown(document: FlowDocument) -> String {
        var out = "---\n"
        let title = document.meta?.title ?? FlowrrStrings.text("未命名")
        out += "title: \(JSONWriter.string(from: .string(title)))\n"
        out += "theme: \(document.themeId.rawValue)\n"
        out += "---\n\n"
        out += "```mermaid\n"
        out += mermaid(document: document)
        out += "```\n"
        return out
    }

    public static func mermaid(document: FlowDocument) -> String {
        let direction = document.layout?.direction == .LR ? "LR" : "TD"
        var lines = ["flowchart \(direction)"]
        let graph = document.graph
        let nodes = graph.nodesByID
        let groups = Dictionary(graph.groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let grouped = Set(graph.groups.flatMap(\.children))
        var emitted = Set<String>()

        func writeGroup(_ group: Group, depth: Int) {
            guard emitted.insert(group.id).inserted else { return }
            let indent = String(repeating: "  ", count: depth)
            lines.append("\(indent)subgraph \(groupTitle(group))")
            for id in group.children {
                if let child = groups[id] { writeGroup(child, depth: depth + 1) }
                if let node = nodes[id], emitted.insert(id).inserted {
                    lines.append("\(indent)  \(nodeLine(node))")
                }
            }
            lines.append("\(indent)end")
        }
        for group in graph.groups where !grouped.contains(group.id) { writeGroup(group, depth: 1) }
        for node in graph.nodes where !emitted.contains(node.id) { lines.append("  \(nodeLine(node))") }

        var edgeStyles: [String] = []
        for (index, edge) in graph.edges.filter({ nodes[$0.from.node] != nil && nodes[$0.to.node] != nil }).enumerated() {
            lines.append("  \(edgeLine(edge))")
            edgeStyles += edgeStylesFor(edge, index: index).map { "  " + $0 }
        }
        lines += edgeStyles
        lines += graph.nodes.compactMap { nodeStyle($0).map { "  " + $0 } }
        return lines.joined(separator: "\n") + "\n"
    }

    static let modernShapes: [NodeShape: String] = [
        .cloud: "cloud", .trapezoid: "trap-b", .manualOperation: "trap-t", .manualInput: "sl-rect",
        .document: "doc", .multiDocument: "docs", .internalStorage: "win-pane", .tape: "flag",
        .card: "notch-rect", .storedData: "bow-rect", .display: "curv-trap", .triangle: "tri",
        .merge: "flip-tri", .text: "text"
    ]

    static func identifier(_ id: String) -> String {
        let prefix = "fr_id_"
        if MermaidSource.validIdentifier(id), !id.hasPrefix(prefix) { return id }
        return prefix + id.utf8.map { String(format: "%02x", $0) }.joined()
    }

    static func groupTitle(_ group: Group, sourceID: String? = nil) -> String {
        "\(sourceID ?? identifier(group.id))[\"\(escape(group.title ?? group.id))\"]"
    }

    static func edgeLine(_ edge: Edge, nodeID: (String) -> String = identifier) -> String {
        "\(nodeID(edge.from.node)) \(edgeConnector(edge)) \(nodeID(edge.to.node))"
    }

    static func edgeConnector(_ edge: Edge) -> String {
        let arrow: String
        switch (edge.effectiveArrow, edge.ornament) {
        case (.both, .block): arrow = "<==>"
        case (.end, .block): arrow = "==>"
        case (.none, .block): arrow = "==="
        case (.end, .dotted): arrow = "-.->"
        case (.none, .dotted): arrow = "-.-"
        case (.end, _): arrow = "-->"
        case (.both, _): arrow = "<-->"
        case (.none, _): arrow = "---"
        }
        let label = edge.label.flatMap { $0.isEmpty ? nil : "|\(escape($0))|" } ?? ""
        return "\(identifier(edge.id))@\(arrow)\(label)"
    }

    static func edgeStylesFor(_ edge: Edge, index: Int) -> [String] {
        var styles: [String] = []
        var appearance = MermaidAppearance(style: edge.style)
        switch edge.ornament {
        case .curve: styles.append("\(identifier(edge.id))@{ curve: basis }")
        case .dashed where appearance.fields.isEmpty: styles.append("linkStyle \(index) stroke-dasharray:6 4")
        case .dotted where edge.effectiveArrow == .both && appearance.fields.isEmpty:
            styles.append("linkStyle \(index) stroke-dasharray:1 4")
        case .dashed: appearance.fields["stroke-dasharray"] = appearance.fields["stroke-dasharray"] ?? "6 4"
        case .dotted where edge.effectiveArrow == .both:
            appearance.fields["stroke-dasharray"] = appearance.fields["stroke-dasharray"] ?? "1 4"
        default: break
        }
        if !appearance.fields.isEmpty { styles.append("linkStyle \(index) \(appearance.css)") }
        return styles
    }

    static func nodeStyle(_ node: Node, sourceID: String? = nil) -> String? {
        let css = MermaidAppearance(style: node.style).css
        guard !css.isEmpty else { return nil }
        return "style \(sourceID ?? identifier(node.id)) \(css)"
    }

    static func nodeLine(_ node: Node, sourceID: String? = nil) -> String {
        let id = sourceID ?? identifier(node.id)
        let label = escape(node.text)
        switch node.effectiveShape {
        case .diamond: return "\(id){\"\(label)\"}"
        // Older Mermaid renderers do not recognize the person shape keyword.
        case .stadium, .actor: return "\(id)([\"\(label)\"])"
        case .roundRect: return "\(id)(\"\(label)\")"
        case .circle, .ellipse: return "\(id)((\"\(label)\"))"
        case .predefinedProcess: return "\(id)[[\"\(label)\"]]"
        case .database: return "\(id)[(\"\(label)\")]"
        case .preparation: return "\(id){{\"\(label)\"}}"
        case .data: return "\(id)[/\"\(label)\"/]"
        default:
            let shape = [.textBox, .listItem].contains(node.effectiveShape) ? .text : node.effectiveShape
            guard let name = modernShapes[shape] else { return "\(id)[\"\(label)\"]" }
            return "\(id)@{ shape: \(name), label: \(JSONWriter.string(from: .string(label))) }"
        }
    }

    static func escape(_ text: String) -> String {
        var needsEscape = false
        var copy = text
        copy.withUTF8 { utf8 in
            for b in utf8 {
                if b == 0x23 || b == 0x3C || b == 0x3E || b == 0x22 || b == 0x0A || b == 0x7C {
                    needsEscape = true
                    break
                }
            }
        }
        if !needsEscape { return text }
        var out: [UInt8] = []
        out.reserveCapacity(text.utf8.count + 16)
        copy.withUTF8 { utf8 in
            var cleanStart = 0
            for i in 0..<utf8.count {
                let b = utf8[i]
                let replacement: StaticString?
                switch b {
                case 0x23: replacement = "#35;"
                case 0x3C: replacement = "#60;"
                case 0x3E: replacement = "#62;"
                case 0x22: replacement = "#quot;"
                case 0x0A: replacement = "<br/>"
                case 0x7C: replacement = "#124;"
                default: replacement = nil
                }
                if let replacement {
                    if i > cleanStart { out.append(contentsOf: utf8[cleanStart..<i]) }
                    replacement.withUTF8Buffer { out.append(contentsOf: $0) }
                    cleanStart = i &+ 1
                }
            }
            if cleanStart < utf8.count { out.append(contentsOf: utf8[cleanStart..<utf8.count]) }
        }
        return String(decoding: out, as: UTF8.self)
    }
}
