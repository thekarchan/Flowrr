import AppKit
import FlowrrKit
import SwiftUI

/// 全屏预览（Presentation P0）：单页/多页、黑屏白屏、方向键翻页。
final class PresentationWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class PresentationController {
    static let shared = PresentationController()
    private var window: PresentationWindow?

    func present(document: FlowDocument) {
        close()
        guard let screen = NSScreen.main else { return }

        let window = PresentationWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        window.isOpaque = true
        window.backgroundColor = .black
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hasShadow = false

        let view = PresentationView(frame: screen.frame, document: document) { [weak self] in
            self?.close()
        }
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        self.window = window
        view.resetCursorTimer()
    }

    func close() {
        guard let current = window else { return }
        window = nil
        (current.contentView as? PresentationView)?.stopCursorTimer()
        current.orderOut(nil)
    }

    var isPresenting: Bool { window != nil }
}

final class PresentationView: NSView {
    private enum Blanking {
        case black, white
        var color: NSColor { self == .black ? .black : .white }
    }

    private let document: FlowDocument
    private let pages: [PresentationPage]
    private let onClose: () -> Void
    private let renderCache = Renderer.Cache()
    private var index = 0
    private var blanking: Blanking?
    private var showFlowAnimation = true
    private var currentPageDocument = FlowDocument()
    private var flowBranches: [String: FlowTrace.Branch] = [:]
    private var flowTimer: Timer?
    private var idleCursor: DispatchWorkItem?
    private var pointerTracking: NSTrackingArea?
    private var hud: NSHostingView<PresentationHUD>?
    private var hudShown = false

