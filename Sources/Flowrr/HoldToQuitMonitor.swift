import AppKit
import FlowrrKit

/// 监听 ⌘Q 长按 2 秒后才触发退出，并提供原生悬浮进度提示 HUD。
@MainActor
final class HoldToQuitMonitor {
    private let tracker = HoldToQuitTracker(requiredDuration: 2.0)
    private let onQuit: () -> Void
    private var eventMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var timer: Timer?
    private var hud: HoldToQuitHUD?

    init(onQuit: @escaping () -> Void) {
        self.onQuit = onQuit
    }

    func install() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.cancelHold() }
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .keyDown:
            guard isCommandQ(event) else { return event }
            startOrContinueHold()
            return nil
        case .keyUp:
            if tracker.isHolding, isQKey(event) {
                cancelHold()
                return nil
            }
            return event
        case .flagsChanged:
            if tracker.isHolding, !event.modifierFlags.contains(.command) {
                cancelHold()
            }
            return event
        default:
            return event
        }
    }

    private func isCommandQ(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        guard flags == .command else { return false }
        return isQKey(event)
    }

    private func isQKey(_ event: NSEvent) -> Bool {
        event.keyCode == 12 || event.charactersIgnoringModifiers?.lowercased() == "q"
    }

    private func startOrContinueHold() {
        let now = ProcessInfo.processInfo.systemUptime
        let update = tracker.beginHold(at: now)
        switch update {
        case .holding(let progress):
            showHUD(progress: progress)
            if timer == nil {
                let tickTimer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.tick() }
                }
                RunLoop.main.add(tickTimer, forMode: .common)
                timer = tickTimer
            }
        case .triggered:
            triggerQuit()
        case .idle:
            break
        }
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        switch tracker.tick(at: now) {
        case .holding(let progress):
            hud?.setProgress(progress)
        case .triggered:
            triggerQuit()
        case .idle:
            cancelHold()
        }
    }

    private func triggerQuit() {
        stopTimer()
        hud?.hide(immediate: true)
        onQuit()
    }

    private func cancelHold() {
        stopTimer()
        tracker.cancel()
        hud?.hide(immediate: false)
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func showHUD(progress: Double) {
        if hud == nil {
            hud = HoldToQuitHUD()
        }
        hud?.show(title: L("holdToQuit.prompt"), progress: progress)
    }
}

@MainActor
private final class HoldToQuitHUD {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private let trackView = NSView()
    private let fillView = NSView()
    private var progress: Double = 0

    init() {
        let size = NSSize(width: 248, height: 64)
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]

        let visual = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        visual.material = .hudWindow
        visual.blendingMode = .behindWindow
        visual.state = .active
        visual.wantsLayer = true
        visual.layer?.cornerRadius = 14
        visual.layer?.masksToBounds = true
        visual.layer?.borderWidth = 0.5
        visual.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor

        label.font = .systemFont(ofSize: 13.5, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center
        label.frame = NSRect(x: 16, y: 30, width: size.width - 32, height: 20)
        visual.addSubview(label)

        trackView.wantsLayer = true
        trackView.frame = NSRect(x: 24, y: 16, width: size.width - 48, height: 4)
        trackView.layer?.cornerRadius = 2
        trackView.layer?.masksToBounds = true
        trackView.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor

        fillView.wantsLayer = true
        fillView.frame = NSRect(x: 0, y: 0, width: 0, height: 4)
        fillView.layer?.cornerRadius = 2
        fillView.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        trackView.addSubview(fillView)
        visual.addSubview(trackView)

        panel.contentView = visual
    }

    func show(title: String, progress: Double) {
        label.stringValue = title
        setProgress(progress)
        positionPanel()
        panel.alphaValue = 1
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    func setProgress(_ value: Double) {
        progress = min(max(value, 0), 1)
        let width = trackView.bounds.width * CGFloat(progress)
        fillView.frame = NSRect(x: 0, y: 0, width: width, height: trackView.bounds.height)
    }

    func hide(immediate: Bool) {
        guard panel.isVisible else { return }
        if immediate || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak panel] in
            Task { @MainActor in
                if let panel, panel.alphaValue <= 0.01 {
                    panel.orderOut(nil)
                }
            }
        })
    }

    private func positionPanel() {
        let anchor = NSApp.keyWindow?.frame
            ?? NSApp.mainWindow?.frame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let size = panel.frame.size
        let x = round(anchor.midX - size.width / 2)
        let y = round(anchor.maxY - size.height - min(120, anchor.height * 0.18))
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}
