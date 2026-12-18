import AppKit

public struct TextWidthLimits: Equatable, Hashable {
    public let minimum: Double
    public let maximum: Double

    public init(minimum: Double = 80, maximum: Double = 280) {
        self.minimum = minimum.isFinite ? max(1, minimum) : 80
        self.maximum = max(self.minimum, maximum.isFinite ? maximum : 280)
    }
}

public extension Node {
    /// 文本输入或字号变化引起宽度改变时，是否固定左边界向右延伸。
    var anchorsLeadingOnTextResize: Bool {
        effectiveShape.anchorsLeadingOnTextResize || textStyle.alignment == .left
    }

    var textWidthLimits: TextWidthLimits {
        get {
            guard case .object(let fields) = style?["app.flowrr.textWidth"] else { return TextWidthLimits() }
            return TextWidthLimits(minimum: fields["min"]?.doubleValue ?? 80, maximum: fields["max"]?.doubleValue ?? 280)
        }
        set {
            var fields = style ?? [:]
            fields["app.flowrr.textWidth"] = .object([
                "min": .number(newValue.minimum), "max": .number(newValue.maximum)
            ])
            style = fields
        }
    }
}

/// 文本测量：布局、命中检测、导出共用同一套结果。
///
/// 用 `NSLayoutManager` 而不是 `boundingRect`，因为中文断行、行首禁则由 Core Text 处理，
/// 与屏幕上 NSTextView 的行为一致。
public enum TextMeasurer {
    public static let fontSize: CGFloat = 13
    public static let lineHeightRatio: CGFloat = 1.55
    public static let insetX: CGFloat = 10
    public static let insetY: CGFloat = 8
    public static let minNodeWidth: CGFloat = 80
    public static let maxNodeWidth: CGFloat = 280

    public static func centeredBaselineOffset(for font: NSFont) -> CGFloat {
        let lineHeight = font.pointSize * lineHeightRatio
        let naturalHeight = font.ascender - font.descender + font.leading
        return max(0, (lineHeight - naturalHeight) / 2)
    }

    public static func attributes(
        fontSize size: CGFloat = fontSize, alignment: NSTextAlignment = .center
    ) -> [NSAttributedString.Key: Any] {
        attributes(font: .systemFont(ofSize: size), alignment: alignment)
    }

    public static func attributes(font: NSFont, alignment: NSTextAlignment) -> [NSAttributedString.Key: Any] {
        let size = font.pointSize
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.minimumLineHeight = size * lineHeightRatio
        paragraph.maximumLineHeight = size * lineHeightRatio
        return [
            .font: font,
            .paragraphStyle: paragraph,
            .baselineOffset: centeredBaselineOffset(for: font)
        ]
    }

    /// 按宽度模式算出节点尺寸（含内边距，量化到 0.5）。
    public static func measure(
        text: String,
        widthMode: WidthMode = .auto,
        fixedWidth: Double? = nil,
        limits: TextWidthLimits = TextWidthLimits(),
        font: NSFont = .systemFont(ofSize: fontSize)
    ) -> Size2 {
        let key = FontMeasureKey(
            text: text, widthMode: widthMode, fixedWidth: fixedWidth, limits: limits,
            fontName: font.fontName, pointSize: font.pointSize
        )
        if let cached = cache.measure(for: key) { return cached }
        let content = text.isEmpty ? " " : text
        let attributed = NSAttributedString(string: content, attributes: attributes(font: font, alignment: .center))
        let result = measure(attributed: attributed, pointSize: font.pointSize,
                             widthMode: widthMode, fixedWidth: fixedWidth, limits: limits)
        cache.store(result, for: key)
        return result
    }

    public static func measure(
        text: String,
        widthMode: WidthMode = .auto,
        fixedWidth: Double? = nil,
        limits: TextWidthLimits = TextWidthLimits(),
        style: NodeTextStyle
    ) -> Size2 {
        let key = StyleMeasureKey(
            text: text, widthMode: widthMode, fixedWidth: fixedWidth, limits: limits, style: style
        )
        if let cached = cache.measure(for: key) { return cached }
        let content = text.isEmpty ? " " : text
        let attributed = style.attributedString(for: content, alignment: .center)
        let result = measure(attributed: attributed, pointSize: style.size,
                             widthMode: widthMode, fixedWidth: fixedWidth, limits: limits)
        cache.store(result, for: key)
        return result
    }

