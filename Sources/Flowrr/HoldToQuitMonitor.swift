import AppKit
import FlowrrKit

/// 监听 ⌘Q 长按 2 秒后才触发退出，并在长按期间持续显示简洁悬浮 Toast 提示。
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
        switch tracker.beginHold(at: now) {
        case .holding(let progress):
            showHUD()
            if timer == nil {
                let remaining = max(0.02, tracker.requiredDuration * (1 - progress))
                scheduleQuitCheck(after: remaining)
            }
        case .triggered:
            triggerQuit()
        case .idle:
            break
        }
    }

    private func scheduleQuitCheck(after delay: TimeInterval) {
        stopTimer()
        let checkTimer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.checkHoldCompletion() }
        }
        RunLoop.main.add(checkTimer, forMode: .common)
        timer = checkTimer
    }

    private func checkHoldCompletion() {
        timer = nil
        let now = ProcessInfo.processInfo.systemUptime
        switch tracker.tick(at: now) {
        case .holding(let progress):
            let remaining = max(0.02, tracker.requiredDuration * (1 - progress))
            scheduleQuitCheck(after: remaining)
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

    private func showHUD() {
        if hud == nil {
            hud = HoldToQuitHUD()
        }
        hud?.show(title: L("holdToQuit.prompt"))
    }
}

@MainActor
private final class HoldToQuitHUD {
    private let panel: NSPanel
    private let container = NSView()
    private let label = NSTextField(labelWithString: "")

    init() {
        let initialSize = NSSize(width: 260, height: 58)
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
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

        container.frame = NSRect(origin: .zero, size: initialSize)
        container.wantsLayer = true
        container.layer?.cornerRadius = 12
        container.layer?.masksToBounds = true
        container.layer?.backgroundColor = NSColor(white: 0.17, alpha: 0.90).cgColor

        label.font = .systemFont(ofSize: 18, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byClipping
        container.addSubview(label)

        panel.contentView = container
    }

    func show(title: String) {
        label.stringValue = title
        label.sizeToFit()
        let textSize = label.frame.size
        let width = max(240, ceil(textSize.width) + 64)
        let height: CGFloat = 58
        let panelSize = NSSize(width: width, height: height)
        panel.setContentSize(panelSize)
        container.frame = NSRect(origin: .zero, size: panelSize)
        label.frame = NSRect(
            x: round((width - textSize.width) / 2),
            y: round((height - textSize.height) / 2),
            width: ceil(textSize.width),
            height: ceil(textSize.height)
        )
        positionPanel()
        panel.alphaValue = 1
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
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
