import XCTest
@testable import FlowrrKit

final class CanvasInteractionTests: XCTestCase {
    func testManualMovePinsChangedNodesAndUndoRestoresOriginalPin() {
        var document = FlowDocument.starter
        let before = document.graph
        let newPosition = Vec2(x: 240, y: 150)
        let after = GraphOperations.movingManually(["n1": newPosition, "n2": before.nodes[1].pos], in: before)
        let move = GraphEdit(name: "移动节点", before: before, after: after)
        move.apply(to: &document)
        XCTAssertEqual(document.graph.node("n1")?.pinned, true)
        XCTAssertNil(document.graph.node("n2")?.pinned)
        XCTAssertNil(LayeredLayout.positions(for: document.graph)["n1"])
        move.revert(in: &document)
        XCTAssertEqual(document.graph, before)
    }
    func testLineHitDistanceUsesSegmentsAndEndpoints() {
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 10), CGPoint(x: 0, y: 10), CGPoint(x: 10, y: 10)]
        XCTAssertEqual(EdgeGeometry.distance(from: CGPoint(x: 4, y: 12), to: line), 2)
        XCTAssertEqual(EdgeGeometry.distance(from: CGPoint(x: -3, y: -4), to: line), 5)
    }

    func testEdgeSelectionCanDeleteOrChooseConnectionToolButCannotAlign() throws {
        let context = CommandContext(selectionCount: 2, selectedNodeCount: 0, nodeCount: 3, edgeCount: 2)
        let alignment = try XCTUnwrap(CommandRegistry.all.first { $0.id == "arrange.align.left" })
        XCTAssertFalse(alignment.isEnabled(context))
        let connect = try XCTUnwrap(CommandRegistry.command(forSingleKey: "c"))
        XCTAssertTrue(connect.isEnabled(CommandContext(selectionCount: 1, selectedNodeCount: 0, nodeCount: 3)))

        let document = FlowDocument.starter
        let graph = GraphOperations.deleting(selection: ["e1"], in: document.graph)
        XCTAssertEqual(graph.nodes, document.graph.nodes)
        XCTAssertTrue(graph.edges.isEmpty)
    }
    func testMarqueeWorksInEitherDirectionAndSelectsIntersectingNodes() {
        let start = CGPoint(x: 100, y: 80)
        let end = CGPoint(x: 42, y: 10)
        let rect = CanvasInteraction.marquee(from: start, to: end)
        XCTAssertEqual(rect, CanvasInteraction.marquee(from: end, to: start))
        let size = Size2(w: 50, h: 30)
        let nodes = [
            Node(id: "n1", type: .process, text: "", pos: .zero, size: size),
            Node(id: "n2", type: .process, text: "", pos: Vec2(x: 120, y: 0), size: size)
        ]
        XCTAssertEqual(CanvasInteraction.nodeIDs(in: rect, among: nodes), ["n1"])
        XCTAssertTrue(CanvasInteraction.nodeIDs(in: .zero, among: nodes).isEmpty)
    }

    func testGuideTakesPrecedenceAndGridSnapsOtherAxis() {
        let adjusted = CanvasInteraction.adjustedDrag(
            Vec2(x: 21, y: 15), bounds: CGRect(x: 0, y: 0, width: 40, height: 40),
            guides: .init(stationary: [CGRect(x: 63, y: 100, width: 80, height: 40)]),
            tolerance: 5, options: CanvasOptions(snapToGrid: true)
        )
        XCTAssertEqual(adjusted.delta, Vec2(x: 23, y: 16))
        XCTAssertEqual(adjusted.guideX, 63)
        XCTAssertNil(adjusted.guideY)
    }

    func testDisabledGuidesAndGridDoNotAffectDrag() {
        let delta = Vec2(x: -5, y: 11)
        let adjusted = CanvasInteraction.adjustedDrag(
            delta, bounds: CGRect(x: 0, y: 0, width: 35, height: 35),
            guides: .init(stationary: [CGRect(x: 0, y: 0, width: 35, height: 35)]),
            tolerance: 10, options: CanvasOptions(smartGuides: false)
        )
        XCTAssertEqual(adjusted.delta, delta)
        XCTAssertNil(adjusted.guideX)
        XCTAssertNil(adjusted.guideY)
    }

    func testPreparedGuidesPreserveInclusiveToleranceAndTieOrder() {
        let bounds = CGRect(x: 10, y: 0, width: 40, height: 40)
        let left = CGRect(x: 7, y: 100, width: 1, height: 10)
        let right = CGRect(x: 12, y: 100, width: 1, height: 10)
        let end = CGRect(x: 52, y: 100, width: 1, height: 10)
        let guides = CanvasInteraction.DragGuides(stationary: [left, right, left])
        let tied = CanvasInteraction.adjustedDrag(
            .zero, bounds: bounds, guides: guides, tolerance: 2, options: CanvasOptions()
        )
        XCTAssertEqual(tied.guideX, 8)
        XCTAssertEqual(tied.delta, Vec2(x: -2, y: 0))
        XCTAssertNil(tied.guideY)

        let secondFrame = CanvasInteraction.adjustedDrag(
            Vec2(x: 2, y: 0), bounds: bounds, guides: guides, tolerance: 2, options: CanvasOptions()
        )
        XCTAssertEqual(secondFrame.guideX, 12)
        XCTAssertEqual(secondFrame.delta, Vec2(x: 2, y: 0))

        let anchorTie = CanvasInteraction.adjustedDrag(
            .zero, bounds: bounds, guides: .init(stationary: [end, left]), tolerance: 2, options: CanvasOptions()
        )
        XCTAssertEqual(anchorTie.guideX, 52)
        XCTAssertEqual(anchorTie.delta, Vec2(x: 2, y: 0))
    }

    func testNearestNodePrefersClosestBoundaryAndHandlesEmptyGraph() {
        XCTAssertNil(CanvasInteraction.nearestNode(to: CGPoint(x: 10, y: 10), in: []))
        let wide = Node(id: "wide", type: .process, text: "", pos: Vec2(x: 0, y: 0), size: Size2(w: 200, h: 40))
        let small = Node(id: "small", type: .process, text: "", pos: Vec2(x: 240, y: 0), size: Size2(w: 40, h: 40))
        XCTAssertEqual(
            CanvasInteraction.nearestNode(to: CGPoint(x: 208, y: 20), in: [wide, small])?.id,
            "wide"
        )
        XCTAssertEqual(
            CanvasInteraction.nearestNode(to: CGPoint(x: 235, y: 20), in: [wide, small])?.id,
            "small"
        )
    }

    func testTrimmedEdgeShortensArrowedEndpointsCleanly() {
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 40), CGPoint(x: 60, y: 40), CGPoint(x: 60, y: 80)]
        let trimmed = EdgeGeometry.trimmed(points, start: 6.5, end: 6.5)
        XCTAssertEqual(trimmed.first?.y ?? -1, 6.5, accuracy: 0.01)
        XCTAssertEqual(trimmed.last?.y ?? -1, 73.5, accuracy: 0.01)
        XCTAssertEqual(trimmed[1], points[1])
        XCTAssertEqual(trimmed[2], points[2])
    }

    func testArrowHeadUsesFourPointStealthDartGeometry() {
        let tip = CGPoint(x: 100, y: 200)
        let points = EdgeGeometry.arrowHead(at: tip, direction: CGVector(dx: 0, dy: 1))
        XCTAssertEqual(points.count, 4)
        XCTAssertEqual(points[0], tip)
        // Left and right wings are symmetric around x = 100 and behind the tip
        XCTAssertEqual(points[1].x + points[3].x, tip.x * 2, accuracy: 1e-4)
        XCTAssertEqual(points[1].y, points[3].y, accuracy: 1e-4)
        XCTAssertLessThan(points[1].y, tip.y)
        // Inner notch lies on shaft axis, ahead of wing tips (concave stealth tail)
        XCTAssertEqual(points[2].x, tip.x, accuracy: 1e-4)
        XCTAssertGreaterThan(points[2].y, points[1].y)
        XCTAssertLessThan(points[2].y, tip.y)
    }

    func testFloatingBarCenterAnchorsAboveTargetAndFlipsBelowNearTopEdge() {
        let container = CGSize(width: 1000, height: 700)
        let bar = CGSize(width: 220, height: 34)

        let normalTarget = CGRect(x: 450, y: 300, width: 120, height: 48)
        let above = CanvasInteraction.floatingBarCenter(for: normalTarget, barSize: bar, in: container)
        XCTAssertEqual(above.x, normalTarget.midX, accuracy: 1e-4)
        XCTAssertEqual(above.y, normalTarget.minY - 12 - bar.height / 2, accuracy: 1e-4)

        let topTarget = CGRect(x: 40, y: 16, width: 120, height: 48)
        let flipped = CanvasInteraction.floatingBarCenter(for: topTarget, barSize: bar, in: container)
        XCTAssertEqual(flipped.x, 12 + bar.width / 2, accuracy: 1e-4)
        XCTAssertEqual(flipped.y, topTarget.maxY + 12 + bar.height / 2, accuracy: 1e-4)
    }

    func testResizedRectClampsMinimumSizeAndAnchorsOppositeCorner() {
        let start = CGRect(x: 100, y: 100, width: 120, height: 60)
        let grown = CanvasInteraction.resizedRect(from: start, corner: .bottomRight, to: CGPoint(x: 260, y: 190))
        XCTAssertEqual(grown, CGRect(x: 100, y: 100, width: 160, height: 90))

        let clamped = CanvasInteraction.resizedRect(from: start, corner: .topLeft, to: CGPoint(x: 300, y: 300))
        XCTAssertEqual(clamped.maxX, start.maxX)
        XCTAssertEqual(clamped.maxY, start.maxY)
        XCTAssertEqual(clamped.width, 48)
        XCTAssertEqual(clamped.height, 32)
    }

    func testEdgeResizeHitTestingDetectsEdgesCornersAndYieldsToPortHandles() {
        let node = Node(id: "n1", type: .process, text: "", pos: Vec2(x: 100, y: 100), size: Size2(w: 160, h: 80))
        XCTAssertEqual(CanvasInteraction.resizeHandle(at: CGPoint(x: 100, y: 100), for: node, zoom: 1), .topLeft)
        XCTAssertEqual(CanvasInteraction.resizeHandle(at: CGPoint(x: 260, y: 180), for: node, zoom: 1), .bottomRight)
        XCTAssertEqual(CanvasInteraction.resizeHandle(at: CGPoint(x: 100, y: 120), for: node, zoom: 1), .left)
        XCTAssertEqual(CanvasInteraction.resizeHandle(at: CGPoint(x: 260, y: 160), for: node, zoom: 1), .right)
        XCTAssertEqual(CanvasInteraction.resizeHandle(at: CGPoint(x: 130, y: 100), for: node, zoom: 1), .top)
        XCTAssertEqual(CanvasInteraction.resizeHandle(at: CGPoint(x: 220, y: 180), for: node, zoom: 1), .bottom)
        // Interior should not trigger resize
        XCTAssertNil(CanvasInteraction.resizeHandle(at: CGPoint(x: 180, y: 140), for: node, zoom: 1))
        // Cardinal port handles must win over edge resize
        let eastPort = CanvasInteraction.portHandleFrame(for: .e, of: node, zoom: 1)
        XCTAssertNil(CanvasInteraction.resizeHandle(at: CGPoint(x: eastPort.midX, y: eastPort.midY), for: node, zoom: 1))
    }

    func testShiftPreservesAspectRatioOnCornerAndEdgeResize() {
        let start = CGRect(x: 100, y: 100, width: 120, height: 60) // 2:1 aspect ratio
        let cornerScaled = CanvasInteraction.resizedRect(
            from: start, handle: .bottomRight, to: CGPoint(x: 340, y: 180), preserveAspectRatio: true
        )
        XCTAssertEqual(cornerScaled.minX, start.minX, accuracy: 0.01)
        XCTAssertEqual(cornerScaled.minY, start.minY, accuracy: 0.01)
        XCTAssertEqual(cornerScaled.width / cornerScaled.height, 2.0, accuracy: 0.02)

        let edgeScaled = CanvasInteraction.resizedRect(
            from: start, handle: .right, to: CGPoint(x: 280, y: 130), preserveAspectRatio: true
        )
        XCTAssertEqual(edgeScaled.minX, start.minX, accuracy: 0.01)
        XCTAssertEqual(edgeScaled.midY, start.midY, accuracy: 0.5)
        XCTAssertEqual(edgeScaled.width, 180, accuracy: 0.01)
        XCTAssertEqual(edgeScaled.height, 90, accuracy: 0.01)

        let freeRight = CanvasInteraction.resizedRect(
            from: start, handle: .right, to: CGPoint(x: 280, y: 190), preserveAspectRatio: false
        )
        XCTAssertEqual(freeRight, CGRect(x: 100, y: 100, width: 180, height: 60))
    }

    func testPortHandleRedrawBoundsCoverEveryStrokedHandleAcrossZoomLevels() {
        let node = Node(id: "n1", type: .actor, text: "", pos: Vec2(x: 12, y: 34), size: Size2(w: 140, h: 32))
        for zoom: CGFloat in [0.25, 1, 2.5, 8] {
            let redraw = CanvasInteraction.portHandleRedrawBounds(for: node, zoom: zoom)
            for port in CanvasInteraction.cardinalPorts {
                let frame = CanvasInteraction.portHandleFrame(for: port, of: node, zoom: zoom)
                let edgeAllowance = (1.25 / 2 + 1) / zoom
                XCTAssertTrue(redraw.contains(frame.insetBy(dx: -edgeAllowance, dy: -edgeAllowance)))
            }
        }
    }

    func testSnapTargetSelectsNearbyNodeAndNearestCardinalPort() {
        let a = Node(id: "a", type: .process, text: "", pos: Vec2(x: 0, y: 0), size: Size2(w: 100, h: 40))
        let b = Node(id: "b", type: .process, text: "", pos: Vec2(x: 200, y: 0), size: Size2(w: 100, h: 40))

        let hit = CanvasInteraction.snapTarget(at: CGPoint(x: 190, y: 20), excluding: "a", in: [a, b], radius: 16)
        XCTAssertEqual(hit?.node.id, "b")
        XCTAssertEqual(hit?.port, .w)

        let miss = CanvasInteraction.snapTarget(at: CGPoint(x: 150, y: 20), excluding: "a", in: [a, b], radius: 16)
        XCTAssertNil(miss)

        let excluded = CanvasInteraction.snapTarget(at: CGPoint(x: 50, y: 20), excluding: "a", in: [a, b], radius: 16)
        XCTAssertNil(excluded)
    }

    func testNearlyAlignedDiamondToProcessOrthogonalEdgeSnapsStraight() {
        let diamond = Node(id: "n3", type: .decision, shape: .diamond, text: "库存足够？",
                           pos: Vec2(x: 16, y: 240), size: Size2(w: 144, h: 72))
        let edge = Edge(id: "e3", from: Endpoint(node: "n3", port: .e), to: Endpoint(node: "n4", port: .w), label: "是")
        let outline = Renderer.shapePaths(.diamond, in: diamond.rect.cgRect).outline
        for offset in [-10.0, -4, 0, 4, 10] {
            for x in [232.0, 499] {
                let process = Node(id: "n4", type: .process, text: "扣减库存",
                                   pos: Vec2(x: x, y: 252 + offset), size: Size2(w: 128, h: 48))
                let points = EdgeGeometry.polyline(for: edge, from: diamond, to: process)
                XCTAssertEqual(points.count, 2, "offset \(offset), x \(x)")
                XCTAssertLessThan(points[0].x, diamond.rect.cgRect.maxX)
                XCTAssertEqual(points[0].x, outline.boundingBoxOfPath.maxX, accuracy: 0.1)
                XCTAssertEqual(points[0].y, 276)
                XCTAssertEqual(points.last, CGPoint(x: x, y: 276))
            }
        }
    }

    func testHorizontalEdgeToCloudWithAutoTargetPortPointsRightNotDown() {
        let box = Node(id: "n1", type: .process, text: "", pos: Vec2(x: 0, y: 100), size: Size2(w: 100, h: 48))
        let edge = Edge(id: "e1", from: Endpoint(node: "n1", port: .e), to: Endpoint(node: "n2"))
        for y in [94.0, 98, 102, 106, 112] {
            for x in [260.0, 520] {
                let cloud = Node(id: "n2", type: .system, shape: .cloud, text: "",
                                 pos: Vec2(x: x, y: y), size: Size2(w: 120, h: 60))
                let points = EdgeGeometry.polyline(for: edge, from: box, to: cloud)
                let dir = EdgeGeometry.direction(from: points[points.count - 2], to: points[points.count - 1])
                XCTAssertGreaterThan(dir.dx, 0.99)
                XCTAssertEqual(dir.dy, 0, accuracy: 0.01)
                XCTAssertTrue(zip(points, points.dropFirst()).allSatisfy { segment in segment.0 != segment.1 })
            }
        }
    }

    func testExampleBranchArrowsEnterTheTopOfBothProcessNodes() throws {
        for shift in [Vec2.zero, Vec2(x: -160, y: 84), Vec2(x: 550.5, y: -200.5)] {
            var graph = FlowDocument.example.graph
            for index in graph.nodes.indices { graph.nodes[index].pos = graph.nodes[index].pos + shift }
            let decision = try XCTUnwrap(graph.node("n3"))
            for (targetID, exitSide) in [("n4", Port.w), ("n5", Port.e)] {
                let edge = try XCTUnwrap(graph.edges.first { $0.from.node == decision.id && $0.to.node == targetID })
                let target = try XCTUnwrap(graph.node(targetID))
                let points = EdgeGeometry.polyline(for: edge, from: decision, to: target)
                let last = try XCTUnwrap(points.last)
                XCTAssertEqual(points.first, EdgeGeometry.anchor(node: decision, port: exitSide, toward: target))
                XCTAssertEqual(last, EdgeGeometry.anchor(node: target, port: .n, toward: decision))
                let beforeTip = points[points.count - 2]
                XCTAssertEqual(beforeTip.x, last.x, accuracy: 0.01)
                XCTAssertGreaterThan(last.y - beforeTip.y, 8)
            }
        }
    }

    func testShortOrthogonalConnectorKeepsAnExplicitTargetPort() {
        let size = Size2(w: 100, h: 40)
        let source = Node(id: "source", type: .process, text: "", pos: .zero, size: size)
        let target = Node(id: "target", type: .process, text: "", pos: Vec2(x: 104, y: 56), size: size)
        let edge = Edge(id: "edge", from: Endpoint(node: source.id), to: Endpoint(node: target.id, port: .w))

        let route = EdgeGeometry.polyline(for: edge, from: source, to: target)
        XCTAssertEqual(route, [CGPoint(x: 50, y: 40), CGPoint(x: 50, y: 76), CGPoint(x: 104, y: 76)])
    }

    func testPlacementRectSupportsAnyDirectionSnappingAndSquareAspect() {
        let normal = CanvasInteraction.placementRect(
            from: CGPoint(x: 100, y: 100), to: CGPoint(x: 240, y: 180), shape: .roundRect, snapToGrid: false
        )
        XCTAssertEqual(normal, CGRect(x: 100, y: 100, width: 140, height: 80))

        let reversed = CanvasInteraction.placementRect(
            from: CGPoint(x: 200, y: 160), to: CGPoint(x: 100, y: 80), shape: .diamond, snapToGrid: false
        )
        XCTAssertEqual(reversed, CGRect(x: 100, y: 80, width: 100, height: 80))

        let tiny = CanvasInteraction.placementRect(
            from: CGPoint(x: 50, y: 50), to: CGPoint(x: 55, y: 55), shape: .rect, snapToGrid: false
        )
        XCTAssertEqual(tiny.width, 32)
        XCTAssertEqual(tiny.height, 24)

        let circle = CanvasInteraction.placementRect(
            from: CGPoint(x: 100, y: 100), to: CGPoint(x: 190, y: 140), shape: .circle, snapToGrid: false
        )
        XCTAssertEqual(circle.width, 90)
        XCTAssertEqual(circle.height, 90)

        let snapped = CanvasInteraction.placementRect(
            from: CGPoint(x: 13, y: 19), to: CGPoint(x: 99, y: 67), shape: .rect, snapToGrid: true
        )
        XCTAssertEqual(snapped.minX.truncatingRemainder(dividingBy: CanvasInteraction.gridStep), 0)
        XCTAssertEqual(snapped.minY.truncatingRemainder(dividingBy: CanvasInteraction.gridStep), 0)
        XCTAssertEqual(snapped.width.truncatingRemainder(dividingBy: CanvasInteraction.gridStep), 0)
        XCTAssertEqual(snapped.height.truncatingRemainder(dividingBy: CanvasInteraction.gridStep), 0)
    }

    func testSameSideEastToEastConnectorRoutesOutwardAndAvoidsIntermediateNodes() {
        // 复现用户场景：上方菱形右侧端口 -> 下方较窄结束节点右侧端口，中间有更宽的菱形和矩形节点。
        let topDiamond = Node(
            id: "n1", type: .decision, shape: .diamond, text: "病史是否有调整？",
            pos: Vec2(x: 100, y: 100), size: Size2(w: 200, h: 80)
        )
        let widerMidDiamond = Node(
            id: "n2", type: .decision, shape: .diamond, text: "是否创建修改任务？",
            pos: Vec2(x: 80, y: 240), size: Size2(w: 240, h: 90)
        )
        let midProcess = Node(
            id: "n3", type: .process, text: "创建重签任务提醒",
            pos: Vec2(x: 130, y: 380), size: Size2(w: 140, h: 48)
        )
        let endNode = Node(
            id: "n4", type: .actor, shape: .stadium, text: "结束",
            pos: Vec2(x: 160, y: 500), size: Size2(w: 80, h: 40)
        )
        let edge = Edge(id: "e1", from: Endpoint(node: "n1", port: .e), to: Endpoint(node: "n4", port: .e))
        let allNodes = [topDiamond, widerMidDiamond, midProcess, endNode]

        let points = EdgeGeometry.polyline(for: edge, from: topDiamond, to: endNode, obstacles: allNodes)
        XCTAssertEqual(points.count, 4)
        // 第一段必须向右走出，而不是往回穿入菱形内部
        XCTAssertGreaterThan(points[1].x, points[0].x)
        XCTAssertEqual(points[1].y, points[0].y, accuracy: 0.01)
        // 垂直走廊必须完全避开中间最宽菱形（maxX = 320）
        XCTAssertGreaterThan(points[1].x, widerMidDiamond.rect.cgRect.maxX)
        XCTAssertEqual(points[1].x, points[2].x, accuracy: 0.01)
        // 末段必须从右侧向左进入结束节点的东端口
        XCTAssertGreaterThan(points[2].x, points[3].x)
        XCTAssertEqual(points[2].y, points[3].y, accuracy: 0.01)
        // hitBounds 必须覆盖绕行后的外侧线段
        let bounds = EdgeGeometry.hitBounds(for: edge, points: points)
        XCTAssertTrue(bounds.contains(CGPoint(x: points[1].x, y: 300)))
    }

    func testStraightVerticalConnectorDetoursAroundIntermediateObstacle() {
        let top = Node(id: "n1", type: .process, text: "A", pos: Vec2(x: 100, y: 0), size: Size2(w: 100, h: 40))
        let middle = Node(id: "n2", type: .process, text: "B", pos: Vec2(x: 90, y: 120), size: Size2(w: 120, h: 40))
        let bottom = Node(id: "n3", type: .process, text: "C", pos: Vec2(x: 100, y: 240), size: Size2(w: 100, h: 40))
        let edge = Edge(id: "e1", from: Endpoint(node: "n1", port: .s), to: Endpoint(node: "n3", port: .n))

        let points = EdgeGeometry.polyline(for: edge, from: top, to: bottom, obstacles: [top, middle, bottom])
        XCTAssertEqual(points.count, 6)
        let corridorX = points[2].x
        XCTAssertTrue(corridorX > middle.rect.cgRect.maxX || corridorX < middle.rect.cgRect.minX)
    }

    func testManualEdgeSegmentDraggingPersistsWaypointsAndStaysOrthogonal() throws {
        let top = Node(id: "n1", type: .decision, shape: .diamond, text: "判断",
                       pos: Vec2(x: 100, y: 100), size: Size2(w: 160, h: 80))
        let bottom = Node(id: "n2", type: .actor, shape: .stadium, text: "结束",
                          pos: Vec2(x: 140, y: 340), size: Size2(w: 80, h: 40))
        var edge = Edge(id: "e1", from: Endpoint(node: "n1", port: .e), to: Endpoint(node: "n2", port: .e))

        let initial = EdgeGeometry.polyline(for: edge, from: top, to: bottom)
        let segments = EdgeGeometry.draggableSegments(for: edge, points: initial)
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0].orientation, .vertical)

        let hit = EdgeGeometry.segmentHit(at: segments[0].midpoint, for: edge, points: initial, tolerance: 6)
        XCTAssertEqual(hit, segments[0])

        let dragged = EdgeGeometry.waypointsByDraggingSegment(
            segments[0].segmentIndex, in: initial, fromPort: .e, toPort: .e, to: CGPoint(x: 420, y: 220)
        )
        edge.waypoints = dragged
        XCTAssertEqual(edge.waypoints, dragged)

        // 拖拽后路径中段位于 x = 420
        let routed = EdgeGeometry.polyline(for: edge, from: top, to: bottom)
        XCTAssertEqual(routed.count, 4)
        XCTAssertEqual(routed[1].x, 420, accuracy: 0.01)
        XCTAssertEqual(routed[2].x, 420, accuracy: 0.01)

        // 移动终点节点后，手动走廊仍停留在 x = 420 且与新端点保持正交
        var movedBottom = bottom
        movedBottom.pos.y = 400
        let afterMove = EdgeGeometry.polyline(for: edge, from: top, to: movedBottom)
        XCTAssertEqual(afterMove[1].x, 420, accuracy: 0.01)
        XCTAssertEqual(afterMove[2].x, 420, accuracy: 0.01)
        XCTAssertEqual(afterMove[2].y, afterMove[3].y, accuracy: 0.01)

        // 反转连线时 waypoints 顺序随之反转
        let graph = Graph(nodes: [top, bottom], edges: [edge])
        let reversed = try XCTUnwrap(GraphEditing.reverseEdgeEdit(id: "e1", in: graph, name: "Reverse"))
        XCTAssertEqual(reversed.after.edges[0].waypoints, Array(dragged.reversed()))

        // 同时平移起止节点时，waypoints 同步平移
        let movedBoth = GraphOperations.movingManually(
            ["n1": Vec2(x: 120, y: 110), "n2": Vec2(x: 160, y: 350)], in: graph
        )
        XCTAssertEqual(movedBoth.edges[0].waypoints?[0].x, dragged[0].x + 20)
        XCTAssertEqual(movedBoth.edges[0].waypoints?[0].y, dragged[0].y + 10)
    }

    func testDraggingTwoPointOrthogonalEdgeCreatesDetourWaypoints() {
        let points = [CGPoint(x: 150, y: 40), CGPoint(x: 150, y: 240)]
        let waypoints = EdgeGeometry.waypointsByDraggingSegment(
            0, in: points, fromPort: .s, toPort: .n, to: CGPoint(x: 260, y: 140)
        )
        XCTAssertEqual(waypoints.count, 4)
        XCTAssertEqual(waypoints[1].x, 260, accuracy: 0.01)
        XCTAssertEqual(waypoints[2].x, 260, accuracy: 0.01)
    }

    func testParallelSameSideConnectorsSeparateIntoNestedLanesWithoutCrowding() throws {
        let d1 = Node(id: "n1", type: .decision, shape: .diamond, text: "病史是否有调整？",
                      pos: Vec2(x: 100, y: 100), size: Size2(w: 180, h: 65))
        let d2 = Node(id: "n2", type: .decision, shape: .diamond, text: "是否创建修改任务？",
                      pos: Vec2(x: 90, y: 220), size: Size2(w: 200, h: 65))
        let d3 = Node(id: "n3", type: .decision, shape: .diamond, text: "是否已存在提醒任务？",
                      pos: Vec2(x: 82, y: 340), size: Size2(w: 216, h: 65))
        let p1 = Node(id: "n4", type: .process, text: "创建重签任务提醒",
                      pos: Vec2(x: 120, y: 460), size: Size2(w: 140, h: 36.5))
        let end = Node(id: "n5", type: .actor, shape: .stadium, text: "结束",
                       pos: Vec2(x: 150, y: 620), size: Size2(w: 80, h: 36.5))

        let eLong = Edge(id: "e1", from: Endpoint(node: "n1", port: .e), to: Endpoint(node: "n5", port: .e), label: "否")
        let eMid = Edge(id: "e2", from: Endpoint(node: "n2", port: .e), to: Endpoint(node: "n5", port: .e))
        let eShort = Edge(id: "e3", from: Endpoint(node: "n3", port: .e), to: Endpoint(node: "n4", port: .e), label: "是，更新任务")
        let graph = Graph(nodes: [d1, d2, d3, p1, end], edges: [eLong, eMid, eShort])

        let routes = EdgeGeometry.polylines(in: graph)
        let rShort = try XCTUnwrap(routes["e3"])
        let rMid = try XCTUnwrap(routes["e2"])
        let rLong = try XCTUnwrap(routes["e1"])

        // 三条同侧平行引线必须清晰分道，且短跨度在内侧、长跨度在外侧（避免交叉）
        XCTAssertGreaterThan(rShort[1].x, d3.rect.cgRect.maxX)
        XCTAssertGreaterThanOrEqual(rMid[1].x - rShort[1].x, 24)
        XCTAssertGreaterThanOrEqual(rLong[1].x - rMid[1].x, 24)
    }

    func testSegmentHandleAnchorAvoidsEdgeLabelsAndDropsWhenNoRoom() throws {
        let top = Node(id: "n1", type: .decision, shape: .diamond, text: "是否创建修改任务？",
                       pos: Vec2(x: 90, y: 100), size: Size2(w: 200, h: 65))
        let bottom = Node(id: "n2", type: .actor, shape: .stadium, text: "结束",
                          pos: Vec2(x: 150, y: 500), size: Size2(w: 80, h: 36))
        let labeledEdge = Edge(id: "e1", from: Endpoint(node: "n1", port: .e), to: Endpoint(node: "n2", port: .e), label: "否")
        let points = EdgeGeometry.polyline(for: labeledEdge, from: top, to: bottom)
        let segment = try XCTUnwrap(EdgeGeometry.draggableSegments(for: labeledEdge, points: points).first)

        // 无障碍物时保持在线段中点
        let unobstructed = try XCTUnwrap(EdgeGeometry.segmentHandleAnchor(
            for: segment, pillLength: 14, pillThickness: 5, avoiding: []
        ))
        XCTAssertEqual(unobstructed.x, segment.midpoint.x, accuracy: 0.01)
        XCTAssertEqual(unobstructed.y, segment.midpoint.y, accuracy: 0.01)

        // 有标签（如「否」）时沿线段平移避让，不与标签重叠
        let decorations = Renderer.edgeDecorationRects(for: labeledEdge, points: points)
        XCTAssertEqual(decorations.count, 1)
        let shifted = try XCTUnwrap(EdgeGeometry.segmentHandleAnchor(
            for: segment, pillLength: 14, pillThickness: 5, avoiding: decorations, clearance: 8
        ))
        XCTAssertEqual(shifted.x, segment.midpoint.x, accuracy: 0.01)
        let pillRect = CGRect(x: shifted.x - 2.5, y: shifted.y - 7, width: 5, height: 14)
        XCTAssertFalse(pillRect.insetBy(dx: -7.9, dy: -7.9).intersects(decorations[0]))

        // 水平线段同样避让中段标签
        let hSeg = EdgeGeometry.SegmentHandle(
            segmentIndex: 1, orientation: .horizontal,
            start: CGPoint(x: 100, y: 200), end: CGPoint(x: 340, y: 200)
        )
        let hLabel = CGRect(x: 200, y: 190, width: 40, height: 20)
        let hAnchor = try XCTUnwrap(EdgeGeometry.segmentHandleAnchor(
            for: hSeg, pillLength: 14, pillThickness: 5, avoiding: [hLabel], clearance: 8
        ))
        XCTAssertEqual(hAnchor.y, 200, accuracy: 0.01)
        let hPill = CGRect(x: hAnchor.x - 7, y: hAnchor.y - 2.5, width: 14, height: 5)
        XCTAssertFalse(hPill.insetBy(dx: -7.9, dy: -7.9).intersects(hLabel))

        // 线段过短且被标签完全占据时返回 nil，避免遮挡标签
        let shortSeg = EdgeGeometry.SegmentHandle(
            segmentIndex: 1, orientation: .vertical,
            start: CGPoint(x: 100, y: 100), end: CGPoint(x: 100, y: 136)
        )
        let bigLabel = CGRect(x: 80, y: 105, width: 40, height: 26)
        XCTAssertNil(EdgeGeometry.segmentHandleAnchor(
            for: shortSeg, pillLength: 14, pillThickness: 5, avoiding: [bigLabel], clearance: 8
        ))
    }

    func testSpeechBubbleTailFollowsNearestFlowchartNodeOnAllFourSides() throws {
        let box = Node(id: "p1", type: .process, text: "关联的病史确认单",
                       pos: Vec2(x: 100, y: 200), size: Size2(w: 160, h: 40))
        let farBox = Node(id: "p2", type: .process, text: "远端步骤",
                          pos: Vec2(x: 700, y: 200), size: Size2(w: 140, h: 40))
        let otherNote = Node(id: "n_other", type: .note, text: "另一条注释",
                             pos: Vec2(x: 280, y: 250), size: Size2(w: 120, h: 36))

        // 气泡在流程框右侧 → 尾巴朝左指向流程框
        let noteRight = Node(id: "n1", type: .note, text: "关联之前的继承病史单",
                             pos: Vec2(x: 280, y: 202), size: Size2(w: 160, h: 36))
        let targetRight = try XCTUnwrap(Renderer.speechBubbleTargetRect(for: noteRight, in: [box, farBox, otherNote, noteRight]))
        XCTAssertEqual(targetRight, box.rect.cgRect)
        let gLeft = Renderer.speechBubbleGeometry(in: noteRight.rect.cgRect, pointingAt: targetRight)
        XCTAssertEqual(gLeft.tailSide, .left)
        XCTAssertLessThan(gLeft.tailTip.x, noteRight.rect.cgRect.minX)

        // 气泡在流程框左侧 → 尾巴朝右
        let noteLeft = Node(id: "n2", type: .note, text: "左侧说明",
                            pos: Vec2(x: -80, y: 202), size: Size2(w: 150, h: 36))
        let gRight = Renderer.speechBubbleGeometry(in: noteLeft.rect.cgRect, pointingAt: box.rect.cgRect)
        XCTAssertEqual(gRight.tailSide, .right)
        XCTAssertGreaterThan(gRight.tailTip.x, noteLeft.rect.cgRect.maxX)

        // 气泡在流程框下方 → 尾巴朝上
        let noteBelow = Node(id: "n3", type: .note, text: "下方说明",
                             pos: Vec2(x: 110, y: 265), size: Size2(w: 140, h: 36))
        let gTop = Renderer.speechBubbleGeometry(in: noteBelow.rect.cgRect, pointingAt: box.rect.cgRect)
        XCTAssertEqual(gTop.tailSide, .top)
        XCTAssertLessThan(gTop.tailTip.y, noteBelow.rect.cgRect.minY)

        // 气泡在流程框上方 → 尾巴朝下
        let noteAbove = Node(id: "n4", type: .note, text: "上方说明",
                             pos: Vec2(x: 110, y: 135), size: Size2(w: 140, h: 36))
        let gBottom = Renderer.speechBubbleGeometry(in: noteAbove.rect.cgRect, pointingAt: box.rect.cgRect)
        XCTAssertEqual(gBottom.tailSide, .bottom)
        XCTAssertGreaterThan(gBottom.tailTip.y, noteAbove.rect.cgRect.maxY)

        // 图中没有流程框时回退到默认左下尾巴
        XCTAssertNil(Renderer.speechBubbleTargetRect(for: noteRight, in: [noteRight, otherNote]))
        let fallback = Renderer.speechBubbleGeometry(in: noteRight.rect.cgRect, pointingAt: nil)
        XCTAssertEqual(fallback.tailSide, .bottom)
        XCTAssertTrue(fallback.hasTail)

        // 路径包围盒与 SVG 导出同步反映左指尾巴
        let outline = Renderer.nodeOutline(for: noteRight, in: [box, noteRight])
        XCTAssertLessThan(outline.bounds.minX, noteRight.rect.cgRect.minX)
        let doc = FlowDocument(graph: Graph(nodes: [box, noteRight]))
        let svg = SVGExporter.svg(document: doc)
        XCTAssertTrue(svg.contains("L 273 "))
    }
}
