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

    // MARK: - Proven Invariants

    func testMermaidIdentifierIsInjectiveAndProducesValidIdentifiers() {
        let samples = ["a", "n1", "end", "subgraph", "fr_id_61", "fr_id_", "node with spaces", "中文", "a-b", "-a", "a-", ""]
        var seen: [String: String] = [:]
        for raw in samples {
            let encoded = MermaidExporter.identifier(raw)
            XCTAssertTrue(MermaidSource.validIdentifier(encoded), "encoded \(encoded) for \(raw)")
            if let existing = seen[encoded] {
                XCTAssertEqual(existing, raw, "collision between \(existing) and \(raw)")
            }
            seen[encoded] = raw
        }
    }

    func testNodeShapeV1CompatibilityAndLosslessRoundTrip() throws {
        let v1Shapes: Set<NodeShape> = [.roundRect, .rect, .diamond, .ellipse, .stadium, .note]
        for shape in NodeShape.allCases {
            var n = node("n1")
            n.shape = shape
            if let legacy = n.legacyShape {
                XCTAssertTrue(v1Shapes.contains(legacy), "\(shape) fell back to non-v1 \(legacy)")
            }
            let data = try FlowdocJSON.encode(FlowDocument(graph: Graph(nodes: [n])))
            let decoded = try FlowdocJSON.decode(data)
            XCTAssertEqual(decoded.graph.nodes[0].shape, shape)
        }
    }

    func testEdgeGeometryPolylineAlwaysReturnsAtLeastTwoPoints() {
        let from = Node(id: "n1", type: .process, shape: .diamond, text: "A", pos: .zero, size: Size2(w: 80, h: 40))
        let to = Node(id: "n2", type: .process, shape: .cloud, text: "B", pos: Vec2(x: 10, y: 10), size: Size2(w: 80, h: 40))
        for kind in EdgeKind.allCases {
            for p1 in Port.allCases {
                for p2 in Port.allCases {
                    let e = Edge(id: "e1", from: Endpoint(node: "n1", port: p1), to: Endpoint(node: "n2", port: p2), kind: kind)
                    let pts = EdgeGeometry.polyline(for: e, from: from, to: to)
                    XCTAssertGreaterThanOrEqual(pts.count, 2, "\(kind) \(p1)->\(p2)")
                }
            }
        }
    }

    func testViewStateClampedIsIdempotentAndAlwaysFinite() {
        let values: [Double] = [-Double.infinity, -100, 0, 0.05, 0.1, 1, 8, 99, .infinity, .nan]
        for z in values {
            for x in [0.0, -50.5, .infinity, -.infinity, .nan] {
                let c1 = ViewState(zoom: z, pan: Vec2(x: x, y: -x)).clamped()
                let c2 = c1.clamped()
                XCTAssertEqual(c1, c2)
                XCTAssertTrue(c1.zoom.isFinite && c1.zoom >= 0.1 && c1.zoom <= 8)
                XCTAssertTrue(c1.pan.x.isFinite && c1.pan.y.isFinite)
            }
        }
    }

    // MARK: - Additional Counterexamples to Implicit Invariants

    func testCounterexampleToDistributedPositionsKeepingLastEndpointFixed() {
        let a = Node(id: "a", type: .process, text: "A", pos: Vec2(x: 0, y: 0), size: Size2(w: 200, h: 40))
        let b = Node(id: "b", type: .process, text: "B", pos: Vec2(x: 50, y: 0), size: Size2(w: 20, h: 40))
        let c = Node(id: "c", type: .process, text: "C", pos: Vec2(x: 100, y: 0), size: Size2(w: 20, h: 40))
        let moved = Arranger.distributedPositions([a, b, c], axis: .horizontal)
        // Last node in x-order ("c") is moved from x=100 to x=180 because "a" defines maxEdge=200.
        XCTAssertEqual(moved["c"]?.x, 180)
    }

    func testCounterexampleToValidationCatchingNonFiniteSizeAndOneWayMembership() {
        let nanNode = Node(id: "n1", type: .process, text: "NaN", pos: .zero, size: Size2(w: .nan, h: 40), parent: "g1")
        let infNode = Node(id: "n2", type: .process, text: "Inf", pos: .zero, size: Size2(w: .infinity, h: 40))
        let g1 = Group(id: "g1", kind: .frame, children: ["n2", "n2"], bounds: Rect2(x: 0.1, y: 0, w: -20, h: 0))
        let doc = FlowDocument(graph: Graph(nodes: [nanNode, infNode], edges: [], groups: [g1]))
        XCTAssertTrue(DocumentValidator.issues(in: doc).isEmpty)
    }

    func testCounterexampleToGraphOverloadNextNodeIDAvoidingCrossTypeCollision() {
        let graph = Graph(nodes: [], edges: [], groups: [Group(id: "n1", kind: .group, children: [])])
        XCTAssertEqual(GraphEditing.nextNodeID(in: graph), "n1")
        XCTAssertEqual(GraphEditing.nextNodeID(in: FlowDocument(graph: graph)), "n2")
    }

    func testCounterexampleToMermaidRoundTripWithCarriageReturn() {
        let n = Node(id: "n1", type: .process, shape: .roundRect, text: "Line1\r\nLine2", pos: .zero, size: Size2(w: 80, h: 40))
        let exported = MermaidExporter.mermaid(document: FlowDocument(graph: Graph(nodes: [n])))
        XCTAssertThrowsError(try MermaidSource.parse(exported))
    }

    func testCounterexampleToMermaidProjectingDirectionWithoutExplicitHeaderDirection() throws {
        let raw = "flowchart\n  A --> B\n"
        let parsed = try MermaidSource.parse(raw)
        var before = parsed.document()
        MermaidCode.generated(for: before).install(in: &before)
        // Install raw source without explicit TD/LR
        before.ext["app.flowrr.mermaid"] = .object([
            "source": .string(raw),
            "edges": .array(before.graph.edges.map { .string($0.id) })
        ])
        var after = before
        after.layout?.direction = .LR
        let projected = try XCTUnwrap(MermaidCode.projecting(before, to: after, previous: parsed))
        XCTAssertEqual(projected.parsed.direction, .TB)
    }

    func testCounterexampleToDrawioImportRejectingNonFiniteGeometry() throws {
        let xml = """
        <mxfile><diagram><mxGraphModel><root>
          <mxCell id="0"/><mxCell id="1" parent="0"/>
          <mxCell id="2" value="Bad" vertex="1" parent="1">
            <mxGeometry x="NaN" y="0" width="inf" height="40" as="geometry"/>
          </mxCell>
        </root></mxGraphModel></diagram></mxfile>
        """
        let imported = try DrawioImporter.importDocument(from: Data(xml.utf8))
        let node = try XCTUnwrap(imported.document.graph.nodes.first)
        XCTAssertTrue(node.pos.x.isNaN)
        XCTAssertTrue(node.size.w.isInfinite)
    }

    func testCounterexampleToEdgeGeometryTrimmedSymmetryOnShortSegments() {
        let trimmed = EdgeGeometry.trimmed([CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0)], start: 8, end: 8)
        XCTAssertEqual(trimmed.first?.x, 2)
        XCTAssertEqual(trimmed.last?.x, 2)
    }

    func testCounterexampleToDocumentDiskStateBeyondFourInFlightWrites() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(FlowdocPackage.documentFileName)
        let d0 = Data("d0".utf8)
        let state = DocumentDiskState(source: d0)
        try d0.write(to: url)
        try state.attach(to: folder)
        let first = Data("v1".utf8)
        try state.prepareWrite(first)
        for i in 2...5 { try state.prepareWrite(Data("v\(i)".utf8)) }
        try first.write(to: url, options: .atomic)
        XCTAssertNotNil(try state.unrecognizedRevision())
    }

    func testCounterexampleToFlowdocUnknownFieldsPreservingNestedGeometryFields() throws {
        let raw = """
        {"version":1,"id":"FD186E0B-D7A0-406E-9FAA-6B577C7BD22E","ext":{},
         "graph":{"edges":[],"groups":[],"nodes":[
           {"id":"n1","type":"process","text":"A","pos":{"x":0,"y":0,"z":5},"size":{"w":80,"h":40}}
         ]}}
        """
        let doc = try FlowdocJSON.decode(Data(raw.utf8))
        let out = String(decoding: try FlowdocJSON.encode(doc), as: UTF8.self)
        XCTAssertFalse(out.contains("\"z\""))
    }

    func testCounterexampleToJSONWriterRejectingNonFiniteNumbers() {
        XCTAssertEqual(JSONWriter.string(from: .number(.nan)), "nan")
        XCTAssertEqual(JSONWriter.string(from: .number(.infinity)), "inf")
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
