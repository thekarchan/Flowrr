import AppKit

public struct NodeTextStyle: Hashable {
    public static let presetSizes: [Double] = [8, 10, 12, 13, 14, 16, 18, 20, 24, 28, 32, 36, 48, 64, 72]

    public enum Face: String, CaseIterable {
        case regular, bold, italic, boldItalic

        public var isBold: Bool { self == .bold || self == .boldItalic }
        public var isItalic: Bool { self == .italic || self == .boldItalic }

        public func togglingBold() -> Face {
            switch self {
            case .regular: .bold
            case .bold: .regular
            case .italic: .boldItalic
            case .boldItalic: .italic
            }
        }

        public func togglingItalic() -> Face {
            switch self {
            case .regular: .italic
            case .bold: .boldItalic
            case .italic: .regular
            case .boldItalic: .bold
            }
        }

        public var titleKey: String { "text.style.face.\(rawValue)" }
    }

    public enum Alignment: String, CaseIterable {
        case automatic, left, center, right

        public var explicit: NSTextAlignment? {
            switch self {
            case .automatic: nil
            case .left: .left
            case .center: .center
            case .right: .right
            }
        }

        public var titleKey: String { "text.style.alignment.\(rawValue)" }
    }

    public var size: Double {
        didSet { size = Self.normalized(size) }
    }
    public var face: Face
    public var alignment: Alignment

    public init(size: Double = TextMeasurer.fontSize, face: Face = .regular, alignment: Alignment = .automatic) {
        self.size = Self.normalized(size)
        self.face = face
        self.alignment = alignment
    }

    public func font(scale: CGFloat = 1) -> NSFont {
        let font = NSFont.systemFont(ofSize: size * scale, weight: face.isBold ? .bold : .regular)
        return face.isItalic ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font
    }

    /// 按预设阶梯放大或缩小字号（`direction > 0` 放大，`< 0` 缩小）。
    public static func steppedSize(from current: Double, direction: Int) -> Double {
        if direction > 0 {
            return presetSizes.first { $0 > current + 0.01 } ?? presetSizes.last ?? current
        } else if direction < 0 {
            return presetSizes.last { $0 < current - 0.01 } ?? presetSizes.first ?? current
        }
        return normalized(current)
    }

    private static func normalized(_ size: Double) -> Double {
        size.isFinite ? min(max(size, 8), 72) : TextMeasurer.fontSize
    }
}

public extension Node {
    var textStyle: NodeTextStyle {
        get {
            guard case .object(let values) = style?["app.flowrr.textStyle"] else { return NodeTextStyle() }
            return NodeTextStyle(
                size: values["size"]?.doubleValue ?? TextMeasurer.fontSize,
                face: values["face"]?.stringValue.flatMap(NodeTextStyle.Face.init(rawValue:)) ?? .regular,
                alignment: values["alignment"]?.stringValue.flatMap(NodeTextStyle.Alignment.init(rawValue:)) ?? .automatic
            )
        }
        set {
            let key = "app.flowrr.textStyle"
            var fields = style ?? [:]
            var values: [String: JSONValue] = [:]
            if case .object(let stored) = fields[key] { values = stored }
            values["size"] = newValue.size == TextMeasurer.fontSize ? nil : .number(newValue.size)
            values["face"] = newValue.face == .regular ? nil : .string(newValue.face.rawValue)
            values["alignment"] = newValue.alignment == .automatic ? nil : .string(newValue.alignment.rawValue)
            fields[key] = values.isEmpty ? nil : .object(values)
            style = fields.isEmpty ? nil : fields
        }
    }
}
