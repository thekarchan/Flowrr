import AppKit
import FlowrrKit
import SwiftUI

struct MermaidEditor: View {
    let workspace: CodeWorkspace
    let onChange: (String) -> Void
    let onSelect: (Set<String>) -> Void
    let onUndo: (Bool) -> Void
    let onDiscard: () -> Void
    let onCopy: (Bool) -> Bool
    let onMerge: (() -> Void)?
    @AppStorage("mermaidEditorFontSize") private var fontSize = 13.0
    @AppStorage("mermaidCompletionShortcut") private var shortcut = "control-space"

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(L("Mermaid")).font(.subheadline.weight(.medium))
                Spacer()
                Menu {
                    Button(L("Format Code")) { workspace.editor?.format() }
                    Button(L("Toggle Comment")) { workspace.editor?.toggleComment() }
                    Button(L("Fold or Unfold Subgraph")) { workspace.editor?.toggleFold() }
                    Divider()
                    Button(L("Increase Font Size")) { fontSize = min(28, fontSize + 1) }
                    Button(L("Decrease Font Size")) { fontSize = max(9, fontSize - 1) }
                    Button(L("Reset Font Size")) { fontSize = 13 }
                    Picker(L("Completion Shortcut"), selection: $shortcut) {
                        Text(L("Control–Space")).tag("control-space")
                        Text(L("Option–Escape")).tag("option-escape")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L("Code Editor Options"))
                if let onMerge {
                    Button(action: onMerge) { Image(systemName: "rectangle.split.2x1") }
                        .buttonStyle(.borderless)
                        .help(L("Merge Editors"))
                        .accessibilityLabel(L("Merge Editors"))
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            Divider()
            MermaidTextHost(workspace: workspace, fontSize: fontSize, shortcut: shortcut,
                            onChange: onChange, onSelect: onSelect, onUndo: onUndo, onCopy: onCopy)
            Divider()
            status
        }
        .background(Color(nsColor: .textBackgroundColor))
        .frame(minWidth: 270, minHeight: 260)
    }

