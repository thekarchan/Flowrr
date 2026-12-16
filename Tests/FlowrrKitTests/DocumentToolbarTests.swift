import AppKit
import FlowrrKit
import XCTest

final class DocumentToolbarTests: XCTestCase {
    @MainActor
    func testLeadingShapeLibraryToggleAndInspectorRemainIndependent() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: true)
        let originalToolbar = NSToolbar(identifier: "original")
        window.toolbar = originalToolbar
        var action: DocumentToolbar.Action?
        let send: (DocumentToolbar.Action) -> Void = { action = $0 }
        let initial = DocumentToolbar.State(
            language: .english, documentTitle: "Example", theme: .mono, shapeLibraryVisible: true,
            hasImportReport: false, hasDiskChange: false
        )
        let coordinator = DocumentToolbar.Coordinator(state: initial, send: send)
        coordinator.attach(to: window)
        let toolbar = try XCTUnwrap(window.toolbar)
        let library = try XCTUnwrap(toolbar.items.first)
        XCTAssertEqual(library.itemIdentifier.rawValue, "Flowrr.ShapeLibrary")
        XCTAssertTrue(library.isNavigational, "侧边栏按钮应固定在工具栏最左侧导航区")
        XCTAssertEqual(library.label, FlowrrStrings.text("library.hide", language: .english))
        let identifiers = toolbar.items.map(\.itemIdentifier.rawValue)
        let title = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "Flowrr.DocumentTitle" })
        XCTAssertFalse(identifiers.contains("Flowrr.Inspector"))
        XCTAssertEqual(window.titleVisibility, .hidden)
        // 即使 SwiftUI 更新重新将 titleVisibility 设为 .visible，也应自动保持隐藏
        window.titleVisibility = .visible
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertEqual(toolbar.centeredItemIdentifiers.map(\.rawValue), ["Flowrr.DocumentTitle"])
        XCTAssertEqual(title.label, "Example")
        XCTAssertLessThan(try XCTUnwrap(identifiers.firstIndex(of: "Flowrr.ShapeLibrary")),
                          try XCTUnwrap(identifiers.firstIndex(of: "Flowrr.DocumentTitle")))
        XCTAssertLessThan(try XCTUnwrap(identifiers.firstIndex(of: "Flowrr.DocumentTitle")),
                          try XCTUnwrap(identifiers.firstIndex(of: "Flowrr.More")))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(library.action), to: library.target, from: library))
        guard case .toggleShapeLibrary = action else { return XCTFail("Shape library toggle was not sent") }
        let editTitle = try XCTUnwrap(title.menuFormRepresentation)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(editTitle.action), to: editTitle.target, from: editTitle))
        guard case .editFileTitle = action else { return XCTFail("Document title action was not sent") }

        let more = try XCTUnwrap(toolbar.items.compactMap { $0 as? NSMenuToolbarItem }.first)
        let export = try XCTUnwrap(more.menu.items.first { $0.submenu?.items.contains { $0.title == "PDF…" } == true })
        let svg = try XCTUnwrap(export.submenu?.items.first { $0.title == "SVG…" })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(svg.action), to: svg.target, from: svg))
        guard case .document(.export(.svg)) = action else { return XCTFail("SVG export was not sent") }

        let showGridItem = try XCTUnwrap(more.menu.items.first { $0.title == FlowrrStrings.text("显示网格", language: .english) })
        let showCoordinatesItem = try XCTUnwrap(more.menu.items.first { $0.title == FlowrrStrings.text("显示坐标", language: .english) })
        let snapItem = try XCTUnwrap(more.menu.items.first { $0.title == FlowrrStrings.text("吸附到网格", language: .english) })
        let guidesItem = try XCTUnwrap(more.menu.items.first { $0.title == FlowrrStrings.text("智能参考线", language: .english) })
        XCTAssertEqual(showGridItem.state, .on)
        XCTAssertEqual(showCoordinatesItem.state, .off)
        XCTAssertEqual(snapItem.state, .off)
        XCTAssertEqual(guidesItem.state, .on)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(showCoordinatesItem.action), to: showCoordinatesItem.target, from: showCoordinatesItem))
        guard case .document(.toggleCoordinates) = action else { return XCTFail("Show coordinates toggle was not sent") }
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(snapItem.action), to: snapItem.target, from: snapItem))
        guard case .document(.toggleSnapToGrid) = action else { return XCTFail("Snap to grid toggle was not sent") }
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(guidesItem.action), to: guidesItem.target, from: guidesItem))
        guard case .document(.toggleSmartGuides) = action else { return XCTFail("Smart guides toggle was not sent") }

        coordinator.update(.init(language: .english, documentTitle: "Example", theme: .mono,
                                 showGrid: false, showCoordinates: true, snapToGrid: true, smartGuides: false,
                                 shapeLibraryVisible: true,
                                 hasImportReport: false, hasDiskChange: false), send: send)
        let updatedGridItem = try XCTUnwrap(more.menu.items.first { $0.title == FlowrrStrings.text("显示网格", language: .english) })
        let updatedCoordinatesItem = try XCTUnwrap(more.menu.items.first { $0.title == FlowrrStrings.text("显示坐标", language: .english) })
        let updatedSnapItem = try XCTUnwrap(more.menu.items.first { $0.title == FlowrrStrings.text("吸附到网格", language: .english) })
        let updatedGuidesItem = try XCTUnwrap(more.menu.items.first { $0.title == FlowrrStrings.text("智能参考线", language: .english) })
        XCTAssertEqual(updatedGridItem.state, .off)
        XCTAssertEqual(updatedCoordinatesItem.state, .on)
        XCTAssertEqual(updatedSnapItem.state, .on)
        XCTAssertEqual(updatedGuidesItem.state, .off)

        coordinator.update(.init(language: .traditionalChinese, documentTitle: "範例", theme: .paper,
                                 shapeLibraryVisible: false,
                                 hasImportReport: true, hasDiskChange: true), send: send)
        XCTAssertTrue(window.toolbar === toolbar)
        XCTAssertEqual(toolbar.items.first { $0.itemIdentifier.rawValue == "Flowrr.DocumentTitle" }?.label, "範例")
        XCTAssertEqual(library.label, FlowrrStrings.text("library.show", language: .traditionalChinese))
        XCTAssertTrue(toolbar.items.contains { $0.itemIdentifier.rawValue == "Flowrr.DiskChange" })
        XCTAssertTrue(more.menu.items.contains { $0.title == FlowrrStrings.text("导入报告", language: .traditionalChinese) })

        coordinator.update(initial, send: send)
        XCTAssertNil(toolbar.selectedItemIdentifier)
        XCTAssertFalse(toolbar.items.contains { $0.itemIdentifier.rawValue == "Flowrr.DiskChange" })
        coordinator.attach(to: nil)
        XCTAssertTrue(window.toolbar === originalToolbar)
        XCTAssertEqual(window.titleVisibility, .visible)
    }
}
