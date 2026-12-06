import Foundation

public enum MermaidEditorTools {
    public struct Completion: Equatable {
        public let title: String
        public let text: String
        public let symbol: String?
        public let placeholders: [NSRange]

        init(_ title: String, text: String? = nil, symbol: String? = nil, stops: [String] = []) {
            self.title = title
            self.text = text ?? title
            self.symbol = symbol
            placeholders = stops.compactMap { stop in
                let range = ((text ?? title) as NSString).range(of: stop)
                return range.location == NSNotFound ? nil : range
            }
        }
    }

    public struct CompletionList {
        public let range: NSRange
        public let items: [Completion]
    }

    private static let wordEnd = try! NSRegularExpression(pattern: #"[\p{L}\p{N}_-]+$"#)
    private static let headings = ["flowchart", "graph"].map { Completion($0, text: $0 + " ") }
    private static let directions = ["TD", "TB", "LR", "RL", "BT"].map { Completion($0) }
    private static let shapes = [
        Completion("Rectangle", text: "[\"Text\"]", symbol: "rectangle", stops: ["Text"]),
        Completion("Decision", text: "{\"Condition\"}", symbol: "diamond", stops: ["Condition"]),
        Completion("Circle", text: "((\"Text\"))", symbol: "circle", stops: ["Text"]),
        Completion("Database", text: "[(\"Data\")]", symbol: "cylinder", stops: ["Data"]),
        Completion("Rounded", text: "(\"Text\")", symbol: "rectangle.roundedtop", stops: ["Text"])
    ]
    private static let arrows = [" --> ", " <--> ", " -.-> ", " --- ", " ==> "].map { Completion($0.trimmingCharacters(in: .whitespaces), text: $0) }
    private static let templates = [
        Completion("Decision branch", text: "choice{\"Condition\"}\n  choice -->|Yes| accept[\"Accept\"]\n  choice -->|No| decline[\"Decline\"]",
                   symbol: "arrow.triangle.branch", stops: ["Condition", "Accept", "Decline"]),
        Completion("Loop", text: "check{\"Continue?\"}\n  check -->|Yes| action[\"Action\"] --> check\n  check -->|No| finish[\"Finish\"]",
                   symbol: "arrow.clockwise", stops: ["Continue?", "Action", "Finish"]),
        Completion("Subgraph", text: "subgraph section[\"Title\"]\n    step[\"Step\"]\n  end",
                   symbol: "rectangle.dashed", stops: ["Title", "Step"])
    ]

    public static func completions(_ text: String, at caret: Int, nodes: [Node], explicit: Bool) -> CompletionList {
        let source = text as NSString
        let cursor = min(max(0, caret), source.length)
        let line = source.lineRange(for: NSRange(location: cursor, length: 0))
        let prefix = source.substring(with: NSRange(location: line.location, length: cursor - line.location))
        let trimmed = prefix.trimmingCharacters(in: .whitespaces)
        let full = NSRange(location: 0, length: prefix.utf16.count)
        let tail = wordEnd.firstMatch(in: prefix, range: full)?.range ?? NSRange(location: full.length, length: 0)
        let query = (prefix as NSString).substring(with: tail)
        let replacement = NSRange(location: line.location + tail.location, length: tail.length)
        let insertion = NSRange(location: cursor, length: 0)
        let parts = trimmed.split(whereSeparator: \.isWhitespace)
        if trimmed.hasPrefix("%%") || trimmed.filter({ $0 == "\"" }).count % 2 == 1 {
            return CompletionList(range: insertion, items: [])
        }
        if let first = parts.first, ["flowchart", "graph"].contains(first), (parts.count > 1 || prefix.last?.isWhitespace == true) {
            return CompletionList(range: replacement, items: directions.filter { query.isEmpty || $0.title.hasPrefix(query.uppercased()) })
        }
        if line.location == 0 || (!text.contains("flowchart") && !text.contains("graph ")) {
            return CompletionList(range: replacement, items: headings.filter { $0.title.hasPrefix(query.lowercased()) })
        }
        if explicit, parts.count == 1, prefix.last?.isWhitespace == false,
           MermaidSource.validIdentifier(trimmed) {
            return CompletionList(range: insertion, items: shapes + arrows)
        }

        if let keyword = parts.first, ["style", "classDef", "linkStyle"].contains(keyword), parts.count >= 2 {
            let style = prefix as NSString
            let lastSpace = style.range(of: " ", options: .backwards)
            let comma = style.range(of: ",", options: .backwards)
            let colon = style.range(of: ":", options: .backwards)
            let boundary = max(lastSpace.location == NSNotFound ? 0 : NSMaxRange(lastSpace),
                               comma.location == NSNotFound ? 0 : NSMaxRange(comma))
            let inValue = colon.location != NSNotFound && colon.location >= boundary - 1
            let start = inValue ? NSMaxRange(colon) : boundary
            let raw = style.substring(from: start).trimmingCharacters(in: .whitespaces).lowercased()
            let range = NSRange(location: line.location + start, length: style.length - start)
            let values: [String]
            if inValue {
                let property = style.substring(to: colon.location).split(whereSeparator: { $0 == "," || $0.isWhitespace }).last
                switch property {
                case "stroke-width": values = ["1px", "2px", "4px"]
                case "stroke-dasharray": values = ["6 4", "1 4", "8 3 2 3"]
                default: values = MermaidAppearance.colors.keys.sorted() + ["#3478c0", "transparent"]
                }
            } else {
                values = (keyword == "linkStyle" ? ["stroke", "color"] : MermaidAppearance.colorKeys)
                    + ["stroke-width", "stroke-dasharray"]
            }
            return CompletionList(range: range, items: values.filter { $0.hasPrefix(raw) }
                .map { Completion($0, text: inValue ? $0 : $0 + ":") })
        }

        let normalized = query.lowercased()
        func rank(_ title: String, _ identifier: String) -> Int? {
            if normalized.isEmpty { return 3 }
            if identifier.lowercased().hasPrefix(normalized) { return 0 }
            if title.lowercased().hasPrefix(normalized) { return 1 }
            if title.lowercased().contains(normalized) { return 2 }
            return nil
        }
        var choices: [(Int, Completion)] = []
        for node in nodes {
            if let priority = rank(node.text, node.id) {
                let id = MermaidExporter.identifier(node.id)
                let title = node.text.isEmpty || node.text == node.id ? id : "\(id) · \(node.text)"
                choices.append((priority, Completion(title, text: id)))
            }
        }
        if parts.count <= 1 {
            for template in templates + [Completion("end")] {
                if let rank = rank(template.title, template.title) { choices.append((rank + 1, template)) }
            }
        }
        return CompletionList(range: replacement, items: choices.sorted {
            $0.0 == $1.0 ? $0.1.title.localizedStandardCompare($1.1.title) == .orderedAscending : $0.0 < $1.0
        }.prefix(30).map(\.1))
    }

    public static func indentation(in text: String, at caret: Int) -> String {
        let source = text as NSString
        let line = source.lineRange(for: NSRange(location: caret, length: 0))
        let prefix = source.substring(with: NSRange(location: line.location, length: caret - line.location))
        let indent = prefix.prefix { $0 == " " || $0 == "\t" }
        let statement = prefix.dropFirst(indent.count)
        let extra = statement.hasPrefix("subgraph ") || statement.hasPrefix("flowchart ") || statement.hasPrefix("graph ")
        return String(indent) + (extra ? "  " : "")
    }

    public static func formatted(_ text: String) throws -> String {
        let parsed = try MermaidSource.parse(text)
        let source = text as NSString
        let body = source.substring(with: parsed.body)
        let newline = body.contains("\r\n") ? "\r\n" : "\n"
        var depth = 0
        let result = body.enumeratedLines.map { line -> String in
            let statement = line.source.trimmingCharacters(in: .whitespaces)
            if statement.isEmpty { return "" }
            if statement == "end" || statement == "end;" { depth = max(1, depth - 1) }
            let result = String(repeating: "  ", count: depth) + statement
            if statement.hasPrefix("subgraph ") { depth += 1 }
            if statement.hasPrefix("flowchart ") || statement.hasPrefix("graph ") { depth = 1 }
            return result
        }.joined(separator: newline)
        return source.replacingCharacters(in: parsed.body, with: result)
    }

    public static func folds(in text: String) -> [NSRange] {
        var starts: [Int] = []
        var result: [NSRange] = []
        for line in text.enumeratedLines {
            let statement = line.source.trimmingCharacters(in: .whitespaces)
            if statement.hasPrefix("subgraph ") { starts.append(line.offset) }
            if statement == "end" || statement == "end;", let start = starts.popLast() {
                result.append(NSRange(location: start, length: line.offset + line.source.utf16.count - start))
            }
        }
        return result
    }
}
