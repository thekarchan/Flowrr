import CryptoKit
import Foundation

public struct AutomationError: LocalizedError {
    public let code: String
    public let message: String

    public init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }
}

public enum FlowrrAutomation {
    public typealias Arguments = [String: JSONValue]

    public enum Operation: String, CaseIterable, Codable {
        case version, capabilities, create, read, search, validate, export, open
        case addNode = "add_node", updateNode = "update_node", deleteNode = "delete_node"
        case addEdge = "add_edge", updateEdge = "update_edge", deleteEdge = "delete_edge"
        case importDocument = "import"
        case duplicate, group, layout, batch

        public var mutation: Bool {
            switch self {
            case .addNode, .updateNode, .deleteNode, .addEdge, .updateEdge, .deleteEdge, .duplicate, .group, .layout, .batch:
                true
            default: false
            }
        }

        private var specification: (description: String, fields: [String: JSONValue], required: [String]) {
            let string: JSONValue = .object(["type": .string("string")])
            let number: JSONValue = .object(["type": .string("number")])
            let object: JSONValue = .object(["type": .string("object")])
            let flag: JSONValue = .object(["type": .string("boolean")])
            let strings: JSONValue = .object(["type": .string("array"), "items": string])
            func options(_ names: [String]) -> JSONValue { .object(["type": .string("string"), "enum": .array(names.map(JSONValue.string))]) }
            let type = options(NodeType.allCases.map(\.rawValue))
            let shape = options(NodeShape.allCases.map(\.rawValue))
            let node = ["id": string, "type": type, "shape": shape, "text": string, "x": number, "y": number,
                        "width": number, "height": number, "style": object,
                        "pinned": flag, "color": options(NodeColor.allCases.map(\.rawValue))]
            let edge = ["id": string, "from": string, "to": string, "label": string,
                        "arrow": options(ArrowStyle.allCases.map(\.rawValue)),
                        "kind": options(EdgeKind.allCases.map(\.rawValue)),
                        "from_port": options(Port.allCases.map(\.rawValue)), "to_port": options(Port.allCases.map(\.rawValue)),
                        "ornament": options(EdgeOrnament.allCases.map(\.rawValue)), "style": object, "reverse": flag]
            switch self {
            case .version: return ("Read the Flowrr and document format versions.", [:], [])
            case .capabilities: return ("List supported operations and parameter schemas.", [:], [])
            case .create: return ("Create a new .flowdoc from Mermaid, Markdown, or a structured graph.",
                                  ["path": string, "source": string, "graph": object, "title": string], ["path"])
            case .read: return ("Read a document and its revision, graph, groups and styles.", ["path": string], ["path"])
            case .search: return ("Search object IDs, text, labels, titles or types.",
                                  ["path": string, "query": string, "type": string], ["path", "query"])
            case .validate: return ("Validate a .flowdoc or a Mermaid/Markdown source string.",
                                    ["path": string, "source": string], [])
            case .importDocument: return ("Import Mermaid, Markdown or draw.io into a new .flowdoc.",
                                          ["input": string, "path": string], ["input", "path"])
            case .export: return ("Export a document to a new PNG, SVG, PDF, Mermaid or Markdown file.",
                                  ["path": string, "output": string, "scale": number, "transparent": flag, "pages": flag], ["path", "output"])
            case .open: return ("Open an existing .flowdoc in Flowrr.", ["path": string], ["path"])
            case .addNode: return ("Add a node and return its ID.", node, ["type", "text"])
            case .updateNode: return ("Modify a node. Omitted properties retain their current values.", node, ["id"])
            case .deleteNode: return ("Delete a node and its incident edges.", ["id": string], ["id"])
            case .duplicate: return ("Duplicate selected nodes, groups or edges and remap internal references.", ["ids": strings], ["ids"])
            case .addEdge: return ("Create an edge between existing nodes.", edge, ["from", "to"])
            case .updateEdge: return ("Modify an edge's endpoints, arrow, label or style.", edge, ["id"])
            case .deleteEdge: return ("Delete an edge.", ["id": string], ["id"])
            case .group:
                return ("Create, update or dissolve a group.",
                        ["action": options(["create", "update", "ungroup"]), "id": string, "ids": strings,
                         "kind": options(GroupKind.allCases.map(\.rawValue)), "title": string], ["action"])
            case .layout: return ("Apply layered layout to the document or the specified nodes.",
                                  ["direction": options(LayoutDirection.allCases.map(\.rawValue)), "ids": strings], [])
            case .batch:
                let step: JSONValue = .object([
                    "type": .string("object"), "additionalProperties": .bool(false),
                    "required": .array([.string("operation"), .string("arguments")]),
                    "properties": .object([
                        "operation": options(Self.allCases.filter { $0.mutation && $0 != .batch }.map(\.rawValue)),
                        "arguments": object
                    ])
                ])
                return ("Apply multiple edits atomically. A failed operation rolls back the entire batch.",
                        ["operations": .object(["type": .string("array"), "minItems": .number(1), "maxItems": .number(500),
                                               "items": step])], ["operations"])
            }
        }

