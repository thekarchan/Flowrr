import CoreGraphics

public struct PresentationPage: Equatable {
    public let title: String?
    public let bounds: CGRect
    public let frameID: String?

    public static func pages(in document: FlowDocument) -> [PresentationPage] {
        let groupBounds = GraphGrouping.bounds(in: document.graph)
        let frames = document.graph.groups.compactMap { group -> PresentationPage? in
            guard group.kind == .frame else { return nil }
            guard let bounds = groupBounds[group.id],
                  !bounds.isNull, !bounds.isEmpty, bounds.width.isFinite, bounds.height.isFinite else { return nil }
            return PresentationPage(title: group.title, bounds: bounds, frameID: group.id)
        }
        guard !frames.isEmpty else {
            return [PresentationPage(title: nil, bounds: document.contentBounds, frameID: nil)]
        }
        let indices = Dictionary(frames.enumerated().compactMap { index, page in
            page.frameID.map { ($0, index) }
        }, uniquingKeysWith: { first, _ in first })
        var used = Set<Int>()
        let ordered = (document.presentation?.order ?? []).compactMap { id -> PresentationPage? in
            guard let index = indices[id], used.insert(index).inserted else { return nil }
            return frames[index]
        }
        return ordered + frames.enumerated().filter { !used.contains($0.offset) }.map(\.element)
    }

    public func content(in document: FlowDocument) -> FlowDocument {
        guard let frameID else { return document }
        let graph = document.graph
        let nodes = graph.nodes.filter { bounds.intersects($0.rect.cgRect) }
        let nodeIDs = Set(nodes.map(\.id))
        let edges = graph.edges.filter { nodeIDs.contains($0.from.node) && nodeIDs.contains($0.to.node) }
        let groups = graph.groups.filter { group in
            group.id == frameID || (group.kind != .frame && (
                group.bounds.map { bounds.intersects($0.cgRect) } == true
                || group.children.contains { nodeIDs.contains($0) }
            ))
        }
        var result = document
        result.graph = Graph(nodes: nodes, edges: edges, groups: groups)
        return result
    }
}
