import AppKit

public enum Appearance {
    case light
    case dark

    public static func current(in view: NSView) -> Appearance {
        let match = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        return match == .darkAqua ? .dark : .light
    }
}

/// 画布外观 token。只作用于内容（节点/边/底），不作用于应用外壳。
public struct Theme {
    public let id: ThemeID
    public let appearance: Appearance
    public let increasedContrast: Bool

    public struct NodeColorStyle: Equatable {
        public let fill: NSColor
        public let stroke: NSColor
    }

    public let canvas: NSColor
    public let nodeFill: NSColor
    public let noteFill: NSColor
    public let nodeStroke: NSColor
    public let nodeText: NSColor
    public let nodeShadow: NSColor?
    public let edge: NSColor
    public let edgeLabel: NSColor
    public let edgeLabelBackground: NSColor
    public let selection: NSColor
    public let groupStroke: NSColor
    public let groupTitle: NSColor
    public let laneFill: NSColor

    private static func rgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    public static func resolve(
        _ themeID: ThemeID,
        appearance: Appearance,
        increasedContrast: Bool = false,
        isEmphasized: Bool = true
    ) -> Theme {
        let canvas: NSColor
        let fill: NSColor
        let noteFill: NSColor
        let baseStroke: NSColor
        let highContrastStroke: NSColor
        let baseEdge: NSColor
        let highContrastEdge: NSColor
        let baseGroupStroke: NSColor
        let text: NSColor
        let shadow: NSColor?

        switch (themeID, appearance) {
        case (.mono, .light):
            canvas = rgb(0xF7F8FA)
            fill = rgb(0xFFFFFF)
            noteFill = rgb(0xF2F4F8)
            baseStroke = rgb(0xCDD4DF)
            highContrastStroke = rgb(0x6E7480)
            baseEdge = rgb(0x8B95A5)
            highContrastEdge = rgb(0x4C5361)
            baseGroupStroke = rgb(0xC5CDD9)
            text = rgb(0x181C24)
            shadow = rgb(0x0F172A, alpha: 0.065)
        case (.mono, .dark):
            canvas = rgb(0x131519)
            fill = rgb(0x1D2027)
            noteFill = rgb(0x232731)
            baseStroke = rgb(0x383E4C)
            highContrastStroke = rgb(0x8A92A3)
            baseEdge = rgb(0x6B7385)
            highContrastEdge = rgb(0xA2AAB9)
            baseGroupStroke = rgb(0x333845)
            text = increasedContrast ? rgb(0xF4F6FA) : rgb(0xE5E8F0)
            shadow = rgb(0x000000, alpha: 0.32)
        case (.paper, .light):
            canvas = rgb(0xF8F6F1)
            fill = rgb(0xFFFFFF)
            noteFill = rgb(0xF4EFE2)
            baseStroke = rgb(0xD4CEC2)
            highContrastStroke = rgb(0x736C60)
            baseEdge = rgb(0x9A9386)
            highContrastEdge = rgb(0x5A5449)
            baseGroupStroke = rgb(0xCBC4B7)
            text = rgb(0x23201B)
            shadow = rgb(0x2C2416, alpha: 0.065)
        case (.paper, .dark):
            canvas = rgb(0x171613)
            fill = rgb(0x22201C)
            noteFill = rgb(0x292620)
            baseStroke = rgb(0x423E36)
            highContrastStroke = rgb(0x948D7F)
            baseEdge = rgb(0x7A7366)
            highContrastEdge = rgb(0xABA496)
            baseGroupStroke = rgb(0x3B3730)
            text = increasedContrast ? rgb(0xF6F2EA) : rgb(0xE8E3D9)
            shadow = rgb(0x000000, alpha: 0.34)
        case (.contrast, .light):
            canvas = rgb(0xFFFFFF)
            fill = rgb(0xFFFFFF)
            noteFill = rgb(0xFFFFFF)
            baseStroke = rgb(0x000000)
            highContrastStroke = rgb(0x000000)
            baseEdge = rgb(0x262626)
            highContrastEdge = rgb(0x000000)
            baseGroupStroke = rgb(0x000000)
            text = rgb(0x000000)
            shadow = nil
        case (.contrast, .dark):
            canvas = rgb(0x000000)
            fill = rgb(0x000000)
            noteFill = rgb(0x000000)
            baseStroke = rgb(0xFFFFFF)
            highContrastStroke = rgb(0xFFFFFF)
            baseEdge = rgb(0xD9D9D9)
            highContrastEdge = rgb(0xFFFFFF)
            baseGroupStroke = rgb(0xFFFFFF)
            text = rgb(0xFFFFFF)
            shadow = nil
        }

        let stroke = increasedContrast ? highContrastStroke : baseStroke
        let edgeColor = increasedContrast ? highContrastEdge : baseEdge
        let groupStrokeColor = increasedContrast ? highContrastStroke : baseGroupStroke
        let groupTitleAlpha: CGFloat = increasedContrast ? 0.88 : 0.68
        let macaronSelection = appearance == .dark ? rgb(0x7CE0BA) : rgb(0x259B72)
        let selectionColor: NSColor = isEmphasized
            ? contrastingAccent(macaronSelection, canvas: canvas, fill: fill, ink: text)
            : text.withAlphaComponent(increasedContrast ? 0.65 : 0.50)

        return Theme(
            id: themeID,
            appearance: appearance,
            increasedContrast: increasedContrast,
            canvas: canvas,
            nodeFill: fill,
            noteFill: noteFill,
            nodeStroke: stroke,
            nodeText: text,
            nodeShadow: shadow,
            edge: edgeColor,
            edgeLabel: text,
            edgeLabelBackground: canvas,
            selection: selectionColor,
            groupStroke: groupStrokeColor,
            groupTitle: text.withAlphaComponent(groupTitleAlpha),
            laneFill: fill.withAlphaComponent(appearance == .dark ? 0.28 : 0.45)
        )
    }

