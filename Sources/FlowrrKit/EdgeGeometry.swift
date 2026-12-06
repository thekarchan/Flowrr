import CoreGraphics
import Foundation

/// 连线几何：渲染与 SVG 导出共用，避免两套算法漂移。
public enum EdgeGeometry {
    public static func polyline(for edge: Edge, from source: Node, to target: Node) -> [CGPoint] {
        let rawFrom = edge.from.port ?? .auto
        let rawTo = edge.to.port ?? .auto
        let fromPort = resolvedPort(rawFrom, from: source, toward: target)
        let toPort = resolvedPort(rawTo, from: target, toward: source)
        let ornament = edge.ornament
        guard edge.effectiveKind == .orthogonal, ornament != .curve, ornament != .block, ornament != .link else {
            let start = anchor(node: source, port: fromPort, toward: target)
            let end = anchor(node: target, port: toPort, toward: source)
            return ornament == .curve ? curvedPoints(from: start, to: end) : [start, end]
        }

        func route(from exit: Port, to entry: Port) -> [CGPoint] {
            var start = anchor(node: source, port: exit, toward: target)
            var end = anchor(node: target, port: entry, toward: source)
            alignNearlyCollinearAnchors(
                start: &start, fromPort: exit, source: source,
                end: &end, toPort: entry, target: target
            )
            return points(from: start, fromPort: exit, to: end, toPort: entry, kind: .orthogonal)
        }

        let preferred = route(from: fromPort, to: toPort)
        guard rawFrom == .auto || rawTo == .auto,
              !hasTerminalClearance(preferred, from: fromPort, to: toPort) else { return preferred }

        // Keep the source's preferred exit when the target can accept the arrow on a different side.
        let exits = rawFrom == .auto ? [fromPort, perpendicular(to: fromPort, from: source, toward: target)] : [fromPort]
        let entries = rawTo == .auto ? [toPort, perpendicular(to: toPort, from: target, toward: source)] : [toPort]
        for exit in exits {
            for entry in entries where exit != fromPort || entry != toPort {
                let alternative = route(from: exit, to: entry)
                if hasTerminalClearance(alternative, from: exit, to: entry) { return alternative }
            }
        }
        return preferred
    }

    private static func resolvedPort(_ port: Port, from node: Node, toward other: Node) -> Port {
        guard port == .auto else { return port }
        let rect = node.rect.cgRect
        let otherRect = other.rect.cgRect
        let dx = otherRect.midX - rect.midX
        let dy = otherRect.midY - rect.midY
        return abs(dx) > abs(dy) ? (dx > 0 ? .e : .w) : (dy > 0 ? .s : .n)
    }

    /// 拖动连线端点重连（未吸附到新节点）时的预览路径：固定端贴紧节点边框锚点而非节点中心。
    public static func reconnectionPreview(
        for edge: Edge, movingStart isStart: Bool, to cursor: CGPoint, fixedNode: Node
    ) -> [CGPoint] {
        let probe = Node(id: "", type: .process, text: "",
                         pos: Vec2(x: cursor.x, y: cursor.y), size: Size2(w: 0, h: 0))
        let fixedEndpoint = isStart ? edge.to : edge.from
        let resolved = resolvedPort(fixedEndpoint.port ?? .auto, from: fixedNode, toward: probe)
        let fixedAnchor = anchor(node: fixedNode, port: resolved, toward: probe)
        return isStart ? [cursor, fixedAnchor] : [fixedAnchor, cursor]
    }

    private static func perpendicular(to port: Port, from node: Node, toward other: Node) -> Port {
        let rect = node.rect.cgRect
        let otherRect = other.rect.cgRect
        switch port {
        case .e, .w: return otherRect.midY > rect.midY ? .s : .n
        case .n, .s, .auto: return otherRect.midX > rect.midX ? .e : .w
        }
    }

    private static func hasTerminalClearance(_ points: [CGPoint], from exit: Port, to entry: Port) -> Bool {
        func outwardRun(from port: Port, anchor: CGPoint, adjacent: CGPoint) -> CGFloat {
            switch port {
            case .n: return anchor.y - adjacent.y
            case .e: return adjacent.x - anchor.x
            case .s: return adjacent.y - anchor.y
            case .w: return anchor.x - adjacent.x
            case .auto: return 0
            }
        }

        // Leave at least one arrowhead of straight run outside each port.
        let last = points.count - 1
        return outwardRun(from: exit, anchor: points[0], adjacent: points[1]) >= 8
            && outwardRun(from: entry, anchor: points[last], adjacent: points[last - 1]) >= 8
    }

