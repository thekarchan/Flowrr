import AppKit
import FlowrrKit

/// 浮层文本编辑器：处理画布节点的文本输入与编辑命令。
///
/// 按键语义：
/// - Esc：组合中交给输入法取消组合，否则提交
/// - Enter：组合中交给输入法上屏，否则提交
/// - ⌘Enter：强制提交（绕开输入法组合态）
/// - Tab / ⇧Tab：提交并前往后继 / 新建同级节点
final class NodeTextView: NSTextView {
    var onCommit: (() -> Void)?
    var onAdvance: ((Bool) -> Void)?
    var onResignFocus: (() -> Void)?
    var onTextChange: ((String) -> Void)?
    var verticalCenter: CGFloat?
    var automaticallyAlignsText = true
    var nodeTextStyle: NodeTextStyle?
    var nodeTextScale: CGFloat = 1
    private let textUndoManager = UndoManager()
    private var compositionStart: (
        text: NSAttributedString, selection: NSRange, typing: [NSAttributedString.Key: Any]
    )?
    private var nativeInputDepth = 0

    override var undoManager: UndoManager? { textUndoManager }

    override func didChangeText() {
        super.didChangeText()
        guard nativeInputDepth == 0 else { return }
        updateAfterTextChange()
    }

    private func updateAfterTextChange(adjustAlignment: Bool = true) {
        applyNodeTextStyleAttributes()
        onTextChange?(string)
        if adjustAlignment { updateAlignment() }
        centerTextIfNeeded()
    }

    func applyNodeTextStyleAttributes() {
        guard !hasMarkedText(), let style = nodeTextStyle, let textStorage else { return }
        let upright = style.uprightFont(scale: nodeTextScale)
        let uprightBaseline = TextMeasurer.centeredBaselineOffset(for: upright)
        typingAttributes[.font] = upright
        typingAttributes[.baselineOffset] = uprightBaseline
        let fullRange = NSRange(location: 0, length: textStorage.length)
        guard fullRange.length > 0 else { return }
        textStorage.beginEditing()
        textStorage.addAttribute(.font, value: upright, range: fullRange)
        textStorage.addAttribute(.baselineOffset, value: uprightBaseline, range: fullRange)
        if style.face.isItalic {
            let italic = style.font(scale: nodeTextScale)
            let italicBaseline = TextMeasurer.centeredBaselineOffset(for: italic)
            let adjustBaseline = abs(italicBaseline - uprightBaseline) > 0.001
            for run in style.runs(for: string) where run.isItalic {
                let range = NSRange(run.range, in: string)
                textStorage.addAttribute(.font, value: italic, range: range)
                if adjustBaseline {
                    textStorage.addAttribute(.baselineOffset, value: italicBaseline, range: range)
                }
            }
        }
        textStorage.endEditing()
    }

    // AppKit may call didChangeText or unmarkText again while handling marked text.
    private func handleNativeInput(adjustAlignment: Bool = true, _ change: () -> Void) {
        nativeInputDepth += 1
        change()
        nativeInputDepth -= 1
        if nativeInputDepth == 0 { updateAfterTextChange(adjustAlignment: adjustAlignment) }
    }

    func centerTextIfNeeded() {
        guard let verticalCenter, let superview, let window else { return }
        // Use the native caret metrics, including the extra line in an empty editor
        // or after a trailing newline. The document's measured text height may differ.
        let first = super.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
        let end = (string as NSString).length
        let last = end == 0 ? first : super.firstRect(
            forCharacterRange: NSRange(location: end, length: 0), actualRange: nil
        )
        guard first.height > 0, last.height > 0 else { return }
        let firstLine = superview.convert(window.convertFromScreen(first), from: nil)
        let lastLine = superview.convert(window.convertFromScreen(last), from: nil)
        let top = min(firstLine.minY, lastLine.minY)
        let bottom = max(firstLine.maxY, lastLine.maxY)
        guard bottom - top <= frame.height else { return }
        let delta = verticalCenter - (top + bottom) / 2
        // AppKit rounds the text inset, so align the overlay to the measured caret.
        if abs(delta) > 0.01 {
            setFrameOrigin(CGPoint(x: frame.minX, y: frame.minY + delta))
        }
    }

    private func updateAlignment() {
        guard automaticallyAlignsText, !hasMarkedText(), let textStorage, let layoutManager, let textContainer,
              let prior = typingAttributes[.paragraphStyle] as? NSParagraphStyle else { return }
        layoutManager.ensureLayout(for: textContainer)
        let glyphs = layoutManager.glyphRange(for: textContainer)
        var lines = 0
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, _, stop in
            lines += 1
            if lines > 1 { stop.pointee = true }
        }
        let alignment: NSTextAlignment = lines > 1 || string.contains(where: \.isNewline) ? .left : .center
        guard prior.alignment != alignment, let paragraph = prior.mutableCopy() as? NSMutableParagraphStyle else { return }
        paragraph.alignment = alignment
        textStorage.addAttribute(.paragraphStyle, value: paragraph,
                                 range: NSRange(location: 0, length: textStorage.length))
        typingAttributes[.paragraphStyle] = paragraph
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // ⌘Return：强制提交，即使正在组合
        if modifiers == .command, event.keyCode == 36 || event.keyCode == 76 {
            onCommit?()
            return
        }
        // ⇧Return / ⌥Return：插入换行
        if !hasMarkedText(), (modifiers == .shift || modifiers == .option), event.keyCode == 36 || event.keyCode == 76 {
            super.insertNewline(nil)
            return
        }
        if event.keyCode == 48, modifiers.isEmpty || modifiers == .shift {
            onAdvance?(modifiers == .shift)
            return
        }
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onResignFocus?()
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() {
            if let compositionStart {
                handleNativeInput(adjustAlignment: false) {
                    inputContext?.discardMarkedText()
                    if hasMarkedText() { unmarkText() }
                    textStorage?.setAttributedString(compositionStart.text)
                    setSelectedRange(compositionStart.selection)
                    typingAttributes = compositionStart.typing
                    self.compositionStart = nil
                }
            } else {
                super.cancelOperation(sender)
            }
            return
        }
        onCommit?()
    }

    override func insertNewline(_ sender: Any?) {
        if hasMarkedText() {
            super.insertNewline(sender)
            return
        }
        onCommit?()
    }

    override func insertTab(_ sender: Any?) {
        onAdvance?(false)
    }

    override func insertBacktab(_ sender: Any?) {
        onAdvance?(true)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if !hasMarkedText(), let textStorage {
            compositionStart = (
                NSAttributedString(attributedString: textStorage), self.selectedRange(), typingAttributes
            )
        }
        handleNativeInput {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        }
    }

    override func unmarkText() {
        handleNativeInput {
            super.unmarkText()
            compositionStart = nil
        }
    }

    override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rect = super.firstRect(forCharacterRange: range, actualRange: actualRange)
        guard rect.height <= 0, let window else { return rect }
        let insertion = NSRect(origin: textContainerOrigin,
                               size: NSSize(width: 1, height: (font?.pointSize ?? 13) * 1.55))
        return window.convertToScreen(convert(insertion, to: nil))
    }
}
