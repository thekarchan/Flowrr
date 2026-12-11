import AppKit

public struct TextLine: Equatable {
    public var text: String
    /// 相对文本容器原点的位置（y 向下）。
    public var rect: CGRect
    public var baseline: CGFloat
}

public struct TextOverflow: Equatable {
    public var bottom: Bool
    public var leading: Bool
    public var trailing: Bool

    public init(bottom: Bool = false, leading: Bool = false, trailing: Bool = false) {
        self.bottom = bottom
        self.leading = leading
        self.trailing = trailing
    }

    public var isEmpty: Bool { !bottom && !leading && !trailing }
}

/// 把文本按给定宽度拆行，供 SVG / 文本测量复用。
public enum TextLayout {
    public static func lines(_ text: String, width: CGFloat, fontSize: CGFloat = TextMeasurer.fontSize) -> [TextLine] {
        guard !text.isEmpty, width > 1 else { return [] }
        return Block(text, width: width, font: .systemFont(ofSize: fontSize)).lines()
    }

    public static func prefersLeading(_ text: String, width: CGFloat, fontSize: CGFloat = TextMeasurer.fontSize) -> Bool {
        if text.contains(where: \.isNewline) { return true }
        guard !text.isEmpty, width > 1 else { return false }
        return Block(text, width: width, font: .systemFont(ofSize: fontSize)).prefersLeading
    }

    public static func alignment(for node: Node, width: CGFloat) -> NSTextAlignment {
        if let alignment = node.textStyle.alignment.explicit { return alignment }
        if node.effectiveShape.alignsLabelToTop || node.text.contains(where: \.isNewline) { return .left }
        guard !node.text.isEmpty, width > 1 else { return .center }
        return Block(node.text, width: width, style: node.textStyle).resolvedAlignment(topAligned: false)
    }

    final class Block {
        private static let fadeOutGradient: CGGradient? = {
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let components: [CGFloat] = [
                0, 0, 0, 0,
                0, 0, 0, 1,
            ]
            let locations: [CGFloat] = [0, 1]
            return CGGradient(colorSpace: space, colorComponents: components, locations: locations, count: 2)
        }()

        private let storage: NSTextStorage
        private let manager: NSLayoutManager
        private let glyphs: NSRange
        let usedRect: CGRect
        private let contentBounds: CGRect
        let prefersLeading: Bool
        private let alignment: NodeTextStyle.Alignment
        private let lineHeight: CGFloat

        convenience init(_ text: String, width: CGFloat, font: NSFont = .systemFont(ofSize: TextMeasurer.fontSize),
                         alignment: NodeTextStyle.Alignment = .automatic, color: NSColor? = nil) {
            var attributes = TextMeasurer.attributes(font: font, alignment: alignment.explicit ?? .left)
            if let color { attributes[.foregroundColor] = color }
            self.init(
                attributed: NSAttributedString(string: text, attributes: attributes),
                width: width,
                fontSize: font.pointSize,
                alignment: alignment
            )
        }

        convenience init(_ text: String, width: CGFloat, style: NodeTextStyle, color: NSColor? = nil) {
            let attributed = style.attributedString(for: text, alignment: style.alignment.explicit ?? .left, color: color)
            self.init(attributed: attributed, width: width, fontSize: style.size, alignment: style.alignment)
        }

        private init(attributed: NSAttributedString, width: CGFloat, fontSize: CGFloat, alignment: NodeTextStyle.Alignment) {
            self.alignment = alignment
            self.lineHeight = fontSize * TextMeasurer.lineHeightRatio
            let storage = NSTextStorage(attributedString: attributed)
            let manager = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
            let range = manager.glyphRange(for: container)
            glyphs = range
            usedRect = manager.usedRect(for: container)
            let glyphBounds = manager.boundingRect(forGlyphRange: range, in: container)
            contentBounds = usedRect.union(glyphBounds)
            var lineCount = 0
            manager.enumerateLineFragments(forGlyphRange: range) { _, _, _, _, stop in
                lineCount += 1
                if lineCount > 1 { stop.pointee = true }
            }
            self.storage = storage
            self.manager = manager
            prefersLeading = lineCount > 1 || attributed.string.contains(where: \.isNewline)
        }

        func resolvedAlignment(topAligned: Bool) -> NSTextAlignment {
            alignment.explicit ?? (prefersLeading || topAligned ? .left : .center)
        }

        func origin(in rect: CGRect, topAligned: Bool = false) -> CGPoint {
            let centersUnalignedText = alignment == .automatic && !prefersLeading && !topAligned
            return CGPoint(x: centersUnalignedText ? rect.midX - usedRect.midX : rect.minX,
                           y: topAligned ? rect.minY : max(rect.minY, rect.midY - usedRect.midY))
        }

        func overflow(in rect: CGRect, topAligned: Bool = false) -> TextOverflow {
            let origin = origin(in: rect, topAligned: topAligned)
            let tolerance: CGFloat = 0.5
            return TextOverflow(
                bottom: origin.y + contentBounds.maxY > rect.maxY + tolerance,
                leading: origin.x + contentBounds.minX < rect.minX - tolerance,
                trailing: origin.x + contentBounds.maxX > rect.maxX + tolerance
            )
        }

        func lines() -> [TextLine] {
            var result: [TextLine] = []
            let source = storage.string as NSString
            let manager = self.manager
            manager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, usedRect, _, range, _ in
                let characters = manager.characterRange(forGlyphRange: range, actualGlyphRange: nil)
                let text = source.substring(with: characters).trimmingCharacters(in: .newlines)
                let baseline = fragment.minY + manager.location(forGlyphAt: range.location).y
                result.append(TextLine(text: text, rect: usedRect, baseline: baseline))
            }
            return result
        }

        func draw(in rect: CGRect, topAligned: Bool = false) {
            guard rect.width > 0, rect.height > 0, let context = NSGraphicsContext.current else { return }
            let drawOrigin = origin(in: rect, topAligned: topAligned)
            let overflow = overflow(in: rect, topAligned: topAligned)
            let cgContext = context.cgContext

            context.saveGraphicsState()
            cgContext.clip(to: rect)
            if overflow.isEmpty {
                manager.drawGlyphs(forGlyphRange: glyphs, at: drawOrigin)
            } else {
                cgContext.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
                manager.drawGlyphs(forGlyphRange: glyphs, at: drawOrigin)
                if let gradient = Self.fadeOutGradient {
                    cgContext.setBlendMode(.destinationOut)
                    if overflow.bottom {
                        let fadeHeight = min(rect.height * 0.45, max(lineHeight * 0.9, 14))
                        cgContext.drawLinearGradient(
                            gradient,
                            start: CGPoint(x: rect.midX, y: rect.maxY - fadeHeight),
                            end: CGPoint(x: rect.midX, y: rect.maxY),
                            options: []
                        )
                    }
                    if overflow.trailing {
                        let fadeWidth = min(rect.width * 0.35, 24)
                        cgContext.drawLinearGradient(
                            gradient,
                            start: CGPoint(x: rect.maxX - fadeWidth, y: rect.midY),
                            end: CGPoint(x: rect.maxX, y: rect.midY),
                            options: []
                        )
                    }
                    if overflow.leading {
                        let fadeWidth = min(rect.width * 0.35, 24)
                        cgContext.drawLinearGradient(
                            gradient,
                            start: CGPoint(x: rect.minX + fadeWidth, y: rect.midY),
                            end: CGPoint(x: rect.minX, y: rect.midY),
                            options: []
                        )
                    }
                }
                cgContext.endTransparencyLayer()
            }
            context.restoreGraphicsState()
        }
    }
}
