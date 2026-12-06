import XCTest
@testable import FlowrrKit

final class StructuredEditingTests: XCTestCase {
    func testGroupingAndUngroupingPreserveParentAndConnections() throws {
        var document = FlowDocument.starter
        document.graph.groups = [Group(id: "g1", kind: .lane, children: ["n1", "n2"])]
        for index in document.graph.nodes.indices { document.graph.nodes[index].parent = "g1" }
        let grouped = try XCTUnwrap(GraphGrouping.grouping(["n1", "n2"], as: .group, in: document))
        XCTAssertEqual(grouped.id, "g2")
        XCTAssertEqual(grouped.graph.groups[0].children, ["g2"])
        XCTAssertEqual(grouped.graph.groups[1].children, ["n1", "n2"])
        XCTAssertEqual(grouped.graph.nodes.compactMap(\.parent), ["g2", "g2"])
        XCTAssertNotNil(GraphGrouping.bounds(of: grouped.graph.groups[0], in: grouped.graph))
        XCTAssertEqual(GraphGrouping.ungrouping(["g2"], in: grouped.graph), document.graph)
        XCTAssertEqual(GraphOperations.deleting(selection: ["g2"], in: grouped.graph), document.graph)
    }

    func testGroupHeaderClearsNodesAndNestedGroups() throws {
        var document = FlowDocument.starter
        document.graph.groups = [Group(id: "g1", kind: .group, title: "Outer", children: ["n1", "n2"])]
        for index in document.graph.nodes.indices { document.graph.nodes[index].parent = "g1" }
        let originalPositions = document.graph.nodes.map(\.pos)
        let grouped = try XCTUnwrap(GraphGrouping.grouping(["n1", "n2"], as: .group, in: document))
        document.graph = grouped.graph

        let bounds = GraphGrouping.bounds(in: document.graph)
        let outer = try XCTUnwrap(bounds["g1"])
        let inner = try XCTUnwrap(bounds[grouped.id])
        let firstNode = try XCTUnwrap(document.graph.node("n1"))
        XCTAssertLessThan(GraphGrouping.titleRect(in: outer).maxY, inner.minY)
        XCTAssertLessThan(GraphGrouping.titleRect(in: inner).maxY, firstNode.rect.cgRect.minY)
        XCTAssertEqual(document.contentBounds, outer)
        XCTAssertEqual(document.graph.nodes.map(\.pos), originalPositions)
    }

    func testTitleClearanceAlsoAppliesToSavedGroupBounds() throws {
        var document = FlowDocument.starter
        let stored = Rect2(x: 64, y: 64, w: 180, h: 191)
        let saved = Group(id: "g1", kind: .group, title: "Saved", children: ["n1"], bounds: stored)
        document.graph.groups = [saved]
        let displayed = try XCTUnwrap(GraphGrouping.bounds(of: saved, in: document.graph))
        let firstNode = try XCTUnwrap(document.graph.node("n1"))
        XCTAssertLessThan(GraphGrouping.titleRect(in: displayed).maxY, firstNode.rect.cgRect.minY)
        XCTAssertEqual(displayed.maxY, stored.cgRect.maxY)
        XCTAssertEqual(document.graph.groups[0].bounds, stored)

        var frame = saved
        frame.kind = .frame
        document.graph.groups = [frame]
        XCTAssertEqual(PresentationPage.pages(in: document).first?.bounds, stored.cgRect)
    }

    func testPasteRemapsNodeEdgeAndGroupIDsAndRetainsLabelsAndGeometry() throws {
        let destination = FlowDocument.starter
        let grouped = try XCTUnwrap(GraphGrouping.grouping(["n1", "n2"], as: .frame, in: destination))
        var copied = grouped.graph
        copied.edges[0].label = "✓"
        let fragment = GraphOperations.selectedGraph([grouped.id], in: copied)
        let fromPasteboard = try GraphClipboard.decode(GraphClipboard.encode(fragment))
        let result = GraphClipboard.inserting(fromPasteboard, in: destination, at: Vec2(x: 200, y: 500))
        XCTAssertEqual(result.graph.nodes.map(\.id), ["n1", "n2", "n3", "n4"])
        XCTAssertEqual(result.graph.groups.first?.children, ["n3", "n4"])
        XCTAssertEqual(result.graph.groups.first?.bounds?.x, 200)
        XCTAssertEqual(result.graph.groups.first?.bounds?.y, 500)
        XCTAssertEqual(result.graph.nodes.last?.parent, "g1")
        XCTAssertEqual(result.graph.edges.last?.id, "e2")
        XCTAssertEqual(result.graph.edges.last?.from.node, "n3")
        XCTAssertEqual(result.graph.edges.last?.to.node, "n4")
        XCTAssertEqual(result.graph.edges.last?.label, "✓")
        XCTAssertEqual(result.selection, ["g1"])
    }

