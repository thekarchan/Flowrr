import XCTest
@testable import FlowrrKit

final class ArrangerTests: XCTestCase {
    private func node(_ id: String, x: Double, y: Double, w: Double = 100, h: Double = 40) -> Node {
        Node(id: id, type: .process, text: id, pos: Vec2(x: x, y: y), size: Size2(w: w, h: h))
    }

    func testAlignLeft() {
        let nodes = [node("n1", x: 10, y: 0), node("n2", x: 80, y: 100), node("n3", x: 40, y: 200)]
        let positions = Arranger.alignedPositions(nodes, axis: .left)
        XCTAssertEqual(positions["n2"]?.x, 10)
        XCTAssertEqual(positions["n3"]?.x, 10)
        XCTAssertNil(positions["n1"], "已经在最左的节点不需要移动")
    }

    func testAlignCenterXUsesSelectionBounds() {
        let nodes = [node("n1", x: 0, y: 0, w: 100), node("n2", x: 200, y: 0, w: 100)]
        let positions = Arranger.alignedPositions(nodes, axis: .centerX)
        // 包围盒 x:0...300，中心 150 → n1.x = 100，n2.x = 100
        XCTAssertEqual(positions["n1"]?.x, 100)
        XCTAssertEqual(positions["n2"]?.x, 100)
    }

    func testAlignNeedsTwoNodes() {
        let single = [node("n1", x: 0, y: 0)]
        XCTAssertTrue(Arranger.alignedPositions(single, axis: .left).isEmpty)
    }

    func testDistributeHorizontalEqualGaps() {
        let nodes = [
            node("n1", x: 0, y: 0, w: 100),
            node("n2", x: 120, y: 0, w: 100),
            node("n3", x: 500, y: 0, w: 100)
        ]
        let positions = Arranger.distributedPositions(nodes, axis: .horizontal)
        // 跨度 0...600，总宽 300，间隙 (600-300)/2 = 150 → n2.x = 250
        XCTAssertEqual(positions["n2"]?.x, 250)
        XCTAssertNil(positions["n1"])
        XCTAssertNil(positions["n3"])
    }

    func testDistributeNeedsThreeNodes() {
        let pair = [node("n1", x: 0, y: 0), node("n2", x: 100, y: 0)]
        XCTAssertTrue(Arranger.distributedPositions(pair, axis: .horizontal).isEmpty)
    }

    func testMoveCommandUsesProvidedName() {
        let graph = Graph(nodes: [node("n1", x: 0, y: 0), node("n2", x: 10, y: 0)], edges: [], groups: [])
        let command = Arranger.moveCommand(for: ["n2": Vec2(x: 0, y: 0)], in: graph, name: "左对齐")
        XCTAssertEqual(command?.name, "左对齐")
    }
}
