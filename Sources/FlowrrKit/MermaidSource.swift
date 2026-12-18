import Foundation

/// Source ranges report UTF-16 offsets, matching NSTextView and JSON-RPC diagnostics.
public struct MermaidDiagnostic: LocalizedError, Equatable {
    public let line: Int
    public let range: NSRange
    public let insertion: String?
    public let insertionOffset: Int?
    public fileprivate(set) var precedingTokens: [MermaidToken] = []
    private let messageFormat: String
    private let messageArguments: [String]

    init(line: Int, range: NSRange, message: String, arguments: [String] = [], insertion: String? = nil,
         insertionOffset: Int? = nil) {
        self.line = line
        self.range = range
        self.messageFormat = message
        self.messageArguments = arguments
        self.insertion = insertion
        self.insertionOffset = insertionOffset
    }

    /// Stable English message for the CLI and MCP protocol.
    public var message: String {
        String(format: messageFormat, arguments: messageArguments)
    }

    public var errorDescription: String? {
        let format = FlowrrStrings.text(messageFormat)
        let localized = String(format: format, locale: FlowrrLanguage.current.locale, arguments: messageArguments)
        return FlowrrStrings.format("mermaid.diagnostic", fallback: "Mermaid · %1$ld: %2$@", line, localized)
    }
}

public struct MermaidToken: Equatable {
    public enum Kind { case keyword, direction, identifier, label, connector, delimiter, style, attribute, value, comment }
    public let kind: Kind
    public let range: NSRange
}

public struct MermaidSource {
    public enum Object: Hashable { case node(String), edge(Int), group(String) }
    public struct Reference {
        public let object: Object
        public let range: NSRange
        // A full node definition, connector expression, or subgraph title.
        let definition: Bool
        let label: NSRange?
        let jsonLabel: Bool

        init(object: Object, range: NSRange, definition: Bool, label: NSRange? = nil, jsonLabel: Bool = false) {
            self.object = object
            self.range = range
            self.definition = definition
            self.label = label
            self.jsonLabel = jsonLabel
        }
    }

    public let direction: LayoutDirection
    public let reversedLayout: Bool
    public let graph: Graph
    public let tokens: [MermaidToken]
    public let references: [Reference]
    public let body: NSRange
    let directionRange: NSRange?
    let statements: [(range: NSRange, objects: [Object])]
    let explicitEdges: Set<Int>
    let groupEnds: [String: Int]
    let syntaxParents: [String: String]
    let styleStatements: [(range: NSRange, objects: [Object])]

    public static func looksLikeMermaid(_ text: String) -> Bool {
        text.enumeratedLines.contains {
            let trimmed = $0.source.trimmingCharacters(in: .whitespaces)
            return headerPrefix.firstMatch(in: trimmed, range: NSRange(location: 0, length: trimmed.utf16.count)) != nil
                || fenceKind(trimmed) == .mermaid
                || unsupportedDiagrams.contains(String(trimmed.split(whereSeparator: \.isWhitespace).first ?? ""))
        }
    }

    public static func parse(_ text: String) throws -> Self {
        let parser = Parser(text)
        do {
            return try parser.parse()
        } catch var issue as MermaidDiagnostic {
            issue.precedingTokens = parser.tokens.sorted { $0.range.location < $1.range.location }
            throw issue
        }
    }

    /// Standalone import uses the same strict grammar as live edits and smart paste.
    public func document() -> FlowDocument {
        var document = FlowDocument(layout: LayoutSpec(engine: .layered, direction: direction), graph: graph)
        for index in document.graph.nodes.indices {
            document.graph.nodes[index].size = TextMeasurer.measure(text: document.graph.nodes[index].text)
        }
        let positions = positions(for: document.graph)
        for index in document.graph.nodes.indices {
            let id = document.graph.nodes[index].id
            if let position = positions[id] { document.graph.nodes[index].pos = position }
        }
        return document
    }

    func positions(for graph: Graph) -> [String: Vec2] {
        let positions = LayeredLayout.positions(for: graph, options: LayoutOptions(direction: direction))
        guard reversedLayout else { return positions }
        let widthByID = graph.nodesByID
        return positions.reduce(into: [:]) { result, pair in
            let (id, pos) = pair
            let size = widthByID[id]?.size ?? Size2(w: 0, h: 0)
            result[id] = direction == .LR ? Vec2(x: -pos.x - size.w, y: pos.y) : Vec2(x: pos.x, y: -pos.y - size.h)
        }
    }

    private enum Fence { case mermaid, other, close }

    private static func fenceKind(_ text: String) -> Fence? {
        let line = text.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("```") || line.hasPrefix("~~~") else { return nil }
        let marker = line.first!
        let suffix = line.drop(while: { $0 == marker }).trimmingCharacters(in: .whitespaces)
        if suffix.isEmpty { return .close }
        return suffix.lowercased() == "mermaid" ? .mermaid : .other
    }

