import CoreGraphics
import Foundation

/// 连线几何：渲染与 SVG 导出共用，避免两套算法漂移。
public enum EdgeGeometry {
    private static let minStub: CGFloat = 16
    private static let defaultClearance: CGFloat = 24
    private static let obstacleMargin: CGFloat = 16

    public enum SegmentOrientation: Equatable {
        case horizontal, vertical
    }

    public struct SegmentHandle: Equatable {
        public let segmentIndex: Int
        public let orientation: SegmentOrientation
        public let start: CGPoint
        public let end: CGPoint

        public var midpoint: CGPoint {
            CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        }
    }

    public static func resolvedPorts(for edge: Edge, from source: Node, to target: Node) -> (from: Port, to: Port) {
        let rawFrom = edge.from.port ?? .auto
        let rawTo = edge.to.port ?? .auto
        return (
            resolvedPort(rawFrom, from: source, toward: target),
            resolvedPort(rawTo, from: target, toward: source)
        )
    }

    public static func polyline(
        for edge: Edge,
        from source: Node,
        to target: Node,
        obstacles: [Node] = []
    ) -> [CGPoint] {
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

        // 用户手动调整过折线路径时，保留手动拐点并自动贴合起止端口保持正交。
        if let manual = edge.waypoints, !manual.isEmpty {
            let start = anchor(node: source, port: fromPort, toward: target)
            let end = anchor(node: target, port: toPort, toward: source)
            return manualOrthogonalPolyline(from: start, fromPort: fromPort, to: end, toPort: toPort, waypoints: manual)
        }

        let obstacleIndex = ObstacleIndex(nodes: obstacles)
        let excludeA = obstacles.firstIndex { $0.id == source.id } ?? -1
        let excludeB = obstacles.firstIndex { $0.id == target.id } ?? -1
        return polyline(
            for: edge,
            from: source,
            to: target,
            rawFrom: rawFrom,
            rawTo: rawTo,
            fromPort: fromPort,
            toPort: toPort,
            obstacles: obstacleIndex,
            excludeA: excludeA,
            excludeB: excludeB
        )
    }

    private struct ObstacleRect {
        let index: Int
        let minX: CGFloat
        let maxX: CGFloat
        let minY: CGFloat
        let maxY: CGFloat
    }

    private struct ObstacleIndex {
        let byMinX: [ObstacleRect]
        let byMaxXDesc: [ObstacleRect]
        let byMinY: [ObstacleRect]
        let byMaxYDesc: [ObstacleRect]

        var isEmpty: Bool { byMinX.isEmpty }

        init(nodes: [Node]) {
            var items: [ObstacleRect] = []
            items.reserveCapacity(nodes.count)
            for (idx, node) in nodes.enumerated() {
                let r = node.rect.cgRect
                items.append(ObstacleRect(index: idx, minX: r.minX, maxX: r.maxX, minY: r.minY, maxY: r.maxY))
            }
            self.byMinX = items.sorted { $0.minX < $1.minX }
            self.byMaxXDesc = items.sorted { $0.maxX > $1.maxX }
            self.byMinY = items.sorted { $0.minY < $1.minY }
            self.byMaxYDesc = items.sorted { $0.maxY > $1.maxY }
        }
    }

    private static func polyline(
        for edge: Edge,
        from source: Node,
        to target: Node,
        rawFrom: Port,
        rawTo: Port,
        fromPort: Port,
        toPort: Port,
        obstacles: ObstacleIndex,
        excludeA: Int,
        excludeB: Int
    ) -> [CGPoint] {
        func route(from exit: Port, to entry: Port) -> [CGPoint] {
            var start = anchor(node: source, port: exit, toward: target)
            var end = anchor(node: target, port: entry, toward: source)
            alignNearlyCollinearAnchors(
                start: &start, fromPort: exit, source: source,
                end: &end, toPort: entry, target: target
            )
            return orthogonalRoute(
                from: start, fromPort: exit, sourceRect: source.rect.cgRect,
                to: end, toPort: entry, targetRect: target.rect.cgRect,
                obstacles: obstacles, excludeA: excludeA, excludeB: excludeB
            )
        }

        let preferred = route(from: fromPort, to: toPort)
        let preferredClean = hasTerminalClearance(preferred, from: fromPort, to: toPort)
            && preferred.count <= 4
            && !polylineIntersectsAny(preferred, obstacles: obstacles, excludeA: excludeA, excludeB: excludeB)
        guard rawFrom == .auto || rawTo == .auto, !preferredClean else { return preferred }

        // Keep the source's preferred exit when the target can accept the arrow on a different side.
        let exits = rawFrom == .auto ? [fromPort, perpendicular(to: fromPort, from: source, toward: target)] : [fromPort]
        let entries = rawTo == .auto ? [toPort, perpendicular(to: toPort, from: target, toward: source)] : [toPort]
        for exit in exits {
            for entry in entries where exit != fromPort || entry != toPort {
                let alternative = route(from: exit, to: entry)
                if hasTerminalClearance(alternative, from: exit, to: entry),
                   alternative.count <= 4,
                   !polylineIntersectsAny(alternative, obstacles: obstacles, excludeA: excludeA, excludeB: excludeB) {
                    return alternative
                }
            }
        }
        return preferred
    }

    private static func manualOrthogonalPolyline(
        from start: CGPoint,
        fromPort: Port,
        to end: CGPoint,
        toPort: Port,
        waypoints: [Vec2]
    ) -> [CGPoint] {
        var interior = waypoints.map { CGPoint(x: $0.x, y: $0.y) }
        if interior.count >= 2 {
            let w0 = interior[0]
            let w1 = interior[1]
            if abs(w0.x - w1.x) <= abs(w0.y - w1.y) {
                interior[0].y = start.y
            } else {
                interior[0].x = start.x
            }
            let last = interior.count - 1
            let wPrev = interior[last - 1]
            let wLast = interior[last]
            if abs(wPrev.x - wLast.x) <= abs(wPrev.y - wLast.y) {
                interior[last].y = end.y
            } else {
                interior[last].x = end.x
            }
        } else if interior.count == 1 {
            if fromPort == .n || fromPort == .s {
                interior[0] = CGPoint(x: start.x, y: end.y)
            } else {
                interior[0] = CGPoint(x: end.x, y: start.y)
            }
        }
        return simplifiedOrthogonal([start] + interior + [end])
    }

