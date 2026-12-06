import XCTest
@testable import FlowrrKit

final class LayeredLayoutTests: XCTestCase {
    private func node(_ id: String, _ x: Double = 0, _ y: Double = 0) -> Node {
        Node(id: id, type: .process, text: id, pos: Vec2(x: x, y: y), size: Size2(w: 100, h: 40))
    }

    private func edge(_ id: String, _ from: String, _ to: String) -> Edge {
        Edge(id: id, from: Endpoint(node: from), to: Endpoint(node: to))
    }

    func testChainGoesTopToBottom() {
        let graph = Graph(
            nodes: [node("n1"), node("n2"), node("n3")],
            edges: [edge("e1", "n1", "n2"), edge("e2", "n2", "n3")],
            groups: []
        )
        let positions = LayeredLayout.positions(for: graph)
        let n1 = try! XCTUnwrap(positions["n1"])
        let n2 = try! XCTUnwrap(positions["n2"])
        let n3 = try! XCTUnwrap(positions["n3"])

        XCTAssertLessThan(n1.y, n2.y)
        XCTAssertLessThan(n2.y, n3.y)
        XCTAssertEqual(n1.x, n2.x, accuracy: 0.5, "同宽节点应水平居中对齐")
    }

    func testDiamondPutsBranchesOnSameLayer() {
        let graph = Graph(
            nodes: [node("n1"), node("n2"), node("n3"), node("n4")],
            edges: [
                edge("e1", "n1", "n2"),
                edge("e2", "n1", "n3"),
                edge("e3", "n2", "n4"),
                edge("e4", "n3", "n4")
            ],
            groups: []
        )
        let positions = LayeredLayout.positions(for: graph)
        let n2 = try! XCTUnwrap(positions["n2"])
        let n3 = try! XCTUnwrap(positions["n3"])
        let n4 = try! XCTUnwrap(positions["n4"])

        XCTAssertEqual(n2.y, n3.y, accuracy: 0.5, "同层节点 y 相同")
        XCTAssertNotEqual(n2.x, n3.x, "同层节点要并排，不能重叠")
        XCTAssertGreaterThan(n4.y, n2.y)
    }

    func testPinnedNodesAreNotMoved() {
        var pinned = node("n1")
        pinned.pinned = true
        let graph = Graph(
            nodes: [pinned, node("n2")],
            edges: [edge("e1", "n1", "n2")],
            groups: []
        )
        let positions = LayeredLayout.positions(for: graph)
        XCTAssertNil(positions["n1"], "pinned 节点不参与自动布局")
        XCTAssertNotNil(positions["n2"])
    }

    func testCycleTerminates() {
        let graph = Graph(
            nodes: [node("n1"), node("n2")],
            edges: [edge("e1", "n1", "n2"), edge("e2", "n2", "n1")],
            groups: []
        )
        let positions = LayeredLayout.positions(for: graph)
        XCTAssertEqual(positions.count, 2)
        for position in positions.values {
            XCTAssertTrue(position.x.isFinite && position.y.isFinite)
        }
    }

    func testLeftToRightDirection() {
        let graph = Graph(
            nodes: [node("n1"), node("n2")],
            edges: [edge("e1", "n1", "n2")],
            groups: []
        )
        let positions = LayeredLayout.positions(for: graph, options: LayoutOptions(direction: .LR))
        let n1 = try! XCTUnwrap(positions["n1"])
        let n2 = try! XCTUnwrap(positions["n2"])
        XCTAssertLessThan(n1.x, n2.x)
    }
}