    private static let unsupportedDiagrams: Set<String> = [
        "sequenceDiagram", "classDiagram", "stateDiagram", "stateDiagram-v2", "erDiagram", "gantt", "pie",
        "mindmap", "timeline", "gitGraph", "journey", "architecture-beta", "block-beta", "sankey-beta"
    ]
    private static let headerPrefix = try! NSRegularExpression(pattern: #"^(flowchart|graph)(?:\s|;|$)"#)
    private static let header = try! NSRegularExpression(pattern: #"^(flowchart|graph)(?:\s+(TD|TB|LR|RL|BT))?$"#)
    private static let identifier = try! NSRegularExpression(pattern: #"^[\p{L}\p{N}_]+(?:-[\p{L}\p{N}_]+)*"#)
    private static let connector = try! NSRegularExpression(
        pattern: #"^(?:(<-->|<==>|-->|==>|-\.\->|---|===|-\.-)(?:\s*\|([^|]*)\|)?|--\s+(.+?)\s+-->|-\.\s+(.+?)\s+\.->)"#
    )
    private static let modernShape = try! NSRegularExpression(
        pattern: #"^@\{\s*shape\s*:\s*([\w-]+)\s*,\s*label\s*:\s*("(?:[^"\\]|\\.)*")\s*\}"#
    )
    private static let linkStyle = try! NSRegularExpression(pattern: #"^linkStyle\s+(\d+)\s+(stroke-dasharray:\s*(?:6 4|1 4)|stroke-width:\s*4px)$"#)
    private static let styleHead = try! NSRegularExpression(pattern: #"^(style|classDef|class|linkStyle)\s+([\p{L}\p{N}_-]+(?:,[\p{L}\p{N}_-]+)*)\s+"#)
    private static let curveStyle = try! NSRegularExpression(pattern: #"^([\w-]+)@\{\s*curve\s*:\s*basis\s*\}$"#)
    private static let reserved: Set<String> = ["end", "subgraph", "flowchart", "graph", "direction",
                                               "style", "classDef", "class", "linkStyle", "click"]

    static func validIdentifier(_ id: String) -> Bool {
        guard !id.isEmpty, !reserved.contains(id) else { return false }
        var prevHyphen = true
        for scalar in id.unicodeScalars {
            let v = scalar.value
            if (v >= 0x61 && v <= 0x7A) || (v >= 0x41 && v <= 0x5A) || (v >= 0x30 && v <= 0x39) || v == 0x5F {
                prevHyphen = false
            } else if v == 0x2D { // '-'
                if prevHyphen { return false }
                prevHyphen = true
            } else if v >= 0x80 && (CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)) {
                prevHyphen = false
            } else {
                return false
            }
        }
        return !prevHyphen
    }

    private final class Parser {
        let text: String
        let lines: [String.SourceLine]
        var tokens: [MermaidToken] = []
        var references: [Reference] = []
        var statements: [(range: NSRange, objects: [Object])] = []
        var graph = Graph()
        var nodes: [String: Int] = [:]
        var defined = Set<String>()
        var groupIndices: [String: Int] = [:]
        var groups: [String] = []
        var members: [String: Set<String>] = [:]
        var parents: [String: String] = [:]
        var groupEnds: [String: Int] = [:]
        var explicitEdges: [String: Int] = [:]
        var edgeStyles: [(Int?, String?, EdgeOrnament, String.SourceLine, NSRange)] = []
        private struct Styling {
            let targets: [String]
            let appearance: MermaidAppearance?
            let className: String?
            let line: String.SourceLine
            let range: NSRange
            let links: Bool
            let inline: Bool
        }

        private var classes: [String: MermaidAppearance] = [:]
        private var styling: [Styling] = []
        var styleStatements: [(range: NSRange, objects: [Object])] = []

        init(_ text: String) {
            self.text = text
            lines = text.enumeratedLines
        }

        func parse() throws -> MermaidSource {
            let content = try diagramLines()
            var direction: LayoutDirection?
            var reversedLayout = false
            var directionRange: NSRange?
            for line in content.lines {
                if line.number.isMultiple(of: 128), Task.isCancelled { throw CancellationError() }
                let input = line.source as NSString
                var cursor = Cursor(text: input)
                cursor.skipSpaces()
                if cursor.end { continue }
                if cursor.take("%%{") != nil { throw issue(line, cursor.position - 3, "Mermaid directives are unsupported.") }
                if cursor.take("%%") != nil {
                    add(.comment, NSRange(location: cursor.position - 2, length: input.length - cursor.position + 2), line)
                    continue
                }
                if direction == nil {
                    let raw = input.substring(from: cursor.position)
                    let headerText = raw.trimmingCharacters(in: .whitespaces)
                    let clean = headerText.hasSuffix(";") ? String(headerText.dropLast()).trimmingCharacters(in: .whitespaces) : headerText
                    let range = NSRange(location: cursor.position, length: clean.utf16.count)
                    guard let match = MermaidSource.header.firstMatch(in: clean, range: NSRange(location: 0, length: range.length)) else {
                        throw issue(line, cursor.position, "Expected ‘flowchart TD’ or ‘flowchart LR’.")
                    }
                    let keyword = match.range(at: 1)
                    add(.keyword, NSRange(location: range.location, length: keyword.length), line)
                    let value = match.range(at: 2)
                    if value.location != NSNotFound {
                        let local = NSRange(location: range.location + value.location, length: value.length)
                        let rawDirection = input.substring(with: local)
                        reversedLayout = rawDirection == "RL" || rawDirection == "BT"
                        add(.direction, local, line)
                        directionRange = line.absolute(local)
                        direction = rawDirection == "LR" || rawDirection == "RL" ? .LR : .TB
                    } else { direction = .TB }
                    continue
                }
                try parseLine(&cursor, line)
            }
            guard let direction else {
                throw MermaidDiagnostic(line: content.lines.first?.number ?? 1,
                                       range: NSRange(location: content.body.location, length: 0),
                                       message: "Add a flowchart header.", insertion: "flowchart TD\n")
            }
            if let group = groups.last {
                throw MermaidDiagnostic(line: (content.lines.last?.number ?? 0) + 1,
                                       range: NSRange(location: NSMaxRange(content.body), length: 0),
                                       message: "Close subgraph ‘%@’ with ‘end’.", arguments: [group], insertion: "\nend\n")
            }

            var used = Set(nodes.keys).union(groupIndices.keys)
            for (id, index) in explicitEdges {
                guard used.insert(id).inserted else {
                    let reference = references.first { $0.object == .edge(index) }!
                    let line = lines.last { $0.offset <= reference.range.location }!
                    throw issue(line, reference.range.location - line.offset, "The ID ‘%@’ is already in use.", id)
                }
            }
            var nextEdge = 1
            for index in graph.edges.indices where graph.edges[index].id.isEmpty {
                while !used.insert("e\(nextEdge)").inserted { nextEdge += 1 }
                graph.edges[index].id = "e\(nextEdge)"
                nextEdge += 1
            }
            for (ordinal, id, ornament, line, range) in edgeStyles {
                guard let index = ordinal ?? id.flatMap({ explicitEdges[$0] }), graph.edges.indices.contains(index) else {
                    throw issue(line, range.location - line.offset, "This edge style refers to an unknown edge.")
                }
                graph.edges[index].ornament = ornament
                styleStatements.append((range, [.edge(index)]))
            }
            try applyStyles()
            return MermaidSource(direction: direction, reversedLayout: reversedLayout, graph: graph, tokens: tokens.sorted { $0.range.location < $1.range.location },
                                 references: references,
                                 body: content.body, directionRange: directionRange, statements: statements,
                                 explicitEdges: Set(explicitEdges.values), groupEnds: groupEnds,
                                 syntaxParents: parents, styleStatements: styleStatements)
        }

        private func diagramLines() throws -> (lines: ArraySlice<String.SourceLine>, body: NSRange) {
            var block: (start: Int, marker: String, mermaid: Bool)?
            var selected: Range<Int>?
            for (index, line) in lines.enumerated() {
                let value = line.source.trimmingCharacters(in: .whitespaces)
                guard let fence = MermaidSource.fenceKind(value) else { continue }
                let marker = String(value.prefix(while: { $0 == value.first }))
                if let open = block {
                    if fence == .close, marker.first == open.marker.first, marker.count >= open.marker.count {
                        if open.mermaid {
                            guard selected == nil else {
                                throw issue(lines[open.start], 0, "Use one Mermaid block per Flowrr document.")
                            }
                            selected = (open.start + 1)..<index
                        }
                        block = nil
                    }
                } else if fence != .close {
                    block = (index, marker, fence == .mermaid)
                } else if index == 0 {
                    // Preserve support for the old importer's bare fenced flowchart.
                    block = (index, marker, true)
                }
            }
            if let block, block.mermaid {
                throw MermaidDiagnostic(line: lines.count + 1, range: NSRange(location: text.utf16.count, length: 0),
                                       message: "Close the Mermaid code fence.", insertion: "\n\(block.marker)\n")
            }
            guard let selected else { return (lines[...], NSRange(location: 0, length: text.utf16.count)) }
            let start = lines[selected.lowerBound].offset
            return (lines[selected], NSRange(location: start, length: lines[selected.upperBound].offset - start))
        }

        private func parseLine(_ cursor: inout Cursor, _ line: String.SourceLine) throws {
            let start = cursor.position
            let remaining = cursor.text.substring(from: start).trimmingCharacters(in: .whitespaces)
            let trimmed = remaining.hasSuffix(";") ? String(remaining.dropLast()).trimmingCharacters(in: .whitespaces) : remaining

            if trimmed == "end" {
                guard let group = groups.popLast() else { throw issue(line, start, "‘end’ has no matching subgraph.") }
                add(.keyword, NSRange(location: start, length: 3), line)
                groupEnds[group] = line.offset
                statements.append((line.absolute(NSRange(location: start, length: remaining.utf16.count)), [.group(group)]))
                return
            }
            if let keyword = cursor.take("subgraph"), cursor.skipSpaces() {
                add(.keyword, keyword, line)
                try openGroup(&cursor, line)
                return
            }
            cursor.position = start

            if trimmed.hasPrefix("linkStyle ") {
                if let match = MermaidSource.linkStyle.firstMatch(in: trimmed, range: NSRange(location: 0, length: trimmed.utf16.count)) {
                    let value = (trimmed as NSString).substring(with: match.range(at: 2))
                    let index = Int((trimmed as NSString).substring(with: match.range(at: 1)))
                    let ornament: EdgeOrnament = value.contains("6 4") ? .dashed : value.contains("1 4") ? .dotted : .block
                    let range = NSRange(location: start, length: remaining.utf16.count)
                    edgeStyles.append((index, nil, ornament, line, line.absolute(range)))
                    add(.style, NSRange(location: start, length: 9), line)
                    let attribute = (value as NSString).range(of: ":")
                    let location = start + match.range(at: 2).location
                    add(.attribute, NSRange(location: location, length: attribute.location), line)
                    add(.value, NSRange(location: location + NSMaxRange(attribute), length: value.utf16.count - NSMaxRange(attribute)), line)
                    return
                }
            } else if trimmed.hasSuffix("}"), trimmed.contains("@{") {
                if let match = MermaidSource.curveStyle.firstMatch(in: trimmed, range: NSRange(location: 0, length: trimmed.utf16.count)) {
                    let value = (trimmed as NSString).substring(with: match.range(at: 1))
                    let range = NSRange(location: start, length: remaining.utf16.count)
                    edgeStyles.append((nil, value, .curve, line, line.absolute(range)))
                    add(.style, NSRange(location: start, length: value.utf16.count + 2), line)
                    return
                }
            }
            if trimmed.hasPrefix("style ") || trimmed.hasPrefix("classDef ") || trimmed.hasPrefix("class ") || trimmed.hasPrefix("linkStyle ") {
                if try styleStatement(trimmed, line, at: start) { return }
            }
            if let first = trimmed.utf8.first,
               first == 0x65 || first == 0x73 || first == 0x66 || first == 0x67 || first == 0x64 || first == 0x63 || first == 0x6C {
                let firstWord = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                if MermaidSource.reserved.contains(firstWord) {
                    throw issue(line, start, "Unsupported or incomplete statement ‘%@’.", firstWord)
                }
            }

            var objects: [Object] = []
            var source = try readNode(&cursor, line)
            objects.append(.node(source))
            while true {
                cursor.skipSpaces()
                if cursor.end || cursor.take(";") != nil {
                    cursor.skipSpaces()
                    guard cursor.end else { throw issue(line, cursor.position, "Use one statement per line.") }
                    statements.append((line.absolute(NSRange(location: start, length: cursor.position - start)), objects))
                    return
                }
                let arrowStart = cursor.position
                var edgeID = ""
                if let idRange = cursor.scanIdentifier(), cursor.take("@") != nil {
                    edgeID = cursor.text.substring(with: idRange)
                    guard MermaidSource.validIdentifier(edgeID), explicitEdges[edgeID] == nil else {
                        throw issue(line, arrowStart, "Duplicate or invalid edge ID ‘%@’.", edgeID)
                    }
                    add(.identifier, idRange, line)
                } else { cursor.position = arrowStart }
                let arrowRange: NSRange
                let operation: String
                let labelRange: NSRange?
                let isDottedTextLabel: Bool
                if let fast = cursor.scanSimpleConnector() {
                    arrowRange = fast.range
                    operation = fast.operation
                    labelRange = fast.labelRange
                    isDottedTextLabel = false
                } else if let arrow = cursor.match(MermaidSource.connector) {
                    arrowRange = arrow.range
                    operation = arrow.range(at: 1).location == NSNotFound ? "" : cursor.text.substring(with: arrow.range(at: 1))
                    let idx = (2...4).first { arrow.range(at: $0).location != NSNotFound }
                    labelRange = idx.map { arrow.range(at: $0) }
                    isDottedTextLabel = idx == 4
                } else {
                    throw issue(line, arrowStart, "Expected a supported connector or the end of the node definition.")
                }
                if let labelRange {
                    add(.connector, NSRange(location: arrowRange.location, length: labelRange.location - arrowRange.location), line)
                    add(.label, labelRange, line)
                    add(.connector, NSRange(location: NSMaxRange(labelRange), length: NSMaxRange(arrowRange) - NSMaxRange(labelRange)), line)
                } else {
                    add(.connector, arrowRange, line)
                }
                let label = labelRange.map { decodeMermaidLabel(cursor.text.substring(with: $0)) }
                let kind: ArrowStyle = operation.hasPrefix("<") ? .both : (operation == "---" || operation == "===" || operation == "-.-") ? .none : .end
                cursor.skipSpaces()
                let target = try readNode(&cursor, line)
                guard target != source else { throw issue(line, arrowStart, "Self-loop edges are unsupported.") }
                let index = graph.edges.count
                var edge = Edge(id: edgeID, from: Endpoint(node: source), to: Endpoint(node: target), label: label, arrow: kind)
                if operation.hasPrefix("-.") || isDottedTextLabel { edge.ornament = .dotted }
                if operation.contains("=") { edge.ornament = .block }
                if !edgeID.isEmpty { explicitEdges[edgeID] = index }
                graph.edges.append(edge)
                references.append(Reference(object: .edge(index),
                                            range: line.absolute(NSRange(location: arrowStart, length: NSMaxRange(arrowRange) - arrowStart)),
                                            definition: true, label: labelRange.map(line.absolute)))
                objects += [.edge(index), .node(target)]
                source = target
            }
        }

        private func styleStatement(_ trimmed: String, _ line: String.SourceLine, at offset: Int) throws -> Bool {
            let text = trimmed as NSString
            let range = NSRange(location: 0, length: text.length)
            guard let match = MermaidSource.styleHead.firstMatch(in: trimmed, range: range) else { return false }
            let keyword = text.substring(with: match.range(at: 1))
            let target = match.range(at: 2)
            let names = text.substring(with: target).split(separator: ",").map(String.init)
            let local = NSRange(location: offset, length: line.source.utf16.count - offset)
            let valueStart = NSMaxRange(match.range)
            let value = text.substring(from: valueStart)
            let declaration = line.absolute(local)
            add(.style, NSRange(location: offset, length: keyword.utf16.count), line)
            add(.identifier, NSRange(location: offset + target.location, length: target.length), line)
            if keyword == "class" {
                guard MermaidSource.validIdentifier(value) else { throw issue(line, offset + valueStart, "Expected a class name.") }
                add(.identifier, NSRange(location: offset + valueStart, length: value.utf16.count), line)
                styling.append(Styling(targets: names, appearance: nil, className: value, line: line,
                                       range: declaration, links: false, inline: false))
                return true
            }
            var fields: [String: String] = [:]
            var fieldOffset = offset + valueStart
            for segment in value.components(separatedBy: ",") {
                let pair = segment.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2 else { throw issue(line, fieldOffset, "Expected a style property and value.") }
                let key = pair[0].trimmingCharacters(in: .whitespaces)
                let value = pair[1].trimmingCharacters(in: .whitespaces).lowercased()
                let supported = keyword != "linkStyle" || ["stroke", "color", "stroke-width", "stroke-dasharray"].contains(key)
                guard supported, MermaidAppearance.valid(key, value) else {
                    throw issue(line, fieldOffset, "Unsupported style property or value ‘%1$@: %2$@’.", key, value)
                }
                fields[key] = value
                add(.attribute, NSRange(location: fieldOffset, length: pair[0].utf16.count), line)
                add(.value, NSRange(location: fieldOffset + pair[0].utf16.count + 1, length: pair[1].utf16.count), line)
                fieldOffset += segment.utf16.count + 1
            }
            let style = MermaidAppearance(fields)
            if keyword == "classDef" {
                for name in names {
                    guard classes[name] == nil else { throw issue(line, offset, "Duplicate class definition ‘%@’.", name) }
                    classes[name] = style
                }
            } else {
                styling.append(Styling(targets: names, appearance: style, className: nil, line: line,
                                       range: declaration, links: keyword == "linkStyle", inline: false))
            }
            return true
        }

        private func applyStyles() throws {
            for assignment in styling {
                let style: MermaidAppearance
                if let appearance = assignment.appearance { style = appearance }
                else if let name = assignment.className, let appearance = classes[name] { style = appearance }
                else {
                    throw issue(assignment.line, assignment.range.location - assignment.line.offset,
                                "Unknown Mermaid style class ‘%@’.", assignment.className ?? "")
                }
                var objects: [Object] = []
                for target in assignment.targets {
                    if assignment.links, let index = Int(target), graph.edges.indices.contains(index) {
                        let current = MermaidAppearance(style: graph.edges[index].style)
                        MermaidAppearance(current.fields.merging(style.fields) { _, new in new }).install(in: &graph.edges[index].style)
                        objects.append(.edge(index))
                    } else if !assignment.links, let index = nodes[target] {
                        let current = MermaidAppearance(style: graph.nodes[index].style)
                        MermaidAppearance(current.fields.merging(style.fields) { _, new in new }).install(in: &graph.nodes[index].style)
                        objects.append(.node(target))
                    } else {
                        throw issue(assignment.line, assignment.range.location - assignment.line.offset, "Unknown style target ‘%@’.", target)
                    }
                }
                if !assignment.inline { styleStatements.append((assignment.range, objects)) }
            }
        }

        private func openGroup(_ cursor: inout Cursor, _ line: String.SourceLine) throws {
            let start = cursor.position
            guard !cursor.end else { throw issue(line, start, "Give the subgraph a name.") }
            let matchedID = cursor.match(MermaidSource.identifier)
            let id: String
            let title: String
            if let matchedID, cursor.take("[") != nil {
                id = cursor.text.substring(with: matchedID.range)
                title = try readLabel(&cursor, line, close: "]")
                cursor.skipSpaces()
                _ = cursor.take(";")
                cursor.skipSpaces()
                guard cursor.end else { throw issue(line, cursor.position, "Unexpected text after the subgraph title.") }
            } else {
                cursor.position = start
                title = decodeMermaidLabel(cursor.text.substring(from: start).trimmingCharacters(in: .whitespaces))
                let normalized = title.trimmingCharacters(in: CharacterSet(charactersIn: ";"))
                id = MermaidSource.validIdentifier(normalized) ? normalized
                    : "sg_" + normalized.utf8.map { String(format: "%02x", $0) }.joined()
                cursor.position = cursor.text.length
                guard !normalized.isEmpty, !normalized.contains(where: { "[]{}()".contains($0) }) else {
                    throw issue(line, start, "Invalid subgraph declaration.")
                }
            }
            guard MermaidSource.validIdentifier(id), nodes[id] == nil, groupIndices[id] == nil else {
                throw issue(line, start, "Duplicate or invalid subgraph ID ‘%@’.", id)
            }
            let range = NSRange(location: start, length: cursor.position - start)
            if matchedID == nil { add(.label, range, line) }
            else if let matchedID { add(.identifier, matchedID.range, line) }
            groupIndices[id] = graph.groups.count
            graph.groups.append(Group(id: id, kind: .group, title: title, children: []))
            addMember(id)
            groups.append(id)
            references.append(Reference(object: .group(id), range: line.absolute(range), definition: true))
        }

        private func readNode(_ cursor: inout Cursor, _ line: String.SourceLine) throws -> String {
            let start = cursor.position
            guard let idRange = cursor.scanIdentifier() else {
                throw issue(line, start, "Expected a node ID.")
            }
            let id = cursor.text.substring(with: idRange)
            guard !MermaidSource.reserved.contains(id), groupIndices[id] == nil else {
                throw issue(line, start, "‘%@’ cannot be used as a node ID here.", id)
            }
            add(.identifier, idRange, line)
            var label: String?
            var labelRange: NSRange?
            var jsonLabel = false
            var shape: NodeShape?
            var type = NodeType.process
            let afterID = cursor.position
            cursor.skipSpaces()
            if !cursor.end, cursor.peek() == 0x40, let modern = cursor.match(MermaidSource.modernShape) { // '@'
                let name = cursor.text.substring(with: modern.range(at: 1))
                guard let mapped = MermaidExporter.modernShapes.first(where: { $0.value == name })?.key else {
                    throw issue(line, modern.range(at: 1).location, "Unsupported node shape ‘%@’.", name)
                }
                let raw = cursor.text.substring(with: modern.range(at: 2))
                guard let value = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)) else {
                    throw issue(line, modern.range(at: 2).location, "Invalid quoted label.")
                }
                label = decodeMermaidLabel(value, stripQuotes: false)
                labelRange = modern.range(at: 2)
                jsonLabel = true
                shape = mapped
                add(.attribute, modern.range(at: 1), line)
                add(.label, modern.range(at: 2), line)
            } else if !cursor.end, let ch = cursor.peek(), ch == 0x5B || ch == 0x28 || ch == 0x7B { // '[', '(', '{'
                for spec in MermaidImporter.nodeShapes {
                    guard let open = cursor.take(spec.open) else { continue }
                    add(.delimiter, open, line)
                    let start = cursor.position
                    label = try readLabel(&cursor, line, close: spec.close)
                    labelRange = NSRange(location: start, length: cursor.position - spec.close.utf16.count - start)
                    shape = spec.shape
                    type = spec.type
                    break
                }
            }
            if label == nil { cursor.position = afterID }
            let definitionEnd = cursor.position
            if !cursor.end, cursor.peek() == 0x3A, let suffix = cursor.take(":::") {
                guard let nameRange = cursor.scanIdentifier() else { throw issue(line, cursor.position, "Expected a class name.") }
                add(.style, suffix, line)
                add(.identifier, nameRange, line)
                styling.append(Styling(targets: [id], appearance: nil, className: cursor.text.substring(with: nameRange),
                                       line: line, range: line.absolute(nameRange), links: false, inline: true))
            }
            let explicit = label != nil
            references.append(Reference(object: .node(id),
                                        range: line.absolute(NSRange(location: start, length: definitionEnd - start)),
                                        definition: explicit, label: labelRange.map(line.absolute), jsonLabel: jsonLabel))
            if let index = nodes[id] {
                if let label {
                    if defined.contains(id), graph.nodes[index].text != label || graph.nodes[index].shape != shape {
                        throw issue(line, start, "Conflicting definitions of node ‘%@’.", id)
                    }
                    graph.nodes[index].text = label
                    graph.nodes[index].shape = shape
                    graph.nodes[index].type = type
                    defined.insert(id)
                }
            } else {
                nodes[id] = graph.nodes.count
                graph.nodes.append(Node(id: id, type: type, shape: shape, text: label ?? id,
                                        pos: .zero, size: Size2(w: 0, h: 0)))
                if explicit { defined.insert(id) }
                addMember(id)
            }
            if explicit, let group = groups.last, parents[id] == nil {
                addMember(id)
                graph.nodes[nodes[id]!].parent = group
            } else if let parent = parents[id] {
                graph.nodes[nodes[id]!].parent = parent
            }
            return id
        }

        private func readLabel(_ cursor: inout Cursor, _ line: String.SourceLine, close: String) throws -> String {
            let start = cursor.position
            let tail = NSRange(location: start, length: cursor.text.length - start)
            let first = cursor.text.substring(with: NSRange(location: start, length: min(1, tail.length)))
            let labelEnd: Int
            let raw: String
            if first == "\"" || first == "'" {
                let quote = cursor.text.range(of: first, options: [], range: NSRange(location: start + 1, length: tail.length - 1))
                guard quote.location != NSNotFound else {
                    throw issue(line, start, "Close the quoted label.", fix: first + close)
                }
                labelEnd = NSMaxRange(quote)
                raw = cursor.text.substring(with: NSRange(location: start + 1, length: quote.location - start - 1))
                cursor.position = labelEnd
                cursor.skipSpaces()
            } else {
                let end = cursor.text.range(of: close, options: [], range: tail)
                guard end.location != NSNotFound else {
                    throw issue(line, start, "Close the node shape with ‘%@’.", close, fix: close)
                }
                labelEnd = end.location
                raw = cursor.text.substring(with: NSRange(location: start, length: labelEnd - start))
                guard !raw.contains(where: { "\"[]{}()".contains($0) }) else {
                    throw issue(line, start, "Quote labels containing brackets or quotation marks.")
                }
                cursor.position = labelEnd
            }
            guard let end = cursor.take(close) else {
                throw issue(line, cursor.position, "Expected ‘%@’ after the label.", close,
                            fix: cursor.end ? close : nil)
            }
            add(.label, NSRange(location: start, length: labelEnd - start), line)
            add(.delimiter, end, line)
            return decodeMermaidLabel(raw, stripQuotes: false)
        }

        private func addMember(_ id: String) {
            guard let group = groups.last, members[group, default: []].insert(id).inserted else { return }
            graph.groups[groupIndices[group]!].children.append(id)
            parents[id] = group
        }

        private func add(_ kind: MermaidToken.Kind, _ range: NSRange, _ line: String.SourceLine) {
            if range.length > 0 { tokens.append(MermaidToken(kind: kind, range: line.absolute(range))) }
        }

        private func issue(_ line: String.SourceLine, _ offset: Int, _ message: String, _ arguments: String...,
                           fix: String? = nil) -> MermaidDiagnostic {
            let start = min(offset, line.source.utf16.count)
            return MermaidDiagnostic(line: line.number,
                                     range: line.absolute(NSRange(location: start, length: line.source.utf16.count - start)),
                                     message: message, arguments: arguments, insertion: fix,
                                     insertionOffset: fix.map { _ in line.offset + line.source.utf16.count })
        }
    }

    private struct Cursor {
        let text: NSString
        var position = 0
        var end: Bool { position >= text.length }

        @inline(__always)
        func peek() -> unichar? {
            position < text.length ? text.character(at: position) : nil
        }

        @discardableResult mutating func skipSpaces() -> Bool {
            let start = position
            let length = text.length
            while position < length {
                let c = text.character(at: position)
                if c == 0x20 || c == 0x09 {
                    position &+= 1
                } else if c >= 0x80, let scalar = UnicodeScalar(c), CharacterSet.whitespaces.contains(scalar) {
                    position &+= 1
                } else {
                    break
                }
            }
            return start != position
        }

        mutating func take(_ literal: String) -> NSRange? {
            let utf16 = literal.utf16
            let len = utf16.count
            guard position &+ len <= text.length else { return nil }
            var i = 0
            for unit in utf16 {
                if text.character(at: position &+ i) != unit { return nil }
                i &+= 1
            }
            let range = NSRange(location: position, length: len)
            position &+= len
            return range
        }

        mutating func scanIdentifier() -> NSRange? {
            let start = position
            let length = text.length
            var pos = start
            var lastValidEnd = start
            var prevHyphen = true
            while pos < length {
                let c = text.character(at: pos)
                if (c >= 0x61 && c <= 0x7A) || (c >= 0x41 && c <= 0x5A) || (c >= 0x30 && c <= 0x39) || c == 0x5F {
                    pos &+= 1
                    lastValidEnd = pos
                    prevHyphen = false
                } else if c == 0x2D { // '-'
                    if prevHyphen { break }
                    pos &+= 1
                    prevHyphen = true
                } else if c >= 0x80 {
                    // Handle non-ASCII letters/digits (including surrogate pairs)
                    if (0xD800...0xDBFF).contains(c), pos &+ 1 < length {
                        let low = text.character(at: pos &+ 1)
                        if (0xDC00...0xDFFF).contains(low) {
                            let val = 0x10000 + ((UInt32(c) - 0xD800) << 10) + (UInt32(low) - 0xDC00)
                            if let scalar = UnicodeScalar(val),
                               CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) {
                                pos &+= 2
                                lastValidEnd = pos
                                prevHyphen = false
                                continue
                            }
                        }
                        break
                    } else if let scalar = UnicodeScalar(c),
                              CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) {
                        pos &+= 1
                        lastValidEnd = pos
                        prevHyphen = false
                    } else {
                        break
                    }
                } else {
                    break
                }
            }
            guard lastValidEnd > start else { return nil }
            position = lastValidEnd
            return NSRange(location: start, length: lastValidEnd - start)
        }

        mutating func scanSimpleConnector() -> (range: NSRange, operation: String, labelRange: NSRange?)? {
            let start = position
            let length = text.length
            guard start &+ 3 <= length else { return nil }
            let c0 = text.character(at: start)
            let c1 = text.character(at: start &+ 1)
            let c2 = text.character(at: start &+ 2)
            let op: String
            let opLen: Int
            if c0 == 0x2D && c1 == 0x2D && c2 == 0x3E { // -->
                op = "-->"; opLen = 3
            } else if c0 == 0x3D && c1 == 0x3D && c2 == 0x3E { // ==>
                op = "==>"; opLen = 3
            } else if c0 == 0x2D && c1 == 0x2E && c2 == 0x2D && start &+ 4 <= length && text.character(at: start &+ 3) == 0x3E { // -.->
                op = "-.->"; opLen = 4
            } else if c0 == 0x3C && c1 == 0x2D && c2 == 0x2D && start &+ 4 <= length && text.character(at: start &+ 3) == 0x3E { // <-->
                op = "<-->"; opLen = 4
            } else if c0 == 0x3C && c1 == 0x3D && c2 == 0x3D && start &+ 4 <= length && text.character(at: start &+ 3) == 0x3E { // <==>
                op = "<==>"; opLen = 4
            } else if c0 == 0x2D && c1 == 0x2D && c2 == 0x2D { // ---
                op = "---"; opLen = 3
            } else if c0 == 0x3D && c1 == 0x3D && c2 == 0x3D { // ===
                op = "==="; opLen = 3
            } else if c0 == 0x2D && c1 == 0x2E && c2 == 0x2D { // -.-
                op = "-.-"; opLen = 3
            } else {
                return nil
            }
            position = start &+ opLen
            let afterOp = position
            skipSpaces()
            if position < length, text.character(at: position) == 0x7C { // '|'
                let labelStart = position &+ 1
                var scan = labelStart
                while scan < length && text.character(at: scan) != 0x7C { scan &+= 1 }
                if scan < length {
                    position = scan &+ 1
                    return (NSRange(location: start, length: position - start), op,
                            NSRange(location: labelStart, length: scan - labelStart))
                }
            }
            position = afterOp
            return (NSRange(location: start, length: opLen), op, nil)
        }

        mutating func match(_ expression: NSRegularExpression) -> NSTextCheckingResult? {
            let range = NSRange(location: position, length: text.length - position)
            guard let match = expression.firstMatch(in: text as String, options: .anchored, range: range),
                  match.range.location == position else { return nil }
            position = NSMaxRange(match.range)
            return match
        }
    }
}

extension String {
    struct SourceLine {
        let source: String
        let offset: Int
        let number: Int
        func absolute(_ range: NSRange) -> NSRange {
            NSRange(location: offset + range.location, length: range.length)
        }
    }

