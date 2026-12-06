import AppKit
import FlowrrKit
import XCTest

final class GraphPasteboardTests: XCTestCase {
    @MainActor
    func testPastePrefersNativeGraphThenMermaidThenPlainText() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let code = "flowchart LR\n  A[Draft] --> B[Review]"
        let original = Graph(nodes: [
            Node(id: "n1", type: .note, text: code, pos: .zero, size: Size2(w: 160, h: 60))
        ])
        XCTAssertTrue(try GraphPasteboard.write(original, to: pasteboard))
        let native = try XCTUnwrap(GraphPasteboard.read(from: pasteboard))
        XCTAssertEqual(native.graph, original)
        XCTAssertFalse(native.isMermaid)

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString(code, forType: .string))
        let imported = try XCTUnwrap(GraphPasteboard.read(from: pasteboard))
        XCTAssertEqual(imported.graph.nodes.map(\.text), ["Draft", "Review"])
        XCTAssertEqual(imported.graph.edges.count, 1)
        XCTAssertTrue(imported.isMermaid)

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("A plain note", forType: .string))
        let plain = try XCTUnwrap(GraphPasteboard.read(from: pasteboard))
        XCTAssertEqual(plain.graph.nodes.map(\.text), ["A plain note"])
        XCTAssertFalse(plain.isMermaid)
    }
}

extension GraphPasteboardTests {
    @MainActor
    func testImageClipboardIncludesLongConnectorLabelAndTransparentBackground() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let first = Node(id: "a", type: .process, text: "A", pos: .zero, size: Size2(w: 60, h: 36))
        let last = Node(id: "b", type: .process, text: "B", pos: Vec2(x: 0, y: 100), size: first.size)
        let edge = Edge(id: "edge", from: Endpoint(node: "a"), to: Endpoint(node: "b"),
                        label: String(repeating: "Long label ", count: 8))
        let document = FlowDocument(graph: Graph(nodes: [first, last], edges: [edge]))
        XCTAssertTrue(try GraphPasteboard.writeImage(document, appearance: .light, to: pasteboard))
        let png = try XCTUnwrap(pasteboard.data(forType: .png))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertGreaterThan(bitmap.pixelsWide, 700)
        XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)).alphaComponent, 0, accuracy: 0.01)
        let svg = try XCTUnwrap(pasteboard.data(forType: NSPasteboard.PasteboardType("public.svg-image")))
        XCTAssertTrue(String(decoding: svg, as: UTF8.self).contains("Long label"))
    }
}
