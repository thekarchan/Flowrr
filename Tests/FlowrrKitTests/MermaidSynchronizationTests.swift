import XCTest
@testable import FlowrrKit

final class MermaidSynchronizationTests: XCTestCase {
    func testCodeEditPreservesNativeAttributesAndExistingIDs() throws {
        var original = FlowDocument.starter
        original.graph.nodes[0].pinned = true
        original.graph.nodes[0].meta = ["app.example.owner": .string("owner")]
        original.graph.nodes[0].shape = .foldedNote
        original.graph.nodes[0].text = "Initial"
        original.graph.edges[0].from.port = .s
        original.graph.edges[0].sourceLabel = "native endpoint"
        original.graph.edges[0].ornament = .message
        let old = MermaidCode(document: original).text
        let code = old.replacingOccurrences(of: "Initial", with: "Revised")
        let updated = try MermaidCode.applying(code, parsed: MermaidSource.parse(code), to: original)
        var expected = original.graph.nodes[0]
        expected.text = "Revised"
        XCTAssertEqual(updated.graph.nodes[0], expected)
        XCTAssertEqual(updated.graph.nodes.dropFirst(), original.graph.nodes.dropFirst())
        XCTAssertEqual(updated.graph.edges, original.graph.edges)
        XCTAssertEqual(MermaidCode(document: updated).text, code)
        var restored = updated
        let edit = MermaidEdit(name: "Edit", before: original, after: updated)
        edit.revert(in: &restored)
        XCTAssertEqual(restored.graph, original.graph)
        edit.apply(to: &restored)
        XCTAssertEqual(restored, updated)
    }

    func testCanvasChangePatchesSourceAndKeepsMarkdownAndAnnotations() throws {
        let empty = FlowDocument()
        let source = "# Document\n\n~~~mermaid\nflowchart LR\n    A[\"Initial\"]  --> |No| B\n    %% keep format\n~~~\n"
            .replacingOccurrences(of: "--> |", with: "-->|")
        let before = try MermaidCode.applying(source, parsed: MermaidSource.parse(source), to: empty)
        var after = before
        after.graph.nodes[0].text = "Changed"
        let revised = try XCTUnwrap(MermaidCode.updating(before, to: after))
        XCTAssertEqual(revised.text, source.replacingOccurrences(of: "Initial", with: "Changed"))
        XCTAssertEqual(revised.edgeIDs, MermaidCode(document: before).edgeIDs)

        var moved = before
        moved.graph.nodes[0].pos.x += 50
        XCTAssertNil(try MermaidCode.updating(before, to: moved))
    }

    func testParallelEdgesMatchExactLabelsBeforeFallingBackToEndpoints() throws {
        let empty = FlowDocument()
        let code = "flowchart TD\nA -->|One| B\nA -->|Two| B\n"
        var before = try MermaidCode.applying(code, parsed: MermaidSource.parse(code), to: empty)
        before.graph.edges[0].from.port = .w
        before.graph.edges[1].from.port = .e
        let revision = "flowchart TD\nA -->|Two| B\nA -->|Changed| B\n"
        let after = try MermaidCode.applying(revision, parsed: MermaidSource.parse(revision), to: before)
        XCTAssertEqual(after.graph.edges.map(\.id), before.graph.edges.map(\.id))
        XCTAssertEqual(after.graph.edges.map(\.label), ["Changed", "Two"])
        XCTAssertEqual(after.graph.edges.map(\.from.port), [.w, .e])
        XCTAssertEqual(MermaidCode(document: after).edgeIDs, before.graph.edges.map(\.id).reversed())
    }

    func testCanvasDeletionFromChainKeepsOtherNodesAndEdges() throws {
        let code = "flowchart TD\n  A --> B --> C --> D\n  %% retain\n"
        let before = try MermaidCode.applying(code, parsed: MermaidSource.parse(code), to: FlowDocument())
        var after = before
        after.graph = GraphOperations.deleting(selection: ["B"], in: before.graph)
        let source = try XCTUnwrap(MermaidCode.updating(before, to: after))
        let parsed = try MermaidSource.parse(source.text)
        XCTAssertEqual(Set(parsed.graph.nodes.map(\.id)), ["A", "C", "D"])
        XCTAssertEqual(parsed.graph.edges.map(\.id), after.graph.edges.map(\.id))
        XCTAssertTrue(source.text.contains("  %% retain"))
    }

    func testStrictPasteCandidateDetectionAndLocalCompletion() throws {
        XCTAssertTrue(MermaidSource.looksLikeMermaid("Intro\n~~~mermaid\nanything\n"))
        XCTAssertFalse(MermaidSource.looksLikeMermaid("graphs are useful"))
        let header = "flowchart "
        XCTAssertEqual(MermaidEditorTools.completions(header, at: header.utf16.count, nodes: [], explicit: false)
            .items.map(\.title), ["TD", "TB", "LR", "RL", "BT"])
        let code = "flowchart TD\n  subgraph test[\"Title\"]\n     A[\"a --> b\"]\n   end\n"
        XCTAssertEqual(MermaidEditorTools.folds(in: code).count, 1)
        let formatted = try MermaidEditorTools.formatted(code)
        XCTAssertEqual(try MermaidSource.parse(formatted).graph, try MermaidSource.parse(code).graph)
    }

    func testSelectedEdgeIncludesItsEndpointsAndExcludesParallelUnselectedEdge() throws {
        let code = "flowchart TD\nA one@--> B\nA two@--> B\n"
        let original = try MermaidSource.parse(code).document()
        let fragment = GraphOperations.selectedGraph(["one"], in: original.graph)
        XCTAssertEqual(fragment.nodes.map(\.id), ["A", "B"])
        XCTAssertEqual(fragment.edges.map(\.id), ["one"])
        let duplicate = try XCTUnwrap(GraphClipboard.duplicate(["one"], in: original))
        XCTAssertEqual(duplicate.graph.edges.count, 3)
        XCTAssertEqual(Set(duplicate.graph.edges.map(\.id)).count, 3)
        XCTAssertNil(GraphClipboard.duplicate([], in: original))
    }
}
