import Foundation

public struct LayoutOptions {
    public var direction: LayoutDirection
    public var layerGap: Double
    public var nodeGap: Double
    public var origin: Vec2

    public init(
        direction: LayoutDirection = .TB,
        layerGap: Double = 80,
        nodeGap: Double = 40,
        origin: Vec2 = .zero
    ) {
        self.direction = direction
        self.layerGap = layerGap
        self.nodeGap = nodeGap
        self.origin = origin
    }
}

/// v0 分层布局：最长路径分层 + 层内按创建序 + 等距摆放。
///
/// 目标只有一个：**导入/整理时给出一个可用的初稿**，不追求交叉数最优。
/// `pinned` 节点不参与（作为锚点留在原位）。
public enum LayeredLayout {
    public static func positions(for graph: Graph, options: LayoutOptions = LayoutOptions()) -> [String: Vec2] {
        let nodes = graph.nodes.filter { $0.pinned != true }
        guard !nodes.isEmpty else { return [:] }

        // pinned 节点当作锚点：自动布局整体让开它的包围盒，避免压在一起
        var origin = options.origin
        let pinnedNodes = graph.nodes.filter { $0.pinned == true }
        if let first = pinnedNodes.first {
            var union = first.rect.cgRect
            for node in pinnedNodes.dropFirst() { union = union.union(node.rect.cgRect) }
            switch options.direction {
            case .TB:
                origin = Vec2(x: union.minX, y: union.maxY + options.layerGap)
            case .LR:
                origin = Vec2(x: union.maxX + options.layerGap, y: union.minY)
            }
        }

        let layers = assignLayers(nodes: nodes, edges: graph.edges)
        let layerIDs = Dictionary(grouping: nodes, by: { layers[$0.id] ?? 0 })
        let orderedLayers = layerIDs.keys.sorted()

        let vertical = options.direction == .TB
        func extent(_ node: Node) -> Double { vertical ? node.size.w : node.size.h }
        func thickness(_ node: Node) -> Double { vertical ? node.size.h : node.size.w }
        func layerExtent(_ items: [Node]) -> Double {
            items.reduce(0.0) { $0 + extent($1) } + options.nodeGap * Double(items.count - 1)
        }
        let maxExtent = orderedLayers.compactMap { layerIDs[$0].map(layerExtent) }.max() ?? 0
        let creationOrder = graph.indexOfNode

        var result: [String: Vec2] = [:]
        var cross = 0.0
        for layer in orderedLayers {
            guard let items = layerIDs[layer] else { continue }
            let ordered = items.sorted {
                (creationOrder[$0.id] ?? 0) < (creationOrder[$1.id] ?? 0)
            }
            var along = (maxExtent - layerExtent(ordered)) / 2
            for node in ordered {
                let position = vertical
                    ? Vec2(x: origin.x + along, y: origin.y + cross)
                    : Vec2(x: origin.x + cross, y: origin.y + along)
                result[node.id] = position.quantized()
                along += extent(node) + options.nodeGap
            }
            cross += (items.lazy.map(thickness).max() ?? 0) + options.layerGap
        }
        return result
    }

    /// Longest paths in topological order. Preserve document-order relaxation for cycles.
    static func assignLayers(nodes: [Node], edges: [Edge]) -> [String: Int] {
        let indices = Dictionary(nodes.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let limit = nodes.count
        var outgoing = [[Int]](repeating: [], count: limit)
        var incoming = [Int](repeating: 0, count: limit)
        let connections = edges.compactMap { edge -> (from: Int, to: Int)? in
            guard let from = indices[edge.from.node], let to = indices[edge.to.node] else { return nil }
            outgoing[from].append(to)
            incoming[to] += 1
            return (from, to)
        }
        var ready = incoming.indices.filter { incoming[$0] == 0 }
        var layers = [Int](repeating: 0, count: limit)
        var cursor = 0
        while cursor < ready.count {
            let from = ready[cursor]
            cursor += 1
            for to in outgoing[from] {
                layers[to] = max(layers[to], layers[from] + 1)
                incoming[to] -= 1
                if incoming[to] == 0 { ready.append(to) }
            }
        }
        if cursor < limit {
            layers = [Int](repeating: 0, count: limit)
            for _ in 0..<limit {
                var changed = false
                for (from, to) in connections {
                    let next = layers[from] + 1
                    if layers[to] < next, next < limit {
                        layers[to] = next
                        changed = true
                    }
                }
                if !changed { break }
            }
        }
        return indices.mapValues { layers[$0] }
    }
}
