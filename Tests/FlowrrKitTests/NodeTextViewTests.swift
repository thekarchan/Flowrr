import AppKit
import FlowrrKit
import XCTest

final class NodeTextViewTests: XCTestCase {
    @MainActor
    func testNativeCaretCentersInEmptyNodeAtDifferentZoomsAndAfterTyping() throws {
        for zoom: CGFloat in [0.75, 1, 1.5, 2] {
            let (editor, window) = makeEditor(text: "", zoom: zoom, height: 37)
            let center = editor.frame.midY
            editor.verticalCenter = center
            editor.centerTextIfNeeded()
            XCTAssertEqual(try caret(in: editor, window: window, at: 0).midY, center, accuracy: 0.5)

            editor.insertText("字", replacementRange: NSRange(location: 0, length: 0))
            XCTAssertEqual(editor.string, "字")
            XCTAssertEqual(try caret(in: editor, window: window, at: 1).midY, center, accuracy: 0.5)

            editor.insertText("", replacementRange: NSRange(location: 0, length: 1))
            XCTAssertTrue(editor.string.isEmpty)
            XCTAssertEqual(try caret(in: editor, window: window, at: 0).midY, center, accuracy: 0.5)
        }
    }

    @MainActor
    func testMultipleLinesCenterAsABlockAndTopAlignedEditorKeepsInset() throws {
        let text = "标题\n第二行\n"
        let (editor, window) = makeEditor(text: text, zoom: 1, height: 92)
        let frame = editor.frame
        editor.centerTextIfNeeded()
        XCTAssertEqual(editor.frame, frame)

        editor.verticalCenter = frame.midY
        editor.centerTextIfNeeded()
        let first = try caret(in: editor, window: window, at: 0)
        let last = try caret(in: editor, window: window, at: text.utf16.count)
        XCTAssertFalse(first.intersects(last))
        XCTAssertEqual((first.midY + last.midY) / 2, frame.midY, accuracy: 0.5)
    }

