import AppKit
import SwiftUI

enum WorkspaceLayout: String, CaseIterable {
    case canvas, split, code, detachedCanvas, detachedCode

    var showsCanvas: Bool { self == .canvas || self == .split || self == .detachedCode }
    var showsCode: Bool { self == .code || self == .split || self == .detachedCanvas }
    var detached: Bool { self == .detachedCanvas || self == .detachedCode }

    var title: String {
        switch self {
        case .canvas: "Canvas Only"
        case .split: "Canvas and Code"
        case .code: "Code Only"
        case .detachedCanvas: "Separate Canvas Window"
        case .detachedCode: "Separate Code Window"
        }
    }
}

/// The detached window hosts a second surface of the same DocumentGroup binding.
struct DetachedEditor: NSViewRepresentable {
    let isPresented: Bool
    let title: String
    let frameName: String
    let undoManager: UndoManager?
    let content: () -> AnyView
    let merge: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ anchor: NSView, context: Context) {
        context.coordinator.merge = merge
        context.coordinator.undoManager = undoManager
        if isPresented {
            context.coordinator.present(title: title, frameName: frameName, content: content())
        } else {
            context.coordinator.close()
        }
    }

    static func dismantleNSView(_ anchor: NSView, coordinator: Coordinator) { coordinator.close() }

    final class Coordinator: NSObject, NSWindowDelegate {
        private var controller: NSWindowController?
        var merge: (() -> Void)?
        weak var undoManager: UndoManager?

        func present(title: String, frameName: String, content: AnyView) {
            if let window = controller?.window, let host = window.contentViewController as? NSHostingController<AnyView> {
                window.title = title
                host.rootView = content
                return
            }
            let host = NSHostingController(rootView: content)
            let window = EditorWindow(contentViewController: host)
            window.title = title
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 700, height: 540))
            window.minSize = NSSize(width: 420, height: 360)
            window.center()
            window.setFrameUsingName(frameName)
            window.setFrameAutosaveName(frameName)
            window.isReleasedWhenClosed = false
            window.delegate = self
            let controller = NSWindowController(window: window)
            self.controller = controller
            DispatchQueue.main.async { [weak window] in window?.makeKeyAndOrderFront(nil) }
        }

        func close() {
            controller?.window?.delegate = nil
            controller?.close()
            controller = nil
        }

        func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { undoManager }

        func windowWillClose(_ notification: Notification) {
            controller = nil
            let action = merge
            DispatchQueue.main.async { action?() }
        }
    }
}

private final class EditorWindow: NSWindow {
    // AppKit obtains undo actions from the current document's editor.
    override var canBecomeKey: Bool { true }
}