    var enumeratedLines: [SourceLine] {
        let text = self as NSString
        var result: [SourceLine] = []
        var offset = 0
        while offset < text.length {
            var end = 0
            var contentEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            let line = text.substring(with: NSRange(location: offset, length: contentEnd - offset))
            result.append(SourceLine(source: line, offset: offset, number: result.count + 1))
            offset = end
        }
        if result.isEmpty || (last?.isNewline == true) {
            result.append(SourceLine(source: "", offset: offset, number: result.count + 1))
        }
        return result
    }
}

private func decodeMermaidLabel(_ text: String, stripQuotes: Bool = true) -> String {
    let label = stripQuotes ? MermaidImporter.stripQuotes(text.trimmingCharacters(in: .whitespaces)) : text
    var needsDecode = false
    var copy = label
    copy.withUTF8 { utf8 in
        for b in utf8 {
            if b == 0x23 || b == 0x3C { // '#' or '<'
                needsDecode = true
                break
            }
        }
    }
    if !needsDecode { return label }
    return label.replacingOccurrences(of: "#quot;", with: "\"")
        .replacingOccurrences(of: "#124;", with: "|")
        .replacingOccurrences(of: "<br/>", with: "\n")
        .replacingOccurrences(of: "#39;", with: "'")
        .replacingOccurrences(of: "#60;", with: "<")
        .replacingOccurrences(of: "#62;", with: ">")
        .replacingOccurrences(of: "#35;", with: "#")
}

public extension MermaidSource {
    /// Fast path for a single node label edit. A local parse revalidates the entire
    /// definition. Structural edits and ambiguous definitions use the full grammar.
    func revising(_ original: String, to edited: String) throws -> MermaidSource {
        if original == edited { return self }

        var origCopy = original
        var editCopy = edited
        let (start, end, newEnd): (Int, Int, Int) = origCopy.withUTF8 { a in
            editCopy.withUTF8 { b in
                let aCount = a.count
                let bCount = b.count
                let minCount = min(aCount, bCount)

                var prefix = 0
                while prefix < minCount && a[prefix] == b[prefix] {
                    prefix &+= 1
                }
                // Snap back to UTF-8 scalar boundary in both buffers
                while prefix > 0 && ((prefix < aCount && (a[prefix] & 0xC0) == 0x80)
                                     || (prefix < bCount && (b[prefix] & 0xC0) == 0x80)) {
                    prefix &-= 1
                }

                var aEnd = aCount
                var bEnd = bCount
                while aEnd > prefix && bEnd > prefix && a[aEnd &- 1] == b[bEnd &- 1] {
                    aEnd &-= 1
                    bEnd &-= 1
                }
                // Snap forward to UTF-8 scalar boundary so suffix starts on a lead byte
                while aEnd < aCount && bEnd < bCount && ((a[aEnd] & 0xC0) == 0x80 || (b[bEnd] & 0xC0) == 0x80) {
                    aEnd &+= 1
                    bEnd &+= 1
                }

                @inline(__always)
                func utf16Count(_ buf: UnsafeBufferPointer<UInt8>, _ lo: Int, _ hi: Int) -> Int {
                    var count = 0
                    var i = lo
                    while i < hi {
                        let byte = buf[i]
                        if byte < 0x80 {
                            count &+= 1
                        } else if byte >= 0xC0 {
                            count &+= byte >= 0xF0 ? 2 : 1
                        }
                        i &+= 1
                    }
                    return count
                }

                let start16 = utf16Count(a, 0, prefix)
                let end16 = start16 &+ utf16Count(a, prefix, aEnd)
                let newEnd16 = start16 &+ utf16Count(b, prefix, bEnd)
                return (start16, end16, newEnd16)
            }
        }
        if start == end, start == newEnd { return self }
        let after = edited as NSString
        guard let reference = references.first(where: { reference in
            if case .node = reference.object, let label = reference.label {
                return start >= label.location && end <= NSMaxRange(label)
            }
            return false
        }), case .node(let id) = reference.object,
            references.lazy.filter({ $0.object == reference.object && $0.definition }).prefix(2).count == 1 else {
            return try Self.parse(edited)
        }

        let delta = newEnd - end
        let whole = NSRange(location: reference.range.location, length: reference.range.length + delta)
        let fragment = after.substring(with: whole)
        let header = "flowchart TD\n"
        guard !fragment.contains(where: \.isNewline),
              let local = try? Self.parse(header + fragment),
              let definition = local.references.first,
              definition.object == reference.object, definition.definition,
              NSMaxRange(definition.range) == header.utf16.count + whole.length,
              let node = local.graph.nodes.first, let index = graph.nodes.firstIndex(where: { $0.id == id }),
              node.effectiveShape == graph.nodes[index].effectiveShape else {
            return try Self.parse(edited)
        }

        func shift(_ range: NSRange) -> NSRange {
            if NSMaxRange(range) <= start && range.length > 0 { return range }
            if range.location >= end { return NSRange(location: range.location + delta, length: range.length) }
            return NSRange(location: range.location, length: range.length + delta)
        }
        let fragmentOffset = whole.location - header.utf16.count
        func translate(_ range: NSRange) -> NSRange {
            NSRange(location: fragmentOffset + range.location, length: range.length)
        }
        var graph = self.graph
        graph.nodes[index].text = node.text
        let fragmentTokens = local.tokens.filter { $0.range.location >= header.utf16.count }
            .map { MermaidToken(kind: $0.kind, range: translate($0.range)) }
        let first = tokens.firstIndex { $0.range.location >= reference.range.location } ?? tokens.count
        let last = tokens[first...].firstIndex { $0.range.location >= NSMaxRange(reference.range) } ?? tokens.count
        let tokens = Array(tokens[..<first]) + fragmentTokens + tokens[last...].map {
            MermaidToken(kind: $0.kind, range: shift($0.range))
        }
        let references = references.map { item -> Reference in
            if item.range == reference.range {
                return Reference(object: item.object, range: whole, definition: true, label: definition.label.map(translate),
                                 jsonLabel: definition.jsonLabel)
            }
            return Reference(object: item.object, range: shift(item.range), definition: item.definition,
                             label: item.label.map(shift), jsonLabel: item.jsonLabel)
        }
        return MermaidSource(direction: direction, reversedLayout: reversedLayout, graph: graph, tokens: tokens, references: references, body: shift(body),
                             directionRange: directionRange.map(shift),
                             statements: statements.map { (shift($0.range), $0.objects) },
                             explicitEdges: explicitEdges,
                             groupEnds: groupEnds.mapValues { $0 >= end ? $0 + delta : $0 },
                             syntaxParents: syntaxParents,
                             styleStatements: styleStatements.map { (shift($0.range), $0.objects) })
    }
}
