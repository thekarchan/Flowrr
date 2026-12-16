import Foundation

public enum EdgeOrnament: String, CaseIterable {
    case curve, block, dashed, dotted, link, message

    var dash: [CGFloat] {
        switch self {
        case .dashed: [6, 4]
        case .dotted: [1, 4]
        default: []
        }
    }

    public var titleKey: String { "library.lineStyle.\(rawValue)" }
}

public extension Edge {
    var ornament: EdgeOrnament? {
        get { style?["app.flowrr.connector"]?.stringValue.flatMap(EdgeOrnament.init(rawValue:)) }
        set { setStyle("app.flowrr.connector", text: newValue?.rawValue) }
    }

    var sourceLabel: String? {
        get { style?["app.flowrr.sourceLabel"]?.stringValue }
        set { setStyle("app.flowrr.sourceLabel", text: newValue) }
    }

    var targetLabel: String? {
        get { style?["app.flowrr.targetLabel"]?.stringValue }
        set { setStyle("app.flowrr.targetLabel", text: newValue) }
    }

    /// 用户手动调整的正交折线内部拐点（不含起止端口锚点），存储在 style 扩展字段中以保持 flowdoc v1 兼容。
    var waypoints: [Vec2]? {
        get {
            guard case .array(let items) = style?["app.flowrr.waypoints"], !items.isEmpty else { return nil }
            var points: [Vec2] = []
            points.reserveCapacity(items.count)
            for item in items {
                guard case .object(let dict) = item,
                      case .number(let x) = dict["x"],
                      case .number(let y) = dict["y"],
                      x.isFinite, y.isFinite else { return nil }
                points.append(Vec2(x: x, y: y))
            }
            return points.isEmpty ? nil : points
        }
        set {
            let key = "app.flowrr.waypoints"
            if let newValue, !newValue.isEmpty {
                var values = style ?? [:]
                let encoded: [JSONValue] = newValue.map { point in
                    let q = point.quantized()
                    return .object(["x": .number(q.x), "y": .number(q.y)])
                }
                values[key] = .array(encoded)
                style = values
            } else if style?.removeValue(forKey: key) != nil, style?.isEmpty == true {
                style = nil
            }
        }
    }

    private mutating func setStyle(_ key: String, text: String?) {
        if let text, !text.isEmpty {
            var values = style ?? [:]
            values[key] = .string(text)
            style = values
        } else if style?.removeValue(forKey: key) != nil, style?.isEmpty == true {
            style = nil
        }
    }
}
