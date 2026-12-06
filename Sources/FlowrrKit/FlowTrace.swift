/// The downstream branches of a single selected node, in document edge order.
public enum FlowTrace {
    public enum Branch: Hashable {
        case outgoing(Int)
        case shared
    }

    public static func branches(for selection: Set<String>, in graph: Graph) -> [String: Branch] {
        guard selection.count == 1, let root = selection.first, graph.node(root) != nil else { return [:] }
        let edges = validEdges(in: graph)
        let outgoing = Dictionary(grouping: edges, by: { $0.from.node })
        let canonical = allBranches(in: graph, edges: edges, outgoing: outgoing)
        guard !canonical.isEmpty else { return [:] }

        var result: [String: Branch] = [:]
        var visited: Set<String> = [root]
        var queue: [String] = [root]
        var cursor = 0
        while cursor < queue.count {
            let node = queue[cursor]
            cursor += 1
            for edge in outgoing[node] ?? [] {
                if let branch = canonical[edge.id] {
                    result[edge.id] = branch
                }
                if visited.insert(edge.to.node).inserted {
                    queue.append(edge.to.node)
                }
            }
        }
        return result
    }

    /// 演示模式下为整张图的所有流程路径分配分支颜色与走向：
    /// 从所有入度为 0 的起点出发，遇到分叉自动分配独立支路编号，汇合后标记为 `.shared`；
    /// 若存在无起点的纯环路，则按文档顺序补齐追踪，确保每条有效连线都有走向展示。
    public static func allBranches(in graph: Graph) -> [String: Branch] {
        let edges = validEdges(in: graph)
        return allBranches(in: graph, edges: edges, outgoing: Dictionary(grouping: edges, by: { $0.from.node }))
    }

    private static func validEdges(in graph: Graph) -> [Edge] {
        let nodes = Set(graph.nodes.map(\.id))
        return graph.edges.filter { nodes.contains($0.from.node) && nodes.contains($0.to.node) }
    }

    private static func allBranches(in graph: Graph, edges: [Edge], outgoing: [String: [Edge]]) -> [String: Branch] {
        guard !edges.isEmpty else { return [:] }
        var incomingCount: [String: Int] = [:]
        for edge in edges {
            incomingCount[edge.to.node, default: 0] += 1
        }

        var branches: [String: Branch] = [:]
        var arrivals: [String: Branch] = [:]
        var pending: [String] = []
        var nextBranchIndex = 0
        var roots = Set<String>()

        func arrive(at node: String, from branch: Branch) {
            guard !roots.contains(node) else { return }
            if let previous = arrivals[node] {
                guard previous != .shared, previous != branch else { return }
                arrivals[node] = .shared
            } else {
                arrivals[node] = branch
            }
            pending.append(node)
        }

        func trace(_ edge: Edge, as branch: Branch? = nil) {
            let assigned = branch ?? .outgoing(nextBranchIndex)
            if branch == nil { nextBranchIndex += 1 }
            branches[edge.id] = assigned
            arrive(at: edge.to.node, from: assigned)
        }

        func drainQueue() {
            var cursor = 0
            while cursor < pending.count {
                let node = pending[cursor]
                cursor += 1
                guard let branch = arrivals[node] else { continue }
                let edges = outgoing[node] ?? []
                let inherited = edges.count > 1 && branch != .shared ? nil : branch
                for edge in edges {
                    trace(edge, as: inherited)
                }
            }
            pending.removeAll(keepingCapacity: true)
        }

        func seed(from root: String) {
            roots.insert(root)
            for edge in outgoing[root] ?? [] {
                trace(edge)
            }
        }

        for node in graph.nodes where incomingCount[node.id, default: 0] == 0 && !(outgoing[node.id]?.isEmpty ?? true) {
            seed(from: node.id)
        }
        drainQueue()

        // 补齐独立环路中未被起点覆盖的连线
        for edge in edges where branches[edge.id] == nil {
            seed(from: edge.from.node)
            drainQueue()
        }

        return branches
    }
}
