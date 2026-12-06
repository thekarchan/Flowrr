import XCTest
@testable import FlowrrKit

final class InspectorTextDraftTests: XCTestCase {
    func testDocumentTitleIsUndoableAndLeavesCreationDateIntact() {
        var document = FlowDocument.starter
        let original = document.meta
        let stack = CommandStack()
        let title = SetDocumentTitle(title: "Checkout", in: document, name: "Rename Document")
        stack.execute(title, on: &document)
        XCTAssertEqual(document.meta?.title, "Checkout")
        XCTAssertEqual(document.meta?.createdAt, original?.createdAt)
        stack.undo(on: &document)
        XCTAssertEqual(document.meta, original)
        stack.redo(on: &document)
        XCTAssertEqual(document.meta?.title, "Checkout")
    }

    func testDocumentThemeIsUndoableAndLeavesGraphIntact() {
        var document = FlowDocument.starter
        let originalTheme = document.themeId
        let originalGraph = document.graph
        let stack = CommandStack()
        stack.execute(SetDocumentTheme(from: originalTheme, to: .paper, name: "Change Theme"), on: &document)
        XCTAssertEqual(document.themeId, .paper)
        XCTAssertEqual(document.graph, originalGraph)
        stack.undo(on: &document)
        XCTAssertEqual(document.themeId, originalTheme)
        XCTAssertEqual(document.graph, originalGraph)
        stack.redo(on: &document)
        XCTAssertEqual(document.themeId, .paper)
    }
    func testChangingSelectionDoesNotOverwriteCanvasTextWithAnUntouchedDraft() throws {
        var draft = InspectorTextDraft()
        let node = Node(id: "n1", type: .process, text: "", pos: .zero, size: Size2(w: 80, h: 40))
        draft.load(id: node.id, text: node.text)
        let document = FlowDocument(graph: Graph(nodes: [node]))
        let continuation = try XCTUnwrap(GraphEditing.continuing(
            from: node.id, committing: "Canvas text", sibling: false, in: document
        ))
        XCTAssertNil(draft.takeChange())
        XCTAssertEqual(continuation.graph.node(node.id)?.text, "Canvas text")
        draft.load(id: continuation.next.id, text: continuation.next.text)
        XCTAssertFalse(draft.hasChange)
    }

    func testAnExplicitInspectorEditIsCommittedOnceForItsOriginalSelection() throws {
        var draft = InspectorTextDraft()
        draft.load(id: "e1", text: "Before")
        draft.text = "After"
        let edit = try XCTUnwrap(draft.takeChange())
        XCTAssertEqual(edit.id, "e1")
        XCTAssertEqual(edit.text, "After")
        XCTAssertNil(draft.takeChange())
    }
}
