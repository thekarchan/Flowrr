import XCTest
@testable import FlowrrKit

final class FlowTraceTests: XCTestCase {
    func testDistinctBranchesKeepTheirColorUntilTheyShareAPath() {
        let graph = makeGraph([
            ("before", "upstream", "root"),
            ("left", "root", "left"), ("right", "root", "right"),
            ("continue-left", "left", "left-child"), ("left-to-join", "left-child", "join"),
            ("right-to-join", "right", "join"), ("shared", "join", "end"),
            ("unrelated", "external", "join")
        ])
        let fromRoot = FlowTrace.branches(for: ["root"], in: graph)
        let fromRight = FlowTrace.branches(for: ["right"], in: graph)
        let fromUpstream = FlowTrace.branches(for: ["upstream"], in: graph)

        XCTAssertEqual(Set(fromRoot.keys), ["left", "continue-left", "left-to-join", "right", "right-to-join", "shared"])
        XCTAssertEqual(fromRoot["left"], fromRoot["continue-left"])
        XCTAssertEqual(fromRoot["left"], fromRoot["left-to-join"])
        XCTAssertEqual(fromRoot["right"], fromRoot["right-to-join"])
        XCTAssertNotEqual(fromRoot["left"], fromRoot["right"])
        XCTAssertEqual(fromRoot["shared"], .shared)

        // 切换选中节点后，同一条路线的蚂蚁线颜色必须保持一致，不随选中节点变化。
        XCTAssertEqual(Set(fromRight.keys), ["right-to-join", "shared"])
        XCTAssertEqual(fromRight["right-to-join"], fromRoot["right-to-join"])
        XCTAssertEqual(fromRight["shared"], fromRoot["shared"])
        for (edgeID, branch) in fromRoot {
            XCTAssertEqual(fromUpstream[edgeID], branch)
        }
    }

    func testCyclesParallelEdgesAndDanglingTargets() {
        var graph = makeGraph([
            ("start", "root", "a"), ("parallel", "root", "a"), ("other", "root", "c"),
            ("forward", "a", "b"), ("cycle", "b", "a"), ("return", "b", "root"),
            ("stay", "root", "root")
        ])
        graph.edges.insert(Edge(id: "dangling", from: Endpoint(node: "root"), to: Endpoint(node: "missing")), at: 0)
        let fromRoot = FlowTrace.branches(for: ["root"], in: graph)
        XCTAssertEqual(Set(fromRoot.keys), ["start", "parallel", "other", "stay", "forward", "cycle", "return"])
        XCTAssertNil(fromRoot["dangling"])
        XCTAssertNotEqual(fromRoot["start"], fromRoot["parallel"])
        XCTAssertNotEqual(fromRoot["start"], fromRoot["other"])
        XCTAssertEqual(fromRoot["forward"], .shared)
        XCTAssertEqual(fromRoot["cycle"], .shared)
        XCTAssertEqual(fromRoot["return"], .shared)

        // 从环路中的其他节点选中时，共享边颜色保持一致
        let fromA = FlowTrace.branches(for: ["a"], in: graph)
        XCTAssertEqual(fromA["forward"], fromRoot["forward"])
        XCTAssertEqual(fromA["cycle"], fromRoot["cycle"])

        XCTAssertTrue(FlowTrace.branches(for: [], in: graph).isEmpty)
        XCTAssertTrue(FlowTrace.branches(for: ["root", "a"], in: graph).isEmpty)
        XCTAssertTrue(FlowTrace.branches(for: ["start"], in: graph).isEmpty)
        XCTAssertTrue(FlowTrace.branches(for: ["c"], in: graph).isEmpty)
    }

    func testDownstreamDecisionForkAssignsDistinctMacaronBranchColors() {
        let graph = makeGraph([
            ("stem", "root", "decision"),
            ("left", "decision", "l1"), ("left-next", "l1", "l2"),
            ("mid", "decision", "m1"), ("mid-next", "m1", "m2"),
            ("right", "decision", "r1")
        ])
        let branches = FlowTrace.branches(for: ["root"], in: graph)
        XCTAssertEqual(branches["stem"], .outgoing(0))
        XCTAssertEqual(branches["left"], .outgoing(1))
        XCTAssertEqual(branches["left-next"], .outgoing(1))
        XCTAssertEqual(branches["mid"], .outgoing(2))
        XCTAssertEqual(branches["mid-next"], .outgoing(2))
        XCTAssertEqual(branches["right"], .outgoing(3))

        // 选中分叉节点或下游子节点时，各支路颜色仍与整条路线保持一致
        let fromDecision = FlowTrace.branches(for: ["decision"], in: graph)
        XCTAssertEqual(fromDecision["left"], branches["left"])
        XCTAssertEqual(fromDecision["mid"], branches["mid"])
        XCTAssertEqual(fromDecision["right"], branches["right"])
        let fromL1 = FlowTrace.branches(for: ["l1"], in: graph)
        XCTAssertEqual(fromL1["left-next"], branches["left-next"])

        let theme = Theme.resolve(.mono, appearance: .light)
        let colors = (0...3).compactMap { Theme.hexString(for: theme.flowBranchColor(.outgoing($0))) }
        XCTAssertEqual(Set(colors).count, 4, "每条分叉支路应有区分明显的马卡龙色值")
    }

    func testAllBranchesTracesEntireFlowWithForksAndMergesForPresentation() {
        let graph = makeGraph([
            ("e1", "start", "decision"),
            ("yes", "decision", "a"), ("no", "decision", "b"),
            ("a-join", "a", "join"), ("b-join", "b", "join"),
            ("after", "join", "end")
        ])
        let branches = FlowTrace.allBranches(in: graph)
        XCTAssertEqual(branches["e1"], .outgoing(0))
        XCTAssertEqual(branches["yes"], .outgoing(1))
        XCTAssertEqual(branches["a-join"], .outgoing(1))
        XCTAssertEqual(branches["no"], .outgoing(2))
        XCTAssertEqual(branches["b-join"], .outgoing(2))
        XCTAssertEqual(branches["after"], .shared)
    }

    func testAllBranchesHandlesMultipleEntriesAndPureCycles() {
        let parallel = makeGraph([
            ("left", "entry1", "mid"),
            ("right", "entry2", "mid"),
            ("out", "mid", "end")
        ])
        let parallelBranches = FlowTrace.allBranches(in: parallel)
        XCTAssertNotEqual(parallelBranches["left"], parallelBranches["right"])
        XCTAssertEqual(parallelBranches["out"], .shared)

        let cycle = makeGraph([
            ("c1", "n1", "n2"),
            ("c2", "n2", "n1")
        ])
        let cycleBranches = FlowTrace.allBranches(in: cycle)
        XCTAssertEqual(cycleBranches.count, 2)
        XCTAssertNotNil(cycleBranches["c1"])
        XCTAssertNotNil(cycleBranches["c2"])

        XCTAssertTrue(FlowTrace.allBranches(in: Graph()).isEmpty)
    }

    private func makeGraph(_ links: [(id: String, from: String, to: String)]) -> Graph {
        let ids = Set(links.flatMap { [$0.from, $0.to] })
        let nodes = ids.sorted().map {
            Node(id: $0, type: .process, text: "", pos: .zero, size: Size2(w: 80, h: 40))
        }
        let edges = links.map { Edge(id: $0.id, from: Endpoint(node: $0.from), to: Endpoint(node: $0.to)) }
        return Graph(nodes: nodes, edges: edges)
    }
}