        public var tool: JSONValue {
            let info = specification
            var fields = info.fields
            var required = info.required
            if mutation {
                fields["path"] = .object(["type": .string("string")])
                fields["expected_revision"] = .object(["type": .string("string"),
                                                        "description": .string("Use the revision returned by read or the preceding edit.")])
                required += ["path", "expected_revision"]
            }
            return .object([
                "name": .string(rawValue), "description": .string(info.description),
                "inputSchema": .object(["type": .string("object"), "properties": .object(fields),
                                        "additionalProperties": .bool(false), "required": .array(required.map(JSONValue.string))]),
                "annotations": .object(["readOnlyHint": .bool(self == .read || self == .search || self == .validate || self == .capabilities || self == .version),
                                        "openWorldHint": .bool(false)])
            ])
        }

        public func check(_ arguments: Arguments, nested: Bool = false) throws {
            let info = specification
            var fields = info.fields
            var required = info.required
            if mutation && !nested {
                fields["path"] = .object(["type": .string("string")])
                fields["expected_revision"] = fields["path"]
                required += ["path", "expected_revision"]
            }
            for key in required where arguments[key] == nil { throw AutomationError("invalid_arguments", "Missing '\(key)'.") }
            for (key, value) in arguments {
                guard case .object(let schema) = fields[key] else {
                    throw AutomationError("invalid_arguments", "Unknown argument '\(key)' for \(rawValue).")
                }
                let valid: Bool
                switch (schema["type"]?.stringValue, value) {
                case ("string", .string), ("object", .object), ("array", .array), ("boolean", .bool),
                     ("number", .number), ("number", .decimal): valid = true
                default: valid = false
                }
                guard valid else { throw AutomationError("invalid_arguments", "Invalid value for '\(key)'.") }
                if case .array(let names) = schema["enum"], !names.contains(value) {
                    throw AutomationError("invalid_arguments", "Unsupported value for '\(key)'.")
                }
            }
        }
    }

    public static func revision(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func snapshot(_ document: FlowDocument, view: ViewState, revision: String, location: String) throws -> JSONValue {
        .object(["document": try encode(document), "view": try encode(view),
                 "revision": .string(revision), "location": .string(location)])
    }

    public static func encode<T: Encodable>(_ value: T) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }

    public static func decode<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(value))
    }

    public static func search(_ query: String, type: String?, in document: FlowDocument) throws -> JSONValue {
        func matches(_ values: [String?]) -> Bool {
            query.isEmpty || values.contains { $0?.localizedCaseInsensitiveContains(query) == true }
        }
        func kind(_ names: String...) -> Bool {
            guard let type else { return true }
            return names.contains { $0.caseInsensitiveCompare(type) == .orderedSame }
        }
        let graph = document.graph
        return try encode(Graph(
            nodes: graph.nodes.filter { kind("node", $0.type.rawValue, $0.effectiveShape.rawValue) && matches([$0.id, $0.text]) },
            edges: graph.edges.filter { kind("edge", $0.effectiveKind.rawValue) && matches([$0.id, $0.label, $0.from.node, $0.to.node]) },
            groups: graph.groups.filter { kind("group", $0.kind.rawValue) && matches([$0.id, $0.title]) }
        ))
    }

    public static func validate(_ document: FlowDocument) -> JSONValue {
        let issues = DocumentValidator.issues(in: document)
        return .object(["valid": .bool(issues.isEmpty),
                        "issues": .array(issues.map { .object(["code": .string($0.kind.rawValue), "message": .string($0.detail)]) })])
    }

    public static func ensureValid(_ document: FlowDocument) throws {
        if let first = DocumentValidator.issues(in: document).first {
            throw AutomationError("invalid_graph", first.description)
        }
    }

    public static func edit(_ operation: Operation, arguments: Arguments, document: FlowDocument)
        throws -> (document: FlowDocument, result: JSONValue) {
        guard operation.mutation else { throw AutomationError("invalid_operation", "Expected an editing operation.") }
        var edited = document
        let result = try apply(operation, arguments: arguments, to: &edited)
        if let source = try MermaidCode.updating(document, to: edited) { source.install(in: &edited) }
        GraphEditing.preserveIDHistory(of: document.graph, replacingWith: edited.graph, in: &edited)
        return (edited, result)
    }

    private static func apply(_ operation: Operation, arguments: Arguments, to document: inout FlowDocument) throws -> JSONValue {
        try operation.check(arguments, nested: true)
        let input = Input(values: arguments)
        var graph = document.graph
        var result: JSONValue = .object([:])
        switch operation {
        case .addNode, .updateNode:
            let creating = operation == .addNode
            let id = creating ? input.string("id") ?? GraphEditing.nextNodeID(in: document) : try input.required("id")
            var node: Node
            if creating {
                try unique(id, graph)
                let text = try input.required("text", nonempty: false)
                let type = try input.option("type", as: NodeType.self) ?? .process
                let bounds = document.contentBounds
                node = Node(id: id, type: type, text: text,
                            pos: graph.nodes.isEmpty ? .zero : Vec2(x: bounds.maxX + 48, y: bounds.minY),
                            size: TextMeasurer.measure(text: text))
            } else {
                guard let existing = graph.node(id) else { throw notFound(id) }
                node = existing
            }
            if let text = input.string("text") { node.text = text }
            if let type = try input.option("type", as: NodeType.self) { node.type = type }
            if let shape = try input.option("shape", as: NodeShape.self) { node.shape = shape }
            if let color = try input.option("color", as: NodeColor.self) { node.nodeColor = color }
            if case .bool(let pinned) = input.values["pinned"] { node.pinned = pinned }
            node.style = input.style(over: node.style)
            node.pos = try Vec2(x: input.number("x") ?? node.pos.x, y: input.number("y") ?? node.pos.y).quantized()
            node.size = try Size2(w: input.number("width", positive: true) ?? node.size.w,
                                  h: input.number("height", positive: true) ?? node.size.h).quantized()
            if creating { graph = GraphEditing.addingNode(node, in: graph) }
            else if let index = graph.nodes.firstIndex(where: { $0.id == id }) { graph.nodes[index] = node }
            result = try encode(node)
        case .deleteNode, .deleteEdge:
            let id = try input.required("id")
            let exists = operation == .deleteNode ? graph.node(id) != nil : graph.edges.contains { $0.id == id }
            guard exists else { throw notFound(id) }
            graph = GraphOperations.deleting(selection: [id], in: graph)
            result = .object(["deleted": .string(id)])
        case .addEdge, .updateEdge:
            let creating = operation == .addEdge
            let id = creating ? input.string("id") ?? GraphEditing.nextEdgeID(in: document) : try input.required("id")
            var edge: Edge
            if creating {
                try unique(id, graph)
                edge = Edge(id: id, from: Endpoint(node: try input.required("from")), to: Endpoint(node: try input.required("to")))
            } else {
                guard let existing = graph.edges.first(where: { $0.id == id }) else { throw notFound(id) }
                edge = existing
            }
            if let from = input.string("from"), from != edge.from.node { edge.from = Endpoint(node: from) }
            if let to = input.string("to"), to != edge.to.node { edge.to = Endpoint(node: to) }
            guard graph.node(edge.from.node) != nil else { throw notFound(edge.from.node) }
            guard graph.node(edge.to.node) != nil else { throw notFound(edge.to.node) }
            if let label = input.string("label") { edge.label = label.isEmpty ? nil : label }
            if let arrow = try input.option("arrow", as: ArrowStyle.self) { edge.arrow = arrow }
            if let kind = try input.option("kind", as: EdgeKind.self) { edge.kind = kind }
            if let port = try input.option("from_port", as: Port.self) { edge.from.port = port }
            if let port = try input.option("to_port", as: Port.self) { edge.to.port = port }
            if let ornament = try input.option("ornament", as: EdgeOrnament.self) { edge.ornament = ornament }
            edge.style = input.style(over: edge.style)
            if creating { graph = GraphEditing.addingEdge(edge, in: graph) }
            else if let index = graph.edges.firstIndex(where: { $0.id == id }) { graph.edges[index] = edge }
            if input.values["reverse"] == .bool(true),
               let reversed = GraphEditing.reverseEdgeEdit(id: id, in: graph, name: "Reverse Edge") {
                graph = reversed.after
                edge = graph.edges.first { $0.id == id } ?? edge
            }
            result = try encode(edge)
        case .duplicate:
            let ids = try input.ids("ids", in: graph)
            guard let duplicated = GraphClipboard.duplicate(ids, in: document) else {
                throw AutomationError("invalid_arguments", "Select at least one object to duplicate.")
            }
            let previous = Set(graph.nodes.map(\.id) + graph.edges.map(\.id) + graph.groups.map(\.id))
            graph = duplicated.graph
            result = .object(["selection": .array(duplicated.selection.sorted().map(JSONValue.string)),
                              "created": .array((graph.nodes.map(\.id) + graph.edges.map(\.id) + graph.groups.map(\.id))
                                .filter { !previous.contains($0) }.map(JSONValue.string))])
        case .group:
            (graph, result) = try group(input, document: document)
        case .layout:
            let direction = try input.option("direction", as: LayoutDirection.self) ?? document.layout?.direction ?? .TB
            let ids = input.values["ids"] == nil ? Set(graph.nodes.map(\.id)) : try input.ids("ids", in: graph)
            guard ids.isSubset(of: Set(graph.nodes.map(\.id))) else {
                throw AutomationError("invalid_arguments", "Only node IDs can be laid out.")
            }
            let positions = LayeredLayout.positions(for: graph, options: LayoutOptions(direction: direction))
            var positioned: [String] = []
            for index in graph.nodes.indices {
                let id = graph.nodes[index].id
                if ids.contains(id), graph.nodes[index].pinned != true, let pos = positions[id] {
                    graph.nodes[index].pos = pos.quantized()
                    positioned.append(id)
                }
            }
            if input.values["ids"] == nil {
                var layout = document.layout ?? .manual
                layout.direction = direction
                layout.engine = .layered
                document.layout = layout
            }
            result = .object(["positioned": .array(positioned.map(JSONValue.string))])
        case .batch:
            guard case .array(let steps) = input.values["operations"], (1...500).contains(steps.count) else {
                throw AutomationError("invalid_arguments", "Batch requires 1–500 operations.")
            }
            var results: [JSONValue] = []
            for (index, step) in steps.enumerated() {
                guard case .object(let fields) = step, fields.count == 2,
                      let name = fields["operation"]?.stringValue, let command = Operation(rawValue: name),
                      command.mutation, command != .batch, case .object(let arguments) = fields["arguments"] else {
                    throw AutomationError("invalid_arguments", "Invalid operation at batch index \(index).")
                }
                do {
                    results.append(try apply(command, arguments: arguments, to: &document))
                } catch let error as AutomationError {
                    throw AutomationError(error.code, "Batch index \(index): \(error.message)")
                }
            }
            return .object(["results": .array(results)])
        default: throw AutomationError("invalid_operation", "This operation cannot edit a graph.")
        }
        let before = document.graph
        document.graph = graph
        try ensureValid(document)
        GraphEditing.preserveIDHistory(of: before, replacingWith: graph, in: &document)
        return result
    }

    private static func group(_ input: Input, document: FlowDocument) throws -> (Graph, JSONValue) {
        var graph = document.graph
        let action = try input.required("action")
        let kind = try input.option("kind", as: GroupKind.self)
        let id: String
        switch action {
        case "create":
            let ids = try input.ids("ids", in: graph)
            guard ids.isSubset(of: Set(graph.nodes.map(\.id))),
                  let grouped = GraphGrouping.grouping(ids, as: kind ?? .group, in: document) else {
                throw AutomationError("invalid_arguments", "Group creation requires one or more node IDs.")
            }
            id = grouped.id
            graph = grouped.graph
        case "ungroup":
            id = try input.required("id")
            guard graph.groups.contains(where: { $0.id == id }) else { throw notFound(id) }
            return (GraphGrouping.ungrouping([id], in: graph), .object(["ungrouped": .string(id)]))
        default:
            id = try input.required("id")
            guard let index = graph.groups.firstIndex(where: { $0.id == id }) else { throw notFound(id) }
            if input.values["ids"] != nil {
                let selected = try input.ids("ids", in: graph)
                guard !selected.contains(id),
                      selected.isSubset(of: Set(graph.nodes.map(\.id) + graph.groups.map(\.id))) else {
                    throw AutomationError("invalid_arguments", "Group children must be nodes or other groups.")
                }
                for group in graph.groups.indices where group != index {
                    graph.groups[group].children.removeAll { selected.contains($0) }
                }
                graph.groups[index].children = (graph.nodes.map(\.id) + graph.groups.map(\.id)).filter { selected.contains($0) }
                for node in graph.nodes.indices {
                    if selected.contains(graph.nodes[node].id) { graph.nodes[node].parent = id }
                    else if graph.nodes[node].parent == id { graph.nodes[node].parent = nil }
                }
            }
        }
        guard let index = graph.groups.firstIndex(where: { $0.id == id }) else { throw notFound(id) }
        if let title = input.string("title") { graph.groups[index].title = title }
        if let kind { graph.groups[index].kind = kind }
        return (graph, try encode(graph.groups[index]))
    }

    private static func notFound(_ id: String) -> AutomationError { AutomationError("object_not_found", "Unknown object '\(id)'.") }

    private static func unique(_ id: String, _ graph: Graph) throws {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !id.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw AutomationError("invalid_arguments", "An ID must be nonempty and cannot contain control characters.")
        }
        guard !graph.nodes.contains(where: { $0.id == id }),
              !graph.edges.contains(where: { $0.id == id }),
              !graph.groups.contains(where: { $0.id == id }) else {
            throw AutomationError("duplicate_id", "ID '\(id)' is already in use.")
        }
    }

    private struct Input {
        let values: Arguments

        func string(_ name: String) -> String? { values[name]?.stringValue }

        func required(_ name: String, nonempty: Bool = true) throws -> String {
            guard let value = string(name), !nonempty || !value.isEmpty else {
                throw AutomationError("invalid_arguments", "'\(name)' requires a string.")
            }
            return value
        }

        func number(_ name: String, positive: Bool = false) throws -> Double? {
            guard let value = values[name] else { return nil }
            guard let number = value.doubleValue, number.isFinite, abs(number) <= 1_000_000, !positive || number >= 0.5 else {
                throw AutomationError("invalid_arguments", "'\(name)' is outside its numeric range.")
            }
            return number
        }

        func option<T: RawRepresentable>(_ name: String, as type: T.Type) throws -> T? where T.RawValue == String {
            guard let value = string(name) else { return nil }
            guard let option = T(rawValue: value) else { throw AutomationError("invalid_arguments", "Invalid '\(name)'.") }
            return option
        }

        func ids(_ name: String, in graph: Graph) throws -> Set<String> {
            guard case .array(let values) = values[name] else { throw AutomationError("invalid_arguments", "'\(name)' requires ID strings.") }
            let known = Set(graph.nodes.map(\.id) + graph.edges.map(\.id) + graph.groups.map(\.id))
            var ids: Set<String> = []
            for value in values {
                guard let id = value.stringValue else { throw AutomationError("invalid_arguments", "'\(name)' requires ID strings.") }
                guard known.contains(id) else { throw notFound(id) }
                ids.insert(id)
            }
            return ids
        }

        func style(over existing: [String: JSONValue]?) -> [String: JSONValue]? {
            guard case .object(let changes) = values["style"] else { return existing }
            var result = existing ?? [:]
            for (key, value) in changes { result[key] = value == .null ? nil : value }
            return result.isEmpty ? nil : result
        }
    }
}
