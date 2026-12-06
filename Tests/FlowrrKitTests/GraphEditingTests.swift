import XCTest
@testable import FlowrrKit

final class GraphEditingTests: XCTestCase {
    func testInspectorShapeAndPositionPreserveTypeAndRoundTripThroughUndo() throws {
        let original = Node(id: "n1", type: .decision, text: "Yes?", pos: .zero, size: Size2(w: 80, h: 40))
        var document = FlowDocument(graph: Graph(nodes: [original]))
        let shape = try XCTUnwrap(GraphEditing.nodeShapeEdit(.ellipse, id: "n1", in: document.graph, name: "Shape"))
        shape.apply(to: &document)
        let move = try XCTUnwrap(GraphEditing.nodePositionEdit(
            Vec2(x: 10.24, y: -2.26), id: "n1", in: document.graph, name: "Move"
        ))
        move.apply(to: &document)
        XCTAssertEqual(document.graph.node("n1")?.type, .decision)
        XCTAssertEqual(document.graph.node("n1")?.effectiveShape, .ellipse)
        XCTAssertEqual(document.graph.node("n1")?.pos, Vec2(x: 10, y: -2.5))
        XCTAssertNil(GraphEditing.nodePositionEdit(Vec2(x: .infinity, y: 0), id: "n1", in: document.graph, name: "Move"))

        move.revert(in: &document)
        shape.revert(in: &document)
        XCTAssertEqual(document.graph.nodes, [original])
        shape.apply(to: &document)
        move.apply(to: &document)
        XCTAssertEqual(document.graph.node("n1")?.pos, Vec2(x: 10, y: -2.5))
    }
    func testContinuingCommitsTextAndCreatesTheNextNodeInOneGraph() throws {
        let start = Node(id: "n1", type: .process, text: "", pos: .zero, size: Size2(w: 80, h: 40))
        var document = FlowDocument(graph: Graph(nodes: [start]))
        var id = start.id
        for index in 1...19 {
            let result = try XCTUnwrap(GraphEditing.continuing(
                from: id, committing: "Step \(index) 简体 繁體", sibling: false, in: document
            ))
            XCTAssertTrue(result.createdNode)
            XCTAssertEqual(result.graph.node(id)?.text, "Step \(index) 简体 繁體")
            XCTAssertEqual(result.graph.edges.last?.to.node, result.next.id)
            GraphEdit(name: "续写节点", before: document.graph, after: result.graph).apply(to: &document)
            id = result.next.id
        }
        XCTAssertEqual(document.graph.nodes.count, 20)
        XCTAssertEqual(document.graph.edges.count, 19)
        XCTAssertEqual(document.graph.nodes.first?.text, "Step 1 简体 繁體")
        XCTAssertEqual(document.graph.nodes[18].text, "Step 19 简体 繁體")
    }
    func testDeletedAndUndoneIDsStayReservedAfterReopening() throws {
        var document = FlowDocument.starter
        let original = document.graph
        let deletion = GraphEdit(
            name: "删除节点", before: original,
            after: GraphOperations.deleting(nodeIDs: ["n2"], in: original)
        )
        deletion.apply(to: &document)
        document = try FlowdocJSON.decode(FlowdocJSON.encode(document))
        XCTAssertEqual(GraphEditing.nextNodeID(in: document), "n3")
        XCTAssertEqual(GraphEditing.nextEdgeID(in: document), "e2")

        deletion.revert(in: &document)
        let added = Node(id: "n3", type: .process, text: "", pos: .zero, size: Size2(w: 80, h: 40))
        let creation = GraphEdit(name: "新建节点", before: document.graph,
                                 after: GraphEditing.addingNode(added, in: document.graph))
        creation.apply(to: &document)
        creation.revert(in: &document)
        XCTAssertEqual(GraphEditing.nextNodeID(in: document), "n4")
    }

    func testVeryLargeNumericIDDoesNotOverflow() {
        let node = Node(id: "n999999999999999999999", type: .process, text: "",
                        pos: .zero, size: Size2(w: 80, h: 40))
        XCTAssertEqual(GraphEditing.nextNodeID(in: Graph(nodes: [node])), "n1000000000000000000000")
    }

