import AppKit

public struct NodeTextStyle: Hashable {
    public static let presetSizes: [Double] = [8, 10, 12, 13, 14, 16, 18, 20, 24, 28, 32, 36, 48, 64, 72]

    public struct TextRun: Equatable, Sendable {
        public let range: Range<String.Index>
        public let isItalic: Bool

        public init(range: Range<String.Index>, isItalic: Bool) {
            self.range = range
            self.isItalic = isItalic
        }
    }

    public enum Face: String, CaseIterable {
        case regular, bold, italic, boldItalic

        public var isBold: Bool { self == .bold || self == .boldItalic }
        public var isItalic: Bool { self == .italic || self == .boldItalic }
        public var withoutItalic: Face { isBold ? .bold : .regular }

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

    public func uprightFont(scale: CGFloat = 1) -> NSFont {
        NSFont.systemFont(ofSize: size * scale, weight: face.isBold ? .bold : .regular)
    }

    public func font(scale: CGFloat = 1) -> NSFont {
        let font = uprightFont(scale: scale)
        return face.isItalic ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font
    }

    public func effectiveFace(for text: String) -> Face {
        face.isItalic && !Self.containsEnglish(text) ? face.withoutItalic : face
    }

    /// 仅保留英文斜体：中文、全角及非英文片段始终使用正体。
    public static func containsEnglish(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isEnglishLetterScalar)
    }

    public func runs(for text: String) -> [TextRun] {
        guard !text.isEmpty else { return [] }
        guard face.isItalic else {
            return [TextRun(range: text.startIndex..<text.endIndex, isItalic: false)]
        }
        return Self.italicRuns(in: text)
    }

    public static func italicRuns(in text: String) -> [TextRun] {
        guard !text.isEmpty else { return [] }
        guard containsEnglish(text) else {
            return [TextRun(range: text.startIndex..<text.endIndex, isItalic: false)]
        }

        var runs: [TextRun] = []
        func appendRun(_ range: Range<String.Index>, isItalic: Bool) {
            guard range.lowerBound < range.upperBound else { return }
            if let last = runs.last, last.isItalic == isItalic, last.range.upperBound == range.lowerBound {
                runs[runs.count - 1] = TextRun(range: last.range.lowerBound..<range.upperBound, isItalic: isItalic)
            } else {
                runs.append(TextRun(range: range, isItalic: isItalic))
            }
        }

        var index = text.startIndex
        while index < text.endIndex {
            guard isItalicCarrier(at: index, in: text) else {
                let start = index
                index = text.index(after: index)
                while index < text.endIndex, !isItalicCarrier(at: index, in: text) {
                    index = text.index(after: index)
                }
                appendRun(start..<index, isItalic: false)
                continue
            }

            let segStart = index
            var hasLetter = isEnglishLetter(text[index])
            index = text.index(after: index)
            while index < text.endIndex, isItalicCarrier(at: index, in: text) {
                if !hasLetter && isEnglishLetter(text[index]) {
                    hasLetter = true
                }
                index = text.index(after: index)
            }
            let segEnd = index

            guard hasLetter else {
                appendRun(segStart..<segEnd, isItalic: false)
                continue
            }

            var trimStart = segStart
            while trimStart < segEnd, isInlineWhitespace(text[trimStart]) {
                trimStart = text.index(after: trimStart)
            }
            if segStart > text.startIndex, trimStart < segEnd, isSeparatingPunctuation(text[trimStart]) {
                var probe = text.index(after: trimStart)
                while probe < segEnd, isSeparatingPunctuation(text[probe]) {
                    probe = text.index(after: probe)
                }
                if probe < segEnd, isInlineWhitespace(text[probe]) {
                    while probe < segEnd, isInlineWhitespace(text[probe]) {
                        probe = text.index(after: probe)
                    }
                    trimStart = probe
                }
            }

            var trimEnd = segEnd
            while trimEnd > trimStart {
                let prev = text.index(before: trimEnd)
                if isInlineWhitespace(text[prev]) {
                    trimEnd = prev
                } else {
                    break
                }
            }
            if segEnd < text.endIndex, trimEnd < segEnd, trimEnd > trimStart {
                var probe = trimEnd
                while probe > trimStart {
                    let prev = text.index(before: probe)
                    if isSeparatingPunctuation(text[prev]) {
                        probe = prev
                    } else {
                        break
                    }
                }
                if probe > trimStart, text[trimStart..<probe].unicodeScalars.contains(where: isEnglishLetterScalar) {
                    trimEnd = probe
                }
            }

            if trimStart < trimEnd {
                appendRun(segStart..<trimStart, isItalic: false)
                appendRun(trimStart..<trimEnd, isItalic: true)
                appendRun(trimEnd..<segEnd, isItalic: false)
            } else {
                appendRun(segStart..<segEnd, isItalic: false)
            }
        }

        return runs
    }

    public func attributedString(
        for text: String,
        alignment: NSTextAlignment,
        color: NSColor? = nil,
        scale: CGFloat = 1
    ) -> NSAttributedString {
        let upright = uprightFont(scale: scale)
        var baseAttributes = TextMeasurer.attributes(font: upright, alignment: alignment)
        if let color { baseAttributes[.foregroundColor] = color }
        guard face.isItalic, Self.containsEnglish(text) else {
            return NSAttributedString(string: text, attributes: baseAttributes)
        }

        let italic = font(scale: scale)
        let uprightBaseline = TextMeasurer.centeredBaselineOffset(for: upright)
        let italicBaseline = TextMeasurer.centeredBaselineOffset(for: italic)
        let adjustBaseline = abs(italicBaseline - uprightBaseline) > 0.001

        let attributed = NSMutableAttributedString(string: text, attributes: baseAttributes)
        for run in Self.italicRuns(in: text) where run.isItalic {
            let range = NSRange(run.range, in: text)
            attributed.addAttribute(.font, value: italic, range: range)
            if adjustBaseline {
                attributed.addAttribute(.baselineOffset, value: italicBaseline, range: range)
            }
        }
        return attributed
    }

    private static func isItalicCarrier(at index: String.Index, in text: String) -> Bool {
        let character = text[index]
        if isEnglishLetter(character) { return true }
        if character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first {
            if (0x0020...0x007E).contains(scalar.value) || scalar.value == 0x0009 {
                return true
            }
            if scalar.value == 0x2019, index > text.startIndex {
                let next = text.index(after: index)
                if next < text.endIndex,
                   isEnglishLetter(text[text.index(before: index)]),
                   isEnglishLetter(text[next]) {
                    return true
                }
            }
        }
        return false
    }

    private static func isEnglishLetter(_ character: Character) -> Bool {
        character.unicodeScalars.first.map(isEnglishLetterScalar) == true
    }

    private static func isEnglishLetterScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0041...0x005A,
             0x0061...0x007A,
             0x00C0...0x00D6,
             0x00D8...0x00F6,
             0x00F8...0x024F,
             0x1E00...0x1EFF:
            true
        default:
            false
        }
    }

    private static func isInlineWhitespace(_ character: Character) -> Bool {
        character == " " || character == "\t"
    }

    private static func isSeparatingPunctuation(_ character: Character) -> Bool {
        character == "," || character == ";" || character == ":"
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
