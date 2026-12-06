import AppKit

class CanvasAccessibilityElement: NSAccessibilityElement {
    var documentBounds: CGRect = .zero
    private let frameInParent: (CGRect) -> CGRect
    private let selected: () -> Bool

    init(parent: NSView, role: NSAccessibility.Role, frameInParent: @escaping (CGRect) -> CGRect,
         selected: @escaping () -> Bool) {
        self.frameInParent = frameInParent
        self.selected = selected
        super.init()
        setAccessibilityElement(true)
        setAccessibilityParent(parent)
        setAccessibilityRole(role)
    }

    override func accessibilityFrameInParentSpace() -> NSRect { frameInParent(documentBounds) }
    override func isAccessibilitySelected() -> Bool { selected() }
}

/// A virtual button for the node drawn by the canvas.
final class NodeAccessibilityElement: CanvasAccessibilityElement {
    private let press: () -> Bool

    init(parent: NSView, frameInParent: @escaping (CGRect) -> CGRect, selected: @escaping () -> Bool,
         press: @escaping () -> Bool) {
        self.press = press
        super.init(parent: parent, role: .button, frameInParent: frameInParent, selected: selected)
    }

    override func accessibilityPerformPress() -> Bool {
        press()
    }
}