    func testContinuationSkipsOccupiedSpaceAndKeepsGroupMembership() {
        let size = Size2(w: 80, h: 40)
        let first = Node(id: "n1", type: .process, text: "", pos: .zero, size: size, parent: "g1")
        let below = Node(id: "n2", type: .process, text: "", pos: Vec2(x: 0, y: 104), size: size)
        let beside = Node(id: "n3", type: .process, text: "", pos: Vec2(x: 144, y: 0), size: size)
        let graph = Graph(nodes: [first, below, beside], groups: [Group(id: "g1", kind: .group, children: ["n1"])])
        XCTAssertEqual(GraphEditing.continuationPosition(after: first, size: size, in: graph, sibling: false),
                       Vec2(x: 0, y: 208))
        XCTAssertEqual(GraphEditing.continuationPosition(after: first, size: size, in: graph, sibling: true),
                       Vec2(x: 288, y: 0))
        let next = Node(id: "n4", type: .process, text: "", pos: .zero, size: size, parent: "g1")
        XCTAssertEqual(GraphEditing.addingNode(next, in: graph).groups[0].children, ["n1", "n4"])
    }
    func testNextNodeIDIsMonotonic() {
        var document = FlowDocument.starter
        XCTAssertEqual(GraphEditing.nextNodeID(in: document.graph), "n3")

        // 删掉 n1 之后不能复用 id
        document.graph = GraphOperations.deleting(nodeIDs: ["n1"], in: document.graph)
        XCTAssertEqual(GraphEditing.nextNodeID(in: document.graph), "n3")
    }

    func testNextEdgeID() {
        let document = FlowDocument.starter
        XCTAssertEqual(GraphEditing.nextEdgeID(in: document.graph), "e2")
    }

    func testSuccessorFollowsOutgoingEdge() {
        let document = FlowDocument.starter
        XCTAssertEqual(GraphEditing.successor(of: "n1", in: document.graph), "n2")
        XCTAssertNil(GraphEditing.successor(of: "n2", in: document.graph))
    }

    func testConnectionCandidatesExcludeSource() {
        let document = FlowDocument.starter
        XCTAssertEqual(GraphEditing.connectionCandidates(from: "n1", in: document.graph), ["n2"])
        XCTAssertEqual(GraphEditing.connectionCandidates(from: "n2", in: document.graph), ["n1"])
    }

    func testAddingNodeAndEdge() {
        var document = FlowDocument.starter
        let node = Node(id: "n3", type: .decision, text: "库存足够？", pos: Vec2(x: 0, y: 320), size: Size2(w: 120, h: 48))
        document.graph = GraphEditing.addingNode(node, in: document.graph)
        XCTAssertNotNil(document.graph.node("n3"))

        let edge = Edge(id: "e2", from: Endpoint(node: "n2"), to: Endpoint(node: "n3"))
        document.graph = GraphEditing.addingEdge(edge, in: document.graph)
        XCTAssertEqual(document.graph.edges.count, 2)
        XCTAssertEqual(GraphEditing.successor(of: "n2", in: document.graph), "n3")
    }

    func testNudgeEditMovesSelectedNodesAndGroupsByOneOrTenPoints() throws {
        var document = FlowDocument.starter
        let original = try XCTUnwrap(document.graph.node("n1"))

        let nudge1 = try XCTUnwrap(GraphEditing.nudgeEdit(selection: ["n1"], by: Vec2(x: 1, y: 0), in: document.graph))
        nudge1.apply(to: &document)
        XCTAssertEqual(document.graph.node("n1")?.pos, Vec2(x: original.pos.x + 1, y: original.pos.y))
        XCTAssertEqual(document.graph.node("n1")?.pinned, true)

        let nudge10 = try XCTUnwrap(GraphEditing.nudgeEdit(selection: ["n1"], by: Vec2(x: 0, y: -10), in: document.graph))
        nudge10.apply(to: &document)
        XCTAssertEqual(document.graph.node("n1")?.pos, Vec2(x: original.pos.x + 1, y: original.pos.y - 10))

        nudge10.revert(in: &document)
        nudge1.revert(in: &document)
        XCTAssertEqual(document.graph.node("n1")?.pos, original.pos)

        let group = Group(id: "g1", kind: .group, title: "组", children: ["n1", "n2"], bounds: Rect2(x: 40, y: 40, w: 200, h: 200))
        document.graph.groups.append(group)
        let n2Before = try XCTUnwrap(document.graph.node("n2")).pos
        let groupNudge = try XCTUnwrap(GraphEditing.nudgeEdit(selection: ["g1"], by: Vec2(x: 10, y: 10), in: document.graph))
        groupNudge.apply(to: &document)
        XCTAssertEqual(document.graph.node("n1")?.pos, Vec2(x: original.pos.x + 10, y: original.pos.y + 10))
        XCTAssertEqual(document.graph.node("n2")?.pos, Vec2(x: n2Before.x + 10, y: n2Before.y + 10))
        XCTAssertEqual(document.graph.groups.first?.bounds, Rect2(x: 50, y: 50, w: 200, h: 200))

        XCTAssertNil(GraphEditing.nudgeEdit(selection: [], by: Vec2(x: 1, y: 0), in: document.graph))
        XCTAssertNil(GraphEditing.nudgeEdit(selection: ["e1"], by: Vec2(x: 1, y: 0), in: document.graph))
    }
}
