import AppKit
import PDFKit
import XCTest
@testable import FlowrrKit

final class ShapeLibraryTests: XCTestCase {
    private let galleryShapes = NodeShape.allCases

    func testCatalogListsEveryShapeExceptListItemOnce() {
        let shapes = ShapeLibrarySection.allCases.flatMap(\.shapes)
        XCTAssertEqual(Set(shapes), Set(NodeShape.allCases).subtracting([.listItem]))
        XCTAssertEqual(shapes.count, 39)
        XCTAssertEqual(ShapeCategory.allCases, [.basic, .flowchart, .logic, .annotations])
        XCTAssertEqual(ShapeLibrarySection.allCases.map(\.id), ["basic", "flowchart", "logic", "annotations"])

        let encoded = ShapeLibrarySection.encodeCollapsedIDs(["logic", "basic", "common", "unknown"])
        XCTAssertEqual(encoded, "basic,logic")
        XCTAssertEqual(ShapeLibrarySection.decodeCollapsedIDs(from: encoded), ["basic", "logic"])
        XCTAssertEqual(CanvasTool.all.filter { $0.intent == .connect }, [.connect])
        XCTAssertEqual(shapes.filter { $0 == .internalStorage }.count, 1)
    }

    func testShapesAndConnectorsSaveAndRecoverWithV1Fallbacks() throws {
        let document = gallery()
        let data = try FlowdocJSON.encode(document)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 1)
        let graph = try XCTUnwrap(object["graph"] as? [String: Any])
        let nodes = try XCTUnwrap(graph["nodes"] as? [[String: Any]])
        let fallbackNames = Set(["rect", "roundRect", "diamond", "ellipse", "stadium", "note"])
        XCTAssertTrue(nodes.allSatisfy { fallbackNames.contains($0["shape"] as? String ?? "") })
        XCTAssertEqual(try FlowdocJSON.decode(data), document)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let view = ViewState(zoom: 1.5, pan: Vec2(x: 8, y: -20))
        let file = root.appendingPathComponent("Gallery.flowdoc", isDirectory: true)
        try FlowdocPackage.write(document, view: view, to: file)
        let reopened = try FlowdocPackage.read(from: file)
        XCTAssertEqual(reopened.document, document)
        XCTAssertEqual(reopened.view, view)