    private static func flatEdgeRange(for node: Node, port: Port) -> ClosedRange<CGFloat>? {
        let rect = node.rect.cgRect
        switch node.effectiveShape {
        case .rect, .roundRect, .note, .square, .predefinedProcess, .card, .document,
             .textBox, .container, .verticalContainer, .horizontalContainer, .list, .listItem, .internalStorage:
            switch port {
            case .e, .w:
                let inset = min(8, rect.height / 4)
                return rect.minY + inset <= rect.maxY - inset ? (rect.minY + inset)...(rect.maxY - inset) : nil
            case .n, .s:
                let inset = min(8, rect.width / 4)
                return rect.minX + inset <= rect.maxX - inset ? (rect.minX + inset)...(rect.maxX - inset) : nil
            case .auto:
                return nil
            }
        case .stadium:
            guard port == .n || port == .s else { return nil }
            let inset = min(rect.height / 2, rect.width / 2)
            return rect.minX + inset <= rect.maxX - inset ? (rect.minX + inset)...(rect.maxX - inset) : nil
        default:
            return nil
        }
    }

    private static func alignNearlyCollinearAnchors(
        start: inout CGPoint, fromPort: Port, source: Node,
        end: inout CGPoint, toPort: Port, target: Node,
        tolerance: CGFloat = 10
    ) {
        let horizontal: Set<Port> = [.e, .w]
        let vertical: Set<Port> = [.n, .s]

        if horizontal.contains(fromPort), horizontal.contains(toPort) {
            let delta = abs(start.y - end.y)
            guard delta > 0.01, delta <= tolerance else { return }
            let fromRange = flatEdgeRange(for: source, port: fromPort)
            let toRange = flatEdgeRange(for: target, port: toPort)
            switch (fromRange, toRange) {
            case (let lhs?, let rhs?):
                let mid = (start.y + end.y) / 2
                if lhs.contains(mid) && rhs.contains(mid) {
                    start.y = mid
                    end.y = mid
                }
            case (nil, let rhs?):
                if rhs.contains(start.y) { end.y = start.y }
            case (let lhs?, nil):
                if lhs.contains(end.y) { start.y = end.y }
            case (nil, nil):
                break
            }
        } else if vertical.contains(fromPort), vertical.contains(toPort) {
            let delta = abs(start.x - end.x)
            guard delta > 0.01, delta <= tolerance else { return }
            let fromRange = flatEdgeRange(for: source, port: fromPort)
            let toRange = flatEdgeRange(for: target, port: toPort)
            switch (fromRange, toRange) {
            case (let lhs?, let rhs?):
                let mid = (start.x + end.x) / 2
                if lhs.contains(mid) && rhs.contains(mid) {
                    start.x = mid
                    end.x = mid
                }
            case (nil, let rhs?):
                if rhs.contains(start.x) { end.x = start.x }
            case (let lhs?, nil):
                if lhs.contains(end.x) { start.x = end.x }
            case (nil, nil):
                break
            }
        }
    }

    public static func distance(from point: CGPoint, to points: [CGPoint]) -> CGFloat {
        zip(points, points.dropFirst()).reduce(.infinity) { best, segment in
            let (start, end) = segment
            let dx = end.x - start.x
            let dy = end.y - start.y
            let lengthSquared = dx * dx + dy * dy
            let projection = lengthSquared > 0 ? ((point.x - start.x) * dx + (point.y - start.y) * dy) / lengthSquared : 0
            let fraction = min(max(0, projection), 1)
            return min(best, hypot(point.x - start.x - dx * fraction, point.y - start.y - dy * fraction))
        }
    }

