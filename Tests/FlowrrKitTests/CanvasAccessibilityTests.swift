import AppKit
import XCTest

final class CanvasAccessibilityTests: XCTestCase {
    @MainActor
    func testVirtualButtonTracksParentAndSelection() {
        let window = NSWindow(contentRect: NSRect(x: 40, y: 60, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        let parent = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = parent
        var pan: CGFloat = 0
        var present = true
        var selected = false
        let element = NodeAccessibilityElement(
            parent: parent, frameInParent: { $0.offsetBy(dx: pan, dy: 0) }, selected: { selected },
            press: {
                guard present else { return false }
                selected = true
                return true
            }
        )
        element.documentBounds = NSRect(x: 30, y: 40, width: 70, height: 30)

        XCTAssertTrue(element.accessibilityParent() as? NSView === parent)
        XCTAssertEqual(element.accessibilityRole(), .button)
        XCTAssertFalse(element.isAccessibilitySelected())
        XCTAssertEqual(element.accessibilityFrame(), NSAccessibility.screenRect(fromView: parent, rect: element.documentBounds))

        pan = 20
        XCTAssertEqual(element.accessibilityFrame(),
                       NSAccessibility.screenRect(fromView: parent, rect: element.documentBounds.offsetBy(dx: 20, dy: 0)))
        XCTAssertTrue(element.accessibilityPerformPress())
        XCTAssertTrue(element.isAccessibilitySelected())
        present = false
        XCTAssertFalse(element.accessibilityPerformPress())
    }
}
