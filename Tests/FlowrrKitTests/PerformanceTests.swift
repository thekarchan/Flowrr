import XCTest
@testable import FlowrrKit

final class PerformanceTests: XCTestCase {
    private func hundredNodeDocument() -> FlowDocument {
        var nodes: [Node] = []
        var edges: [Edge] = []
        for index in 1...100 {
            let text = "步骤 \(index)"
            nodes.append(
                Node(
                    id: "n\(index)",
                    type: .process,
                    text: text,
                    pos: Vec2(x: Double(index % 10) * 180, y: Double(index / 10) * 120),
                    size: TextMeasurer.measure(text: text)
                )
            )
            if index > 1 {
                edges.append(
                    Edge(id: "e\(index - 1)", from: Endpoint(node: "n\(index - 1)"), to: Endpoint(node: "n\(index)"))
                )
            }
        }
        return FlowDocument(graph: Graph(nodes: nodes, edges: edges, groups: []))
    }

    func testHundredNodesEncodeDecodeBudget() throws {
        let document = hundredNodeDocument()

        let encodeStart = CFAbsoluteTimeGetCurrent()
        let data = try FlowdocJSON.encode(document)
        let encodeTime = CFAbsoluteTimeGetCurrent() - encodeStart

        let decodeStart = CFAbsoluteTimeGetCurrent()
        let decoded = try FlowdocJSON.decode(data)
        let decodeTime = CFAbsoluteTimeGetCurrent() - decodeStart

        XCTAssertLessThan(data.count, 120_000, "100 节点 document.json 应小于 120KB")
        XCTAssertLessThan(encodeTime, 0.5, "编码应远低于 500ms")
        XCTAssertLessThan(decodeTime, 0.2, "解码应远低于 200ms")
        XCTAssertEqual(decoded.graph.nodes.count, 100)
    }

    func testLayoutHundredNodesBudget() {
        let document = hundredNodeDocument()
        let start = CFAbsoluteTimeGetCurrent()
        let positions = LayeredLayout.positions(for: document.graph)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertEqual(positions.count, 100)
        XCTAssertLessThan(elapsed, 0.5)
    }
}
