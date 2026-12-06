import XCTest
@testable import FlowrrKit

final class GraphInvariantTests: XCTestCase {
    func testLayoutMatchesPreviousRelaxationAcrossEveryThreeNodeGraph() {
        let nodes = (0..<3).map { node("n\($0)") }
        let candidates = nodes.flatMap { from in nodes.map { (from.id, $0.id) } }
        for mask in 0..<(1 << candidates.count) {
            let edges = candidates.enumerated().compactMap { index, pair in
                mask & (1 << index) == 0 ? nil : edge("e\(index)", pair.0, pair.1)
            }
            for ordered in [edges, Array(edges.reversed()), edges + edges.prefix(1)] {
                let input = ordered + [edge("missing", "n0", "absent")]
                XCTAssertEqual(
                    LayeredLayout.assignLayers(nodes: nodes, edges: input),
                    previousLayers(nodes: nodes, edges: input),
                    "edge mask \(mask), order \(input.map(\.id))"
                )
            }
        }
        let duplicateNodes = nodes + [nodes[0]]
        let cycle = [edge("e1", "n0", "n1"), edge("e2", "n1", "n0")]
        XCTAssertEqual(LayeredLayout.assignLayers(nodes: duplicateNodes, edges: cycle),
                       previousLayers(nodes: duplicateNodes, edges: cycle))
    }

    func testTraceUsesCanonicalColorsForEveryReachableEdge() {
        let nodes = (0..<3).map { node("n\($0)") }
        let candidates = nodes.flatMap { from in nodes.map { (from.id, $0.id) } }
        for mask in 0..<(1 << candidates.count) {
            let edges = candidates.enumerated().compactMap { index, pair in
                mask & (1 << index) == 0 ? nil : edge("e\(index)", pair.0, pair.1)
            }
            let graph = Graph(nodes: nodes, edges: edges + [edge("missing", "n0", "absent")])
            let colors = FlowTrace.allBranches(in: graph)
            XCTAssertEqual(Set(colors.keys), Set(edges.map(\.id)), "edge mask \(mask)")
            for root in nodes {
                var reached: Set<String> = [root.id]
                for _ in nodes {
                    for edge in edges where reached.contains(edge.from.node) { reached.insert(edge.to.node) }
                }
                let reachable = Set(edges.filter { reached.contains($0.from.node) }.map(\.id))
                XCTAssertEqual(FlowTrace.branches(for: [root.id], in: graph), colors.filter { reachable.contains($0.key) },
                               "edge mask \(mask), root \(root.id)")
            }
        }
    }

    func testPastingUsesSequentialIdsWithCrossTypeAndRetiredReservations() throws {
        for digits in ["9", "99", "999999999999999999999"] {
            for count in [1, 2, 5, 12] {
                let destination = FlowDocument(
                    graph: Graph(nodes: [node("e" + digits), node("g" + digits)],
                                 edges: [edge("n" + digits, "e" + digits, "g" + digits)]),
                    ext: ["app.flowrr.retiredIDs": .array([.string("n" + digits + "9"), .string("g0"), .string("e01")])]
                )
                let nodes = (0..<count).map { index in
                    node("node\(index)", at: Vec2(x: Double(index) * 90, y: 0), parent: "group\(index)")
                }
                let edges = nodes.dropFirst().enumerated().map { index, node in
                    edge("edge\(index)", nodes[index].id, node.id)
                }
                let groups = nodes.enumerated().map { index, node in
                    Group(id: "group\(index)", kind: .group, children: [node.id])
                }
                let fragment = Graph(nodes: nodes, edges: edges + [
                    edge("self", nodes[0].id, nodes[0].id), edge("bad", nodes[0].id, "absent")
                ], groups: groups)
                let result = GraphClipboard.inserting(fragment, in: destination, at: .zero)
                var expected = destination
                for original in nodes {
                    var copy = original
                    copy.id = GraphEditing.nextNodeID(in: expected)
                    expected.graph.nodes.append(copy)
                }
                for original in groups {
                    var copy = original
                    copy.id = GraphEditing.nextGroupID(in: expected)
                    expected.graph.groups.append(copy)
                }
                for original in edges {
                    var copy = original
                    copy.id = GraphEditing.nextEdgeID(in: expected)
                    expected.graph.edges.append(copy)
                }
                let pastedNodes = Array(result.graph.nodes.dropFirst(destination.graph.nodes.count))
                let pastedGroups = result.graph.groups
                let pastedEdges = Array(result.graph.edges.dropFirst())
                XCTAssertEqual(result.graph.nodes.map(\.id), expected.graph.nodes.map(\.id))
                XCTAssertEqual(pastedGroups.map(\.id), expected.graph.groups.map(\.id))
                XCTAssertEqual(result.graph.edges.map(\.id), expected.graph.edges.map(\.id))
                XCTAssertEqual(pastedNodes.compactMap(\.parent), pastedGroups.map(\.id))
                XCTAssertEqual(pastedGroups.flatMap(\.children), pastedNodes.map(\.id))
                XCTAssertEqual(pastedEdges.map(\.from.node), pastedNodes.dropLast().map(\.id))
                XCTAssertEqual(pastedEdges.map(\.to.node), pastedNodes.dropFirst().map(\.id))
                XCTAssertEqual(result.selection, Set(pastedGroups.map(\.id)))
                XCTAssertTrue(DocumentValidator.issues(in: FlowDocument(graph: result.graph)).isEmpty)
            }
        }
    }