    func testPasteRespectsRetiredGroupIDs() throws {
        var document = FlowDocument.starter
        let grouped = try XCTUnwrap(GraphGrouping.grouping(["n1"], as: .group, in: document))
        let creation = GraphEdit(name: "分组", before: document.graph, after: grouped.graph)
        creation.apply(to: &document)
        creation.revert(in: &document)
        let graph = GraphOperations.selectedGraph([grouped.id], in: grouped.graph)
        let pasted = GraphClipboard.inserting(graph, in: document, at: .zero)
        XCTAssertEqual(pasted.selection, ["g2"])
    }

    func testGroupBorderResizeHandleAndManualMoveShiftGroupBoundsAndContents() throws {
        var document = FlowDocument.starter
        let grouped = try XCTUnwrap(GraphGrouping.grouping(["n1", "n2"], as: .group, in: document))
        document.graph = grouped.graph
        let initialBounds = try XCTUnwrap(GraphGrouping.bounds(of: document.graph.groups[0], in: document.graph))

        XCTAssertEqual(
            CanvasInteraction.resizeHandle(at: CGPoint(x: initialBounds.maxX, y: initialBounds.midY), for: initialBounds, zoom: 1),
            .right
        )
        XCTAssertEqual(
            CanvasInteraction.resizeHandle(at: CGPoint(x: initialBounds.maxX, y: initialBounds.maxY), for: initialBounds, zoom: 1),
            .bottomRight
        )
        XCTAssertNil(
            CanvasInteraction.resizeHandle(at: CGPoint(x: initialBounds.midX, y: initialBounds.midY), for: initialBounds, zoom: 1)
        )

        let resized = CanvasInteraction.resizedRect(
            from: initialBounds, handle: .bottomRight,
            to: CGPoint(x: initialBounds.maxX + 40, y: initialBounds.maxY + 30),
            minSize: CGSize(width: 80, height: 48)
        )
        document.graph.groups[0].bounds = Rect2(x: resized.minX, y: resized.minY, w: resized.width, h: resized.height)
        let savedBounds = try XCTUnwrap(document.graph.groups[0].bounds)
        let delta = Vec2(x: 50, y: 30)
        let included = GraphOperations.includingGroupContents([grouped.id], in: document.graph)
        var movedPositions: [String: Vec2] = [:]
        for node in document.graph.nodes where included.contains(node.id) {
            movedPositions[node.id] = node.pos + delta
        }
        let shiftedBounds = Rect2(x: savedBounds.x + delta.x, y: savedBounds.y + delta.y, w: savedBounds.w, h: savedBounds.h)
        let moved = GraphOperations.movingManually(movedPositions, groupBounds: [grouped.id: shiftedBounds], in: document.graph)

        XCTAssertEqual(moved.groups[0].bounds, shiftedBounds)
        XCTAssertEqual(moved.node("n1")?.pos, document.graph.node("n1")!.pos + delta)
        XCTAssertEqual(moved.node("n2")?.pos, document.graph.node("n2")!.pos + delta)
    }