    @MainActor
    private func caret(in editor: NodeTextView, window: NSWindow, at location: Int) throws -> CGRect {
        let parent = try XCTUnwrap(editor.superview)
        let screen = editor.firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: nil)
        XCTAssertGreaterThan(screen.height, 0)
        return parent.convert(window.convertFromScreen(screen), from: nil)
    }

    @MainActor
    private func makeEditor(text: String, zoom: CGFloat, height: CGFloat) -> (NodeTextView, NSWindow) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: true)
        let editor = NodeTextView(frame: CGRect(x: 10, y: 12, width: 80 * zoom, height: height * zoom))
        editor.isRichText = false
        editor.isVerticallyResizable = false
        editor.isHorizontallyResizable = false
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.heightTracksTextView = false
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainerInset = CGSize(width: TextMeasurer.insetX * zoom, height: TextMeasurer.insetY * zoom)
        editor.string = text
        let attributes = TextMeasurer.attributes(fontSize: TextMeasurer.fontSize * zoom)
        editor.textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: text.utf16.count))
        editor.typingAttributes = attributes
        window.contentView?.addSubview(editor)
        return (editor, window)
    }

    @MainActor
    func testCancellingMarkedTextRestoresTypingAlignment() throws {
        let editor = NodeTextView(frame: NSRect(x: 0, y: 0, width: 85, height: 120))
        editor.isRichText = false
        editor.textContainer?.lineFragmentPadding = 0
        editor.typingAttributes = TextMeasurer.attributes(alignment: .center)

        let draft = "新的繁體中文及 English 字串"
        editor.setMarkedText(draft, selectedRange: NSRange(location: draft.utf16.count, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        editor.cancelOperation(nil)

        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertEqual(editor.string, "")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 0))
        let paragraph = try XCTUnwrap(editor.typingAttributes[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertEqual(paragraph.alignment, .center)
    }

    @MainActor
    func testTextChangesResizeBeforeUpdatingAlignment() throws {
        let node = Node(id: "n1", type: .note, text: "", pos: Vec2(x: 0, y: 0), size: Size2(w: 80, h: 36))
        let editor = NodeTextView(frame: NSRect(x: 0, y: 0, width: 80, height: 36))
        editor.isRichText = false
        editor.isVerticallyResizable = false
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.heightTracksTextView = false
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainerInset = NSSize(width: TextMeasurer.insetX, height: TextMeasurer.insetY)
        editor.typingAttributes = TextMeasurer.attributes(alignment: .center)

        var observed: [String] = []
        editor.onTextChange = { text in
            observed.append(text)
            let size = TextMeasurer.measure(text: text, for: node)
            editor.frame = NSRect(x: 0, y: 0, width: size.w, height: size.h)
        }

        // 7 CJK chars exceed 80px but fit on a single line once auto-widened.
        editor.insertText("这时备注的内容", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(observed.last, "这时备注的内容")
        XCTAssertGreaterThan(editor.frame.width, 80)
        let singleLineParagraph = try XCTUnwrap(editor.typingAttributes[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertEqual(singleLineParagraph.alignment, .center)

        // Long text exceeding maxNodeWidth wraps and grows vertically, switching to leading alignment.
        let longText = "这是一段足够长到超过节点最大宽度限制并自动换行的备注文本内容"
        editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
        editor.insertText(longText, replacementRange: editor.selectedRange())
        XCTAssertEqual(observed.last, longText)
        XCTAssertEqual(editor.frame.width, TextMeasurer.maxNodeWidth)
        XCTAssertGreaterThan(editor.frame.height, 36)
        let wrappedParagraph = try XCTUnwrap(editor.typingAttributes[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertEqual(wrappedParagraph.alignment, .left)
    }

    @MainActor
    func testMarkedTextAndCancelNotifyOnTextChange() {
        let editor = NodeTextView(frame: NSRect(x: 0, y: 0, width: 80, height: 36))
        editor.isRichText = false
        editor.typingAttributes = TextMeasurer.attributes(alignment: .center)

        var observed: [String] = []
        editor.onTextChange = { observed.append($0) }

        let draft = "zheshibeizhu"
        editor.setMarkedText(draft, selectedRange: NSRange(location: draft.utf16.count, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(observed, [draft])

        editor.cancelOperation(nil)
        XCTAssertEqual(observed, [draft, ""])
    }

    @MainActor
    func testUnmarkingPublishesOneFinalLayoutUpdate() {
        let editor = NodeTextView(frame: NSRect(x: 0, y: 0, width: 80, height: 36))
        editor.isRichText = false
        editor.typingAttributes = TextMeasurer.attributes(alignment: .center)

        var observed: [String] = []
        editor.onTextChange = { observed.append($0) }
        let draft = "繁體中文"
        editor.setMarkedText(draft, selectedRange: NSRange(location: draft.utf16.count, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())

        editor.unmarkText()
        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertEqual(editor.string, draft)
        XCTAssertEqual(observed, [draft, draft])
    }

    @MainActor
    func testInlineEditorAppliesItalicOnlyToEnglishText() throws {
        let style = NodeTextStyle(size: 16, face: .italic)
        let editor = NodeTextView(frame: NSRect(x: 0, y: 0, width: 220, height: 60))
        editor.isRichText = false
        editor.nodeTextStyle = style
        editor.nodeTextScale = 1
        editor.typingAttributes = TextMeasurer.attributes(font: style.uprightFont(), alignment: .center)

        editor.insertText("提交 Order 订单", replacementRange: NSRange(location: 0, length: 0))
        let storage = try XCTUnwrap(editor.textStorage)
        let text = storage.string as NSString
        let cnFont = try XCTUnwrap(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let enFont = try XCTUnwrap(storage.attribute(.font, at: text.range(of: "Order").location, effectiveRange: nil) as? NSFont)
        let tailFont = try XCTUnwrap(storage.attribute(.font, at: text.range(of: "订单").location, effectiveRange: nil) as? NSFont)
        XCTAssertFalse(cnFont.fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertTrue(enFont.fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertFalse(tailFont.fontDescriptor.symbolicTraits.contains(.italic))

        // Replacing with pure Chinese + CJK punctuation keeps every glyph upright.
        editor.insertText("说明——备注123", replacementRange: NSRange(location: 0, length: storage.length))
        storage.enumerateAttribute(.font, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            let font = value as? NSFont
            XCTAssertFalse(font?.fontDescriptor.symbolicTraits.contains(.italic) ?? true)
        }
    }
}