    private static func orthogonalRoute(
        from start: CGPoint,
        fromPort: Port,
        sourceRect: CGRect,
        to end: CGPoint,
        toPort: Port,
        targetRect: CGRect,
        obstacles: ObstacleIndex,
        excludeA: Int,
        excludeB: Int
    ) -> [CGPoint] {
        let startVertical = fromPort == .n || fromPort == .s
        let endVertical = toPort == .n || toPort == .s
        let hasOtherObstacles = obstacles.byMinX.count > ((excludeA >= 0 ? 1 : 0) + (excludeB >= 0 && excludeB != excludeA ? 1 : 0))

        // 1. 同侧端口（e->e, w->w, n->n, s->s）：必须向外绕出，并自动避让中间节点。
        if fromPort == toPort {
            switch fromPort {
            case .e:
                let yMin = min(start.y, end.y)
                let yMax = max(start.y, end.y)
                let baseX = max(start.x, end.x, sourceRect.maxX, targetRect.maxX) + defaultClearance
                let routeX = clearVerticalCorridor(
                    startingAt: baseX, yMin: yMin, yMax: yMax, direction: 1,
                    obstacles: obstacles, excludeA: excludeA, excludeB: excludeB
                )
                return simplifiedOrthogonal([start, CGPoint(x: routeX, y: start.y), CGPoint(x: routeX, y: end.y), end])
            case .w:
                let yMin = min(start.y, end.y)
                let yMax = max(start.y, end.y)
                let baseX = min(start.x, end.x, sourceRect.minX, targetRect.minX) - defaultClearance
                let routeX = clearVerticalCorridor(
                    startingAt: baseX, yMin: yMin, yMax: yMax, direction: -1,
                    obstacles: obstacles, excludeA: excludeA, excludeB: excludeB
                )
                return simplifiedOrthogonal([start, CGPoint(x: routeX, y: start.y), CGPoint(x: routeX, y: end.y), end])
            case .s:
                let xMin = min(start.x, end.x)
                let xMax = max(start.x, end.x)
                let baseY = max(start.y, end.y, sourceRect.maxY, targetRect.maxY) + defaultClearance
                let routeY = clearHorizontalCorridor(
                    startingAt: baseY, xMin: xMin, xMax: xMax, direction: 1,
                    obstacles: obstacles, excludeA: excludeA, excludeB: excludeB
                )
                return simplifiedOrthogonal([start, CGPoint(x: start.x, y: routeY), CGPoint(x: end.x, y: routeY), end])
            case .n:
                let xMin = min(start.x, end.x)
                let xMax = max(start.x, end.x)
                let baseY = min(start.y, end.y, sourceRect.minY, targetRect.minY) - defaultClearance
                let routeY = clearHorizontalCorridor(
                    startingAt: baseY, xMin: xMin, xMax: xMax, direction: -1,
                    obstacles: obstacles, excludeA: excludeA, excludeB: excludeB
                )
                return simplifiedOrthogonal([start, CGPoint(x: start.x, y: routeY), CGPoint(x: end.x, y: routeY), end])
            case .auto:
                break
            }
        }

        // 2. 垂直相对端口（s->n, n->s）
        if startVertical && endVertical {
            let goingDown = fromPort == .s
            let gap = goingDown ? (end.y - start.y) : (start.y - end.y)
            if abs(start.x - end.x) < 0.01 && gap >= 0 {
                if !segmentIntersectsAny(start, end, obstacles: obstacles, excludeA: excludeA, excludeB: excludeB) {
                    return [start, end]
                }
                // 直线被中间节点挡住，自动向更近的一侧绕行
                let stub = min(minStub, max(gap / 4, 8))
                let sY = goingDown ? start.y + stub : start.y - stub
                let eY = goingDown ? end.y - stub : end.y + stub
                let yMin = min(sY, eY)
                let yMax = max(sY, eY)
                let rightX = clearVerticalCorridor(
                    startingAt: max(start.x, sourceRect.maxX, targetRect.maxX) + defaultClearance,
                    yMin: yMin, yMax: yMax, direction: 1,
                    obstacles: obstacles, excludeA: -1, excludeB: -1, extraA: excludeA < 0 ? sourceRect : nil, extraB: excludeB < 0 ? targetRect : nil
                )
                let leftX = clearVerticalCorridor(
                    startingAt: min(start.x, sourceRect.minX, targetRect.minX) - defaultClearance,
                    yMin: yMin, yMax: yMax, direction: -1,
                    obstacles: obstacles, excludeA: -1, excludeB: -1, extraA: excludeA < 0 ? sourceRect : nil, extraB: excludeB < 0 ? targetRect : nil
                )
                let routeX = abs(rightX - start.x) <= abs(leftX - start.x) ? rightX : leftX
                return simplifiedOrthogonal([
                    start, CGPoint(x: start.x, y: sY), CGPoint(x: routeX, y: sY),
                    CGPoint(x: routeX, y: eY), CGPoint(x: end.x, y: eY), end
                ])
            }
            if gap >= 2 * minStub || (gap >= 0 && !hasOtherObstacles && gap >= 16) {
                let loY = min(start.y, end.y) + min(minStub, gap / 2)
                let hiY = max(start.y, end.y) - min(minStub, gap / 2)
                let midY = bestClearHorizontalY(
                    preferred: (start.y + end.y) / 2,
                    range: loY...max(loY, hiY),
                    xMin: min(start.x, end.x),
                    xMax: max(start.x, end.x),
                    obstacles: obstacles, excludeA: excludeA, excludeB: excludeB
                )
                return simplifiedOrthogonal([start, CGPoint(x: start.x, y: midY), CGPoint(x: end.x, y: midY), end])
            }
            // 反向折返（例如从下方节点的 s 绕回上方节点的 n）
            let sY = goingDown ? max(start.y, sourceRect.maxY) + defaultClearance
                               : min(start.y, sourceRect.minY) - defaultClearance
            let eY = goingDown ? min(end.y, targetRect.minY) - defaultClearance
                               : max(end.y, targetRect.maxY) + defaultClearance
            let yMin = min(sY, eY)
            let yMax = max(sY, eY)
            let rightX = clearVerticalCorridor(
                startingAt: max(start.x, end.x, sourceRect.maxX, targetRect.maxX) + defaultClearance,
                yMin: yMin, yMax: yMax, direction: 1,
                obstacles: obstacles, excludeA: -1, excludeB: -1, extraA: excludeA < 0 ? sourceRect : nil, extraB: excludeB < 0 ? targetRect : nil
            )
            let leftX = clearVerticalCorridor(
                startingAt: min(start.x, end.x, sourceRect.minX, targetRect.minX) - defaultClearance,
                yMin: yMin, yMax: yMax, direction: -1,
                obstacles: obstacles, excludeA: -1, excludeB: -1, extraA: excludeA < 0 ? sourceRect : nil, extraB: excludeB < 0 ? targetRect : nil
            )
            let rightCost = abs(rightX - start.x) + abs(rightX - end.x)
            let leftCost = abs(leftX - start.x) + abs(leftX - end.x)
            let routeX = rightCost <= leftCost ? rightX : leftX
            return simplifiedOrthogonal([
                start, CGPoint(x: start.x, y: sY), CGPoint(x: routeX, y: sY),
                CGPoint(x: routeX, y: eY), CGPoint(x: end.x, y: eY), end
            ])
        }

        // 3. 水平相对端口（e->w, w->e）
        if !startVertical && !endVertical {
            let goingRight = fromPort == .e
            let gap = goingRight ? (end.x - start.x) : (start.x - end.x)
            if abs(start.y - end.y) < 0.01 && gap >= 0 {
                if !segmentIntersectsAny(start, end, obstacles: obstacles, excludeA: excludeA, excludeB: excludeB) {
                    return [start, end]
                }
                let stub = min(minStub, max(gap / 4, 8))
                let sX = goingRight ? start.x + stub : start.x - stub
                let eX = goingRight ? end.x - stub : end.x + stub
                let xMin = min(sX, eX)
                let xMax = max(sX, eX)
                let bottomY = clearHorizontalCorridor(
                    startingAt: max(start.y, sourceRect.maxY, targetRect.maxY) + defaultClearance,
                    xMin: xMin, xMax: xMax, direction: 1,
                    obstacles: obstacles, excludeA: -1, excludeB: -1, extraA: excludeA < 0 ? sourceRect : nil, extraB: excludeB < 0 ? targetRect : nil
                )
                let topY = clearHorizontalCorridor(
                    startingAt: min(start.y, sourceRect.minY, targetRect.minY) - defaultClearance,
                    xMin: xMin, xMax: xMax, direction: -1,
                    obstacles: obstacles, excludeA: -1, excludeB: -1, extraA: excludeA < 0 ? sourceRect : nil, extraB: excludeB < 0 ? targetRect : nil
                )
                let routeY = abs(topY - start.y) <= abs(bottomY - start.y) ? topY : bottomY
                return simplifiedOrthogonal([
                    start, CGPoint(x: sX, y: start.y), CGPoint(x: sX, y: routeY),
                    CGPoint(x: eX, y: routeY), CGPoint(x: eX, y: end.y), end
                ])
            }
            if gap >= 2 * minStub || (gap >= 0 && !hasOtherObstacles && gap >= 16) {
                let loX = min(start.x, end.x) + min(minStub, gap / 2)
                let hiX = max(start.x, end.x) - min(minStub, gap / 2)
                let midX = bestClearVerticalX(
                    preferred: (start.x + end.x) / 2,
                    range: loX...max(loX, hiX),
                    yMin: min(start.y, end.y),
                    yMax: max(start.y, end.y),
                    obstacles: obstacles, excludeA: excludeA, excludeB: excludeB
                )
                return simplifiedOrthogonal([start, CGPoint(x: midX, y: start.y), CGPoint(x: midX, y: end.y), end])
            }
            let sX = goingRight ? max(start.x, sourceRect.maxX) + defaultClearance
                                : min(start.x, sourceRect.minX) - defaultClearance
            let eX = goingRight ? min(end.x, targetRect.minX) - defaultClearance
                                : max(end.x, targetRect.maxX) + defaultClearance
            let xMin = min(sX, eX)
            let xMax = max(sX, eX)
            let bottomY = clearHorizontalCorridor(
                startingAt: max(start.y, end.y, sourceRect.maxY, targetRect.maxY) + defaultClearance,
                xMin: xMin, xMax: xMax, direction: 1,
                obstacles: obstacles, excludeA: -1, excludeB: -1, extraA: excludeA < 0 ? sourceRect : nil, extraB: excludeB < 0 ? targetRect : nil
            )
            let topY = clearHorizontalCorridor(
                startingAt: min(start.y, end.y, sourceRect.minY, targetRect.minY) - defaultClearance,
                xMin: xMin, xMax: xMax, direction: -1,
                obstacles: obstacles, excludeA: -1, excludeB: -1, extraA: excludeA < 0 ? sourceRect : nil, extraB: excludeB < 0 ? targetRect : nil
            )
            let bottomCost = abs(bottomY - start.y) + abs(bottomY - end.y)
            let topCost = abs(topY - start.y) + abs(topY - end.y)
            let routeY = topCost <= bottomCost ? topY : bottomY
            return simplifiedOrthogonal([
                start, CGPoint(x: sX, y: start.y), CGPoint(x: sX, y: routeY),
                CGPoint(x: eX, y: routeY), CGPoint(x: eX, y: end.y), end
            ])
        }

        // 4. 垂直 + 水平正交端口
        if startVertical {
            let corner = CGPoint(x: start.x, y: end.y)
            let fromOutward = fromPort == .s ? (corner.y - start.y) : (start.y - corner.y)
            let toOutward = toPort == .e ? (corner.x - end.x) : (end.x - corner.x)
            if fromOutward >= 1 && toOutward >= 1
                && !segmentIntersectsAny(start, corner, obstacles: obstacles, excludeA: excludeA, excludeB: excludeB)
                && !segmentIntersectsAny(corner, end, obstacles: obstacles, excludeA: excludeA, excludeB: excludeB) {
                return simplifiedOrthogonal([start, corner, end])
            }
            let outY = fromPort == .s
                ? max(start.y, sourceRect.maxY) + defaultClearance
                : min(start.y, sourceRect.minY) - defaultClearance
            let entryXBase = toPort == .e
                ? max(end.x, targetRect.maxX) + defaultClearance
                : min(end.x, targetRect.minX) - defaultClearance
            let entryX = clearVerticalCorridor(
                startingAt: entryXBase,
                yMin: min(outY, end.y),
                yMax: max(outY, end.y),
                direction: toPort == .e ? 1 : -1,
                obstacles: obstacles, excludeA: excludeA, excludeB: excludeB
            )
            return simplifiedOrthogonal([
                start, CGPoint(x: start.x, y: outY),
                CGPoint(x: entryX, y: outY), CGPoint(x: entryX, y: end.y), end
            ])
        } else {
            let corner = CGPoint(x: end.x, y: start.y)
            let fromOutward = fromPort == .e ? (corner.x - start.x) : (start.x - corner.x)
            let toOutward = toPort == .s ? (corner.y - end.y) : (end.y - corner.y)
            if fromOutward >= 1 && toOutward >= 1
                && !segmentIntersectsAny(start, corner, obstacles: obstacles, excludeA: excludeA, excludeB: excludeB)
                && !segmentIntersectsAny(corner, end, obstacles: obstacles, excludeA: excludeA, excludeB: excludeB) {
                return simplifiedOrthogonal([start, corner, end])
            }
            let entryY = toPort == .s
                ? max(end.y, targetRect.maxY) + defaultClearance
                : min(end.y, targetRect.minY) - defaultClearance
            let outXBase = fromPort == .e
                ? max(start.x, sourceRect.maxX) + defaultClearance
                : min(start.x, sourceRect.minX) - defaultClearance
            let outX = clearVerticalCorridor(
                startingAt: outXBase,
                yMin: min(start.y, entryY),
                yMax: max(start.y, entryY),
                direction: fromPort == .e ? 1 : -1,
                obstacles: obstacles, excludeA: excludeA, excludeB: excludeB
            )
            return simplifiedOrthogonal([
                start, CGPoint(x: outX, y: start.y),
                CGPoint(x: outX, y: entryY), CGPoint(x: end.x, y: entryY), end
            ])
        }
    }

