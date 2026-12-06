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