    func testDeletionRemovesIncidentEdgesAndMembershipForEverySubset() {
        let nodes = (0..<4).map { node("n\($0)", parent: "g1") }
        let edges = nodes.enumerated().flatMap { index, source in
            nodes.dropFirst(index + 1).map { edge("\(source.id)-\($0.id)", source.id, $0.id) }
        }
        let graph = Graph(nodes: nodes, edges: edges, groups: [Group(id: "g1", kind: .group, children: nodes.map(\.id))])
        for mask in 0..<(1 << nodes.count) {
            let surviving = nodes.enumerated().filter { mask & (1 << $0.offset) == 0 }.map(\.element)
            let children = surviving.map(\.id)
            let result = GraphOperations.deleting(nodeIDs: Set(nodes.map(\.id)).subtracting(children), in: graph)
            XCTAssertEqual(result.nodes, surviving)
            XCTAssertEqual(result.groups[0].children, children)
            XCTAssertEqual(result.edges, edges.filter { children.contains($0.from.node) && children.contains($0.to.node) })
        }
    }

    func testMovingGroupChildrenExpandsEverySideAndKeepsTitleClear() throws {
        let member = node("n1", parent: "g1")
        let saved = Rect2(x: -30, y: -40, w: 160, h: 130)
        let group = Group(id: "g1", kind: .group, title: "Outer", children: [member.id], bounds: saved)
        let graph = Graph(nodes: [member], groups: [group])
        for x in [-256.0, -48, 0, 64, 256] {
            for y in [-256.0, -48, 0, 64, 256] {
                let moved = GraphOperations.movingManually([member.id: Vec2(x: x, y: y)], in: graph)
                let bounds = try XCTUnwrap(GraphGrouping.bounds(of: group, in: moved))
                let rect = moved.nodes[0].rect.cgRect
                XCTAssertTrue(bounds.contains(saved.cgRect))
                XCTAssertTrue(bounds.contains(rect.insetBy(dx: -16, dy: -16)))
                XCTAssertLessThan(GraphGrouping.titleRect(in: bounds).maxY, rect.minY)
                XCTAssertEqual(moved.groups[0].bounds, saved)
            }
        }
    }

    func testCenteredTextEditsRoundTripOnTheDocumentGrid() {
        for x in [-1000.5, -0.5, 0, 0.5, 97] {
            for startWidth in [48.0, 83.5, 189] {
                for endWidth in [48.0, 123.5, 341] {
                    var original = node("n1", at: Vec2(x: x, y: -1.5))
                    original.size.w = startWidth
                    var document = FlowDocument(graph: Graph(nodes: [original]))
                    let edit = SetNodeText(nodeID: original.id, oldText: original.text, newText: "修改🙂",
                                           oldSize: original.size, newSize: Size2(w: endWidth, h: 96))
                    edit.apply(to: &document)
                    XCTAssertEqual(document.graph.nodes[0].rect.cgRect.midX, original.rect.cgRect.midX, accuracy: 0.25)
                    XCTAssertEqual(document.graph.nodes[0].pos.y, original.pos.y)
                    edit.revert(in: &document)
                    XCTAssertEqual(document.graph.nodes, [original])
                }
            }
        }
    }