    public static func anchor(node: Node, port: Port, toward other: Node) -> CGPoint {
        let rect = node.rect.cgRect
        let otherRect = other.rect.cgRect
        var resolved = port
        if resolved == .auto {
            let dx = otherRect.midX - rect.midX
            let dy = otherRect.midY - rect.midY
            resolved = abs(dx) > abs(dy) ? (dx > 0 ? .e : .w) : (dy > 0 ? .s : .n)
        }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let edge: CGPoint
        switch resolved {
        case .n: edge = CGPoint(x: rect.midX, y: rect.minY)
        case .s: edge = CGPoint(x: rect.midX, y: rect.maxY)
        case .e: edge = CGPoint(x: rect.maxX, y: rect.midY)
        case .w: edge = CGPoint(x: rect.minX, y: rect.midY)
        case .auto: return center
        }
        if node.effectiveShape == .actor {
            switch resolved {
            case .n, .auto: return edge
            case .e: return CGPoint(x: rect.minX + rect.width * 0.81, y: rect.minY + rect.height * 0.29)
            case .w: return CGPoint(x: rect.minX + rect.width * 0.19, y: rect.minY + rect.height * 0.29)
            case .s: return CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.51)
            }
        }
        let shape = node.effectiveShape
        guard shape.isExtended || shape == .diamond else { return edge }
        let path = ShapeGeometry.make(shape, in: rect).outline
        guard path.contains(center), !path.contains(edge) else { return edge }
        var inside = center
        var outside = edge
        for _ in 0..<12 {
            let mid = CGPoint(x: (inside.x + outside.x) / 2, y: (inside.y + outside.y) / 2)
            if path.contains(mid) { inside = mid } else { outside = mid }
        }
        return CGPoint(x: (inside.x + outside.x) / 2, y: (inside.y + outside.y) / 2)
    }

    /// 端点 + 端口 → 折线点（正交走中线，直线两点）。
    public static func points(
        from start: CGPoint,
        fromPort: Port,
        to end: CGPoint,
        toPort: Port,
        kind: EdgeKind
    ) -> [CGPoint] {
        guard kind == .orthogonal else { return [start, end] }
        let preferVertical = abs(end.y - start.y) >= abs(end.x - start.x)
        let vertical: Set<Port> = [.n, .s]
        let startVertical = fromPort == .auto ? preferVertical : vertical.contains(fromPort)
        let endVertical = toPort == .auto ? preferVertical : vertical.contains(toPort)

        if startVertical && endVertical {
            if abs(start.x - end.x) < 0.01 { return [start, end] }
            let midY = (start.y + end.y) / 2
            return [start, CGPoint(x: start.x, y: midY), CGPoint(x: end.x, y: midY), end]
        }
        if !startVertical && !endVertical {
            if abs(start.y - end.y) < 0.01 { return [start, end] }
            let midX = (start.x + end.x) / 2
            return [start, CGPoint(x: midX, y: start.y), CGPoint(x: midX, y: end.y), end]
        }
        if abs(start.x - end.x) < 0.01 || abs(start.y - end.y) < 0.01 {
            return [start, end]
        }
        if startVertical {
            return [start, CGPoint(x: start.x, y: end.y), end]
        }
        return [start, CGPoint(x: end.x, y: start.y), end]
    }

    /// 内凹燕尾箭头（4 点多边形：尖端 → 左翼 → 内凹尾槽 → 右翼），兼顾锐利度与线条衔接。
    public static func arrowHead(at point: CGPoint, direction: CGVector, size: CGFloat = 10) -> [CGPoint] {
        let angle = atan2(direction.dy, direction.dx)
        let wingAngle: CGFloat = .pi / 8.5
        let notchDepth = size * 0.72
        return [
            point,
            CGPoint(x: point.x - size * cos(angle - wingAngle), y: point.y - size * sin(angle - wingAngle)),
            CGPoint(x: point.x - notchDepth * cos(angle), y: point.y - notchDepth * sin(angle)),
            CGPoint(x: point.x - size * cos(angle + wingAngle), y: point.y - size * sin(angle + wingAngle))
        ]
    }

    public static func direction(from a: CGPoint, to b: CGPoint) -> CGVector {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let length = max(sqrt(dx * dx + dy * dy), 0.0001)
        return CGVector(dx: dx / length, dy: dy / length)
    }

    /// Shortens the start and/or end segments so strokes stop cleanly at arrowhead bases.
    public static func trimmed(_ points: [CGPoint], start: CGFloat = 0, end: CGFloat = 0) -> [CGPoint] {
        guard points.count >= 2 else { return points }
        var result = points
        if end > 0 {
            let a = result[result.count - 2]
            let b = result[result.count - 1]
            let length = hypot(b.x - a.x, b.y - a.y)
            if length > 0.001 {
                let ratio = min(end, length) / length
                result[result.count - 1] = CGPoint(x: b.x - (b.x - a.x) * ratio, y: b.y - (b.y - a.y) * ratio)
            }
        }
        if start > 0 {
            let a = result[0]
            let b = result[1]
            let length = hypot(b.x - a.x, b.y - a.y)
            if length > 0.001 {
                let ratio = min(start, length) / length
                result[0] = CGPoint(x: a.x + (b.x - a.x) * ratio, y: a.y + (b.y - a.y) * ratio)
            }
        }
        return result
    }

    public static func midpoint(of points: [CGPoint]) -> CGPoint {
        guard points.count >= 2 else { return points.first ?? .zero }
        let index = max((points.count - 1) / 2, 0)
        let a = points[index]
        let b = points[min(index + 1, points.count - 1)]
        return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }
}

