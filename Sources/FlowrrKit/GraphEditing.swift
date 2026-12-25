import Foundation

/// 图结构的纯函数操作：便于测试，也让画布只负责“意图 → 命令”。
public enum LayerOrder: CaseIterable, Hashable {
    case front, back

    public var titleKey: String { self == .front ? "layer.front" : "layer.back" }
}

public enum GraphEditing {
    public static func layerEdit(_ order: LayerOrder, ids: Set<String>, in graph: Graph, name: String) -> GraphEdit? {
        guard !ids.isEmpty else { return nil }
        func reordered<Item>(_ items: [Item], isSelected: (Item) -> Bool) -> [Item] {
            let selected = items.filter(isSelected)
            guard !selected.isEmpty, selected.count < items.count else { return items }
            let rest = items.filter { !isSelected($0) }
            return order == .front ? rest + selected : selected + rest
        }

        var updated = graph
        // Presentation pages use their stored relative order.
        updated.groups = reordered(graph.groups) { $0.kind != .frame && ids.contains($0.id) }
        updated.edges = reordered(graph.edges) { ids.contains($0.id) }
        updated.nodes = reordered(graph.nodes) { ids.contains($0.id) }
        return updated == graph ? nil : GraphEdit(name: name, before: graph, after: updated)
    }

    public static func nodeTextStyleEdit(
        ids: Set<String>,
        in graph: Graph,
        name: String,
        effectiveText: ((Node) -> String)? = nil,
        update: (inout NodeTextStyle) -> Void
    ) -> GraphEdit? {
        var updated = graph
        for index in updated.nodes.indices where ids.contains(updated.nodes[index].id) {
            var node = updated.nodes[index]
            let before = node.textStyle
            var after = before
            update(&after)
            let text = effectiveText?(node) ?? node.text
            if after.face.isItalic && !NodeTextStyle.containsEnglish(text) {
                after.face = after.face.withoutItalic
            }
            guard after != before else { continue }
            node.textStyle = after
            if after.size != before.size || after.face != before.face {
                let measured = TextMeasurer.measure(text: node.text, for: node)
                let newSize = node.effectiveShape.isContainer
                    ? Size2(w: max(node.size.w, measured.w), h: max(node.size.h, measured.h))
                    : Size2(w: node.widthMode == .fixed ? node.size.w : max(node.size.w, measured.w), h: measured.h)
                node.pos = TextMeasurer.textResizePosition(for: node, from: node.pos, oldSize: node.size, newSize: newSize)
                node.size = newSize
            }
            updated.nodes[index] = node
        }
        return updated == graph ? nil : GraphEdit(name: name, before: graph, after: updated)
    }

    public static func reverseEdgeEdit(id: String, in graph: Graph, name: String) -> GraphEdit? {
        guard let index = graph.edges.firstIndex(where: { $0.id == id }) else { return nil }
        let edge = graph.edges[index]
        var updated = graph
        updated.edges[index].from = edge.to
        updated.edges[index].to = edge.from
        updated.edges[index].sourceLabel = edge.targetLabel
        updated.edges[index].targetLabel = edge.sourceLabel
        if let waypoints = edge.waypoints {
            updated.edges[index].waypoints = Array(waypoints.reversed())
        }
        return GraphEdit(name: name, before: graph, after: updated)
    }

    public static func nodeShapeEdit(_ shape: NodeShape?, id: String, in graph: Graph, name: String) -> GraphEdit? {
        nodeShapeEdit(shape, ids: [id], in: graph, name: name)
    }

    public static func nodeShapeEdit(_ shape: NodeShape?, ids: Set<String>, in graph: Graph, name: String) -> GraphEdit? {
        var updated = graph
        for index in updated.nodes.indices where ids.contains(updated.nodes[index].id) && updated.nodes[index].shape != shape {
            var node = updated.nodes[index]
            node.shape = shape
            if let targetShape = shape, targetShape.isExtended || targetShape.hasConstrainedLabelArea {
                let minimum = TextMeasurer.measure(text: node.text, for: node)
                var newSize = Size2(w: max(node.size.w, minimum.w), h: max(node.size.h, minimum.h))
                if targetShape == .circle || targetShape == .square {
                    let side = max(newSize.w, newSize.h)
                    newSize = Size2(w: side, h: side)
                }
                node.pos = TextMeasurer.centeredResizePosition(from: node.pos, oldSize: node.size, newSize: newSize)
                node.size = newSize
            }
            updated.nodes[index] = node
        }
        return updated == graph ? nil : GraphEdit(name: name, before: graph, after: updated)
    }

