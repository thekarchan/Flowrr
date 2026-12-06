import AppKit
import PDFKit
import XCTest
@testable import FlowrrKit

final class NodeStyleAndLayerTests: XCTestCase {
    func testNodeStylesResizeAndRoundTripWithoutLosingOtherStyles() throws {
        var document = FlowDocument.starter
        document.graph.nodes[0].style = [
            "custom": .bool(true),
            "app.flowrr.textStyle": .object(["extension": .string("preserved")])
        ]
        let before = document
        let change = try XCTUnwrap(GraphEditing.nodeTextStyleEdit(ids: ["n1"], in: document.graph, name: "Style") {
            $0.size = 32
            $0.face = .boldItalic
            $0.alignment = .right
        })
        change.apply(to: &document)
        let node = try XCTUnwrap(document.graph.node("n1"))
        XCTAssertEqual(node.textStyle, NodeTextStyle(size: 32, face: .boldItalic, alignment: .right))
        XCTAssertGreaterThan(node.size.h, before.graph.nodes[0].size.h)
        XCTAssertEqual(node.style?["custom"], .bool(true))
        if case .object(let style) = node.style?["app.flowrr.textStyle"] {
            XCTAssertEqual(style["extension"], .string("preserved"))
        } else {
            XCTFail("Missing stored text style")
        }
        XCTAssertEqual(try FlowdocJSON.decode(FlowdocJSON.encode(document)), document.quantized())
        change.revert(in: &document)
        XCTAssertEqual(document, before)
        change.apply(to: &document)
        XCTAssertEqual(document.graph.node("n1")?.textStyle, node.textStyle)
    }

    func testStyledTextReachesLayoutAndVisualExports() throws {
        var document = FlowDocument.starter
        document.graph.nodes[0].text = "Styled"
        document.graph.nodes[0].size = Size2(w: 180, h: 70)
        document.graph.nodes[0].textStyle = NodeTextStyle(size: 24, face: .boldItalic, alignment: .right)
        let node = document.graph.nodes[0]
        let font = node.textStyle.font()
        XCTAssertEqual(font.pointSize, 24, accuracy: 0.01)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertEqual(TextLayout.alignment(for: node, width: 160), .right)

        let svg = SVGExporter.svg(document: document)
        XCTAssertTrue(svg.contains("font-size=\"24\" text-anchor=\"end\" font-weight=\"700\" font-style=\"italic\""))
        let pdf = try XCTUnwrap(PDFDocument(data: Exporter.pdf(document: document)))
        XCTAssertTrue(pdf.string?.contains("Styled") == true)
        XCTAssertNotNil(NSBitmapImageRep(data: try Exporter.png(document: document)))
    }

    func testLayerOrderPreservesRelativeOrderAndSurvivesSave() throws {
        let nodes = (1...4).map { id in
            Node(id: "n\(id)", type: .process, text: "", pos: .zero, size: Size2(w: 120, h: 48))
        }
        var document = FlowDocument(graph: Graph(nodes: nodes))
        let front = try XCTUnwrap(GraphEditing.layerEdit(.front, ids: ["n1", "n3"], in: document.graph, name: "Front"))
        front.apply(to: &document)
        XCTAssertEqual(document.graph.nodes.map(\.id), ["n2", "n4", "n1", "n3"])
        XCTAssertEqual(try FlowdocJSON.decode(FlowdocJSON.encode(document)).graph.nodes, document.graph.nodes)
        XCTAssertNil(GraphEditing.layerEdit(.front, ids: ["n1", "n3"], in: document.graph, name: "Front"))

        let back = try XCTUnwrap(GraphEditing.layerEdit(.back, ids: ["n1", "n3"], in: document.graph, name: "Back"))
        back.apply(to: &document)
        XCTAssertEqual(document.graph.nodes.map(\.id), ["n1", "n3", "n2", "n4"])
        XCTAssertEqual(document.graph.nodes.first?.pos, Vec2.zero)
        back.revert(in: &document)
        front.revert(in: &document)
        XCTAssertEqual(document.graph.nodes, nodes)
    }

    func testLayersKeepPresentationPageOrder() throws {
        let bounds = Rect2(x: 30, y: 30, w: 250, h: 200)
        let groups = [
            Group(id: "g1", kind: .frame, children: [], bounds: bounds),
            Group(id: "g2", kind: .group, children: [], bounds: bounds),
            Group(id: "g3", kind: .frame, children: [], bounds: bounds),
        ]
        var document = FlowDocument(graph: Graph(groups: groups))
        let edit = try XCTUnwrap(GraphEditing.layerEdit(.front, ids: ["g1", "g2"], in: document.graph, name: "Front"))
        edit.apply(to: &document)
        XCTAssertEqual(document.graph.groups.map(\.id), ["g1", "g3", "g2"])
        XCTAssertEqual(PresentationPage.pages(in: document).compactMap(\.frameID), ["g1", "g3"])
    }

}
