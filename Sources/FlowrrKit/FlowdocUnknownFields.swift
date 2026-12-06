/// Keeps v1 extension fields at their original locations. Entity fields follow
/// the entity ID across edits, and disappear from disk when that entity is deleted.
enum FlowdocUnknownFields {
    private enum ObjectKind: String {
        case document, meta, layout, graph, presentation, `import`
        case nodes, edges, groups, from, to

        var knownKeys: Set<String> {
            switch self {
            case .document: ["version", "id", "meta", "themeId", "layout", "graph", "presentation", "import", "ext"]
            case .meta: ["title", "createdAt"]
            case .layout: ["engine", "direction", "spacing"]
            case .graph: ["nodes", "edges", "groups"]
            case .presentation: ["order", "notes"]
            case .import: ["format", "sourceName", "asset"]
            case .nodes: ["id", "type", "shape", "text", "pos", "size", "widthMode", "parent", "pinned", "style", "meta"]
            case .edges: ["id", "from", "to", "label", "kind", "arrow", "style"]
            case .groups: ["id", "kind", "title", "children", "bounds"]
            case .from, .to: ["node", "port"]
            }
        }

        var children: [ObjectKind] {
            switch self {
            case .document: [.meta, .layout, .graph, .presentation, .import]
            case .graph: [.nodes, .edges, .groups]
            case .edges: [.from, .to]
            default: []
            }
        }
    }

    static func capture(_ source: [String: JSONValue]) -> [String: JSONValue] {
        capture(source, kind: .document)
    }

    private static func capture(_ source: [String: JSONValue], kind: ObjectKind) -> [String: JSONValue] {
        let knownKeys = kind.knownKeys
        var unknown = source.filter { !knownKeys.contains($0.key) }
        for child in kind.children {
            let key = child.rawValue
            switch source[key] {
            case .object(let object):
                let extra = capture(object, kind: child)
                if !extra.isEmpty { unknown[key] = .object(extra) }
            case .array(let items):
                var byID: [String: JSONValue] = [:]
                for case .object(let object) in items {
                    guard let id = object["id"]?.stringValue else { continue }
                    let extra = capture(object, kind: child)
                    if !extra.isEmpty { byID[id] = .object(extra) }
                }
                if !byID.isEmpty { unknown[key] = .object(byID) }
            default:
                break
            }
        }
        return unknown
    }

    static func restore(_ unknown: [String: JSONValue], into encoded: [String: JSONValue]) -> [String: JSONValue] {
        restore(unknown, into: encoded, kind: .document)
    }

    private static func restore(
        _ unknown: [String: JSONValue], into encoded: [String: JSONValue], kind: ObjectKind
    ) -> [String: JSONValue] {
        let knownKeys = kind.knownKeys
        var result = encoded.merging(unknown.filter { !knownKeys.contains($0.key) }) { current, _ in current }
        for child in kind.children {
            let key = child.rawValue
            guard case .object(let extra) = unknown[key] else { continue }
            switch encoded[key] {
            case .object(let object):
                result[key] = .object(restore(extra, into: object, kind: child))
            case .array(let items):
                result[key] = .array(items.map { item in
                    guard case .object(let object) = item,
                          let id = object["id"]?.stringValue,
                          case .object(let fields) = extra[id] else { return item }
                    return .object(restore(fields, into: object, kind: child))
                })
            default:
                break
            }
        }
        return result
    }
}