    public static func nodePositionEdit(_ position: Vec2, id: String, in graph: Graph, name: String) -> GraphEdit? {
        let point = position.quantized()
        guard point.x.isFinite, point.y.isFinite, let index = graph.indexOfNode[id],
              graph.nodes[index].pos != point else { return nil }
        var updated = graph
        updated.nodes[index].pos = point
        return GraphEdit(name: name, before: graph, after: updated)
    }

    /// 键盘方向键微移所选节点与分组（支持单像素 1pt / Shift+方向键 10pt）。
    public static func nudgeEdit(
        selection: Set<String>, by delta: Vec2, in graph: Graph, name: String = "移动节点"
    ) -> GraphEdit? {
        guard !selection.isEmpty, delta != .zero, delta.x.isFinite, delta.y.isFinite else { return nil }
        let included = GraphOperations.includingGroupContents(selection, in: graph)
        var positions: [String: Vec2] = [:]
        for node in graph.nodes where included.contains(node.id) {
            positions[node.id] = (node.pos + delta).quantized()
        }
        var updated = GraphOperations.movingManually(positions, in: graph)
        for index in updated.groups.indices where included.contains(updated.groups[index].id) {
            if var bounds = updated.groups[index].bounds {
                let shifted = (Vec2(x: bounds.x, y: bounds.y) + delta).quantized()
                bounds.x = shifted.x
                bounds.y = shifted.y
                updated.groups[index].bounds = bounds
            }
        }
        return updated == graph ? nil : GraphEdit(name: name, before: graph, after: updated)
    }

    private static let retiredIDsKey = "app.flowrr.retiredIDs"

    public static func nextNodeID(in graph: Graph) -> String {
        nextID(prefix: "n", existing: graph.nodes.map(\.id))
    }

    public static func nextEdgeID(in graph: Graph) -> String {
        nextID(prefix: "e", existing: graph.edges.map(\.id))
    }

    public static func nextNodeID(in document: FlowDocument) -> String {
        nextID(prefix: "n", in: document)
    }

    public static func nextEdgeID(in document: FlowDocument) -> String {
        nextID(prefix: "e", in: document)
    }

    public static func nextGroupID(in document: FlowDocument) -> String {
        nextID(prefix: "g", in: document)
    }

    static func nextID(prefix: Character, in document: FlowDocument) -> String {
        nextID(prefix: prefix, existing: graphIDs(in: document.graph) + retiredIDs(in: document))
    }

    private static func graphIDs(in graph: Graph) -> [String] {
        graph.nodes.map(\.id) + graph.edges.map(\.id) + graph.groups.map(\.id)
    }

    private static func nextID(prefix: Character, existing: [String]) -> String {
        incrementID(maximumID(prefix: prefix, in: existing) ?? "\(prefix)0")
    }

    static func incrementID(_ id: String) -> String {
        var bytes = Array(id.utf8.dropFirst())
        let digitCount = bytes.count
        while bytes.last == 57 { bytes.removeLast() }
        let zeros = digitCount - bytes.count
        if let last = bytes.popLast() {
            bytes.append(last + 1)
        } else {
            bytes.append(49)
        }
        bytes.append(contentsOf: repeatElement(48, count: zeros))
        return String(id.prefix(1)) + String(decoding: bytes, as: UTF8.self)
    }

    private static func maximumID(prefix: Character, in ids: [String]) -> String? {
        ids.lazy.filter { id in
            let digits = id.utf8.dropFirst()
            return id.first == prefix && !digits.isEmpty && digits.first != 48
                && digits.allSatisfy { (48...57).contains($0) }
        }.max { lhs, rhs in
            lhs.count == rhs.count ? lhs < rhs : lhs.count < rhs.count
        }
    }

    private static func retiredIDs(in document: FlowDocument) -> [String] {
        guard case .array(let ids) = document.ext[retiredIDsKey] else { return [] }
        return ids.compactMap(\.stringValue)
    }

    /// Retain one high-water mark per entity type, including removals made by undo.
    static func preserveIDHistory(of graph: Graph, replacingWith replacement: Graph, in document: inout FlowDocument) {
        let retired = retiredIDs(in: document)
        let entityIDs: [(Character, [String], [String])] = [
            ("n", graph.nodes.map(\.id), replacement.nodes.map(\.id)),
            ("e", graph.edges.map(\.id), replacement.edges.map(\.id)),
            ("g", graph.groups.map(\.id), replacement.groups.map(\.id))
        ]
        let maxima: [JSONValue] = entityIDs.compactMap { prefix, old, new in
            guard let maximum = maximumID(prefix: prefix, in: old + retired),
                  maximumID(prefix: prefix, in: new + [maximum]) == maximum,
                  !new.contains(maximum) else { return nil }
            return .string(maximum)
        }
        if maxima.isEmpty {
            document.ext.removeValue(forKey: retiredIDsKey)
        } else {
            document.ext[retiredIDsKey] = .array(maxima)
        }
    }

