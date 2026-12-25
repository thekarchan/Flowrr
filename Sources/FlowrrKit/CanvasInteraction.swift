import CoreGraphics

public struct CanvasOptions: Equatable {
    public var showGrid: Bool
    public var showCoordinates: Bool
    public var snapToGrid: Bool
    public var smartGuides: Bool
    public var defaultEdgeKind: EdgeKind
    public var defaultArrowStyle: ArrowStyle
    public var pageSetup: CanvasPageSetup

    public init(
        showGrid: Bool = true, showCoordinates: Bool = false, snapToGrid: Bool = false, smartGuides: Bool = true,
        defaultEdgeKind: EdgeKind = .orthogonal, defaultArrowStyle: ArrowStyle = .end,
        pageSetup: CanvasPageSetup = .infinite
    ) {
        self.showGrid = showGrid
        self.showCoordinates = showCoordinates
        self.snapToGrid = snapToGrid
        self.smartGuides = smartGuides
        self.defaultEdgeKind = defaultEdgeKind
        self.defaultArrowStyle = defaultArrowStyle
        self.pageSetup = pageSetup
    }
}

public enum CanvasInteraction {
    public static let gridStep = 8.0
    public static let cardinalPorts: [Port] = [.n, .e, .s, .w]
    private static let portHandleOffset: CGFloat = 9
    private static let portHandleRadius: CGFloat = 3.75

    public enum ResizeCorner: CaseIterable, Equatable {
        case topLeft, topRight, bottomLeft, bottomRight

        public var handle: ResizeHandle {
            switch self {
            case .topLeft: .topLeft
            case .topRight: .topRight
            case .bottomLeft: .bottomLeft
            case .bottomRight: .bottomRight
            }
        }
    }

    public enum ResizeHandle: CaseIterable, Equatable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    /// 检测鼠标是否靠近节点边缘或四角（避开 4 个连线端口圆点），返回对应的双向缩放方向。
    public static func resizeHandle(at point: CGPoint, for node: Node, zoom: CGFloat) -> ResizeHandle? {
        let safeZoom = max(zoom, 0.1)
        let portRadius = 7.0 / safeZoom
        for port in cardinalPorts {
            let frame = portHandleFrame(for: port, of: node, zoom: safeZoom)
            if hypot(point.x - frame.midX, point.y - frame.midY) <= portRadius {
                return nil
            }
        }
        return resizeHandle(at: point, for: node.rect.cgRect, zoom: safeZoom)
    }

    /// 检测鼠标是否靠近任意矩形（如节点或分组框）的四边或四角，返回对应的双向缩放方向。
    public static func resizeHandle(at point: CGPoint, for rect: CGRect, zoom: CGFloat) -> ResizeHandle? {
        let safeZoom = max(zoom, 0.1)
        let edgeTol = 6.0 / safeZoom
        let cornerTol = min(10.0 / safeZoom, min(rect.width, rect.height) * 0.25)

        if hypot(point.x - rect.minX, point.y - rect.minY) <= cornerTol { return .topLeft }
        if hypot(point.x - rect.maxX, point.y - rect.minY) <= cornerTol { return .topRight }
        if hypot(point.x - rect.minX, point.y - rect.maxY) <= cornerTol { return .bottomLeft }
        if hypot(point.x - rect.maxX, point.y - rect.maxY) <= cornerTol { return .bottomRight }

        let inXBand = point.x >= rect.minX - edgeTol && point.x <= rect.maxX + edgeTol
        let inYBand = point.y >= rect.minY - edgeTol && point.y <= rect.maxY + edgeTol
        if inYBand, abs(point.x - rect.minX) <= edgeTol { return .left }
        if inYBand, abs(point.x - rect.maxX) <= edgeTol { return .right }
        if inXBand, abs(point.y - rect.minY) <= edgeTol { return .top }
        if inXBand, abs(point.y - rect.maxY) <= edgeTol { return .bottom }
        return nil
    }

