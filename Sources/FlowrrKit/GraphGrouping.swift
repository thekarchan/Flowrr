import CoreGraphics

public enum GraphGrouping {
    private static let titleTop: CGFloat = 6
    private static let titleHeight: CGFloat = 16
    private static let headerHeight: CGFloat = titleTop + titleHeight + 8

    public static func grouping(
        _ selection: Set<String>, as kind: GroupKind, in document: FlowDocument
    ) -> (graph: Graph, id: String)? {
        let nodes = document.graph.nodes.filter { selection.contains($0.id) }
        guard let first = nodes.first else { return nil }
        let ids = Set(nodes.map(\.id))
        let id = GraphEditing.nextGroupID(in: document)
        var graph = document.graph
        let parent = kind != .frame && nodes.allSatisfy { $0.parent == first.parent } ? first.parent : nil
        let title: String
        switch kind {
        case .group: title = FlowrrStrings.text("分组")
        case .lane: title = FlowrrStrings.text("泳道")
        case .frame: title = FlowrrStrings.text("页面")
        }

        let items = nodes.dropFirst().reduce(first.rect.cgRect) { $0.union($1.rect.cgRect) }
        let extent = enclosingBounds(of: items, padding: 24, hasTitle: true)
        let bounds = Rect2(x: extent.minX, y: extent.minY, w: extent.width, h: extent.height)

        for index in graph.groups.indices {
            let groupID = graph.groups[index].id
            var added = false
            graph.groups[index].children = graph.groups[index].children.compactMap { child in
                guard ids.contains(child) else { return child }
                guard groupID == parent, !added else { return nil }
                added = true
                return id
            }
            if groupID == parent, !added { graph.groups[index].children.append(id) }
        }
        graph.groups.append(Group(id: id, kind: kind, title: title, children: nodes.map(\.id),
                                  bounds: kind == .group ? nil : bounds))
        for index in graph.nodes.indices where ids.contains(graph.nodes[index].id) {
            graph.nodes[index].parent = id
        }
        return (graph, id)
    }

    public static func ungrouping(_ selection: Set<String>, in graph: Graph) -> Graph {
        let groups = Dictionary(graph.groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let removed = Set(groups.keys).intersection(selection)
        guard !removed.isEmpty else { return graph }
        var parentByChild: [String: String] = [:]
        for group in graph.groups {
            for child in group.children where parentByChild[child] == nil {
                parentByChild[child] = group.id
            }
        }

        var result = graph
        result.groups = graph.groups.filter { !removed.contains($0.id) }.map { original in
            var group = original
            var pending = Array(group.children.reversed())
            var visited = Set<String>()
            var children: [String] = []
            while let id = pending.popLast() {
                guard visited.insert(id).inserted else { continue }
                if removed.contains(id) {
                    pending.append(contentsOf: (groups[id]?.children ?? []).reversed())
                } else {
                    children.append(id)
                }
            }
            group.children = children
            return group
        }
        for index in result.nodes.indices {
            var current = result.nodes[index].parent
            var visited = Set<String>()
            while let id = current, removed.contains(id) {
                guard visited.insert(id).inserted else {
                    current = nil
                    break
                }
                current = parentByChild[id]
            }
            result.nodes[index].parent = current
        }
        return result
    }

    public static func titleRect(in bounds: CGRect) -> CGRect {
        CGRect(x: bounds.minX + 10, y: bounds.minY + titleTop,
               width: max(0, bounds.width - 20), height: titleHeight)
    }

    public static func bounds(of group: Group, in graph: Graph) -> CGRect? {
        resolveBounds(in: graph, for: [group])[group.id]
    }

    public static func bounds(in graph: Graph) -> [String: CGRect] {
        resolveBounds(in: graph, for: graph.groups)
    }

    private static func resolveBounds(in graph: Graph, for roots: [Group]) -> [String: CGRect] {
        guard !roots.isEmpty else { return [:] }
        let nodes = graph.nodesByID
        let groups = Dictionary(graph.groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var resolved: [String: CGRect] = [:]
        var visited = Set<String>()

        func resolve(_ group: Group) -> CGRect {
            if let cached = resolved[group.id] { return cached }
            guard visited.insert(group.id).inserted else { return .null }
            let fixed = group.bounds?.cgRect
            let hasTitle = group.title?.isEmpty == false
            if let fixed, group.kind == .frame {
                resolved[group.id] = fixed
                return fixed
            }

            let items = group.children.reduce(CGRect.null) { union, id in
                if let node = nodes[id] { return union.union(node.rect.cgRect) }
                if let child = groups[id] { return union.union(resolve(child)) }
                return union
            }
            let bounds: CGRect
            if let fixed {
                if items.isNull {
                    bounds = fixed
                } else {
                    let required = enclosingBounds(of: items, padding: 16, hasTitle: hasTitle)
                    bounds = fixed.union(required)
                }
            } else {
                bounds = items.isNull ? .null : enclosingBounds(of: items, padding: 16, hasTitle: hasTitle)
            }
            if !bounds.isNull { resolved[group.id] = bounds }
            return bounds
        }

        for group in roots { _ = resolve(group) }
        return resolved
    }

    private static func enclosingBounds(of items: CGRect, padding: CGFloat, hasTitle: Bool) -> CGRect {
        let padded = items.insetBy(dx: -padding, dy: -padding)
        let top = hasTitle ? min(padded.minY, items.minY - headerHeight) : padded.minY
        return CGRect(x: padded.minX, y: top, width: padded.width, height: padded.maxY - top)
    }
}