    public static func addingNode(_ node: Node, in graph: Graph) -> Graph {
        var result = graph
        result.nodes.append(node)
        if let parent = node.parent, let index = result.groups.firstIndex(where: { $0.id == parent }) {
            result.groups[index].children.append(node.id)
        }
        return result
    }

    public static func addingEdge(_ edge: Edge, in graph: Graph) -> Graph {
        var result = graph
        result.edges.append(edge)
        return result
    }

    /// 沿出边找第一个后继（Tab 续写用）。
    public static func successor(of nodeID: String, in graph: Graph) -> String? {
        graph.edges.first {
            $0.from.node == nodeID && $0.to.node != nodeID && graph.node($0.to.node) != nil
        }?.to.node
    }

    public static func predecessor(of nodeID: String, in graph: Graph) -> String? {
        graph.edges.first {
            $0.to.node == nodeID && $0.from.node != nodeID && graph.node($0.from.node) != nil
        }?.from.node
    }

    public static func continuationPosition(
        after node: Node, size: Size2, in graph: Graph, sibling: Bool
    ) -> Vec2 {
        let gap = 64.0
        let occupied = graph.nodes.map { $0.rect.cgRect }
        var rect = CGRect(
            x: node.pos.x + (sibling ? node.size.w + gap : 0),
            y: node.pos.y + (sibling ? 0 : node.size.h + gap),
            width: size.w, height: size.h
        )
        while let collision = occupied.first(where: { $0.intersects(rect) }) {
            if sibling {
                rect.origin.x = collision.maxX + gap
            } else {
                rect.origin.y = collision.maxY + gap
            }
        }
        return Vec2(x: rect.minX, y: rect.minY).quantized()
    }

    public struct Continuation {
        public let graph: Graph
        public let next: Node
        public let createdNode: Bool
    }

    public static func continuing(
        from id: String, committing text: String?, sibling: Bool, in document: FlowDocument,
        edgeKind: EdgeKind? = nil, arrow: ArrowStyle? = nil
    ) -> Continuation? {
        guard let original = document.graph.node(id) else { return nil }
        var working = document
        var source = original
        if let text, text != original.text {
            var styled = original
            let clearsItalic = styled.textStyle.face.isItalic && !NodeTextStyle.containsEnglish(text)
            if clearsItalic {
                styled.textStyle.face = styled.textStyle.face.withoutItalic
            }
            let size = TextMeasurer.measure(text: text, for: styled)
            SetNodeText(nodeID: id, oldText: original.text, newText: text, oldSize: original.size, newSize: size)
                .apply(to: &working)
            if clearsItalic, let index = working.graph.indexOfNode[id] {
                working.graph.nodes[index].textStyle.face = styled.textStyle.face
            }
            source = working.graph.node(id) ?? source
        }

        if !sibling, let nextID = successor(of: id, in: working.graph), let next = working.graph.node(nextID) {
            return Continuation(graph: working.graph, next: next, createdNode: false)
        }

        let shape = sibling && source.shape?.isExtended == true ? source.shape : nil
        let size = shape?.placementSize ?? TextMeasurer.measure(text: "")
        let position = continuationPosition(after: source, size: size, in: working.graph, sibling: sibling)
        let parent = source.parent.flatMap { id in
            working.graph.groups.contains { $0.id == id } ? id : nil
        }
        let next = Node(id: nextNodeID(in: working), type: sibling ? source.type : .process,
                        shape: shape, text: "", pos: position, size: size, parent: parent)
        var result = addingNode(next, in: working.graph)
        if let from = sibling ? predecessor(of: id, in: working.graph) : id {
            let edge = Edge(id: nextEdgeID(in: working), from: Endpoint(node: from),
                            to: Endpoint(node: next.id), kind: edgeKind, arrow: arrow)
            result = addingEdge(edge, in: result)
        }
        return Continuation(graph: result, next: next, createdNode: true)
    }

    /// 连线候选：按中心距离从近到远。
    public static func connectionCandidates(from nodeID: String, in graph: Graph) -> [String] {
        guard let source = graph.node(nodeID) else { return [] }
        let origin = source.rect.cgRect
        return graph.nodes
            .filter { $0.id != nodeID }
            .sorted { lhs, rhs in
                distance(lhs.rect.cgRect, origin) < distance(rhs.rect.cgRect, origin)
            }
            .map(\.id)
    }

    private static func distance(_ lhs: CGRect, _ rhs: CGRect) -> Double {
        let dx = lhs.midX - rhs.midX
        let dy = lhs.midY - rhs.midY
        return Double(dx * dx + dy * dy)
    }
}