    private static func clearVerticalCorridor(
        startingAt initialX: CGFloat,
        yMin: CGFloat,
        yMax: CGFloat,
        direction: CGFloat,
        obstacles: ObstacleIndex,
        excludeA: Int,
        excludeB: Int,
        extraA: CGRect? = nil,
        extraB: CGRect? = nil
    ) -> CGFloat {
        var x = initialX
        let margin = obstacleMargin
        let yLo = yMin - margin
        let yHi = yMax + margin

        func applyExtra(_ rect: CGRect) {
            guard rect.maxY > yLo && rect.minY < yHi else { return }
            if rect.minX - margin < x && rect.maxX + margin > x {
                let next = direction > 0 ? rect.maxX + margin : rect.minX - margin
                if direction > 0 ? (next > x + 0.01) : (next < x - 0.01) {
                    x = next
                }
            }
        }

        if let extraA { applyExtra(extraA) }
        if let extraB { applyExtra(extraB) }

        if direction > 0 {
            for obs in obstacles.byMinX {
                if obs.minX - margin >= x { break }
                if obs.index == excludeA || obs.index == excludeB { continue }
                guard obs.maxY > yLo && obs.minY < yHi else { continue }
                let next = obs.maxX + margin
                if next > x + 0.01 { x = next }
            }
        } else {
            for obs in obstacles.byMaxXDesc {
                if obs.maxX + margin <= x { break }
                if obs.index == excludeA || obs.index == excludeB { continue }
                guard obs.maxY > yLo && obs.minY < yHi else { continue }
                let next = obs.minX - margin
                if next < x - 0.01 { x = next }
            }
        }
        if let extraA { applyExtra(extraA) }
        if let extraB { applyExtra(extraB) }
        return x
    }