    init(frame frameRect: NSRect, document: FlowDocument, onClose: @escaping () -> Void) {
        self.document = document
        self.onClose = onClose
        pages = PresentationPage.pages(in: document)
        super.init(frame: frameRect)
        refreshCurrentPageFlow()
        let hud = NSHostingView(rootView: makeHUD())
        hud.translatesAutoresizingMaskIntoConstraints = false
        hud.isHidden = true
        hud.alphaValue = 0
        addSubview(hud)
        NSLayoutConstraint.activate([
            hud.centerXAnchor.constraint(equalTo: centerXAnchor),
            hud.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -28),
            hud.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            hud.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24)
        ])
        self.hud = hud
    }

    deinit {
        flowTimer?.invalidate()
        idleCursor?.cancel()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        updateFlowAnimation()
    }

    override func draw(_ dirtyRect: NSRect) {
        let background = blanking?.color ?? .black
        background.setFill()
        NSBezierPath(rect: bounds).fill()

        guard blanking == nil, let context = NSGraphicsContext.current, pages.indices.contains(index) else { return }
        let page = pages[index]
        let theme = Theme.resolve(.contrast, appearance: .dark)
        let transform = CanvasTransform.fit(content: page.bounds, in: bounds.size, padding: 32)

        context.saveGraphicsState()
        if page.frameID != nil {
            let documentRect = page.bounds
            context.cgContext.clip(to: CGRect(
                origin: transform.viewPoint(documentRect.origin),
                size: CGSize(width: documentRect.width * transform.zoom, height: documentRect.height * transform.zoom)
            ))
        }
        Renderer.draw(
            document: currentPageDocument,
            theme: theme,
            selection: [],
            transform: transform,
            in: bounds,
            fillBackground: false,
            cache: renderCache,
            flowBranches: showFlowAnimation ? flowBranches : [:],
            flowDistance: flowTimer == nil ? 0 : ProcessInfo.processInfo.systemUptime * 32
        )
        context.restoreGraphicsState()

    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 126, 116: // ← ↑ PageUp
            goToPage(index - 1)
        case 124, 125, 121, 49: // → ↓ PageDown Space
            goToPage(index + 1)
        case 115: // Home
            goToPage(0)
        case 119: // End
            goToPage(pages.count - 1)
        case 53: // Esc
            onClose()
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "b":
                blanking = blanking == .black ? nil : .black
                if blanking != nil { setHUDVisible(false, animated: false) }
                updateFlowAnimation()
                needsDisplay = true
            case "w":
                blanking = blanking == .white ? nil : .white
                if blanking != nil { setHUDVisible(false, animated: false) }
                updateFlowAnimation()
                needsDisplay = true
            case "f":
                showFlowAnimation.toggle()
                updateFlowAnimation()
                needsDisplay = true
            case "q":
                onClose()
            default:
                if let number = event.charactersIgnoringModifiers.flatMap(Int.init), number > 0 {
                    goToPage(number - 1)
                }
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        goToPage(index + (event.locationInWindow.x > bounds.midX ? 1 : -1))
        resetCursorTimer(showHUD: true)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerTracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        resetCursorTimer(showHUD: true)
    }

    func resetCursorTimer(showHUD: Bool = false) {
        idleCursor?.cancel()
        if showHUD, blanking == nil { setHUDVisible(true) }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.window?.isKeyWindow == true else { return }
            self.setHUDVisible(false)
            NSCursor.setHiddenUntilMouseMoves(true)
        }
        idleCursor = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func stopCursorTimer() {
        idleCursor?.cancel()
        idleCursor = nil
        flowTimer?.invalidate()
        flowTimer = nil
        setHUDVisible(false, animated: false)
        NSCursor.setHiddenUntilMouseMoves(false)
    }

    private func refreshCurrentPageFlow() {
        guard pages.indices.contains(index) else {
            currentPageDocument = FlowDocument()
            flowBranches = [:]
            return
        }
        currentPageDocument = pages[index].content(in: document)
        flowBranches = FlowTrace.allBranches(in: currentPageDocument.graph)
    }

    private func updateFlowAnimation() {
        guard window != nil, blanking == nil, showFlowAnimation, !flowBranches.isEmpty,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            flowTimer?.invalidate()
            flowTimer = nil
            return
        }
        guard flowTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.needsDisplay = true
        }
        flowTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func goToPage(_ page: Int) {
        index = min(max(0, page), pages.count - 1)
        blanking = nil
        refreshCurrentPageFlow()
        updateFlowAnimation()
        if hudShown { hud?.rootView = makeHUD() }
        needsDisplay = true
    }

    private func setHUDVisible(_ visible: Bool, animated: Bool = true) {
        guard let hud, hudShown != visible else { return }
        hudShown = visible
        if visible {
            hud.rootView = makeHUD()
            hud.isHidden = false
        }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            hud.alphaValue = visible ? 1 : 0
            hud.isHidden = !visible
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            hud.animator().alphaValue = visible ? 1 : 0
        }, completionHandler: { [weak self, weak hud] in
            if self?.hudShown == false { hud?.isHidden = true }
        })
    }

    private func makeHUD() -> PresentationHUD {
        PresentationHUD(
            title: pages[index].title,
            page: index + 1,
            count: pages.count,
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            increasedContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
            previous: { [weak self] in self?.stepFromHUD(-1) },
            next: { [weak self] in self?.stepFromHUD(1) },
            close: { [weak self] in self?.onClose() }
        )
    }

    private func stepFromHUD(_ offset: Int) {
        goToPage(index + offset)
        window?.makeFirstResponder(self)
        resetCursorTimer(showHUD: true)
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityLabel() -> String? {
        if let blanking { return blanking == .black ? L("黑屏") : L("白屏") }
        let page = pages[index]
        return page.title ?? L("presentation.page", index + 1, pages.count)
    }

    override func accessibilityValue() -> Any? {
        guard blanking == nil, let id = pages[index].frameID else { return nil }
        return document.presentation?.notes?[id]
    }
}

private struct PresentationHUD: View {
    let title: String?
    let page: Int
    let count: Int
    let reduceTransparency: Bool
    let increasedContrast: Bool
    let previous: () -> Void
    let next: () -> Void
    let close: () -> Void

    var body: some View {
        surface
            .preferredColorScheme(.dark)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L("全屏预览"))
    }

    @ViewBuilder private var surface: some View {
        let strokeOpacity = increasedContrast ? 0.55 : 0.22
        if reduceTransparency {
            controls
                .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(strokeOpacity), lineWidth: 1))
        } else if #available(macOS 26.0, *) {
            controls
                .glassEffect(.regular, in: .capsule)
                .overlay {
                    if increasedContrast {
                        Capsule().strokeBorder(Color.white.opacity(strokeOpacity), lineWidth: 1)
                    }
                }
        } else {
            controls
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(strokeOpacity), lineWidth: 1))
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button(L("上一页"), systemImage: "chevron.left", action: previous)
                .disabled(page <= 1)
            if let title, !title.isEmpty {
                Text(title).lineLimit(1)
                    .frame(maxWidth: 230)
            }
            Text("\(page) / \(count)")
                .monospacedDigit()
                .accessibilityLabel(L("presentation.page", page, count))
            Button(L("下一页"), systemImage: "chevron.right", action: next)
                .disabled(page >= count)
            Divider().frame(height: 16)
            Button(L("退出预览"), systemImage: "xmark", action: close)
                .keyboardShortcut(.cancelAction)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}
