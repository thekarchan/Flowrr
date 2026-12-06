import AppKit

/// A deliberately small CSS subset with the same interpretation in AppKit and SVG.
struct MermaidAppearance: Equatable {
    static let key = "app.flowrr.mermaidStyle"
    static let colorKeys = ["fill", "stroke", "color"]
    static let colors: [String: UInt32] = [
        "black": 0x000000, "silver": 0xc0c0c0, "gray": 0x808080, "white": 0xffffff, "maroon": 0x800000,
        "red": 0xff0000, "purple": 0x800080, "fuchsia": 0xff00ff, "green": 0x008000, "lime": 0x00ff00,
        "olive": 0x808000, "yellow": 0xffff00, "navy": 0x000080, "blue": 0x0000ff, "teal": 0x008080,
        "aqua": 0x00ffff, "orange": 0xffa500
    ]

    var fields: [String: String] = [:]

    init(_ fields: [String: String] = [:]) { self.fields = fields }

    init(style: [String: JSONValue]?) {
        if case .object(let properties) = style?[Self.key] {
            for (key, value) in properties {
                if let raw = value.stringValue, Self.valid(key, raw) { fields[key] = raw }
            }
        }
    }

    func install(in style: inout [String: JSONValue]?) {
        if fields.isEmpty {
            if style?.removeValue(forKey: Self.key) != nil, style?.isEmpty == true { style = nil }
        } else {
            if style == nil { style = [:] }
            style?[Self.key] = .object(fields.mapValues(JSONValue.string))
        }
    }

    static func valid(_ key: String, _ value: String) -> Bool {
        if colorKeys.contains(key) { return hex(value) != nil || ["none", "transparent"].contains(value.lowercased()) }
        if key == "stroke-width", let size = width(value) { return (0.5...24).contains(size) }
        if key == "stroke-dasharray" {
            let values = value.split(whereSeparator: \.isWhitespace)
            return !values.isEmpty && values.count <= 8 && values.allSatisfy { number in
                Double(number).map { (0.5...80).contains($0) } ?? false
            }
        }
        return false
    }

    var css: String {
        fields.sorted(by: { $0.key < $1.key }).map { "\($0.key):\($0.value)" }.joined(separator: ",")
    }

    var width: CGFloat? { fields["stroke-width"].flatMap(Self.width) }
    var dash: [CGFloat]? {
        fields["stroke-dasharray"].map { $0.split(whereSeparator: \.isWhitespace).compactMap { Double($0).map(CGFloat.init(_:)) } }
    }

    func color(_ key: String) -> NSColor? {
        guard let value = fields[key] else { return nil }
        if value == "transparent" || value == "none" { return .clear }
        guard let hex = Self.hex(value) else { return nil }
        return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                       blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    private static func width(_ value: String) -> CGFloat? {
        let raw = value.hasSuffix("px") ? String(value.dropLast(2)) : value
        return Double(raw).map(CGFloat.init(_:))
    }

    private static func hex(_ value: String) -> UInt32? {
        let lower = value.lowercased()
        if let named = colors[lower] { return named }
        guard lower.hasPrefix("#") else { return nil }
        let digits = lower.dropFirst()
        if digits.count == 3 { return UInt32(digits.map { "\($0)\($0)" }.joined(), radix: 16) }
        if digits.count == 6 { return UInt32(digits, radix: 16) }
        return nil
    }
}