    private static func clearHorizontalCorridor(
        startingAt initialY: CGFloat,
        xMin: CGFloat,
        xMax: CGFloat,
        direction: CGFloat,
        obstacles: ObstacleIndex,
        excludeA: Int,
        excludeB: Int,
        extraA: CGRect? = nil,
        extraB: CGRect? = nil
    ) -> CGFloat {
        var y = initialY
        let margin = obstacleMargin
        let xLo = xMin - margin
        let xHi = xMax + margin

        func applyExtra(_ rect: CGRect) {
            guard rect.maxX > xLo && rect.minX < xHi else { return }
            if rect.minY - margin < y && rect.maxY + margin > y {
                let next = direction > 0 ? rect.maxY + margin : rect.minY - margin
                if direction > 0 ? (next > y + 0.01) : (next < y - 0.01) {
                    y = next
                }
            }
        }

        if let extraA { applyExtra(extraA) }
        if let extraB { applyExtra(extraB) }

        if direction > 0 {
            for obs in obstacles.byMinY {
                if obs.minY - margin >= y { break }
                if obs.index == excludeA || obs.index == excludeB { continue }
                guard obs.maxX > xLo && obs.minX < xHi else { continue }
                let next = obs.maxY + margin
                if next > y + 0.01 { y = next }
            }
        } else {
            for obs in obstacles.byMaxYDesc {
                if obs.maxY + margin <= y { break }
                if obs.index == excludeA || obs.index == excludeB { continue }
                guard obs.maxX > xLo && obs.minX < xHi else { continue }
                let next = obs.minY - margin
                if next < y - 0.01 { y = next }
            }
        }
        if let extraA { applyExtra(extraA) }
        if let extraB { applyExtra(extraB) }
        return y
    }

