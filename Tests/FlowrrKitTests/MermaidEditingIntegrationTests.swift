import AppKit
import XCTest
@testable import FlowrrKit

final class MermaidEditingIntegrationTests: XCTestCase {
    func testRebasePreservesBothEditorsAndReportsOverlappingEdits() throws {
        let source = "flowchart TD\n  A[\"Draft target\"]\n  B[\"Canvas target\"]\n  %% comment\n"
        let original = try MermaidCode.applying(source, parsed: MermaidSource.parse(source), to: FlowDocument())
        let edited = source.replacingOccurrences(of: "Draft target", with: "Draft updated")
        var live = original
        live.graph.nodes[1].text = "Canvas updated"
        let code = try XCTUnwrap(MermaidCode.updating(original, to: live))
        code.install(in: &live)
        let merged = try MermaidCode.rebasing(edited, parsed: MermaidSource.parse(edited), from: original, onto: live)
        XCTAssertEqual(merged.graph.nodes.map(\.text), ["Draft updated", "Canvas updated"])
        XCTAssertEqual(MermaidCode(document: merged).text, edited.replacingOccurrences(of: "Canvas target", with: "Canvas updated"))
        live.graph.nodes[0].text = "Conflicting edit"
        XCTAssertThrowsError(try MermaidCode.rebasing(edited, parsed: MermaidSource.parse(edited), from: original, onto: live)) { error in
            XCTAssertEqual((error as? AutomationError)?.code, "edit_conflict")
        }
    }

    func testGroupingChangesKeepUnrelatedStatementsAndComments() throws {
        let text = """
        ~~~mermaid
        flowchart TD
          A["One"] --> B["Two"]
          %% keep here
            C  [unchanged]
        ~~~

        Prose.
        """
        let original = try MermaidCode.applying(text, parsed: MermaidSource.parse(text), to: FlowDocument())
        let grouped = try XCTUnwrap(GraphGrouping.grouping(["A", "B"], as: .group, in: original))
        var updated = original
        updated.graph = grouped.graph
        let code = try XCTUnwrap(MermaidCode.updating(original, to: updated))
        let parsed = try MermaidSource.parse(code.text)
        XCTAssertEqual(parsed.graph.groups.first?.children, ["A", "B"])
        XCTAssertEqual(parsed.graph.edges.first?.id, original.graph.edges.first?.id)
        XCTAssertTrue(code.text.contains("  %% keep here\n    C  [unchanged]"))
        XCTAssertTrue(code.text.hasSuffix("~~~\n\nProse."))
        code.install(in: &updated)
        var ungrouped = updated
        ungrouped.graph = GraphGrouping.ungrouping([grouped.id], in: updated.graph)
        let flattened = try XCTUnwrap(MermaidCode.updating(updated, to: ungrouped))
        XCTAssertTrue(try MermaidSource.parse(flattened.text).graph.groups.isEmpty)
        XCTAssertTrue(flattened.text.contains("  %% keep here\n    C  [unchanged]"))
    }

    func testStyleClassesRenderAndPreserveNativeStyle() throws {
        let text = """
        flowchart LR
          A["Start"]:::primary x@--> B[Done]
          classDef primary fill:#358ac3,stroke:blue,color:white,stroke-width:2px
          class B primary
          linkStyle 0 stroke:#ff0000,stroke-width:3px
        """
        let parsed = try MermaidSource.parse(text)
        let document = parsed.document()
        let svg = SVGExporter.svg(document: document)
        XCTAssertTrue(svg.contains("#358AC3") || svg.contains("#358ac3"))
        XCTAssertTrue(svg.contains("stroke-width=\"3\""))
        XCTAssertEqual(MermaidAppearance(style: document.graph.nodes[1].style).fields["color"], "white")
        let code = MermaidExporter.mermaid(document: document)
        XCTAssertEqual(try MermaidSource.parse(code).graph.edges.first?.style, document.graph.edges.first?.style)
        XCTAssertThrowsError(try MermaidSource.parse(text.replacingOccurrences(of: "color:white", with: "opacity:0.8")))
        XCTAssertThrowsError(try MermaidSource.parse(text.replacingOccurrences(of: "class B", with: "class Missing")))
    }

    func testIncrementalLabelParseReturnsFullParserRanges() throws {
        let source = "Before\n~~~mermaid\nflowchart RL\nsubgraph group[\"Title\"]\n  Alpha[\"中文\"] edge@-.->|Yes| Beta[\"Finish\"]\nend\n~~~"
        let old = try MermaidSource.parse(source)
        let revised = source.replacingOccurrences(of: "中文", with: " New 👩🏽‍💻 [title] <-- ")
        let fast = try old.revising(source, to: revised)
        let full = try MermaidSource.parse(revised)
        XCTAssertEqual(fast.graph, full.graph)
        XCTAssertEqual(fast.tokens, full.tokens)
        XCTAssertEqual(fast.references.map(\.range), full.references.map(\.range))
        XCTAssertEqual(fast.body, full.body)
        XCTAssertEqual(fast.groupEnds, full.groupEnds)
        let laidOut = full.document()
        XCTAssertGreaterThan(laidOut.graph.nodes[0].pos.x, laidOut.graph.nodes[1].pos.x)
        XCTAssertThrowsError(try old.revising(source, to: source.replacingOccurrences(of: "\"中文\"", with: "\"中文")))
    }

    @MainActor
    func testNativeEditorPairingAndFoldDoNotRewriteModel() throws {
        _ = NSApplication.shared
        let editor = MermaidTextView()
        editor.isRichText = false
        editor.delegate = editor
        editor.setFont(size: 13)
        let text = "flowchart TD\nsubgraph Section\n  A[\"Start\"]\nend\n"
        let parsed = try MermaidSource.parse(text)
        var emitted: [String] = []
        editor.onChange = { emitted.append($0) }
        editor.synchronize(text, tokens: parsed.tokens, highlighted: [], diagnostic: nil, reveal: nil)
        editor.setSelectedRange(NSRange(location: 21, length: 0))
        editor.toggleFold()
        XCTAssertTrue(editor.string.contains("…"))
        XCTAssertFalse(editor.string.contains("Start"))
        XCTAssertTrue(emitted.isEmpty)
        editor.toggleFold()
        XCTAssertEqual(editor.string, text)
        editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        editor.insertText("[", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(editor.string, text + "[]")
        XCTAssertEqual(editor.selectedRange().location, text.utf16.count + 1)
        XCTAssertEqual(emitted.last, text + "[]")
    }
}
