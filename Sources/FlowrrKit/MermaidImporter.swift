import Foundation

/// 解析 Mermaid `flowchart` / `graph` 文本为可编辑的 Flowrr 图并自动布局。
public enum MermaidImporter {
    public static func parse(_ raw: String) -> FlowDocument? {
        let lines = unwrapCodeFence(raw)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("%%") }

        guard let header = lines.first else { return nil }
        guard let direction = parseHeader(header) else { return nil }

        var nodesByID: [String: Node] = [:]
        var nodeOrder: [String] = []
        var edges: [Edge] = []
        var groups: [Group] = []
        var subgraphStack: [(id: String, title: String, members: [String])] = []

        func ensureNode(_ id: String, label: String? = nil, type: NodeType? = nil, shape: NodeShape? = nil) {
            if var existing = nodesByID[id] {
                if let label, !label.isEmpty, existing.text == id || existing.text.isEmpty {
                    existing.text = label
                    existing.size = TextMeasurer.measure(text: label)
                }
                if let type { existing.type = type }
                if let shape { existing.shape = shape }
                nodesByID[id] = existing
            } else {
                let text = (label?.isEmpty == false ? label! : id)
                let resolvedType = type ?? .process
                var node = Node(id: id, type: resolvedType, shape: shape, text: text, pos: .zero,
                                size: TextMeasurer.measure(text: text))
                if resolvedType == .decision { node.nodeColor = .amber }
                nodesByID[id] = node
                nodeOrder.append(id)
            }
            if !subgraphStack.isEmpty {
                let last = subgraphStack.count - 1
                if !subgraphStack[last].members.contains(id) {
                    subgraphStack[last].members.append(id)
                }
            }
        }

        for line in lines.dropFirst() {
            let trimmed = line.hasSuffix(";") ? String(line.dropLast()).trimmingCharacters(in: .whitespaces) : line
            if trimmed.isEmpty { continue }

            // Subgraph open/close
            if trimmed.lowercased().hasPrefix("subgraph ") {
                let rest = String(trimmed.dropFirst("subgraph ".count)).trimmingCharacters(in: .whitespaces)
                let title = stripQuotes(rest)
                let groupID = "g\(groups.count + subgraphStack.count + 1)"
                subgraphStack.append((id: groupID, title: title.isEmpty ? groupID : title, members: []))
                continue
            }
            if trimmed.lowercased() == "end" {
                if let popped = subgraphStack.popLast(), !popped.members.isEmpty {
                    groups.append(Group(id: popped.id, kind: .group, title: popped.title, children: popped.members))
                }
                continue
            }

            // Skip Mermaid styling directives
            let lower = trimmed.lowercased()
            if lower.hasPrefix("style ") || lower.hasPrefix("classdef ") || lower.hasPrefix("class ")
                || lower.hasPrefix("linkstyle ") || lower.hasPrefix("click ") {
                continue
            }

            // Try parsing edge chain (supports A --> B --> C and labeled edges)
            let segments = splitEdgeChain(trimmed)
            if segments.count >= 2 {
                var previousID: String?
                for index in segments.indices {
                    let parsed = parseNodeToken(segments[index].nodeText)
                    guard !parsed.id.isEmpty else { continue }
                    ensureNode(parsed.id, label: parsed.label, type: parsed.type, shape: parsed.shape)
                    if let prev = previousID, let connector = segments[index].incoming {
                        let edgeID = "e\(edges.count + 1)"
                        edges.append(Edge(
                            id: edgeID,
                            from: Endpoint(node: prev),
                            to: Endpoint(node: parsed.id),
                            label: connector.label,
                            kind: .orthogonal,
                            arrow: connector.arrow
                        ))
                    }
                    previousID = parsed.id
                }
            } else {
                let parsed = parseNodeToken(trimmed)
                if !parsed.id.isEmpty, parsed.hasExplicitShape {
                    ensureNode(parsed.id, label: parsed.label, type: parsed.type, shape: parsed.shape)
                }
            }
        }

        while let popped = subgraphStack.popLast() {
            if !popped.members.isEmpty {
                groups.append(Group(id: popped.id, kind: .group, title: popped.title, children: popped.members))
            }
        }