    /// 计算贴近目标区域（如正在编辑的文本节点）的悬浮操作条中心点：
    /// 优先放在目标正上方，上方空间不足时自动翻转至正下方，并始终约束在画布安全区内。
    public static func floatingBarCenter(
        for targetRect: CGRect,
        barSize: CGSize,
        in containerSize: CGSize,
        topInset: CGFloat = 12,
        leadingInset: CGFloat = 12,
        trailingInset: CGFloat = 12,
        bottomInset: CGFloat = 12,
        gap: CGFloat = 12
    ) -> CGPoint {
        let halfW = barSize.width / 2
        let halfH = barSize.height / 2
        let minX = leadingInset + halfW
        let maxX = max(minX, containerSize.width - trailingInset - halfW)
        let x = min(max(targetRect.midX, minX), maxX)

        let minY = topInset + halfH
        let maxY = max(minY, containerSize.height - bottomInset - halfH)
        let aboveY = targetRect.minY - gap - halfH
        let belowY = targetRect.maxY + gap + halfH

        let y: CGFloat
        if aboveY >= minY {
            y = min(aboveY, maxY)
        } else if belowY <= maxY {
            y = max(belowY, minY)
        } else {
            y = minY
        }
        return CGPoint(x: x, y: y)
    }

    /// 拖拽节点手柄缩放矩形：非容器节点水平拖拽左右边（非等比）时，高度自动适配新宽度下的文本排版高度。
    public static func resizedNodeRect(
        for node: Node,
        from start: CGRect,
        handle: ResizeHandle,
        to point: CGPoint,
        preserveAspectRatio: Bool = false,
        minSize: CGSize = CGSize(width: 48, height: 32)
    ) -> CGRect {
        let resized = resizedRect(
            from: start, handle: handle, to: point,
            preserveAspectRatio: preserveAspectRatio, minSize: minSize
        )
        guard !preserveAspectRatio, (handle == .left || handle == .right), !node.effectiveShape.isContainer else {
            return resized
        }
        var probe = node
        probe.size = Size2(w: Double(resized.width), h: Double(resized.height))
        probe.widthMode = .fixed
        let fitted = TextMeasurer.measure(text: node.text, for: probe)
        let newH = CGFloat(fitted.h)
        let newY = ((start.midY - newH / 2) * 2).rounded() / 2
        return CGRect(x: resized.minX, y: newY, width: resized.width, height: newH)
    }

    public static func resizedRect(
        from start: CGRect,
        corner: ResizeCorner,
        to point: CGPoint,
        preserveAspectRatio: Bool = false,
        minSize: CGSize = CGSize(width: 48, height: 32)
    ) -> CGRect {
        resizedRect(from: start, handle: corner.handle, to: point, preserveAspectRatio: preserveAspectRatio, minSize: minSize)
    }