    func testCopyAndDuplicateGroupPlacesCopyTwentyPointsRightOrBelow() throws {
        var document = FlowDocument(graph: Graph(nodes: [
            Node(id: "n1", type: .process, text: "A", pos: Vec2(x: 40, y: 40), size: Size2(w: 100, h: 44)),
            Node(id: "n2", type: .process, text: "B", pos: Vec2(x: 40, y: 120), size: Size2(w: 100, h: 44))
        ]))
        let grouped = try XCTUnwrap(GraphGrouping.grouping(["n1", "n2"], as: .group, in: document))
        document.graph = grouped.graph
        let originalBounds = try XCTUnwrap(GraphGrouping.bounds(of: document.graph.groups[0], in: document.graph))

        // First duplicate goes 20pt to the right of the original group.
        let firstDup = try XCTUnwrap(GraphClipboard.duplicate([grouped.id], in: document))
        document.graph = firstDup.graph
        XCTAssertEqual(firstDup.selection.count, 1)
        let dup1ID = try XCTUnwrap(firstDup.selection.first)
        let dup1 = try XCTUnwrap(document.graph.groups.first { $0.id == dup1ID })
        let dup1Bounds = try XCTUnwrap(GraphGrouping.bounds(of: dup1, in: document.graph))
        XCTAssertEqual(dup1Bounds.minX, originalBounds.maxX + 20, accuracy: 1)
        XCTAssertEqual(dup1Bounds.minY, originalBounds.minY, accuracy: 1)

        // Second duplicate of the original group (right side now occupied) goes 20pt below.
        let secondDup = try XCTUnwrap(GraphClipboard.duplicate([grouped.id], in: document))
        let dup2ID = try XCTUnwrap(secondDup.selection.first)
        let dup2 = try XCTUnwrap(secondDup.graph.groups.first { $0.id == dup2ID })
        let dup2Bounds = try XCTUnwrap(GraphGrouping.bounds(of: dup2, in: secondDup.graph))
        XCTAssertEqual(dup2Bounds.minX, originalBounds.minX, accuracy: 1)
        XCTAssertEqual(dup2Bounds.minY, originalBounds.maxY + 20, accuracy: 1)

        // SVG export draws group frames with dashed stroke.
        let svg = SVGExporter.svg(document: document)
        XCTAssertTrue(svg.contains("stroke-dasharray=\"6 4\""))
    }

    func testMovingChildInsideResizedGroupMaintainsBorderPaddingOnAllSides() throws {
        var document = FlowDocument(graph: Graph(nodes: [
            Node(id: "n1", type: .process, text: "A", pos: Vec2(x: 100, y: 100), size: Size2(w: 100, h: 44)),
            Node(id: "n2", type: .process, text: "B", pos: Vec2(x: 100, y: 180), size: Size2(w: 100, h: 44))
        ]))
        let grouped = try XCTUnwrap(GraphGrouping.grouping(["n1", "n2"], as: .group, in: document))
        document.graph = grouped.graph
        let baseBounds = try XCTUnwrap(GraphGrouping.bounds(of: document.graph.groups[0], in: document.graph))
        // Manually enlarge the group box (saved fixed bounds).
        let resized = Rect2(x: baseBounds.minX, y: baseBounds.minY, w: baseBounds.width + 160, h: baseBounds.height + 100)
        document.graph.groups[0].bounds = resized

        // Move n1 past the left and top edges of the saved bounds.
        document.graph = GraphOperations.movingManually(["n1": Vec2(x: 30, y: 40)], in: document.graph)
        let expandedLeftTop = try XCTUnwrap(GraphGrouping.bounds(of: document.graph.groups[0], in: document.graph))
        let movedN1 = try XCTUnwrap(document.graph.node("n1")).rect.cgRect
        XCTAssertLessThanOrEqual(expandedLeftTop.minX, movedN1.minX - 16)
        XCTAssertLessThan(GraphGrouping.titleRect(in: expandedLeftTop).maxY, movedN1.minY)
        XCTAssertEqual(expandedLeftTop.maxX, resized.cgRect.maxX)
        XCTAssertEqual(expandedLeftTop.maxY, resized.cgRect.maxY)

        // Move n2 past the right and bottom edges of the saved bounds.
        document.graph = GraphOperations.movingManually(["n2": Vec2(x: 420, y: 380)], in: document.graph)
        let expandedRightBottom = try XCTUnwrap(GraphGrouping.bounds(of: document.graph.groups[0], in: document.graph))
        let movedN2 = try XCTUnwrap(document.graph.node("n2")).rect.cgRect
        XCTAssertGreaterThanOrEqual(expandedRightBottom.maxX, movedN2.maxX + 16)
        XCTAssertGreaterThanOrEqual(expandedRightBottom.maxY, movedN2.maxY + 16)
    }
}