    public func nodeColors(for color: NodeColor, isNote: Bool = false) -> NodeColorStyle {
        guard color != .default else {
            return NodeColorStyle(fill: isNote ? noteFill : nodeFill, stroke: nodeStroke)
        }
        switch (id, appearance) {
        case (.contrast, .light):
            let stroke: NSColor = switch color {
            case .default: nodeStroke
            case .slate: Self.rgb(0x334155)
            case .blue: Self.rgb(0x1D4ED8)
            case .green: Self.rgb(0x15803D)
            case .amber: Self.rgb(0x92400E)
            case .red: Self.rgb(0xB91C1C)
            case .purple: Self.rgb(0x6D28D9)
            }
            return NodeColorStyle(fill: nodeFill, stroke: stroke)
        case (.contrast, .dark):
            let stroke: NSColor = switch color {
            case .default: nodeStroke
            case .slate: Self.rgb(0xCBD5E1)
            case .blue: Self.rgb(0x93C5FD)
            case .green: Self.rgb(0x86EFAC)
            case .amber: Self.rgb(0xFDE047)
            case .red: Self.rgb(0xFCA5A5)
            case .purple: Self.rgb(0xD8B4FE)
            }
            return NodeColorStyle(fill: nodeFill, stroke: stroke)
        case (_, .light):
            if increasedContrast {
                switch color {
                case .default: return NodeColorStyle(fill: isNote ? noteFill : nodeFill, stroke: nodeStroke)
                case .slate: return NodeColorStyle(fill: Self.rgb(0xF1F3F7), stroke: Self.rgb(0x697182))
                case .blue: return NodeColorStyle(fill: Self.rgb(0xEBF4FF), stroke: Self.rgb(0x3B72BD))
                case .green: return NodeColorStyle(fill: Self.rgb(0xE9F8F1), stroke: Self.rgb(0x28825E))
                case .amber: return NodeColorStyle(fill: Self.rgb(0xFFF5E3), stroke: Self.rgb(0x9F6921))
                case .red: return NodeColorStyle(fill: Self.rgb(0xFFEDF2), stroke: Self.rgb(0xBE4F6B))
                case .purple: return NodeColorStyle(fill: Self.rgb(0xF3EEFF), stroke: Self.rgb(0x7458BD))
                }
            }
            switch color {
            case .default: return NodeColorStyle(fill: isNote ? noteFill : nodeFill, stroke: nodeStroke)
            case .slate: return NodeColorStyle(fill: Self.rgb(0xF1F3F7), stroke: Self.rgb(0xC1C8D6))
            case .blue: return NodeColorStyle(fill: Self.rgb(0xEBF4FF), stroke: Self.rgb(0x9DC2EE))
            case .green: return NodeColorStyle(fill: Self.rgb(0xE9F8F1), stroke: Self.rgb(0x8CCFB1))
            case .amber: return NodeColorStyle(fill: Self.rgb(0xFFF5E3), stroke: Self.rgb(0xE4BE7E))
            case .red: return NodeColorStyle(fill: Self.rgb(0xFFEDF2), stroke: Self.rgb(0xE8A3B5))
            case .purple: return NodeColorStyle(fill: Self.rgb(0xF3EEFF), stroke: Self.rgb(0xC0AEEC))
            }
        case (_, .dark):
            if increasedContrast {
                switch color {
                case .default: return NodeColorStyle(fill: isNote ? noteFill : nodeFill, stroke: nodeStroke)
                case .slate: return NodeColorStyle(fill: Self.rgb(0x252830), stroke: Self.rgb(0x9BA3B5))
                case .blue: return NodeColorStyle(fill: Self.rgb(0x1A2738), stroke: Self.rgb(0x8CC0F5))
                case .green: return NodeColorStyle(fill: Self.rgb(0x182B23), stroke: Self.rgb(0x7ED4B2))
                case .amber: return NodeColorStyle(fill: Self.rgb(0x2E2517), stroke: Self.rgb(0xF2C572))
                case .red: return NodeColorStyle(fill: Self.rgb(0x321E25), stroke: Self.rgb(0xF49BB0))
                case .purple: return NodeColorStyle(fill: Self.rgb(0x272038), stroke: Self.rgb(0xBDA0F5))
                }
            }
            switch color {
            case .default: return NodeColorStyle(fill: isNote ? noteFill : nodeFill, stroke: nodeStroke)
            case .slate: return NodeColorStyle(fill: Self.rgb(0x252830), stroke: Self.rgb(0x4B5263))
            case .blue: return NodeColorStyle(fill: Self.rgb(0x1A2738), stroke: Self.rgb(0x3E638F))
            case .green: return NodeColorStyle(fill: Self.rgb(0x182B23), stroke: Self.rgb(0x38735B))
            case .amber: return NodeColorStyle(fill: Self.rgb(0x2E2517), stroke: Self.rgb(0x7D6135))
            case .red: return NodeColorStyle(fill: Self.rgb(0x321E25), stroke: Self.rgb(0x854759))
            case .purple: return NodeColorStyle(fill: Self.rgb(0x272038), stroke: Self.rgb(0x614E8F))
            }
        }
    }