    public static func resizedRect(
        from start: CGRect,
        handle: ResizeHandle,
        to point: CGPoint,
        preserveAspectRatio: Bool = false,
        minSize: CGSize = CGSize(width: 48, height: 32)
    ) -> CGRect {
        let quantize: (CGFloat) -> CGFloat = { ($0 * 2).rounded() / 2 }

        if preserveAspectRatio, start.width > 0.01, start.height > 0.01 {
            let minScale = max(minSize.width / start.width, minSize.height / start.height)
            switch handle {
            case .topLeft:
                let sx = (start.maxX - point.x) / start.width
                let sy = (start.maxY - point.y) / start.height
                let scale = max(minScale, max(sx, sy))
                let w = quantize(start.width * scale)
                let h = quantize(start.height * scale)
                return CGRect(x: start.maxX - w, y: start.maxY - h, width: w, height: h)
            case .topRight:
                let sx = (point.x - start.minX) / start.width
                let sy = (start.maxY - point.y) / start.height
                let scale = max(minScale, max(sx, sy))
                let w = quantize(start.width * scale)
                let h = quantize(start.height * scale)
                return CGRect(x: start.minX, y: start.maxY - h, width: w, height: h)
            case .bottomLeft:
                let sx = (start.maxX - point.x) / start.width
                let sy = (point.y - start.minY) / start.height
                let scale = max(minScale, max(sx, sy))
                let w = quantize(start.width * scale)
                let h = quantize(start.height * scale)
                return CGRect(x: start.maxX - w, y: start.minY, width: w, height: h)
            case .bottomRight:
                let sx = (point.x - start.minX) / start.width
                let sy = (point.y - start.minY) / start.height
                let scale = max(minScale, max(sx, sy))
                let w = quantize(start.width * scale)
                let h = quantize(start.height * scale)
                return CGRect(x: start.minX, y: start.minY, width: w, height: h)
            case .left:
                let scale = max(minScale, (start.maxX - point.x) / start.width)
                let w = quantize(start.width * scale)
                let h = quantize(start.height * scale)
                return CGRect(x: start.maxX - w, y: quantize(start.midY - h / 2), width: w, height: h)
            case .right:
                let scale = max(minScale, (point.x - start.minX) / start.width)
                let w = quantize(start.width * scale)
                let h = quantize(start.height * scale)
                return CGRect(x: start.minX, y: quantize(start.midY - h / 2), width: w, height: h)
            case .top:
                let scale = max(minScale, (start.maxY - point.y) / start.height)
                let w = quantize(start.width * scale)
                let h = quantize(start.height * scale)
                return CGRect(x: quantize(start.midX - w / 2), y: start.maxY - h, width: w, height: h)
            case .bottom:
                let scale = max(minScale, (point.y - start.minY) / start.height)
                let w = quantize(start.width * scale)
                let h = quantize(start.height * scale)
                return CGRect(x: quantize(start.midX - w / 2), y: start.minY, width: w, height: h)
            }
        }

        var minX = start.minX
        var maxX = start.maxX
        var minY = start.minY
        var maxY = start.maxY

        switch handle {
        case .topLeft:
            minX = min(quantize(point.x), maxX - minSize.width)
            minY = min(quantize(point.y), maxY - minSize.height)
        case .topRight:
            maxX = max(quantize(point.x), minX + minSize.width)
            minY = min(quantize(point.y), maxY - minSize.height)
        case .bottomLeft:
            minX = min(quantize(point.x), maxX - minSize.width)
            maxY = max(quantize(point.y), minY + minSize.height)
        case .bottomRight:
            maxX = max(quantize(point.x), minX + minSize.width)
            maxY = max(quantize(point.y), minY + minSize.height)
        case .left:
            minX = min(quantize(point.x), maxX - minSize.width)
        case .right:
            maxX = max(quantize(point.x), minX + minSize.width)
        case .top:
            minY = min(quantize(point.y), maxY - minSize.height)
        case .bottom:
            maxY = max(quantize(point.y), minY + minSize.height)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    public static func portHandlePosition(for port: Port, of node: Node, offset: CGFloat) -> CGPoint {
        let rect = node.rect.cgRect
        switch port {
        case .n: return CGPoint(x: rect.midX, y: rect.minY - offset)
        case .s: return CGPoint(x: rect.midX, y: rect.maxY + offset)
        case .e: return CGPoint(x: rect.maxX + offset, y: rect.midY)
        case .w: return CGPoint(x: rect.minX - offset, y: rect.midY)
        case .auto: return CGPoint(x: rect.midX, y: rect.midY)
        }
    }

    public static func portHandleFrame(for port: Port, of node: Node, zoom: CGFloat) -> CGRect {
        let center = portHandlePosition(for: port, of: node, offset: portHandleOffset / zoom)
        let radius = portHandleRadius / zoom
        return CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
    }

    public static func portHandleRedrawBounds(for node: Node, zoom: CGFloat) -> CGRect {
        // Allow for the stroke and antialiasing outside the oval.
        let margin = (portHandleOffset + portHandleRadius + 2) / zoom
        return node.rect.cgRect.insetBy(dx: -margin, dy: -margin)
    }

    public static func nearestPort(on node: Node, to point: CGPoint) -> Port {
        let rect = node.rect.cgRect
        let candidates: [(Port, CGPoint)] = [
            (.n, CGPoint(x: rect.midX, y: rect.minY)),
            (.e, CGPoint(x: rect.maxX, y: rect.midY)),
            (.s, CGPoint(x: rect.midX, y: rect.maxY)),
            (.w, CGPoint(x: rect.minX, y: rect.midY))
        ]
        return candidates.min {
            hypot($0.1.x - point.x, $0.1.y - point.y) < hypot($1.1.x - point.x, $1.1.y - point.y)
        }?.0 ?? .auto
    }

    public static func snapTarget(
        at point: CGPoint,
        excluding excludedID: String,
        in nodes: [Node],
        radius: CGFloat
    ) -> (node: Node, port: Port)? {
        let eligible = nodes.filter {
            $0.id != excludedID && $0.rect.cgRect.insetBy(dx: -radius, dy: -radius).contains(point)
        }
        guard let target = nearestNode(to: point, in: eligible) else { return nil }
        return (target, nearestPort(on: target, to: point))
    }

    public struct DragAdjustment {
        public var delta: Vec2
        public var guideX: CGFloat?
        public var guideY: CGFloat?
    }

    public struct DragGuides {
        fileprivate struct Target {
            let position: CGFloat
            let order: Int
        }

        fileprivate let x: [Target]
        fileprivate let y: [Target]

        public init(stationary: [CGRect]) {
            x = Self.makeTargets(stationary.lazy.flatMap { [$0.minX, $0.midX, $0.maxX] })
            y = Self.makeTargets(stationary.lazy.flatMap { [$0.minY, $0.midY, $0.maxY] })
        }

        private static func makeTargets(_ positions: some Sequence<CGFloat>) -> [Target] {
            var lastOrder: [CGFloat: Int] = [:]
            for (order, position) in positions.enumerated() where position.isFinite {
                lastOrder[position] = order
            }
            return lastOrder.map { Target(position: $0.key, order: $0.value) }
                .sorted { $0.position < $1.position }
        }
    }

    public static func marquee(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    public static func objectIDs(
        in rect: CGRect,
        graph: Graph,
        routes precomputedRoutes: [String: [CGPoint]]? = nil
    ) -> Set<String> {
        guard !rect.isEmpty else { return [] }
        let selectedNodes = nodeIDs(in: rect, among: graph.nodes)
        let groups = graph.groups.isEmpty
            ? []
            : GraphGrouping.bounds(in: graph).compactMap { rect.contains($0.value) ? $0.key : nil }
        let contents = graph.groups.isEmpty
            ? selectedNodes
            : GraphOperations.includingGroupContents(selectedNodes.union(groups), in: graph)
        guard !graph.edges.isEmpty else { return selectedNodes.union(groups) }

        var selectedEdges: [String] = []
        var unresolvedEdges: [Edge] = []
        for edge in graph.edges {
            if contents.contains(edge.from.node), contents.contains(edge.to.node) {
                selectedEdges.append(edge.id)
            } else {
                unresolvedEdges.append(edge)
            }
        }
        if !unresolvedEdges.isEmpty {
            let routes = precomputedRoutes ?? EdgeGeometry.polylines(in: graph)
            var nodesByID: [String: Node]?
            for edge in unresolvedEdges {
                let points: [CGPoint]
                if let cached = routes[edge.id] {
                    points = cached
                } else {
                    let nodes = nodesByID ?? graph.nodesByID
                    nodesByID = nodes
                    guard let from = nodes[edge.from.node], let to = nodes[edge.to.node] else { continue }
                    points = EdgeGeometry.polyline(for: edge, from: from, to: to, obstacles: graph.nodes)
                }
                if !points.isEmpty && points.allSatisfy(rect.contains) {
                    selectedEdges.append(edge.id)
                }
            }
        }
        return selectedNodes.union(groups).union(selectedEdges)
    }

    public static func nodeIDs(in rect: CGRect, among nodes: [Node]) -> Set<String> {
        guard !rect.isEmpty else { return [] }
        return Set(nodes.filter { rect.intersects($0.rect.cgRect) }.map(\.id))
    }

    /// Finds the node closest to `point`, preferring edge proximity with center distance as tie-breaker.
    public static func nearestNode(to point: CGPoint, in nodes: [Node]) -> Node? {
        var best: (node: Node, rectDistSq: CGFloat, centerDistSq: CGFloat)?
        for node in nodes {
            let rect = node.rect.cgRect
            let clampedX = min(max(point.x, rect.minX), rect.maxX)
            let clampedY = min(max(point.y, rect.minY), rect.maxY)
            let dx = point.x - clampedX
            let dy = point.y - clampedY
            let rectDistSq = dx * dx + dy * dy
            let cdx = point.x - rect.midX
            let cdy = point.y - rect.midY
            let centerDistSq = cdx * cdx + cdy * cdy
            if let current = best {
                if rectDistSq < current.rectDistSq
                    || (rectDistSq == current.rectDistSq && centerDistSq < current.centerDistSq) {
                    best = (node, rectDistSq, centerDistSq)
                }
            } else {
                best = (node, rectDistSq, centerDistSq)
            }
        }
        return best?.node
    }

    public static func adjustedDrag(
        _ delta: Vec2, bounds: CGRect, guides: DragGuides?, tolerance: CGFloat, options: CanvasOptions
    ) -> DragAdjustment {
        let moved = bounds.offsetBy(dx: delta.x, dy: delta.y)
        let guides = options.smartGuides ? guides : nil
        let x = guides.flatMap { nearestGuide([moved.minX, moved.midX, moved.maxX], near: $0.x, tolerance: tolerance) }
        let y = guides.flatMap { nearestGuide([moved.minY, moved.midY, moved.maxY], near: $0.y, tolerance: tolerance) }
        return DragAdjustment(
            delta: Vec2(
                x: delta.x + (x.map { $0.target - $0.anchor } ?? gridOffset(moved.minX, enabled: options.snapToGrid)),
                y: delta.y + (y.map { $0.target - $0.anchor } ?? gridOffset(moved.minY, enabled: options.snapToGrid))
            ),
            guideX: x?.target,
            guideY: y?.target
        )
    }

    private static func nearestGuide(
        _ anchors: [CGFloat], near targets: [DragGuides.Target], tolerance: CGFloat
    ) -> (anchor: CGFloat, target: CGFloat)? {
        var best: (anchor: CGFloat, target: CGFloat)?
        var distance = tolerance
        for anchor in anchors {
            var lower = 0
            var upper = targets.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if targets[middle].position < anchor {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }

            // Only the adjacent targets can be closest. Keep the original tie order.
            var order = -1
            for index in max(0, lower - 1)..<min(targets.count, lower + 1) {
                let target = targets[index]
                let candidateDistance = abs(target.position - anchor)
                if candidateDistance < distance || (candidateDistance == distance && target.order > order) {
                    distance = candidateDistance
                    order = target.order
                    best = (anchor, target.position)
                }
            }
        }
        return best
    }

    /// 拖拽放置新图形时的目标矩形（支持任意方向拖拽，自动吸附量化并保持最小尺寸；正方形/圆形保持 1:1）。
    public static func placementRect(
        from start: CGPoint, to end: CGPoint, shape: NodeShape?, snapToGrid: Bool
    ) -> CGRect {
        let step = snapToGrid ? gridStep : 0.5
        let p1 = Vec2(x: start.x, y: start.y).quantized(step)
        let p2 = Vec2(x: end.x, y: end.y).quantized(step)
        let minWidth: Double = 32
        let minHeight: Double = 24
        var dx = p2.x - p1.x
        var dy = p2.y - p1.y
        if shape == .square || shape == .circle {
            let side = max(minWidth, max(abs(dx), abs(dy)))
            dx = dx < 0 ? -side : side
            dy = dy < 0 ? -side : side
        } else {
            if abs(dx) < minWidth { dx = dx < 0 ? -minWidth : minWidth }
            if abs(dy) < minHeight { dy = dy < 0 ? -minHeight : minHeight }
        }
        let origin = Vec2(x: min(p1.x, p1.x + dx), y: min(p1.y, p1.y + dy)).quantized(step)
        let size = Size2(w: abs(dx), h: abs(dy)).quantized(step)
        return CGRect(x: origin.x, y: origin.y, width: max(minWidth, size.w), height: max(minHeight, size.h))
    }

    private static func gridOffset(_ position: CGFloat, enabled: Bool) -> CGFloat {
        enabled ? (position / gridStep).rounded() * gridStep - position : 0
    }
}
