import CoreGraphics
import Foundation

public enum GraphClipboard {
    public static let groupPasteGap: Double = 20

    public static func encode(_ graph: Graph) throws -> Data {
        try FlowdocJSON.encode(FlowDocument(graph: graph))
    }

    public static func decode(_ data: Data) throws -> Graph {
        let document = try FlowdocJSON.decode(data)
        return DocumentValidator.repair(document).0.graph
    }

    /// 计算复制/粘贴分组时的目标位置：优先放在参考区域右侧 20pt，若右侧被占用则放在下方 20pt。
    public static func pasteOrigin(
        for fragment: Graph,
        relativeTo reference: CGRect,
        in existingGraph: Graph,
        gap: Double = groupPasteGap
    ) -> Vec2 {
        let fragmentBounds = FlowDocument(graph: fragment).contentBounds
        let occupied = occupiedRects(in: existingGraph)
        let right = CGRect(
            x: reference.maxX + gap, y: reference.minY,
            width: max(1, fragmentBounds.width), height: max(1, fragmentBounds.height)
        )
        let below = CGRect(
            x: reference.minX, y: reference.maxY + gap,
            width: right.width, height: right.height
        )
        let fallback = reference.width >= reference.height ? below : right
        let destination = [right, below].first { candidate in
            !occupied.contains { $0.intersects(candidate) }
        } ?? fallback
        return Vec2(x: destination.minX, y: destination.minY).quantized()
    }

    public static func intersectsExisting(_ rect: CGRect, in graph: Graph) -> Bool {
        occupiedRects(in: graph).contains { $0.intersects(rect) }
    }

    private static func occupiedRects(in graph: Graph) -> [CGRect] {
        var rects = graph.nodes.map { $0.rect.cgRect }
        rects.append(contentsOf: GraphGrouping.bounds(in: graph).values)
        return rects
    }

    public static func duplicate(
        _ selection: Set<String>, in document: FlowDocument
    ) -> (graph: Graph, selection: Set<String>)? {
        guard !selection.isEmpty else { return nil }
        let fragment = GraphOperations.selectedGraph(selection, in: document.graph)
        guard !fragment.nodes.isEmpty || !fragment.groups.isEmpty else { return nil }
        let extent = FlowDocument(graph: fragment).contentBounds
        let origin = fragment.groups.isEmpty
            ? Vec2(x: extent.minX + 24, y: extent.minY + 24)
            : pasteOrigin(for: fragment, relativeTo: extent, in: document.graph)
        let duplicates = inserting(fragment, in: document, at: origin)
        if !fragment.groups.isEmpty {
            return (duplicates.graph, duplicates.selection)
        }
        let edgeIDs = duplicates.graph.edges.dropFirst(document.graph.edges.count).map(\.id)
        return (duplicates.graph, duplicates.selection.union(edgeIDs))
    }

    public static func inserting(
        _ fragment: Graph, in document: FlowDocument, at origin: Vec2
    ) -> (graph: Graph, selection: Set<String>) {
        let bounds = FlowDocument(graph: fragment).contentBounds
        let offset = (origin - Vec2(x: bounds.minX, y: bounds.minY)).quantized()
        var graph = document.graph
        var lastIDs: [Character: String] = [:]
        func allocateID(_ prefix: Character) -> String {
            let id = lastIDs[prefix].map(GraphEditing.incrementID) ?? GraphEditing.nextID(prefix: prefix, in: document)
            lastIDs[prefix] = id
            return id
        }
        var nodeIDs: [String: String] = [:]
        var groupIDs: [String: String] = [:]
        let nodeStart = graph.nodes.count
        let groupStart = graph.groups.count
        for original in fragment.nodes {
            var node = original
            node.id = allocateID("n")
            nodeIDs[original.id] = node.id
            node.pos = (node.pos + offset).quantized()
            graph.nodes.append(node)
        }
        for original in fragment.groups {
            var group = original
            group.id = allocateID("g")
            groupIDs[original.id] = group.id
            if var bounds = group.bounds {
                bounds.x += offset.x
                bounds.y += offset.y
                group.bounds = bounds.quantized()
            }
            graph.groups.append(group)
        }
        for index in nodeStart..<graph.nodes.count {
            graph.nodes[index].parent = graph.nodes[index].parent.flatMap { groupIDs[$0] }
        }
        for index in groupStart..<graph.groups.count {
            graph.groups[index].children = graph.groups[index].children.compactMap { nodeIDs[$0] ?? groupIDs[$0] }
        }
        for original in fragment.edges {
            guard let source = nodeIDs[original.from.node], let target = nodeIDs[original.to.node], source != target else {
                continue
            }
            var edge = original
            edge.id = allocateID("e")
            edge.from.node = source
            edge.to.node = target
            graph.edges.append(edge)
        }
        let insertedNodes = graph.nodes.dropFirst(nodeStart)
        let insertedGroups = graph.groups.dropFirst(groupStart)
        let grouped = Set(insertedGroups.flatMap(\.children))
        let selection = Set(insertedNodes.map(\.id) + insertedGroups.map(\.id)).subtracting(grouped)
        return (graph, selection)
    }
}