    public func nodeColors(for color: NodeColor, customHex: String?, isNote: Bool = false) -> NodeColorStyle {
        guard let customHex, let fill = Self.parseHex(customHex) else {
            return nodeColors(for: color, isNote: isNote)
        }
        let stroke = Self.derivedBorder(for: fill)
        return NodeColorStyle(fill: fill, stroke: stroke)
    }

    public func contrastingText(on fill: NSColor) -> NSColor {
        guard let srgb = fill.usingColorSpace(.sRGB) else { return nodeText }
        return Self.luminance(srgb) < 0.36 ? Self.rgb(0xF7F7FA) : Self.rgb(0x1C1C1E)
    }

    func flowBranchColor(_ branch: FlowTrace.Branch) -> NSColor {
        guard case .outgoing(let index) = branch else {
            return id == .contrast ? nodeText : (appearance == .dark ? Self.rgb(0xA8B3C7) : Self.rgb(0x8E99AD))
        }
        // 马卡龙色板：天空蓝、薄荷绿、蜜桃粉、薰衣草紫、杏仁橘、冰川青、抹茶绿、莓果粉
        let lightMacaron: [UInt32] = [
            0x64A8F0, 0x4CC79A, 0xF2849E, 0xA68DF0,
            0xF0AD56, 0x4DC4D8, 0x8EC96B, 0xE585C8
        ]
        let darkMacaron: [UInt32] = [
            0x8CC2FA, 0x7CE0BA, 0xF8A6BA, 0xC3B0F8,
            0xF7C67E, 0x7AD9E8, 0xB0DF92, 0xF0A8DC
        ]
        let palette = appearance == .dark ? darkMacaron : lightMacaron
        let base = Self.rgb(palette[abs(index) % palette.count])
        if id == .contrast {
            return Self.contrastingAccent(base, canvas: canvas, fill: nodeFill, ink: nodeText)
        }
        return base
    }

