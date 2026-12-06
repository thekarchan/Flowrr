import XCTest
@testable import FlowrrKit

final class MermaidSourceTests: XCTestCase {
    func testStrictParsingTracksUTF16AndQuotedDelimiters() throws {
        let text = "# 中文 👩🏽‍💻\r\n```mermaid\r\nflowchart TD\r\n    A[\"文字 --> {x} % y\"] arrow@-.->|Yes| B[(數據)]\r\n```\r\n保留\r\n"
        let parsed = try MermaidSource.parse(text)
        XCTAssertEqual(parsed.graph.nodes.map(\.text), ["文字 --> {x} % y", "數據"])
        XCTAssertEqual(parsed.graph.edges.map(\.id), ["arrow"])
        XCTAssertEqual(parsed.graph.edges.map(\.ornament), [.dotted])
        let label = try XCTUnwrap(parsed.tokens.first { $0.kind == .label })
        XCTAssertEqual((text as NSString).substring(with: label.range), "\"文字 --> {x} % y\"")
    }

    func testIncompleteUnsupportedAndContradictoryStatementsAreRejected() {
        let cases = [
            "A -->", "A[bad", "A[\"oops]", "A[yes]\nA[no]", "subgraph X\n A",
            "A\nend", "click A callback", "A B", "A & B --> C", "A --> B; B --> C",
            "A --> A", "linkStyle 9 stroke-width:4px", "A x@--> B\nC x@--> D"
        ]
        for statement in cases {
            XCTAssertThrowsError(try MermaidSource.parse("flowchart TD\n" + statement), statement)
        }
    }

    func testDiagnosticsKeepEnglishMessagesAndQuickFixRanges() {
        let text = "flowchart TD\nA[標籤 %]"
        let incomplete = String(text.dropLast())
        XCTAssertThrowsError(try MermaidSource.parse(incomplete)) { error in
            guard let diagnostic = error as? MermaidDiagnostic else {
                return XCTFail("Expected a Mermaid diagnostic, got \(error)")
            }
            XCTAssertEqual(diagnostic.message, "Close the node shape with ‘]’.")
            XCTAssertEqual(diagnostic.line, 2)
            XCTAssertEqual(diagnostic.insertion, "]")
            XCTAssertEqual(diagnostic.insertionOffset, incomplete.utf16.count)
            XCTAssertFalse(diagnostic.precedingTokens.isEmpty)
        }
    }

    func testImplicitReferencesAndNestedSubgraphs() throws {
        let parsed = try MermaidSource.parse("""
        flowchart LR
          subgraph outer["Outer"]
            subgraph inner["Inner"]
              A["A"] --> B
            end
          end
          B --> C
          A["A"]
        """)
        XCTAssertEqual(parsed.direction, .LR)
        XCTAssertEqual(parsed.graph.groups.first?.children, ["inner"])
        XCTAssertEqual(parsed.graph.groups.last?.children, ["A", "B"])
        XCTAssertEqual(parsed.graph.node("B")?.parent, "inner")
        XCTAssertEqual(parsed.graph.nodes.count, 3)
    }

    func testMultipleMarkdownBlocksAndUnclosedFencesAreRejected() {
        let block = "```mermaid\nflowchart LR\nA --> B\n"
        XCTAssertThrowsError(try MermaidSource.parse(block))
        XCTAssertThrowsError(try MermaidSource.parse(block + "```\n\n" + block + "```"))
    }

    func testStrictlyParsesExporterShapesAndLabels() throws {
        var doc = FlowDocument.starter
        doc.graph.nodes[0].text = "特殊符號 --> [] #quot;\n新行 | \""
        doc.graph.nodes[0].shape = .cloud
        doc.graph.edges[0].ornament = .curve
        let parsed = try MermaidSource.parse(MermaidExporter.mermaid(document: doc))
        XCTAssertEqual(parsed.graph.nodes.first?.text, doc.graph.nodes.first?.text)
        XCTAssertEqual(parsed.graph.nodes.first?.shape, .cloud)
        XCTAssertEqual(parsed.graph.edges.first?.ornament, .curve)
    }
}