    private static func bestClearVerticalX(
        preferred: CGFloat,
        range: ClosedRange<CGFloat>,
        yMin: CGFloat,
        yMax: CGFloat,
        obstacles: ObstacleIndex,
        excludeA: Int,
        excludeB: Int
    ) -> CGFloat {
        let clamped = min(max(preferred, range.lowerBound), range.upperBound)
        if !segmentIntersectsAny(CGPoint(x: clamped, y: yMin), CGPoint(x: clamped, y: yMax),
                                 obstacles: obstacles, excludeA: excludeA, excludeB: excludeB) {
            return clamped
        }
        var bestCandidate: CGFloat?
        var bestDist = CGFloat.infinity
        for obs in obstacles.byMinY {
            if obs.minY >= yMax { break }
            if obs.index == excludeA || obs.index == excludeB || obs.maxY <= yMin { continue }
            let left = obs.minX - obstacleMargin
            if range.contains(left) {
                let dist = abs(left - clamped)
                if dist < bestDist, !segmentIntersectsAny(CGPoint(x: left, y: yMin), CGPoint(x: left, y: yMax),
                                                          obstacles: obstacles, excludeA: excludeA, excludeB: excludeB) {
                    bestDist = dist
                    bestCandidate = left
                }
            }
            let right = obs.maxX + obstacleMargin
            if range.contains(right) {
                let dist = abs(right - clamped)
                if dist < bestDist, !segmentIntersectsAny(CGPoint(x: right, y: yMin), CGPoint(x: right, y: yMax),
                                                          obstacles: obstacles, excludeA: excludeA, excludeB: excludeB) {
                    bestDist = dist
                    bestCandidate = right
                }
            }
        }
        return bestCandidate ?? clamped
    }

    private static func bestClearHorizontalY(
        preferred: CGFloat,
        range: ClosedRange<CGFloat>,
        xMin: CGFloat,
        xMax: CGFloat,
        obstacles: ObstacleIndex,
        excludeA: Int,
        excludeB: Int
    ) -> CGFloat {
        let clamped = min(max(preferred, range.lowerBound), range.upperBound)
        if !segmentIntersectsAny(CGPoint(x: xMin, y: clamped), CGPoint(x: xMax, y: clamped),
                                 obstacles: obstacles, excludeA: excludeA, excludeB: excludeB) {
            return clamped
        }
        var bestCandidate: CGFloat?
        var bestDist = CGFloat.infinity
        for obs in obstacles.byMinX {
            if obs.minX >= xMax { break }
            if obs.index == excludeA || obs.index == excludeB || obs.maxX <= xMin { continue }
            let top = obs.minY - obstacleMargin
            if range.contains(top) {
                let dist = abs(top - clamped)
                if dist < bestDist, !segmentIntersectsAny(CGPoint(x: xMin, y: top), CGPoint(x: xMax, y: top),
                                                          obstacles: obstacles, excludeA: excludeA, excludeB: excludeB) {
                    bestDist = dist
                    bestCandidate = top
                }
            }
            let bottom = obs.maxY + obstacleMargin
            if range.contains(bottom) {
                let dist = abs(bottom - clamped)
                if dist < bestDist, !segmentIntersectsAny(CGPoint(x: xMin, y: bottom), CGPoint(x: xMax, y: bottom),
                                                          obstacles: obstacles, excludeA: excludeA, excludeB: excludeB) {
                    bestDist = dist
                    bestCandidate = bottom
                }
            }
        }
        return bestCandidate ?? clamped
    }

    private static func segmentIntersectsAny(
        _ a: CGPoint, _ b: CGPoint,
        obstacles: ObstacleIndex,
        excludeA: Int,
        excludeB: Int
    ) -> Bool {
        guard !obstacles.isEmpty else { return false }
        if abs(a.x - b.x) < 0.01 {
            let x = a.x
            let minY = min(a.y, b.y) - 4
            let maxY = max(a.y, b.y) + 4
            for obs in obstacles.byMinX {
                if obs.minX - 4 >= x { break }
                if obs.index == excludeA || obs.index == excludeB { continue }
                if obs.maxX + 4 > x && obs.maxY > minY && obs.minY < maxY {
                    return true
                }
            }
        } else if abs(a.y - b.y) < 0.01 {
            let y = a.y
            let minX = min(a.x, b.x) - 4
            let maxX = max(a.x, b.x) + 4
            for obs in obstacles.byMinY {
                if obs.minY - 4 >= y { break }
                if obs.index == excludeA || obs.index == excludeB { continue }
                if obs.maxY + 4 > y && obs.maxX > minX && obs.minX < maxX {
                    return true
                }
            }
        }
        return false
    }

    private static func polylineIntersectsAny(
        _ points: [CGPoint],
        obstacles: ObstacleIndex,
        excludeA: Int,
        excludeB: Int
    ) -> Bool {
        guard !obstacles.isEmpty, points.count >= 2 else { return false }
        for index in 0..<(points.count - 1) {
            if segmentIntersectsAny(points[index], points[index + 1],
                                    obstacles: obstacles, excludeA: excludeA, excludeB: excludeB) {
                return true
            }
        }
        return false
    }

