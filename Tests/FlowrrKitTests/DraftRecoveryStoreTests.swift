import XCTest
@testable import FlowrrKit

final class DraftRecoveryStoreTests: XCTestCase {
    func testDraftSurvivesStoreReopenAndAnOlderWriteDoesNotReplaceIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DraftRecoveryStore(root: root)
        let session = UUID()
        let date = Date()
        let original = FlowDocument.starter
        var edited = original
        edited.graph.nodes[0].text = "恢复内容"
        let view = ViewState(zoom: 1.5, pan: Vec2(x: 55, y: -15))
        try store.record(FlowdocPackage.makeFileWrapper(edited, view: view),
                         session: session, title: "最新", original: nil, capturedAt: date)
        try store.record(FlowdocPackage.makeFileWrapper(original, view: .default),
                         session: session, title: "较早", original: nil, capturedAt: date.addingTimeInterval(-1))

        let reopened = DraftRecoveryStore(root: root)
        let draft = try XCTUnwrap(reopened.availableDrafts().first)
        XCTAssertEqual(draft.title, "最新")
        let (document, restoredView) = try FlowdocPackage.read(from: draft.packageURL)
        XCTAssertEqual(document, edited)
        XCTAssertEqual(restoredView, view)
    }

    func testSavedDraftDoesNotAppearInRecoveryList() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DraftRecoveryStore(root: folder.appendingPathComponent("Journal"))
        let originalURL = folder.appendingPathComponent("Original.flowdoc")
        let session = UUID()
        let original = FlowDocument.starter
        var edited = original
        edited.graph.nodes[0].text = "后来保存"
        try FlowdocPackage.write(original, view: .default, to: originalURL)
        let package = try FlowdocPackage.makeFileWrapper(edited, view: .default)
        try store.record(package, session: session, title: "草稿", original: originalURL)
        XCTAssertEqual(try store.availableDrafts().count, 1)

        try FlowdocPackage.write(edited, view: .default, to: originalURL)
        XCTAssertTrue(try store.availableDrafts().isEmpty)
        try store.record(package, session: session, title: "草稿", original: originalURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.root.appendingPathComponent(session.uuidString).path))
    }
}