    public func swatchColor(for color: NodeColor) -> NSColor {
        guard color != .default else { return nodeFill }
        if id == .contrast { return nodeColors(for: color).stroke }
        if appearance == .dark {
            switch color {
            case .default: return nodeFill
            case .slate: return Self.rgb(0x8D96A8)
            case .blue: return Self.rgb(0x7AB3F0)
            case .green: return Self.rgb(0x6ECBA6)
            case .amber: return Self.rgb(0xE8BC66)
            case .red: return Self.rgb(0xEB8FA4)
            case .purple: return Self.rgb(0xB396EE)
            }
        }
        switch color {
        case .default: return nodeFill
        case .slate: return Self.rgb(0xB8C0CF)
        case .blue: return Self.rgb(0x9CC7F7)
        case .green: return Self.rgb(0x8FD9B8)
        case .amber: return Self.rgb(0xF6CF86)
        case .red: return Self.rgb(0xF6A5B8)
        case .purple: return Self.rgb(0xC4B0F6)
        }
    }

    public static func parseHex(_ hex: String) -> NSColor? {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        let digits = trimmed.dropFirst()
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return rgb(value)
    }

    public static func hexString(for color: NSColor) -> String? {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        let r = Int((max(0, min(1, srgb.redComponent)) * 255).rounded())
        let g = Int((max(0, min(1, srgb.greenComponent)) * 255).rounded())
        let b = Int((max(0, min(1, srgb.blueComponent)) * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    private static func derivedBorder(for fill: NSColor) -> NSColor {
        guard let srgb = fill.usingColorSpace(.sRGB) else { return fill }
        let isDark = luminance(srgb) < 0.32
        let target: CGFloat = isDark ? 0.88 : 0.14
        let mix: CGFloat = isDark ? 0.35 : 0.28
        return NSColor(
            srgbRed: srgb.redComponent + (target - srgb.redComponent) * mix,
            green: srgb.greenComponent + (target - srgb.greenComponent) * mix,
            blue: srgb.blueComponent + (target - srgb.blueComponent) * mix,
            alpha: 1
        )
    }

    static func contrastingAccent(_ accent: NSColor, canvas: NSColor, fill: NSColor, ink: NSColor) -> NSColor {
        guard let accent = accent.usingColorSpace(.sRGB) else { return ink }
        let canvasLuminance = luminance(canvas)
        let fillLuminance = luminance(fill)
        func isVisible(_ color: NSColor) -> Bool {
            let foreground = luminance(color)
            return contrast(foreground, canvasLuminance) >= 3.1 && contrast(foreground, fillLuminance) >= 3.1
        }

        if isVisible(accent) { return accent }
        // Keep the system accent's tint and blend only as far toward the theme ink as needed.
        var visible = ink
        var lower: CGFloat = 0
        var upper: CGFloat = 1
        for _ in 0..<8 {
            let middle = (lower + upper) / 2
            let candidate = NSColor(
                srgbRed: accent.redComponent + (ink.redComponent - accent.redComponent) * middle,
                green: accent.greenComponent + (ink.greenComponent - accent.greenComponent) * middle,
                blue: accent.blueComponent + (ink.blueComponent - accent.blueComponent) * middle,
                alpha: 1
            )
            if isVisible(candidate) {
                upper = middle
                visible = candidate
            } else {
                lower = middle
            }
        }
        return visible
    }

    private static func contrast(_ lhs: CGFloat, _ rhs: CGFloat) -> CGFloat {
        (max(lhs, rhs) + 0.05) / (min(lhs, rhs) + 0.05)
    }

    private static func luminance(_ color: NSColor) -> CGFloat {
        func linear(_ srgb: CGFloat) -> CGFloat {
            srgb <= 0.04045 ? srgb / 12.92 : pow((srgb + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
            + 0.0722 * linear(color.blueComponent)
    }
}