        let draftStore = DraftRecoveryStore(root: root.appendingPathComponent("Recovery"))
        let wrapper = try FlowdocPackage.makeFileWrapper(document, view: view)
        try draftStore.record(wrapper, session: UUID(), title: "Gallery", original: nil)
        let draft = try XCTUnwrap(draftStore.availableDrafts().first)
        XCTAssertEqual(try FlowdocPackage.read(from: draft.packageURL).document, document)
    }

    func testShapeEditingPreservesOtherStyleAndCanBeUndone() throws {
        let node = Node(id: "n1", type: .process, shape: .document, text: "Report", pos: .zero,
                        size: Size2(w: 80, h: 40), style: ["custom": .bool(true)])
        var document = FlowDocument(graph: Graph(nodes: [node]))
        let edit = try XCTUnwrap(GraphEditing.nodeShapeEdit(.circle, id: node.id, in: document.graph, name: "Shape"))
        edit.apply(to: &document)
        let changed = try XCTUnwrap(document.graph.nodes.first)
        XCTAssertEqual(changed.shape, .circle)
        XCTAssertEqual(changed.size.w, changed.size.h)
        XCTAssertEqual(changed.style?["custom"], .bool(true))
        edit.revert(in: &document)
        XCTAssertEqual(document.graph.nodes, [node])

        let automatic = try XCTUnwrap(GraphEditing.nodeShapeEdit(nil, id: node.id, in: document.graph, name: "Auto"))
        automatic.apply(to: &document)
        XCTAssertEqual(document.graph.nodes[0].effectiveShape, .roundRect)
        XCTAssertEqual(document.graph.nodes[0].style, ["custom": .bool(true)])
    }

    func testOrientationAndConnectionGeometry() {
        let rect = CGRect(x: 0, y: 0, width: 120, height: 80)
        let narrowTop = Renderer.shapePaths(.trapezoid, in: rect).outline
        let wideTop = Renderer.shapePaths(.manualOperation, in: rect).outline
        let slopedTop = Renderer.shapePaths(.manualInput, in: rect).outline
        XCTAssertFalse(narrowTop.contains(CGPoint(x: 5, y: 4)))
        XCTAssertTrue(narrowTop.contains(CGPoint(x: 5, y: 76)))
        XCTAssertTrue(wideTop.contains(CGPoint(x: 5, y: 4)))
        XCTAssertFalse(wideTop.contains(CGPoint(x: 5, y: 76)))
        XCTAssertFalse(slopedTop.contains(CGPoint(x: 5, y: 4)))
        XCTAssertTrue(slopedTop.contains(CGPoint(x: 115, y: 4)))

        let a = Node(id: "n1", type: .process, shape: .trapezoid, text: "", pos: .zero, size: Size2(w: 120, h: 80))
        let b = Node(id: "n2", type: .process, shape: .merge, text: "", pos: Vec2(x: 250, y: 0), size: a.size)
        var edge = Edge(id: "e1", from: Endpoint(node: a.id, port: .e), to: Endpoint(node: b.id, port: .w))
        edge.ornament = .curve
        let points = EdgeGeometry.polyline(for: edge, from: a, to: b)
        XCTAssertGreaterThan(points.count, 2)
        XCTAssertLessThan(points[0].x, 119)
        XCTAssertGreaterThan(points[points.count - 1].x, 251)
        XCTAssertEqual(EdgeGeometry.distance(from: points[8], to: points), 0, accuracy: 0.001)
    }

    func testDiamondCornersAreSubtleAtCanvasAndPaletteSizes() {
        for size in [CGSize(width: 128, height: 64), CGSize(width: 36, height: 18),
                     CGSize(width: 48, height: 144)] {
            let rect = CGRect(origin: CGPoint(x: 10, y: 20), size: size)
            let outline = Renderer.shapePaths(.diamond, in: rect).outline
            let bounds = outline.boundingBoxOfPath
            let maxInset = min(size.width, size.height) * 0.04

            for inset in [bounds.minX - rect.minX, bounds.minY - rect.minY,
                          rect.maxX - bounds.maxX, rect.maxY - bounds.maxY] {
                XCTAssertGreaterThan(inset, 0)
                XCTAssertLessThan(inset, maxInset)
            }
            XCTAssertEqual(bounds.midX, rect.midX, accuracy: 0.001)
            XCTAssertEqual(bounds.midY, rect.midY, accuracy: 0.001)
            XCTAssertTrue(outline.contains(CGPoint(x: rect.midX, y: rect.midY)))
        }
    }

    func testRoundRectRemainsDistinctFromStadiumAtPaletteAndCanvasSizes() {
        let paletteRect = CGRect(x: 0, y: 0, width: 36, height: 18)
        let roundRectRadius = ShapeGeometry.roundRectCornerRadius(in: paletteRect)
        XCTAssertLessThan(roundRectRadius, paletteRect.height * 0.25)
        XCTAssertGreaterThan(roundRectRadius, 2.5)

        let roundRectOutline = Renderer.shapePaths(.roundRect, in: paletteRect).outline
        let stadiumOutline = Renderer.shapePaths(.stadium, in: paletteRect).outline
        let nearCorner = CGPoint(x: 2.5, y: 2.5)
        XCTAssertTrue(roundRectOutline.contains(nearCorner))
        XCTAssertFalse(stadiumOutline.contains(nearCorner))

        let canvasRect = CGRect(x: 0, y: 0, width: 128, height: 64)
        XCTAssertEqual(ShapeGeometry.roundRectCornerRadius(in: canvasRect), Renderer.cornerRadius, accuracy: 0.001)
    }

    func testSwimlaneContainersUseSpaciousDefaultsAndCappedHeaders() {
        let vertical = NodeShape.verticalContainer.placementSize
        XCTAssertGreaterThanOrEqual(vertical.w, 280)
        XCTAssertGreaterThanOrEqual(vertical.h, 440)
        XCTAssertGreaterThan(vertical.h, vertical.w)

        let horizontal = NodeShape.horizontalContainer.placementSize
        XCTAssertGreaterThanOrEqual(horizontal.w, 600)
        XCTAssertGreaterThanOrEqual(horizontal.h, 200)
        XCTAssertGreaterThan(horizontal.w, horizontal.h)
        let horizontalHeader = NodeShape.horizontalContainer.labelArea(
            in: CGRect(x: 0, y: 0, width: horizontal.w, height: horizontal.h)
        )
        XCTAssertEqual(horizontalHeader.width, 64, accuracy: 0.001)

        let container = NodeShape.container.placementSize
        XCTAssertGreaterThanOrEqual(container.w, 400)
        XCTAssertGreaterThanOrEqual(container.h, 260)
    }

    func testReconnectionPreviewAnchorsToFixedNodeBorderInsteadOfCenter() {
        let fixed = Node(id: "target", type: .process, shape: .rect, text: "前往",
                         pos: Vec2(x: 300, y: 100), size: Size2(w: 120, h: 60))
        let edge = Edge(id: "e1", from: Endpoint(node: "source"), to: Endpoint(node: "target", port: .auto))
        let cursor = CGPoint(x: 150, y: 200)

        let points = EdgeGeometry.reconnectionPreview(for: edge, movingStart: true, to: cursor, fixedNode: fixed)
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points[0], cursor)
        // Fixed endpoint must sit on the west border of the target node (x = 300), not its interior center (x = 360).
        XCTAssertEqual(points[1].x, 300, accuracy: 0.001)
        XCTAssertEqual(points[1].y, 130, accuracy: 0.001)
    }

    func testSVGExportsRoundedPolygonOutlines() throws {
        let document = gallery()
        let svg = try XMLDocument(xmlString: SVGExporter.svg(document: document))
        let roundedShapes: [(NodeShape, Int)] = [(.diamond, 4), (.triangle, 3), (.data, 4), (.merge, 3)]
        for (shape, cornerCount) in roundedShapes {
            let node = try XCTUnwrap(document.graph.nodes.first { $0.effectiveShape == shape })
            let path = try XCTUnwrap(svg.nodes(forXPath: "//g[@id='\(node.id)']/path[1]/@d").first?.stringValue)
            XCTAssertEqual(path.split(separator: " ").filter { $0 == "Q" }.count, cornerCount)
        }
    }

    func testExportsIncludeExtendedShapesAndConnectorDetails() throws {
        let document = gallery()
        let svg = SVGExporter.svg(document: document)
        XCTAssertNoThrow(try XMLDocument(xmlString: svg))
        for node in document.graph.nodes {
            XCTAssertTrue(svg.contains("<g id=\"\(node.id)\">"))
            XCTAssertTrue(svg.contains(">\(node.text)</text>"))
        }
        XCTAssertTrue(svg.contains("stroke-dasharray=\"6 4\""))
        XCTAssertTrue(svg.contains("stroke-dasharray=\"1 4\""))
        let labels = try XCTUnwrap(document.graph.edges.first { $0.sourceLabel != nil })
        let sourceLabel = try XCTUnwrap(labels.sourceLabel)
        let targetLabel = try XCTUnwrap(labels.targetLabel)
        XCTAssertTrue(svg.contains(sourceLabel))
        XCTAssertTrue(svg.contains(targetLabel))
        let reversed = try XCTUnwrap(GraphEditing.reverseEdgeEdit(id: labels.id, in: document.graph, name: "Reverse"))
        var reordered = document
        reversed.apply(to: &reordered)
        XCTAssertEqual(reordered.graph.edges.first { $0.id == labels.id }?.sourceLabel, targetLabel)
        XCTAssertEqual(reordered.graph.edges.first { $0.id == labels.id }?.targetLabel, sourceLabel)

        let markdown = MermaidExporter.markdown(document: document)
        for name in ["sl-rect", "trap-t", "curv-trap", "docs", "win-pane", "flip-tri"] {
            XCTAssertTrue(markdown.contains("shape: \(name)"))
        }
        XCTAssertTrue(markdown.contains("stroke-dasharray:6 4"))
        XCTAssertTrue(markdown.contains("curve: basis"))
        let actorIndex = try XCTUnwrap(galleryShapes.firstIndex(of: .actor)) + 1
        XCTAssertTrue(markdown.contains("n\(actorIndex)([\"N\(actorIndex)\"])"))
        let png = try Exporter.png(document: document, options: ExportOptions(scale: 1))
        XCTAssertNotNil(NSBitmapImageRep(data: png))
        let pdf = try XCTUnwrap(PDFDocument(data: Exporter.pdf(document: document)))
        XCTAssertEqual(pdf.pageCount, 1)
        XCTAssertTrue(pdf.page(at: 0)?.string?.contains("N30") == true)
    }

    func testConstrainedShapeLabelAreasStayStrictlyInsideOutline() {
        let constrained: [NodeShape] = [
            .diamond, .ellipse, .circle, .cloud, .trapezoid, .manualOperation,
            .data, .preparation, .document, .tape, .foldedNote, .card, .stadium
        ]
        let rect = CGRect(x: 0, y: 0, width: 180, height: 100)
        for shape in constrained {
            let outline = Renderer.shapePaths(shape, in: rect).outline
            let area = shape.labelArea(in: rect).insetBy(dx: TextMeasurer.insetX, dy: TextMeasurer.insetY)
            let corners = [
                CGPoint(x: area.minX, y: area.minY),
                CGPoint(x: area.maxX, y: area.minY),
                CGPoint(x: area.minX, y: area.maxY),
                CGPoint(x: area.maxX, y: area.maxY),
            ]
            for corner in corners {
                XCTAssertTrue(
                    outline.contains(corner),
                    "\(shape.rawValue) 的 labelArea 角点 \(corner) 应位于图形轮廓内"
                )
            }
        }
    }

    private func gallery() -> FlowDocument {
        let nodes = galleryShapes.enumerated().map { index, shape in
            Node(id: "n\(index + 1)", type: shape.placementType, shape: shape, text: "N\(index + 1)",
                 pos: Vec2(x: Double(index % 5) * 265, y: Double(index / 5) * 190),
                 size: shape.placementSize)
        }
        let styles: [(EdgeOrnament?, ArrowStyle)] = [
            (.curve, .end), (.block, .both), (.block, .end), (.dashed, .none), (.dotted, .none),
            (nil, .none), (nil, .both), (nil, .end), (.link, .none), (.message, .end)
        ]
        let edges = styles.enumerated().map { index, style in
            let (ornament, arrow) = style
            var edge = Edge(id: "e\(index + 1)", from: Endpoint(node: nodes[index].id),
                            to: Endpoint(node: nodes[index + 5].id), kind: .straight, arrow: arrow)
            edge.ornament = ornament
            if ornament == nil, arrow == .end {
                edge.label = "Label"
                edge.sourceLabel = "Source"
                edge.targetLabel = "Target"
            }
            return edge
        }
        return FlowDocument(graph: Graph(nodes: nodes, edges: edges))
    }

    func testCanvasToolDragPayloadRoundTripsNodesAndShapes() {
        for tool in CanvasTool.all {
            if tool == .connect {
                XCTAssertFalse(tool.isDraggable)
                XCTAssertNil(tool.dragPayload)
            } else {
                XCTAssertTrue(tool.isDraggable)
                let payload = try? XCTUnwrap(tool.dragPayload)
                XCTAssertEqual(payload.flatMap(CanvasTool.fromDragPayload), tool)
            }
        }
        for shape in NodeShape.allCases {
            let tool = CanvasTool.shape(shape)
            XCTAssertTrue(tool.isDraggable)
            let payload = try? XCTUnwrap(tool.dragPayload)
            XCTAssertEqual(payload.flatMap(CanvasTool.fromDragPayload), tool)
        }
        XCTAssertNil(CanvasTool.fromDragPayload("random-text"))
        XCTAssertNil(CanvasTool.fromDragPayload("flowrr-tool:shape:unknown"))
    }
}