    func testCounterexamplesToExactUndoAndUniqueGroupOwnership() throws {
        var original = node("n1", at: Vec2(x: 0.1, y: 0), parent: "g1")
        original.size.w = 80
        let groups = ["g1", "g2"].map { Group(id: $0, kind: .group, children: [original.id]) }
        var document = FlowDocument(graph: Graph(nodes: [original], groups: groups))
        let edit = SetNodeText(nodeID: original.id, oldText: original.text, newText: "Different",
                               oldSize: original.size, newSize: Size2(w: 81, h: 40))
        edit.apply(to: &document)
        edit.revert(in: &document)
        // Off-grid doubles round during addition. The v1 file boundary normalizes them.
        XCTAssertNotEqual(document.graph.nodes[0].pos.x, original.pos.x)
        let reopened = try FlowdocJSON.decode(FlowdocJSON.encode(document))
        // Validation accepts two groups listing the same node even when Node.parent names just one.
        XCTAssertEqual(reopened.graph.groups.filter { $0.children.contains(original.id) }.count, 2)
        XCTAssertTrue(DocumentValidator.issues(in: reopened).isEmpty)
    }

    func testCounterexampleToExactCenterWhenWidthChangesByHalfAPoint() {
        let original = node("n1")
        var document = FlowDocument(graph: Graph(nodes: [original]))
        SetNodeText(nodeID: original.id, oldText: original.text, newText: "Different",
                    oldSize: original.size, newSize: Size2(w: 80.5, h: 40)).apply(to: &document)
        XCTAssertEqual(document.graph.nodes[0].rect.cgRect.midX - original.rect.cgRect.midX, -0.25)
    }

    func testCounterexampleToRetiringCustomIdsWithAnotherEntityPrefix() {
        let nodes = [node("n1"), node("n2")]
        var document = FlowDocument(graph: Graph(nodes: nodes, edges: [edge("n3", "n1", "n2")]))
        XCTAssertEqual(GraphEditing.nextNodeID(in: document), "n4")
        GraphEdit(name: "Delete", before: document.graph, after: Graph(nodes: nodes)).apply(to: &document)
        XCTAssertEqual(GraphEditing.nextNodeID(in: document), "n3")
    }

    func testCounterexampleToGroupingAndUngroupingPreservingSiblingOrder() throws {
        let nodes = (0..<3).map { node("n\($0)", parent: "g1") }
        let group = Group(id: "g1", kind: .group, children: nodes.map(\.id))
        let graph = Graph(nodes: nodes, groups: [group])
        let grouped = try XCTUnwrap(GraphGrouping.grouping(["n0", "n2"], as: .group, in: FlowDocument(graph: graph)))
        let ungrouped = GraphGrouping.ungrouping([grouped.id], in: grouped.graph)
        XCTAssertEqual(ungrouped.nodes, nodes)
        XCTAssertEqual(ungrouped.groups[0].children, ["n0", "n2", "n1"])
    }

    private func node(_ id: String, at position: Vec2 = .zero, parent: String? = nil) -> Node {
        Node(id: id, type: .process, text: id, pos: position, size: Size2(w: 80, h: 40), parent: parent)
    }

    private func edge(_ id: String, _ from: String, _ to: String) -> Edge {
        Edge(id: id, from: Endpoint(node: from), to: Endpoint(node: to))
    }

    private func previousLayers(nodes: [Node], edges: [Edge]) -> [String: Int] {
        var layers = Dictionary(nodes.map { ($0.id, 0) }, uniquingKeysWith: { first, _ in first })
        for _ in nodes {
            var changed = false
            for edge in edges {
                guard let from = layers[edge.from.node], let to = layers[edge.to.node],
                      from + 1 < nodes.count, from + 1 > to else { continue }
                layers[edge.to.node] = from + 1
                changed = true
            }
            if !changed { break }
        }
        return layers
    }
}