extension EdgeGeometry {
    public static func hitBounds(for edge: Edge, from source: Node, to target: Node) -> CGRect {
        // Curves bend beyond the rectangle formed by their original endpoints.
        let margin: CGFloat
        switch edge.ornament {
        case .curve: margin = 30
        case .block, .link, .message: margin = 10
        default: margin = 0
        }
        return source.rect.cgRect.union(target.rect.cgRect).insetBy(dx: -margin, dy: -margin)
    }

    public static func labelPosition(for edge: Edge, at midpoint: CGPoint) -> CGPoint {
        edge.ornament == .message ? CGPoint(x: midpoint.x, y: midpoint.y - 16) : midpoint
    }

    static func curvedPoints(from start: CGPoint, to end: CGPoint) -> [CGPoint] {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = hypot(dx, dy)
        guard distance > 1 else { return [start, end] }
        let bend = min(distance * 0.42, 85)
        let normal = CGVector(dx: -dy / distance * bend, dy: dx / distance * bend)
        let first = CGPoint(x: start.x + dx * 0.24 + normal.dx, y: start.y + dy * 0.24 + normal.dy)
        let second = CGPoint(x: end.x - dx * 0.24 - normal.dx, y: end.y - dy * 0.24 - normal.dy)
        return (0...24).map { index in
            let t = Double(index) / 24
            let u = 1 - t
            return CGPoint(x: u * u * u * start.x + 3 * u * u * t * first.x + 3 * u * t * t * second.x + t * t * t * end.x,
                           y: u * u * u * start.y + 3 * u * u * t * first.y + 3 * u * t * t * second.y + t * t * t * end.y)
        }
    }

    static func blockPath(from start: CGPoint, to end: CGPoint, arrow: ArrowStyle) -> CGPath {
        let distance = hypot(end.x - start.x, end.y - start.y)
        let direction = direction(from: start, to: end)
        let head = min(13, distance / 3)
        let shaft = min(3.5, distance / 10)
        let wing = shaft * 2.2
        func point(_ forward: CGFloat, _ side: CGFloat) -> CGPoint {
            CGPoint(x: start.x + direction.dx * forward - direction.dy * side,
                    y: start.y + direction.dy * forward + direction.dx * side)
        }
        let startHead = arrow == .both ? head : 0
        let endHead = arrow == .none ? distance : distance - head
        var points = [point(startHead, -shaft), point(endHead, -shaft)]
        if arrow != .none { points += [point(endHead, -wing), end, point(endHead, wing)] }
        points += [point(endHead, shaft), point(startHead, shaft)]
        if arrow == .both { points += [point(startHead, wing), start, point(startHead, -wing)] }
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        return path
    }

    static func messageIcon(at center: CGPoint) -> (outline: CGPath, fold: CGPath) {
        let rect = CGRect(x: center.x - 9, y: center.y - 5.5, width: 18, height: 11)
        let fold = CGMutablePath()
        fold.addLines(between: [rect.origin, CGPoint(x: rect.midX, y: rect.midY + 1),
                                CGPoint(x: rect.maxX, y: rect.minY)])
        return (CGPath(rect: rect, transform: nil), fold)
    }

    static func endpointLabelPositions(_ points: [CGPoint]) -> (source: CGPoint, target: CGPoint) {
        func offset(from endpoint: CGPoint, toward next: CGPoint, vertical: CGFloat) -> CGPoint {
            let vector = direction(from: endpoint, to: next)
            let distance = min(32, hypot(endpoint.x - next.x, endpoint.y - next.y) / 2)
            return CGPoint(x: endpoint.x + vector.dx * distance + (abs(vector.dy) > 0.5 ? 28 : 0),
                           y: endpoint.y + vector.dy * distance + vertical)
        }
        let start = points[0]
        let end = points[points.count - 1]
        let next = points.dropFirst().first { $0 != start } ?? end
        let previous = points.reversed().dropFirst().first { $0 != end } ?? start
        return (offset(from: start, toward: next, vertical: 12),
                offset(from: end, toward: previous, vertical: -12))
    }
}