    private static func simplifiedOrthogonal(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count >= 2 else { return points }
        var deduped: [CGPoint] = [points[0]]
        for point in points.dropFirst() {
            if let last = deduped.last, hypot(point.x - last.x, point.y - last.y) < 0.01 {
                continue
            }
            deduped.append(point)
        }
        if deduped.count < 2 {
            return [points[0], points[points.count - 1]]
        }
        var result: [CGPoint] = [deduped[0]]
        for index in 1..<(deduped.count - 1) {
            let prev = result[result.count - 1]
            let curr = deduped[index]
            let next = deduped[index + 1]
            let collinearX = abs(prev.x - curr.x) < 0.01 && abs(curr.x - next.x) < 0.01
            let collinearY = abs(prev.y - curr.y) < 0.01 && abs(curr.y - next.y) < 0.01
            if collinearX || collinearY { continue }
            result.append(curr)
        }
        result.append(deduped[deduped.count - 1])
        return result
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
        if (fromPort == .e || fromPort == .w) && (toPort == .e || toPort == .w) {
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
        } else if (fromPort == .n || fromPort == .s) && (toPort == .n || toPort == .s) {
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
        let startVertical = fromPort == .auto ? preferVertical : (fromPort == .n || fromPort == .s)
        let endVertical = toPort == .auto ? preferVertical : (toPort == .n || toPort == .s)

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
    public static func arrowHead(at point: CGPoint, direction: CGVector, size: CGFloat = 8.8) -> [CGPoint] {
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
    public static func hitBounds(for edge: Edge, points: [CGPoint]) -> CGRect {
        let margin: CGFloat
        switch edge.ornament {
        case .curve: margin = 30
        case .block, .link, .message: margin = 10
        default: margin = 6
        }
        guard let first = points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points.dropFirst() {
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            .insetBy(dx: -margin, dy: -margin)
    }

    public static func hitBounds(
        for edge: Edge,
        from source: Node,
        to target: Node,
        obstacles: [Node] = []
    ) -> CGRect {
        let points = polyline(for: edge, from: source, to: target, obstacles: obstacles)
        let routeBounds = hitBounds(for: edge, points: points)
        let base = source.rect.cgRect.union(target.rect.cgRect)
        return routeBounds.isNull ? base : base.union(routeBounds)
    }

    /// 返回正交连线上允许拖拽调整的线段列表。
    public static func draggableSegments(for edge: Edge, points: [CGPoint]) -> [SegmentHandle] {
        let ornament = edge.ornament
        guard edge.effectiveKind == .orthogonal,
              ornament != .curve, ornament != .block, ornament != .link,
              points.count >= 2 else { return [] }
        let range: Range<Int> = points.count >= 4 ? 1..<(points.count - 2) : 0..<(points.count - 1)
        var handles: [SegmentHandle] = []
        for index in range {
            let a = points[index]
            let b = points[index + 1]
            let dx = abs(b.x - a.x)
            let dy = abs(b.y - a.y)
            let length = hypot(dx, dy)
            guard length >= 10 else { continue }
            if dx < 0.5 && dy >= 10 {
                handles.append(SegmentHandle(segmentIndex: index, orientation: .vertical, start: a, end: b))
            } else if dy < 0.5 && dx >= 10 {
                handles.append(SegmentHandle(segmentIndex: index, orientation: .horizontal, start: a, end: b))
            }
        }
        return handles
    }

    /// 计算可拖拽线段手柄的绘制中心：默认位于线段中点；若与标签等障碍区域重叠，则沿线段平移避让，无足够空间时返回 nil。
    public static func segmentHandleAnchor(
        for segment: SegmentHandle,
        pillLength: CGFloat,
        pillThickness: CGFloat,
        avoiding obstacles: [CGRect],
        clearance: CGFloat = 8,
        endpointClearance: CGFloat = 8
    ) -> CGPoint? {
        let mid = segment.midpoint
        let pillW = segment.orientation == .horizontal ? pillLength : pillThickness
        let pillH = segment.orientation == .horizontal ? pillThickness : pillLength
        let defaultRect = CGRect(x: mid.x - pillW / 2, y: mid.y - pillH / 2, width: pillW, height: pillH)
            .insetBy(dx: -clearance, dy: -clearance)
        if !obstacles.contains(where: { !$0.isNull && !$0.isEmpty && $0.intersects(defaultRect) }) {
            return mid
        }

        let halfPill = pillLength / 2
        let halfThick = pillThickness / 2
        let segMin: CGFloat
        let segMax: CGFloat
        let fixedCoord: CGFloat
        let midCoord: CGFloat
        if segment.orientation == .vertical {
            segMin = min(segment.start.y, segment.end.y)
            segMax = max(segment.start.y, segment.end.y)
            fixedCoord = mid.x
            midCoord = mid.y
        } else {
            segMin = min(segment.start.x, segment.end.x)
            segMax = max(segment.start.x, segment.end.x)
            fixedCoord = mid.y
            midCoord = mid.x
        }

        let usableMin = segMin + endpointClearance + halfPill
        let usableMax = segMax - endpointClearance - halfPill
        guard usableMin <= usableMax else { return nil }

        var blocked: [(CGFloat, CGFloat)] = []
        for rect in obstacles {
            guard !rect.isNull && !rect.isEmpty else { continue }
            if segment.orientation == .vertical {
                guard rect.minX - clearance - halfThick < fixedCoord,
                      rect.maxX + clearance + halfThick > fixedCoord else { continue }
                blocked.append((rect.minY - clearance - halfPill, rect.maxY + clearance + halfPill))
            } else {
                guard rect.minY - clearance - halfThick < fixedCoord,
                      rect.maxY + clearance + halfThick > fixedCoord else { continue }
                blocked.append((rect.minX - clearance - halfPill, rect.maxX + clearance + halfPill))
            }
        }
        blocked.sort { $0.0 < $1.0 }

        var free: [(CGFloat, CGFloat)] = []
        var cursor = usableMin
        for (bMin, bMax) in blocked {
            if bMax <= cursor { continue }
            if bMin >= usableMax { break }
            if bMin > cursor {
                free.append((cursor, min(bMin, usableMax)))
            }
            cursor = max(cursor, bMax)
            if cursor > usableMax { break }
        }
        if cursor <= usableMax {
            free.append((cursor, usableMax))
        }
        guard !free.isEmpty else { return nil }

        var bestCoord: CGFloat?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (lo, hi) in free {
            let candidate = min(max(midCoord, lo), hi)
            let dist = abs(candidate - midCoord)
            if dist < bestDist - 0.001 {
                bestDist = dist
                bestCoord = candidate
            }
        }
        guard let coord = bestCoord else { return nil }
        return segment.orientation == .vertical
            ? CGPoint(x: fixedCoord, y: coord)
            : CGPoint(x: coord, y: fixedCoord)
    }

    /// 命中测试：检测光标是否落在该正交连线的可拖拽线段上（避开起止端点圆柄区域）。
    public static func segmentHit(
        at point: CGPoint,
        for edge: Edge,
        points: [CGPoint],
        tolerance: CGFloat,
        endpointExclusion: CGFloat = 10
    ) -> SegmentHandle? {
        guard let first = points.first, let last = points.last else { return nil }
        if hypot(point.x - first.x, point.y - first.y) <= endpointExclusion
            || hypot(point.x - last.x, point.y - last.y) <= endpointExclusion {
            return nil
        }
        let segments = draggableSegments(for: edge, points: points)
        var best: (handle: SegmentHandle, dist: CGFloat)?
        for segment in segments {
            let d = distance(from: point, to: [segment.start, segment.end])
            if d <= tolerance {
                if let current = best {
                    if d < current.dist { best = (segment, d) }
                } else {
                    best = (segment, d)
                }
            }
        }
        return best?.handle
    }

    /// 根据用户拖拽线段的位置，计算新的内部拐点列表（保持正交连接且端点锚点不变）。
    public static func waypointsByDraggingSegment(
        _ segmentIndex: Int,
        in points: [CGPoint],
        fromPort: Port,
        toPort: Port,
        to cursor: CGPoint,
        snapStep: CGFloat = 0.5
    ) -> [Vec2] {
        guard points.count >= 2, segmentIndex >= 0, segmentIndex < points.count - 1 else { return [] }
        let step = max(snapStep, 0.5)
        func quantize(_ value: CGFloat) -> CGFloat { (value / step).rounded() * step }

        let a = points[segmentIndex]
        let b = points[segmentIndex + 1]
        let isVertical = abs(b.x - a.x) <= abs(b.y - a.y)
        var updated = points

        if segmentIndex >= 1 && segmentIndex <= points.count - 3 {
            // 内部线段：直接沿垂直方向平移两端拐点
            if isVertical {
                let targetX = quantize(cursor.x)
                updated[segmentIndex].x = targetX
                updated[segmentIndex + 1].x = targetX
            } else {
                let targetY = quantize(cursor.y)
                updated[segmentIndex].y = targetY
                updated[segmentIndex + 1].y = targetY
            }
        } else if points.count == 2 {
            // 2 点直线正交边：两端留出短桩后整体平移中段
            let start = points[0]
            let end = points[1]
            let len = hypot(end.x - start.x, end.y - start.y)
            let stub = min(minStub, max(len / 4, 8))
            if isVertical {
                let targetX = quantize(cursor.x)
                let dir: CGFloat = end.y >= start.y ? 1 : -1
                let sY = start.y + dir * stub
                let eY = end.y - dir * stub
                updated = [
                    start,
                    CGPoint(x: start.x, y: sY),
                    CGPoint(x: targetX, y: sY),
                    CGPoint(x: targetX, y: eY),
                    CGPoint(x: end.x, y: eY),
                    end
                ]
            } else {
                let targetY = quantize(cursor.y)
                let dir: CGFloat = end.x >= start.x ? 1 : -1
                let sX = start.x + dir * stub
                let eX = end.x - dir * stub
                updated = [
                    start,
                    CGPoint(x: sX, y: start.y),
                    CGPoint(x: sX, y: targetY),
                    CGPoint(x: eX, y: targetY),
                    CGPoint(x: eX, y: end.y),
                    end
                ]
            }
        } else if segmentIndex == 0 {
            // 紧贴起点的第一段（常见于 3 点 L 形边）：在起点侧留出短桩后平移该段
            let start = points[0]
            let next = points[1]
            if isVertical {
                let targetX = quantize(cursor.x)
                let dir: CGFloat = (fromPort == .s) ? 1 : (fromPort == .n ? -1 : (next.y >= start.y ? 1 : -1))
                let sY = start.y + dir * min(minStub, max(abs(next.y - start.y) / 3, 8))
                updated[1].x = targetX
                updated.insert(contentsOf: [CGPoint(x: start.x, y: sY), CGPoint(x: targetX, y: sY)], at: 1)
            } else {
                let targetY = quantize(cursor.y)
                let dir: CGFloat = (fromPort == .e) ? 1 : (fromPort == .w ? -1 : (next.x >= start.x ? 1 : -1))
                let sX = start.x + dir * min(minStub, max(abs(next.x - start.x) / 3, 8))
                updated[1].y = targetY
                updated.insert(contentsOf: [CGPoint(x: sX, y: start.y), CGPoint(x: sX, y: targetY)], at: 1)
            }
        } else {
            // 紧贴终点的最后一段（segmentIndex == points.count - 2）
            let lastIdx = points.count - 1
            let prev = points[lastIdx - 1]
            let end = points[lastIdx]
            if isVertical {
                let targetX = quantize(cursor.x)
                let dir: CGFloat = (toPort == .s) ? 1 : (toPort == .n ? -1 : (prev.y >= end.y ? 1 : -1))
                let eY = end.y + dir * min(minStub, max(abs(end.y - prev.y) / 3, 8))
                updated[lastIdx - 1].x = targetX
                updated.insert(contentsOf: [CGPoint(x: targetX, y: eY), CGPoint(x: end.x, y: eY)], at: lastIdx)
            } else {
                let targetY = quantize(cursor.y)
                let dir: CGFloat = (toPort == .e) ? 1 : (toPort == .w ? -1 : (prev.x >= end.x ? 1 : -1))
                let eX = end.x + dir * min(minStub, max(abs(end.x - prev.x) / 3, 8))
                updated[lastIdx - 1].y = targetY
                updated.insert(contentsOf: [CGPoint(x: eX, y: targetY), CGPoint(x: eX, y: end.y)], at: lastIdx)
            }
        }

        let simplified = simplifiedOrthogonal(updated)
        guard simplified.count >= 3 else { return [] }
        return simplified.dropFirst().dropLast().map { Vec2(x: $0.x, y: $0.y).quantized() }
    }

    public static func labelPosition(for edge: Edge, at midpoint: CGPoint) -> CGPoint {
        edge.ornament == .message ? CGPoint(x: midpoint.x, y: midpoint.y - 16) : midpoint
    }

    /// 批量计算整张图的连线折线，并对共享同侧通道的重叠正交连线自动分道，避免引线挤在一起。
    public static func polylines(in graph: Graph) -> [String: [CGPoint]] {
        guard !graph.edges.isEmpty else { return [:] }
        let indexByID = graph.indexOfNode
        let obstacleIndex = ObstacleIndex(nodes: graph.nodes)
        var routes: [String: [CGPoint]] = [:]
        routes.reserveCapacity(graph.edges.count)

        struct Corridor {
            let edgeID: String
            let segmentIndex: Int
            var coord: CGFloat
            let spanMin: CGFloat
            let spanMax: CGFloat
            let sideSign: Int // +1: 外侧正方向(右/下), -1: 外侧负方向(左/上), 0: 居中
            let hasLabel: Bool
            var span: CGFloat { spanMax - spanMin }
        }

        var verticalCorridors: [Corridor] = []
        var horizontalCorridors: [Corridor] = []

        for edge in graph.edges {
            guard let fromIdx = indexByID[edge.from.node], let toIdx = indexByID[edge.to.node] else { continue }
            let from = graph.nodes[fromIdx]
            let to = graph.nodes[toIdx]
            let rawFrom = edge.from.port ?? .auto
            let rawTo = edge.to.port ?? .auto
            let fromPort = resolvedPort(rawFrom, from: from, toward: to)
            let toPort = resolvedPort(rawTo, from: to, toward: from)
            let ornament = edge.ornament
            let pts: [CGPoint]
            if edge.effectiveKind != .orthogonal || ornament == .curve || ornament == .block || ornament == .link {
                let start = anchor(node: from, port: fromPort, toward: to)
                let end = anchor(node: to, port: toPort, toward: from)
                pts = ornament == .curve ? curvedPoints(from: start, to: end) : [start, end]
            } else if let manual = edge.waypoints, !manual.isEmpty {
                let start = anchor(node: from, port: fromPort, toward: to)
                let end = anchor(node: to, port: toPort, toward: from)
                pts = manualOrthogonalPolyline(from: start, fromPort: fromPort, to: end, toPort: toPort, waypoints: manual)
            } else {
                pts = polyline(
                    for: edge, from: from, to: to,
                    rawFrom: rawFrom, rawTo: rawTo, fromPort: fromPort, toPort: toPort,
                    obstacles: obstacleIndex, excludeA: fromIdx, excludeB: toIdx
                )
            }
            routes[edge.id] = pts

            guard edge.waypoints == nil,
                  edge.effectiveKind == .orthogonal,
                  ornament != .curve, ornament != .block, ornament != .link,
                  pts.count >= 4,
                  let start = pts.first, let end = pts.last else { continue }

            let hasLabel = !(edge.label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            for idx in 1..<(pts.count - 2) {
                let a = pts[idx]
                let b = pts[idx + 1]
                if abs(a.x - b.x) < 0.5 && abs(a.y - b.y) >= 8 {
                    let sign: Int
                    if a.x >= max(start.x, end.x) - 0.5 { sign = 1 }
                    else if a.x <= min(start.x, end.x) + 0.5 { sign = -1 }
                    else { sign = 0 }
                    verticalCorridors.append(Corridor(
                        edgeID: edge.id, segmentIndex: idx, coord: a.x,
                        spanMin: min(a.y, b.y), spanMax: max(a.y, b.y),
                        sideSign: sign, hasLabel: hasLabel
                    ))
                } else if abs(a.y - b.y) < 0.5 && abs(a.x - b.x) >= 8 {
                    let sign: Int
                    if a.y >= max(start.y, end.y) - 0.5 { sign = 1 }
                    else if a.y <= min(start.y, end.y) + 0.5 { sign = -1 }
                    else { sign = 0 }
                    horizontalCorridors.append(Corridor(
                        edgeID: edge.id, segmentIndex: idx, coord: a.y,
                        spanMin: min(a.x, b.x), spanMax: max(a.x, b.x),
                        sideSign: sign, hasLabel: hasLabel
                    ))
                }
            }
        }

        guard verticalCorridors.count > 1 || horizontalCorridors.count > 1 else { return routes }
        let baseLaneSpacing: CGFloat = 24
        let labeledLaneSpacing: CGFloat = 30

        func separate(_ corridors: [Corridor], isVertical: Bool) {
            guard corridors.count > 1 else { return }
            // 短跨度优先占内侧车道，长跨度依次向外侧排布，避免平行线交叉。
            let ordered = corridors.sorted { lhs, rhs in
                if abs(lhs.span - rhs.span) > 0.5 { return lhs.span < rhs.span }
                return lhs.edgeID < rhs.edgeID
            }
            var placed: [Corridor] = []
            placed.reserveCapacity(ordered.count)

            for var current in ordered {
                let direction: CGFloat = current.sideSign < 0 ? -1 : 1
                var changed = false
                for _ in 0..<(placed.count + 2) {
                    var conflictFound = false
                    for other in placed where other.edgeID != current.edgeID {
                        let overlaps = min(current.spanMax, other.spanMax) - max(current.spanMin, other.spanMin) > -8
                        guard overlaps else { continue }
                        let spacing = (current.hasLabel || other.hasLabel) ? labeledLaneSpacing : baseLaneSpacing
                        if abs(current.coord - other.coord) < spacing - 0.5 {
                            if direction > 0 {
                                current.coord = max(current.coord, other.coord + spacing)
                            } else {
                                current.coord = min(current.coord, other.coord - spacing)
                            }
                            if isVertical {
                                current.coord = clearVerticalCorridor(
                                    startingAt: current.coord, yMin: current.spanMin, yMax: current.spanMax,
                                    direction: direction, obstacles: obstacleIndex, excludeA: -1, excludeB: -1
                                )
                            } else {
                                current.coord = clearHorizontalCorridor(
                                    startingAt: current.coord, xMin: current.spanMin, xMax: current.spanMax,
                                    direction: direction, obstacles: obstacleIndex, excludeA: -1, excludeB: -1
                                )
                            }
                            conflictFound = true
                            changed = true
                        }
                    }
                    if !conflictFound { break }
                }
                if changed, var pts = routes[current.edgeID],
                   current.segmentIndex >= 1, current.segmentIndex < pts.count - 2 {
                    if isVertical {
                        pts[current.segmentIndex].x = current.coord
                        pts[current.segmentIndex + 1].x = current.coord
                    } else {
                        pts[current.segmentIndex].y = current.coord
                        pts[current.segmentIndex + 1].y = current.coord
                    }
                    routes[current.edgeID] = pts
                }
                placed.append(current)
            }
        }

        separate(verticalCorridors, isVertical: true)
        separate(horizontalCorridors, isVertical: false)
        return routes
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