    private static func measure(
        attributed: NSAttributedString,
        pointSize: CGFloat,
        widthMode: WidthMode,
        fixedWidth: Double?,
        limits: TextWidthLimits
    ) -> Size2 {
        let width: CGFloat
        let measured: CGSize
        switch widthMode {
        case .fixed:
            if let fixedWidth, fixedWidth.isFinite {
                width = max(1, fixedWidth)
            } else {
                width = maxNodeWidth
            }
            let contentWidth = max(1, width - insetX * 2)
            measured = boundingSize(attributed, width: contentWidth)
        case .auto, .minmax:
            let active = widthMode == .auto ? TextWidthLimits() : limits
            let singleLine = boundingSize(attributed, width: .greatestFiniteMagnitude)
            width = min(max(singleLine.width + insetX * 2, active.minimum), active.maximum)
            let contentWidth = max(1, width - insetX * 2)
            measured = singleLine.width <= contentWidth ? singleLine : boundingSize(attributed, width: contentWidth)
        }

        let height = quantize(Double(measured.height + insetY * 2))
        return Size2(w: quantize(width), h: max(height, quantize(Double(insetY * 2 + pointSize))))
    }

    public static func measure(text: String, for node: Node) -> Size2 {
        let style = node.textStyle
        let mode = node.widthMode ?? .auto
        let shape = node.effectiveShape
        guard shape.isExtended || shape.hasConstrainedLabelArea else {
            let measured = measure(text: text, widthMode: mode,
                                   fixedWidth: node.size.w, limits: node.textWidthLimits, style: style)
            if mode == .fixed {
                return Size2(w: measured.w, h: max(measured.h, node.size.h))
            }
            if mode == .auto, let explicitShape = node.shape {
                let minimum = explicitShape.placementSize
                return Size2(w: max(measured.w, minimum.w), h: max(measured.h, minimum.h))
            }
            return measured
        }

        let content = text.isEmpty ? " " : text
        let attributed = style.attributedString(for: content, alignment: .center)
        let singleLine = Double(boundingSize(attributed, width: .greatestFiniteMagnitude).width) + Double(insetX * 2)

        if shape == .stadium {
            let capPad = 9.0
            let width: Double
            switch mode {
            case .fixed:
                width = node.size.w
            case .minmax:
                width = min(max(singleLine + capPad * 2, node.textWidthLimits.minimum), node.textWidthLimits.maximum)
            case .auto:
                width = min(max(singleLine + capPad * 2, Double(minNodeWidth)), Double(maxNodeWidth))
            }
            let innerWidth = Double(shape.labelArea(in: CGRect(x: 0, y: 0, width: width, height: max(node.size.h, 44))).width)
            let height = max(
                Self.height(for: text, width: innerWidth, style: style),
                quantize(Double(insetY * 2 + style.size))
            )
            return Size2(w: quantize(width), h: quantize(height))
        }

        let minimum = shape.placementSize
        let area = shape.labelArea(in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let areaWidth = max(0.1, Double(area.width))
        let areaHeight = max(0.1, Double(area.height))
        let width: Double
        switch mode {
        case .fixed:
            width = node.size.w
        case .minmax:
            width = min(max(singleLine / areaWidth, node.textWidthLimits.minimum), node.textWidthLimits.maximum)
        case .auto:
            let maxOuter = shape.autoWrapOuterWidthLimit ?? max(minimum.w, Double(maxNodeWidth))
            width = min(max(singleLine / areaWidth, minimum.w), maxOuter)
        }

        let innerHeight = Self.height(for: text, width: max(1, width * areaWidth), style: style)
        let baseMinHeight = shape == .diamond ? max(minimum.h, 58) : minimum.h
        let minHeight = mode == .fixed ? max(baseMinHeight, node.size.h) : baseMinHeight
        let height = max(minHeight, innerHeight / areaHeight)
        if shape == .square || shape == .circle {
            let side = quantize(max(width, height))
            return Size2(w: side, h: side)
        }
        return Size2(w: quantize(width), h: quantize(height))
    }

    /// 按固定宽度排版时的高度（用于 fixed 模式改字后重算）。
    public static func height(for text: String, width: Double, font: NSFont = .systemFont(ofSize: fontSize)) -> Double {
        let content = text.isEmpty ? " " : text
        let attributed = NSAttributedString(string: content, attributes: attributes(font: font, alignment: .center))
        let measured = boundingSize(attributed, width: max(1, CGFloat(width) - insetX * 2))
        return quantize(Double(measured.height + insetY * 2))
    }

    public static func height(for text: String, width: Double, style: NodeTextStyle) -> Double {
        let content = text.isEmpty ? " " : text
        let attributed = style.attributedString(for: content, alignment: .center)
        let measured = boundingSize(attributed, width: max(1, CGFloat(width) - insetX * 2))
        return quantize(Double(measured.height + insetY * 2))
    }

    /// 文本驱动尺寸变化时，保持水平中心不变的 x 偏移量（量化到 0.5pt，保证撤销精确可逆）。
    public static func centeredResizeOffset(from oldSize: Size2, to newSize: Size2) -> Double {
        quantize((newSize.w - oldSize.w) / 2)
    }

    /// 文本驱动尺寸变化时，保持水平中心不变的新位置（y 锚定顶部）。
    public static func centeredResizePosition(from oldPos: Vec2, oldSize: Size2, newSize: Size2) -> Vec2 {
        Vec2(x: oldPos.x - centeredResizeOffset(from: oldSize, to: newSize), y: oldPos.y)
    }

    /// 文本驱动尺寸变化时的水平左移量（量化到 0.5pt，保证撤销精确可逆）。
    /// 文本/注释类图形与左对齐节点固定左边界向右延伸（偏移为 0），其余节点保持水平中心不变。
    public static func textResizeOffset(for node: Node, from oldSize: Size2, to newSize: Size2) -> Double {
        if node.anchorsLeadingOnTextResize {
            return 0
        }
        return centeredResizeOffset(from: oldSize, to: newSize)
    }

    /// 文本驱动尺寸变化时的新位置（y 锚定顶部）。
    public static func textResizePosition(for node: Node, from oldPos: Vec2, oldSize: Size2, newSize: Size2) -> Vec2 {
        Vec2(x: oldPos.x - textResizeOffset(for: node, from: oldSize, to: newSize), y: oldPos.y)
    }

    // MARK: 私有

    private struct FontMeasureKey: Hashable {
        let text: String
        let widthMode: WidthMode
        let fixedWidth: Double?
        let limits: TextWidthLimits
        let fontName: String
        let pointSize: CGFloat
    }

    private struct StyleMeasureKey: Hashable {
        let text: String
        let widthMode: WidthMode
        let fixedWidth: Double?
        let limits: TextWidthLimits
        let style: NodeTextStyle
    }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var fontMeasures: [FontMeasureKey: Size2] = [:]
        private var styleMeasures: [StyleMeasureKey: Size2] = [:]
        private let storage = NSTextStorage()
        private let layout = NSLayoutManager()
        private let container: NSTextContainer

        init() {
            container = NSTextContainer(
                size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            )
            container.lineFragmentPadding = 0
            container.widthTracksTextView = false
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
        }

        func measure(for key: FontMeasureKey) -> Size2? {
            lock.lock()
            defer { lock.unlock() }
            return fontMeasures[key]
        }

        func store(_ value: Size2, for key: FontMeasureKey) {
            lock.lock()
            defer { lock.unlock() }
            if fontMeasures.count >= 4096 { fontMeasures.removeAll(keepingCapacity: true) }
            fontMeasures[key] = value
        }

        func measure(for key: StyleMeasureKey) -> Size2? {
            lock.lock()
            defer { lock.unlock() }
            return styleMeasures[key]
        }

        func store(_ value: Size2, for key: StyleMeasureKey) {
            lock.lock()
            defer { lock.unlock() }
            if styleMeasures.count >= 4096 { styleMeasures.removeAll(keepingCapacity: true) }
            styleMeasures[key] = value
        }

        func boundingSize(_ attributed: NSAttributedString, width: CGFloat) -> CGSize {
            lock.lock()
            defer { lock.unlock() }
            container.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
            storage.setAttributedString(attributed)
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container)
            return CGSize(width: ceil(used.width), height: ceil(used.height))
        }
    }

    private static let cache = Cache()

    private static func boundingSize(_ attributed: NSAttributedString, width: CGFloat) -> CGSize {
        cache.boundingSize(attributed, width: width)
    }

    private static func quantize(_ value: Double, step: Double = 0.5) -> Double {
        (value / step).rounded() * step
    }
}