    private var status: some View {
        HStack(spacing: 6) {
            if workspace.conflicted {
                Label(L("Canvas changed while editing"), systemImage: "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90")
                    .foregroundStyle(.orange)
                    .help(workspace.projectionError ?? L("Canvas changed while editing"))
                Spacer()
                Menu(L("Draft")) {
                    Button(L("Copy Draft"), action: workspace.exportDraft)
                    Button(L("Discard Draft"), role: .destructive, action: onDiscard)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            } else if let diagnostic = workspace.diagnostic {
                Button {
                    workspace.editor?.showRange(diagnostic.range)
                } label: {
                    Label(diagnostic.localizedDescription, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help(diagnostic.localizedDescription)
                if let insertion = diagnostic.insertion {
                    Spacer()
                    Button(L("Fix")) {
                        workspace.editor?.applyFix(insertion, at: diagnostic.insertionOffset ?? diagnostic.range.location)
                    }
                }
            } else if let error = workspace.projectionError {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            } else if workspace.parsing {
                Text(L("Checking code…")).foregroundStyle(.secondary)
            } else {
                Text(L("In sync")).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .frame(height: 28)
    }
}

private struct MermaidTextHost: NSViewRepresentable {
    let workspace: CodeWorkspace
    let fontSize: Double
    let shortcut: String
    let onChange: (String) -> Void
    let onSelect: (Set<String>) -> Void
    let onUndo: (Bool) -> Void
    let onCopy: (Bool) -> Bool

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        storage.addLayoutManager(layout)
        let container = NSTextContainer(containerSize: NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                              height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        let editor = MermaidTextView(frame: scroll.bounds, textContainer: container)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = true
        editor.autoresizingMask = [.width]
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.usesFindBar = true
        editor.isIncrementalSearchingEnabled = true
        editor.setAccessibilityLabel(L("Mermaid Code"))
        editor.textContainerInset = NSSize(width: 8, height: 8)
        editor.delegate = editor
        scroll.documentView = editor
        let ruler = MermaidRuler(scrollView: scroll, orientation: .verticalRuler)
        ruler.clientView = editor
        ruler.ruleThickness = 44
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? MermaidTextView else { return }
        workspace.editor = editor
        editor.workspace = workspace
        editor.onChange = onChange
        editor.onSelect = onSelect
        editor.onUndo = onUndo
        editor.onCopy = onCopy
        editor.shortcut = shortcut
        editor.setFont(size: fontSize)
        if !editor.hasMarkedText() {
            editor.synchronize(workspace.text, tokens: workspace.parsing ? nil : (workspace.diagnostic?.precedingTokens ?? workspace.parsed?.tokens),
                               highlighted: workspace.highlighted, diagnostic: workspace.diagnostic,
                               reveal: workspace.reveal)
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        (scroll.documentView as? MermaidTextView)?.dismissCompletion()
    }
}

final class MermaidTextView: NSTextView, NSTextViewDelegate {
    weak var workspace: CodeWorkspace?
    var onChange: ((String) -> Void)?
    var onSelect: ((Set<String>) -> Void)?
    var onUndo: ((Bool) -> Void)?
    var onCopy: ((Bool) -> Bool)?
    var shortcut = "control-space"
    private var latestTokens: [MermaidToken] = []
    private var latestHighlights: [NSRange] = []
    private var diagnostic: MermaidDiagnostic?
    private var lastReveal: NSRange?
    private var suppressChanges = false
    private var completion: MermaidEditorTools.CompletionList?
    private var candidate = 0
    private var completionPanel: NSPopover?
    private var placeholders: [NSRange] = []
    private var folded: (range: NSRange, original: String)?
    private var lineStarts: [Int] = [0]
    private var appliedFont: Double = 0
    private var markedBefore = false

    var selectionIDs: Set<String> { workspace?.ids(at: normalRange(selectedRange())) ?? [] }

    func setFont(size: Double) {
        guard appliedFont != size else { return }
        appliedFont = size
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        self.font = font
        typingAttributes[.font] = font
    }

    func synchronize(_ source: String, tokens: [MermaidToken]?, highlighted: [NSRange],
                     diagnostic: MermaidDiagnostic?, reveal: NSRange?) {
        if let folded, (string as NSString).replacingCharacters(in: folded.range, with: folded.original) == source { return }
        if string != source {
            folded = nil
            replaceFromModel(source)
        }
        if let tokens, tokens != latestTokens || highlighted != latestHighlights || diagnostic != self.diagnostic {
            let old = latestTokens
            let oldHighlights = latestHighlights
            latestTokens = tokens
            latestHighlights = highlighted
            self.diagnostic = diagnostic
            decorate(previous: old, previousHighlights: oldHighlights)
        } else if tokens == nil, diagnostic != self.diagnostic {
            self.diagnostic = diagnostic
            needsDisplay = true
        }
        if reveal != lastReveal, let reveal, window?.isKeyWindow != true || window?.firstResponder !== self {
            scrollRangeToVisible(reveal)
        }
        lastReveal = reveal
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        decorate(previous: [], previousHighlights: [])
    }

    private func replaceFromModel(_ source: String) {
        let before = string as NSString
        let after = source as NSString
        var start = 0
        while start < min(before.length, after.length), before.character(at: start) == after.character(at: start) { start += 1 }
        if start > 0, start < before.length { start = before.rangeOfComposedCharacterSequence(at: start).location }
        var oldEnd = before.length
        var newEnd = after.length
        while oldEnd > start, newEnd > start, before.character(at: oldEnd - 1) == after.character(at: newEnd - 1) {
            oldEnd -= 1
            newEnd -= 1
        }
        if oldEnd < before.length, newEnd < after.length {
            let oldTail = NSMaxRange(before.rangeOfComposedCharacterSequence(at: oldEnd)) - oldEnd
            let newTail = NSMaxRange(after.rangeOfComposedCharacterSequence(at: newEnd)) - newEnd
            oldEnd += min(oldTail, newTail)
            newEnd += min(oldTail, newTail)
        }
        let oldSelections = selectedRanges.map(\.rangeValue)
        let clip = enclosingScrollView?.contentView
        let scroll = clip?.bounds.origin
        let range = NSRange(location: start, length: oldEnd - start)
        suppressChanges = true
        textStorage?.replaceCharacters(in: range, with: after.substring(with: NSRange(location: start, length: newEnd - start)))
        func remap(_ offset: Int) -> Int {
            if offset <= start { return offset }
            if offset >= oldEnd { return offset + newEnd - oldEnd }
            return start + min(offset - start, newEnd - start)
        }
        selectedRanges = oldSelections.map { selection in
            let location = remap(selection.location)
            return NSValue(range: NSRange(location: location, length: remap(NSMaxRange(selection)) - location))
        }
        if let scroll { clip?.scroll(to: scroll) }
        suppressChanges = false
        indexLines()
        latestTokens = []
        latestHighlights = []
        dismissCompletion()
    }

    private func decorate(previous: [MermaidToken], previousHighlights: [NSRange]) {
        guard let layoutManager, let storage = textStorage else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let valid = NSRange(location: 0, length: storage.length)
        func rgb(_ light: UInt32, _ darkValue: UInt32) -> NSColor {
            let value = dark ? darkValue : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        func color(_ kind: MermaidToken.Kind) -> NSColor {
            switch kind {
            case .keyword: return rgb(0x874382, 0xD39ACB)
            case .direction: return rgb(0x594EA1, 0xAD9FE4)
            case .identifier: return rgb(0x2B6397, 0x93BDEA)
            case .label: return rgb(0x326C4F, 0x9ABE9D)
            case .connector: return rgb(0xA45223, 0xE1A37C)
            case .delimiter: return .secondaryLabelColor
            case .style: return rgb(0x26757B, 0x8CC7C8)
            case .attribute: return rgb(0x5D55A0, 0xBEB1ED)
            case .value: return rgb(0x98621C, 0xD2B77B)
            case .comment: return .secondaryLabelColor
            }
        }
        // Update only the token span that differs from the last parsed buffer.
        var prefix = 0
        while prefix < min(previous.count, latestTokens.count), previous[prefix] == latestTokens[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(previous.count, latestTokens.count) - prefix,
              previous[previous.count - suffix - 1] == latestTokens[latestTokens.count - suffix - 1] { suffix += 1 }
        for token in previous[prefix..<(previous.count - suffix)] {
            layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSIntersectionRange(token.range, valid))
        }
        for token in latestTokens[prefix..<(latestTokens.count - suffix)] where NSMaxRange(token.range) <= storage.length {
            layoutManager.addTemporaryAttribute(.foregroundColor, value: color(token.kind), forCharacterRange: token.range)
        }
        for range in previousHighlights {
            layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSIntersectionRange(range, valid))
        }
        for range in latestHighlights where NSMaxRange(range) <= storage.length {
            layoutManager.addTemporaryAttribute(.backgroundColor, value: NSColor.selectedContentBackgroundColor.withAlphaComponent(0.30),
                                                forCharacterRange: range)
        }
        needsDisplay = true
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard folded == nil, let manager = layoutManager, let container = textContainer else { return }
        if window?.firstResponder === self {
            let cursor = selectedRange().location
            if cursor < (string as NSString).length {
                let glyph = manager.glyphIndexForCharacter(at: cursor)
                var line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                line.origin.y += textContainerOrigin.y
                line.origin.x = rect.minX
                line.size.width = rect.width
                NSColor.labelColor.withAlphaComponent(0.045).setFill()
                line.intersection(rect).fill()
            }
            drawMatchingPair(manager: manager, container: container)
        }
        if let diagnostic, diagnostic.range.length > 0, NSMaxRange(diagnostic.range) <= (string as NSString).length {
            let glyphRange = manager.glyphRange(forCharacterRange: diagnostic.range, actualCharacterRange: nil)
            let box = manager.boundingRect(forGlyphRange: glyphRange, in: container)
                .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            let wave = NSBezierPath()
            wave.move(to: CGPoint(x: box.minX, y: box.maxY - 1))
            for x in stride(from: box.minX + 2, to: box.maxX, by: 2) {
                let up = Int((x - box.minX) / 2).isMultiple(of: 2)
                wave.line(to: CGPoint(x: x, y: box.maxY - (up ? 1 : 3)))
            }
            NSColor.systemRed.setStroke()
            wave.lineWidth = 1
            wave.stroke()
        }
    }

    private func drawMatchingPair(manager: NSLayoutManager, container: NSTextContainer) {
        let caret = selectedRange().location
        let delimiters = latestTokens.filter { $0.kind == .delimiter }
        guard let index = delimiters.firstIndex(where: {
            $0.range.location == caret || NSMaxRange($0.range) == caret || NSLocationInRange(caret, $0.range)
        }) else { return }
        let source = string as NSString
        let range = delimiters[index].range
        guard NSMaxRange(range) <= source.length else { return }
        let value = source.substring(with: range)
        let pairs = MermaidTextView.shapePairs
        guard let pair = pairs.first(where: { $0.0 == value || $0.1 == value }) else { return }
        let direction = value == pair.0 ? 1 : -1
        var depth = 0
        var current = index + direction
        while delimiters.indices.contains(current) {
            let target = delimiters[current].range
            guard NSMaxRange(target) <= source.length else { break }
            let symbol = source.substring(with: target)
            if symbol == value { depth += 1 }
            else if symbol == (direction == 1 ? pair.1 : pair.0) {
                if depth == 0 {
                    for range in [range, target] {
                        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                        let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
                            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
                        NSColor.systemYellow.withAlphaComponent(0.24).setFill()
                        box.fill()
                    }
                    break
                }
                depth -= 1
            }
            current += direction
        }
    }

    private static let shapePairs = [("[", "]"), ("(", ")"), ("{", "}"), ("[[", "]]"),
                                     ("([", "])"), ("((", "))"), ("[(", ")]"), ("{{", "}}"), ("[/", "/]")]

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                  replacementString: String?) -> Bool {
        if folded != nil {
            unfold()
            return false
        }
        if !placeholders.isEmpty, let replacementString {
            let delta = replacementString.utf16.count - affectedCharRange.length
            placeholders = placeholders.compactMap { stop in
                if NSIntersectionRange(stop, affectedCharRange).length > 0 { return nil }
                if stop.location >= NSMaxRange(affectedCharRange) {
                    return NSRange(location: stop.location + delta, length: stop.length)
                }
                return stop
            }
        }
        return true
    }

    func textDidChange(_ notification: Notification) {
        guard !suppressChanges else { return }
        indexLines()
        if hasMarkedText() {
            markedBefore = true
            workspace?.pauseForComposition()
            dismissCompletion()
            return
        }
        commitUserText()
    }

    override func unmarkText() {
        super.unmarkText()
        if markedBefore, !hasMarkedText() { commitUserText() }
    }

    private func commitUserText() {
        markedBefore = false
        let text = folded.map { (string as NSString).replacingCharacters(in: $0.range, with: $0.original) } ?? string
        onChange?(text)
        if completion != nil { showCompletion(explicit: false) }
        needsDisplay = true
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !suppressChanges, !hasMarkedText() else { return }
        if window?.isKeyWindow == true, window?.firstResponder === self {
            let range = normalRange(selectedRange())
            var matched = workspace?.ids(at: range) ?? []
            if matched.count > 1, range.length == 0 {
                let token = latestTokens.first { $0.kind == .identifier && NSLocationInRange(range.location, $0.range) }
                if let token { matched = workspace?.ids(at: token.range) ?? matched }
            }
            onSelect?(matched)
        }
        needsDisplay = true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !hasMarkedText() {
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "z", modifiers == .command || modifiers == [.command, .shift] {
                onUndo?(modifiers.contains(.shift))
                return true
            }
            if key == "c", modifiers == [.command, .shift] || modifiers == [.command, .option] {
                return onCopy?(modifiers.contains(.shift)) ?? false
            }
            if key == "/", modifiers == .command {
                toggleComment()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard !hasMarkedText() else { super.keyDown(with: event); return }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if (shortcut == "control-space" && event.keyCode == 49 && modifiers == .control)
            || (shortcut == "option-escape" && event.keyCode == 53 && modifiers == .option) {
            showCompletion(explicit: true)
            return
        }
        if let completion {
            switch event.keyCode {
            case 125: candidate = (candidate + 1) % completion.items.count; presentCompletion(); return
            case 126: candidate = (candidate + completion.items.count - 1) % completion.items.count; presentCompletion(); return
            case 48: accept(candidate); return
            case 53: dismissCompletion(); return
            default: break
            }
        }
        if event.keyCode == 48, !placeholders.isEmpty {
            setSelectedRange(placeholders.removeFirst())
            return
        }
        if folded != nil, event.characters != nil { unfold() }
        super.keyDown(with: event)
        if completion == nil, let chars = event.characters, modifiers.isDisjoint(with: [.command, .control, .option]),
           chars.last.map({ $0.isLetter || $0.isNumber || $0 == " " }) == true {
            showCompletion(explicit: false)
        }
    }

    override func insertNewline(_ sender: Any?) {
        guard !hasMarkedText() else { super.insertNewline(sender); return }
        unfold()
        let indent = MermaidEditorTools.indentation(in: string, at: selectedRange().location)
        replace(selectedRange(), with: "\n" + indent)
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        guard !hasMarkedText(), let character = insertString as? String, character.count == 1,
              replacementRange.location == NSNotFound else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        unfold()
        let range = selectedRange()
        let source = string as NSString
        if range.length == 0, range.location < source.length, ")]}\"'".contains(character),
           source.substring(with: NSRange(location: range.location, length: 1)) == character {
            setSelectedRange(NSRange(location: range.location + 1, length: 0))
            return
        }
        if let close = ["[": "]", "(": ")", "{": "}", "\"": "\"", "'": "'"][character] {
            let selected = source.substring(with: range)
            replace(range, with: character + selected + close,
                    selection: NSRange(location: range.location + 1, length: range.length))
        } else {
            super.insertText(insertString, replacementRange: replacementRange)
        }
    }

    override func paste(_ sender: Any?) {
        unfold()
        if let graph = GraphPasteboard.nativeGraph(), !hasMarkedText() {
            let text = MermaidExporter.mermaid(document: FlowDocument(graph: graph))
            let insertion = (string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedRange().length == string.utf16.count)
                ? text : "\n" + text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().joined(separator: "\n")
            replace(selectedRange(), with: insertion)
        } else {
            super.paste(sender)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        if !(workspace?.ids(at: normalRange(selectedRange())).isEmpty ?? true) {
            menu.addItem(.separator())
            let image = NSMenuItem(title: L("Copy as Image"), action: #selector(copyImage), keyEquivalent: "C")
            image.keyEquivalentModifierMask = [.command, .shift]
            image.target = self
            menu.addItem(image)
            let code = NSMenuItem(title: L("Copy as Mermaid"), action: #selector(copyCode), keyEquivalent: "c")
            code.keyEquivalentModifierMask = [.command, .option]
            code.target = self
            menu.addItem(code)
        }
        return menu
    }

    @objc private func copyImage() { _ = onCopy?(true) }
    @objc private func copyCode() { _ = onCopy?(false) }

    func format() {
        unfold()
        if let formatted = try? MermaidEditorTools.formatted(string), formatted != string {
            let caret = min(selectedRange().location, formatted.utf16.count)
            replace(NSRange(location: 0, length: string.utf16.count), with: formatted,
                    selection: NSRange(location: caret, length: 0))
        }
    }

    func toggleComment() {
        unfold()
        let source = string as NSString
        let range = source.lineRange(for: selectedRange())
        let text = source.substring(with: range)
        let lines = text.components(separatedBy: "\n")
        let remove = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix("%%") }
        let replacement = lines.map { line -> String in
            let indent = line.prefix { $0 == " " || $0 == "\t" }
            let body = line.dropFirst(indent.count)
            guard !body.isEmpty else { return line }
            if remove {
                let tail = body.dropFirst(2)
                return String(indent) + (tail.hasPrefix(" ") ? String(tail.dropFirst()) : String(tail))
            }
            return String(indent) + "%% " + body
        }.joined(separator: "\n")
        replace(range, with: replacement, selection: NSRange(location: range.location, length: replacement.utf16.count))
    }

    func toggleFold() {
        if folded != nil { unfold(); return }
        let cursor = selectedRange().location
        let source = string as NSString
        guard let section = MermaidEditorTools.folds(in: string).filter({
            NSLocationInRange(cursor, $0) || cursor == NSMaxRange($0)
        }).min(by: { $0.length < $1.length }) else { return }
        let header = source.lineRange(for: NSRange(location: section.location, length: 0))
        let hidden = NSRange(location: NSMaxRange(header), length: max(0, NSMaxRange(section) - NSMaxRange(header)))
        guard hidden.length > 0 else { return }
        folded = (NSRange(location: hidden.location, length: 1), source.substring(with: hidden))
        suppressChanges = true
        textStorage?.replaceCharacters(in: hidden, with: "…")
        setSelectedRange(NSRange(location: hidden.location, length: 1))
        suppressChanges = false
        indexLines()
    }

    private func unfold() {
        guard let folded else { return }
        self.folded = nil
        suppressChanges = true
        let range = selectedRange()
        let selection = NSIntersectionRange(range, folded.range).length > 0
            ? NSRange(location: folded.range.location, length: 0) : normalRange(range, fold: folded)
        textStorage?.replaceCharacters(in: folded.range, with: folded.original)
        setSelectedRange(selection)
        suppressChanges = false
        indexLines()
    }

    private func normalRange(_ range: NSRange, fold: (range: NSRange, original: String)? = nil) -> NSRange {
        guard let fold = fold ?? folded else { return range }
        let delta = fold.original.utf16.count - fold.range.length
        let start = range.location >= NSMaxRange(fold.range) ? range.location + delta : range.location
        let end = NSMaxRange(range) >= NSMaxRange(fold.range) ? NSMaxRange(range) + delta : NSMaxRange(range)
        return NSRange(location: start, length: end - start)
    }

    func showRange(_ range: NSRange) {
        unfold()
        window?.makeFirstResponder(self)
        let length = string.utf16.count
        let start = min(range.location, length)
        let clamped = NSRange(location: start, length: min(range.length, length - start))
        setSelectedRange(clamped)
        scrollRangeToVisible(clamped)
    }

    func applyFix(_ text: String, at offset: Int) {
        unfold()
        replace(NSRange(location: min(offset, string.utf16.count), length: 0), with: text)
    }

    private func replace(_ range: NSRange, with text: String, selection: NSRange? = nil) {
        guard shouldChangeText(in: range, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: range, with: text)
        setSelectedRange(selection ?? NSRange(location: range.location + text.utf16.count, length: 0))
        didChangeText()
    }

    private func showCompletion(explicit: Bool) {
        guard !hasMarkedText(), folded == nil, selectedRange().length == 0,
              let list = workspace?.completions(at: selectedRange().location, explicit: explicit),
              !list.items.isEmpty else {
            dismissCompletion()
            return
        }
        completion = list
        candidate = 0
        presentCompletion()
    }

    private func presentCompletion() {
        guard let completion, let window, window.isKeyWindow, let container = textContainer,
              let manager = layoutManager else { dismissCompletion(); return }
        let caret = selectedRange()
        let glyphs = manager.glyphRange(forCharacterRange: caret, actualCharacterRange: nil)
        var rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
        if rect.isEmpty {
            rect = glyphs.location >= manager.numberOfGlyphs
                ? manager.extraLineFragmentUsedRect
                : manager.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        }
        let firstRect = firstRect(forCharacterRange: caret, actualRange: nil)
        if !firstRect.isEmpty { rect = convert(window.convertFromScreen(firstRect), from: nil) }
        else { rect = rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y) }
        guard visibleRect.intersects(rect.insetBy(dx: -4, dy: -4)) else { dismissCompletion(); return }
        let items = completion.items
        let content = CompletionRows(items: items, selected: candidate, accept: { [weak self] in self?.accept($0) })
        if let completionPanel, let host = completionPanel.contentViewController as? NSHostingController<CompletionRows> {
            host.rootView = content
            completionPanel.positioningRect = rect
        } else {
            let popover = NSPopover()
            popover.behavior = .applicationDefined
            popover.animates = false
            popover.contentViewController = NSHostingController(rootView: content)
            popover.show(relativeTo: rect, of: self, preferredEdge: .maxY)
            completionPanel = popover
        }
    }

    private func accept(_ index: Int) {
        guard !hasMarkedText(), let completion, completion.items.indices.contains(index) else { return }
        let item = completion.items[index]
        let range = completion.range
        let stops = item.placeholders.map { NSRange(location: range.location + $0.location, length: $0.length) }
        dismissCompletion()
        replace(range, with: item.text, selection: stops.first)
        placeholders = Array(stops.dropFirst())
    }

    func dismissCompletion() {
        completion = nil
        completionPanel?.close()
        completionPanel = nil
    }

    override func resignFirstResponder() -> Bool {
        dismissCompletion()
        return super.resignFirstResponder()
    }

    private func indexLines() {
        let source = string as NSString
        lineStarts = [0]
        var offset = 0
        while offset < source.length {
            source.getLineStart(nil, end: &offset, contentsEnd: nil, for: NSRange(location: offset, length: 0))
            if offset < source.length || string.last?.isNewline == true { lineStarts.append(offset) }
        }
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
    }

    fileprivate func drawNumbers(in ruler: NSRulerView, rect: CGRect) {
        guard let manager = layoutManager, let container = textContainer else { return }
        let visible = ruler.convert(rect, to: self).offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
        let glyphs = manager.glyphRange(forBoundingRect: visible, in: container)
        let glyphCount = manager.numberOfGlyphs
        let first = glyphCount == 0 ? 0 : manager.characterIndexForGlyph(at: min(glyphs.location, glyphCount - 1))
        var lower = 0
        var upper = lineStarts.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if lineStarts[middle] <= first { lower = middle + 1 } else { upper = middle }
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: max(9, appliedFont - 1), weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        for index in max(0, lower - 1)..<lineStarts.count {
            let location = lineStarts[index]
            let line: CGRect
            if location == string.utf16.count {
                line = manager.extraLineFragmentRect
            } else {
                let glyph = manager.glyphIndexForCharacter(at: location)
                line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            }
            if line.minY > visible.maxY { break }
            guard line.maxY >= visible.minY else { continue }
            let point = convert(CGPoint(x: 0, y: line.minY + textContainerOrigin.y), to: ruler)
            let number = "\(index + 1)" as NSString
            number.draw(at: CGPoint(x: ruler.bounds.maxX - number.size(withAttributes: attributes).width - 9, y: point.y + 1),
                        withAttributes: attributes)
        }
    }
}

private final class MermaidRuler: NSRulerView {
    override var isFlipped: Bool { true }
    override func drawHashMarksAndLabels(in rect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        rect.fill()
        (clientView as? MermaidTextView)?.drawNumbers(in: self, rect: rect)
    }
}

private struct CompletionRows: View {
    let items: [MermaidEditorTools.Completion]
    let selected: Int
    let accept: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(items.indices, id: \.self) { index in
                        Button { accept(index) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: items[index].symbol ?? "chevron.left.forwardslash.chevron.right")
                                    .frame(width: 18)
                                Text(items[index].title).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 7)
                            .frame(height: 23)
                            .background(index == selected ? Color.accentColor.opacity(0.22) : .clear,
                                        in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(index)
                    }
                }
                .padding(4)
            }
            .onChange(of: selected, initial: true) { _, index in proxy.scrollTo(index) }
        }
        .font(.system(size: 12))
        .frame(width: 240, height: CGFloat(min(7, items.count)) * 24 + 8)
    }
}
