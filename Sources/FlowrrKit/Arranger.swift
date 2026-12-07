import Foundation

public enum AlignAxis: String, CaseIterable {
    case left, centerX, right, top, centerY, bottom

    public var title: String {
        switch self {
        case .left: return "左对齐"
        case .centerX: return "水平居中"
        case .right: return "右对齐"
        case .top: return "顶对齐"
        case .centerY: return "垂直居中"
        case .bottom: return "底对齐"
        }
    }
}

public enum DistributionAxis: String, CaseIterable {
    case horizontal, vertical

    public var title: String {
        switch self {
        case .horizontal: return "水平等距"
        case .vertical: return "垂直等距"
        }
    }
}

/// 排列：对齐与等距。纯函数，输入节点、输出新位置（只含有变化的节点）。
public enum Arranger {
    public static func alignedPositions(_ nodes: [Node], axis: AlignAxis) -> [String: Vec2] {
        guard nodes.count >= 2 else { return [:] }
        let rects = nodes.map(\.rect)
        let minX = rects.map(\.x).min() ?? 0
        let maxX = rects.map { $0.x + $0.w }.max() ?? 0
        let minY = rects.map(\.y).min() ?? 0
        let maxY = rects.map { $0.y + $0.h }.max() ?? 0
        let midX = (minX + maxX) / 2
        let midY = (minY + maxY) / 2

        var result: [String: Vec2] = [:]
        for node in nodes {
            var position = node.pos
            switch axis {
            case .left: position.x = minX
            case .right: position.x = maxX - node.size.w
            case .centerX: position.x = midX - node.size.w / 2
            case .top: position.y = minY
            case .bottom: position.y = maxY - node.size.h
            case .centerY: position.y = midY - node.size.h / 2
            }
            position = position.quantized()
            if position != node.pos { result[node.id] = position }
        }
        return result
    }

    /// 等距：首尾不动，中间节点按等间隙分布。少于 3 个节点时无意义。
    public static func distributedPositions(_ nodes: [Node], axis: DistributionAxis) -> [String: Vec2] {
        guard nodes.count >= 3 else { return [:] }
        let sorted = nodes.sorted {
            switch axis {
            case .horizontal: return $0.rect.x < $1.rect.x
            case .vertical: return $0.rect.y < $1.rect.y
            }
        }
        let sizes = sorted.map { axis == .horizontal ? $0.size.w : $0.size.h }
        let starts = sorted.map { axis == .horizontal ? $0.rect.x : $0.rect.y }
        let minEdge = starts.min() ?? 0
        let maxEdge = zip(starts, sizes).map { $0 + $1 }.max() ?? 0
        let totalSize = sizes.reduce(0, +)
        let gap = (maxEdge - minEdge - totalSize) / Double(sorted.count - 1)

        var result: [String: Vec2] = [:]
        var cursor = minEdge
        for (index, node) in sorted.enumerated() {
            var position = node.pos
            switch axis {
            case .horizontal: position.x = cursor
            case .vertical: position.y = cursor
            }
            cursor += sizes[index] + gap
            position = position.quantized()
            if position != node.pos { result[node.id] = position }
        }
        return result
    }

    /// 把位置变化包成一条可撤销命令。
    public static func moveCommand(for positions: [String: Vec2], in graph: Graph, name: String) -> MoveNodes? {
        guard !positions.isEmpty else { return nil }
        var from: [String: Vec2] = [:]
        from.reserveCapacity(positions.count)
        for node in graph.nodes where positions[node.id] != nil {
            from[node.id] = node.pos
        }
        guard !from.isEmpty else { return nil }
        return MoveNodes(from: from, to: positions, name: name)
    }
}
