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
        let text: NSColor

        switch (themeID, appearance) {
        case (.mono, .light):
            canvas = rgb(0xFFFFFF); fill = rgb(0xFFFFFF); noteFill = rgb(0xF5F5F7); baseStroke = rgb(0x8D8D93); text = rgb(0x1C1C1E)
        case (.mono, .dark):
            canvas = rgb(0x141416); fill = rgb(0x1E1E22); noteFill = rgb(0x222227); baseStroke = rgb(0x6B6B74)
            text = increasedContrast ? rgb(0xF2F2F7) : rgb(0xDCDCE2)
        case (.paper, .light):
            canvas = rgb(0xFBFAF7); fill = rgb(0xFFFFFF); noteFill = rgb(0xF6F1E4); baseStroke = rgb(0x90897C); text = rgb(0x1F1D18)
        case (.paper, .dark):
            canvas = rgb(0x181713); fill = rgb(0x22201A); noteFill = rgb(0x27241D); baseStroke = rgb(0x756F61)
            text = increasedContrast ? rgb(0xF5F1E8) : rgb(0xE3DDD2)
        case (.contrast, .light):
            canvas = rgb(0xFFFFFF); fill = rgb(0xFFFFFF); noteFill = rgb(0xFFFFFF); baseStroke = rgb(0x000000); text = rgb(0x000000)
        case (.contrast, .dark):
            canvas = rgb(0x000000); fill = rgb(0x000000); noteFill = rgb(0x000000); baseStroke = rgb(0xFFFFFF); text = rgb(0xFFFFFF)
        }

        let stroke = increasedContrast && themeID != .contrast ? text.withAlphaComponent(0.68) : baseStroke
        let edgeAlpha: CGFloat = increasedContrast ? 0.85 : 0.55
        let groupTitleAlpha: CGFloat = increasedContrast ? 0.88 : 0.7
        let macaronSelection = appearance == .dark ? rgb(0x7CE0BA) : rgb(0x259B72)
        let selectionColor: NSColor = isEmphasized
            ? contrastingAccent(macaronSelection, canvas: canvas, fill: fill, ink: text)
            : text.withAlphaComponent(increasedContrast ? 0.65 : 0.50)

        let shadow: NSColor? = themeID == .contrast
            ? nil
            : (appearance == .light ? rgb(0x000000, alpha: 0.055) : rgb(0x000000, alpha: 0.24))

        return Theme(
            id: themeID,
            appearance: appearance,
            canvas: canvas,
            nodeFill: fill,
            noteFill: noteFill,
            nodeStroke: stroke,
            nodeText: text,
            nodeShadow: shadow,
            edge: text.withAlphaComponent(edgeAlpha),
            edgeLabel: text,
            edgeLabelBackground: canvas,
            selection: selectionColor,
            groupStroke: stroke,
            groupTitle: text.withAlphaComponent(groupTitleAlpha),
            laneFill: fill.withAlphaComponent(0.35)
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
            switch color {
            case .default: return NodeColorStyle(fill: isNote ? noteFill : nodeFill, stroke: nodeStroke)
            case .slate: return NodeColorStyle(fill: Self.rgb(0xF1F2F6), stroke: Self.rgb(0x747C8C))
            case .blue: return NodeColorStyle(fill: Self.rgb(0xE8F3FF), stroke: Self.rgb(0x4F84CE))
            case .green: return NodeColorStyle(fill: Self.rgb(0xE6F7EF), stroke: Self.rgb(0x368F6B))
            case .amber: return NodeColorStyle(fill: Self.rgb(0xFFF4DF), stroke: Self.rgb(0xAD742A))
            case .red: return NodeColorStyle(fill: Self.rgb(0xFFEBF0), stroke: Self.rgb(0xCC5E78))
            case .purple: return NodeColorStyle(fill: Self.rgb(0xF2ECFF), stroke: Self.rgb(0x8266CA))
            }
        case (_, .dark):
            switch color {
            case .default: return NodeColorStyle(fill: isNote ? noteFill : nodeFill, stroke: nodeStroke)
            case .slate: return NodeColorStyle(fill: Self.rgb(0x282B33), stroke: Self.rgb(0x9BA3B5))
            case .blue: return NodeColorStyle(fill: Self.rgb(0x1D2A3A), stroke: Self.rgb(0x8CC0F5))
            case .green: return NodeColorStyle(fill: Self.rgb(0x1B2E26), stroke: Self.rgb(0x7ED4B2))
            case .amber: return NodeColorStyle(fill: Self.rgb(0x31281A), stroke: Self.rgb(0xF2C572))
            case .red: return NodeColorStyle(fill: Self.rgb(0x342027), stroke: Self.rgb(0xF49BB0))
            case .purple: return NodeColorStyle(fill: Self.rgb(0x2A223A), stroke: Self.rgb(0xBDA0F5))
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
        if appearance == .dark { return nodeColors(for: color).stroke }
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