        guard !nodeOrder.isEmpty else { return nil }
        var nodes = nodeOrder.compactMap { nodesByID[$0] }
        var graph = Graph(nodes: nodes, edges: edges, groups: groups)
        let positions = LayeredLayout.positions(for: graph, options: LayoutOptions(direction: direction))
        for index in nodes.indices {
            if let pos = positions[nodes[index].id] {
                nodes[index].pos = pos
            }
        }
        graph.nodes = nodes
        return FlowDocument(layout: LayoutSpec(engine: .layered, direction: direction), graph: graph)
    }

    // MARK: Private parsing helpers

    private static func unwrapCodeFence(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if !lines.isEmpty { lines.removeFirst() }
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    private static func parseHeader(_ line: String) -> LayoutDirection? {
        let parts = line.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
        guard parts.count >= 1, parts[0] == "flowchart" || parts[0] == "graph" else { return nil }
        let dir = parts.count >= 2 ? parts[1].replacingOccurrences(of: ";", with: "") : "td"
        switch dir {
        case "lr", "rl": return .LR
        case "td", "tb", "bt": return .TB
        default: return .TB
        }
    }

    private struct IncomingConnector {
        let arrow: ArrowStyle
        let label: String?
    }

    private struct ChainSegment {
        let incoming: IncomingConnector?
        let nodeText: String
    }

    private static func splitEdgeChain(_ line: String) -> [ChainSegment] {
        // Regex matches common Mermaid flowchart arrows with optional |label| or -- label -->
        let pattern = #"\s*(?:(<-->|<==>|-->|==>|-\.->|---|===|-\.-)(?:\|([^|]*)\|)?|--\s+([^-\n]+?)\s+-->|-\.\s+([^.\n]+?)\s+\.->)\s*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = line as NSString
        let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [] }

        var result: [ChainSegment] = []
        var cursor = 0
        var pending: IncomingConnector? = nil

        for match in matches {
            let nodeSlice = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                .trimmingCharacters(in: .whitespaces)
            if !nodeSlice.isEmpty {
                result.append(ChainSegment(incoming: pending, nodeText: nodeSlice))
            }
            let rawOp = match.range(at: 1).location != NSNotFound ? ns.substring(with: match.range(at: 1)) : "-->"
            let pipeLabel = match.range(at: 2).location != NSNotFound ? ns.substring(with: match.range(at: 2)) : nil
            let dashLabel = match.range(at: 3).location != NSNotFound ? ns.substring(with: match.range(at: 3)) : nil
            let dotLabel = match.range(at: 4).location != NSNotFound ? ns.substring(with: match.range(at: 4)) : nil
            let labelText = (pipeLabel ?? dashLabel ?? dotLabel)?.trimmingCharacters(in: .whitespaces)
            let arrow: ArrowStyle
            if rawOp.hasPrefix("<") {
                arrow = .both
            } else if rawOp == "---" || rawOp == "===" || rawOp == "-.-" {
                arrow = .none
            } else {
                arrow = .end
            }
            pending = IncomingConnector(arrow: arrow, label: labelText?.isEmpty == false ? stripQuotes(labelText!) : nil)
            cursor = match.range.location + match.range.length
        }

        let tail = ns.substring(from: cursor).trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty {
            result.append(ChainSegment(incoming: pending, nodeText: tail))
        }
        return result
    }

    private struct ParsedNode {
        let id: String
        let label: String?
        let type: NodeType?
        let shape: NodeShape?
        let hasExplicitShape: Bool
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

    private static func parseNodeToken(_ token: String) -> ParsedNode {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        for spec in nodeShapes {
            if let openRange = trimmed.range(of: spec.open), trimmed.hasSuffix(spec.close) {
                let id = String(trimmed[..<openRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                guard !id.isEmpty, isValidID(id) else { continue }
                let labelStart = openRange.upperBound
                let labelEnd = trimmed.index(trimmed.endIndex, offsetBy: -spec.close.count)
                guard labelStart <= labelEnd else { continue }
                let rawLabel = String(trimmed[labelStart..<labelEnd]).trimmingCharacters(in: .whitespaces)
                return ParsedNode(
                    id: id,
                    label: stripQuotes(rawLabel),
                    type: spec.type,
                    shape: spec.shape == .rect ? .roundRect : spec.shape,
                    hasExplicitShape: true
                )
            }
        }

        let cleanID = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        return ParsedNode(
            id: isValidID(cleanID) ? cleanID : "",
            label: nil,
            type: nil,
            shape: nil,
            hasExplicitShape: false
        )
    }

    private static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-"
        }
    }

    static func stripQuotes(_ text: String) -> String {
        if text.count >= 2, (text.hasPrefix("\"") && text.hasSuffix("\"")) || (text.hasPrefix("'") && text.hasSuffix("'")) {
            return String(text.dropFirst().dropLast())
        }
        return text
    }
}
