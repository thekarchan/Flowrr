import AppKit

/// 纯绘制：不依赖 NSView，可在任意 NSGraphicsContext 里跑（后续 PDF 导出复用）。
public enum Renderer {
    public static let labelFontSize: CGFloat = 11
    public static let edgeLabelLineSpacing: CGFloat = 2
    public static let cornerRadius: CGFloat = 8
    public static let textInset: CGFloat = 10
    public static let selectionDashPattern: [CGFloat] = [5, 3]

    public static func selectionDashPhase(distance: CGFloat, zoom: CGFloat) -> CGFloat {
        let period = selectionDashPattern.reduce(0, +)
        guard period > 0, zoom > 0 else { return 0 }
        return -((distance * 0.75).truncatingRemainder(dividingBy: period)) / zoom
    }

    /// Owned by one canvas. Drawing layouts are reused during zoom, selection and drag.
    public final class Cache {
        fileprivate struct TextKey: Hashable {
            let text: String
            let width: CGFloat
            let color: NSColor
            let style: NodeTextStyle
        }

        private struct LabelKey: Hashable {
            let text: String
            let color: NSColor
        }

        private var blocks: [TextKey: TextLayout.Block] = [:]
        private var edgeLayouts: [String: (key: EdgeLayoutKey, layout: EdgeLayout)] = [:]
        private var graphRoutes: (hash: Int, nodesByID: [String: Node], routes: [String: [CGPoint]])?
        private var labels: [LabelKey: LabelLayout] = [:]

        public init() {}

        public func routes(for graph: Graph) -> [String: [CGPoint]] {
            cachedGraphData(for: graph).routes
        }

        fileprivate func cachedGraphData(for graph: Graph) -> (nodesByID: [String: Node], routes: [String: [CGPoint]]) {
            let hash = Renderer.graphRoutingHash(for: graph)
            if let cached = graphRoutes, cached.hash == hash {
                return (cached.nodesByID, cached.routes)
            }
            let nodesByID = graph.nodesByID
            let computed = EdgeGeometry.polylines(in: graph)
            graphRoutes = (hash, nodesByID, computed)
            return (nodesByID, computed)
        }

        fileprivate func block(for node: Node, width: CGFloat, color: NSColor) -> TextLayout.Block {
            let style = node.textStyle
            let key = TextKey(text: node.text, width: width, color: color, style: style)
            if let block = blocks[key] { return block }
            let block = TextLayout.Block(node.text, width: width, style: style, color: color)
            if blocks.count >= 4096 { blocks.removeAll(keepingCapacity: true) }
            blocks[key] = block
            return block
        }

        fileprivate func edgeLayout(
            for edge: Edge, from source: Node, to target: Node,
            points: [CGPoint]
        ) -> EdgeLayout {
            let key = EdgeLayoutKey(
                points: points,
                kind: edge.effectiveKind, arrow: edge.effectiveArrow, ornament: edge.ornament
            )
            if let cached = edgeLayouts[edge.id], cached.key == key { return cached.layout }

            let layout = Renderer.makeEdgeLayout(edge, from: source, to: target, points: points)
            if edgeLayouts.count >= 8192, edgeLayouts[edge.id] == nil {
                edgeLayouts.removeAll(keepingCapacity: true)
            }
            edgeLayouts[edge.id] = (key, layout)
            return layout
        }

        fileprivate func label(for text: String, color: NSColor) -> LabelLayout {
            let key = LabelKey(text: text, color: color)
            if let label = labels[key] { return label }
            let label = Renderer.makeLabelLayout(text, color: color)
            if labels.count >= 4096 { labels.removeAll(keepingCapacity: true) }
            labels[key] = label
            return label
        }
    }

    private struct EdgeLayoutKey: Equatable {
        let points: [CGPoint]
        let kind: EdgeKind
        let arrow: ArrowStyle
        let ornament: EdgeOrnament?
    }

    fileprivate struct EdgeLayout {
        let stroke: NSBezierPath
        let blockCenterline: NSBezierPath?
        let startArrow: NSBezierPath?
        let endArrow: NSBezierPath?
        let labelPoint: CGPoint
        let endpoints: (source: CGPoint, target: CGPoint)
        let hitBounds: CGRect
    }

    private static func graphRoutingHash(for graph: Graph) -> Int {
        var hasher = Hasher()
        hasher.combine(graph.nodes.count)
        for node in graph.nodes {
            hasher.combine(node.id)
            hasher.combine(node.pos.x)
            hasher.combine(node.pos.y)
            hasher.combine(node.size.w)
            hasher.combine(node.size.h)
            hasher.combine(node.effectiveShape.rawValue)
        }
        hasher.combine(graph.edges.count)
        for edge in graph.edges {
            hasher.combine(edge.id)
            hasher.combine(edge.from.node)
            hasher.combine(edge.from.port?.rawValue ?? "")
            hasher.combine(edge.to.node)
            hasher.combine(edge.to.port?.rawValue ?? "")
            hasher.combine(edge.effectiveKind.rawValue)
            hasher.combine(edge.ornament?.rawValue ?? "")
            hasher.combine(edge.label ?? "")
            if let waypoints = edge.waypoints {
                hasher.combine(waypoints.count)
                for pt in waypoints {
                    hasher.combine(pt.x)
                    hasher.combine(pt.y)
                }
            } else {
                hasher.combine(-1)
            }
        }
        return hasher.finalize()
    }

    fileprivate struct LabelLayout {
        let text: NSAttributedString
        let size: CGSize
    }

    public static func draw(
        document: FlowDocument,
        theme: Theme,
        selection: Set<String>,
        transform: CanvasTransform,
        in bounds: CGRect,
        fillBackground: Bool = true,
        cache: Cache? = nil,
        selectableText: Bool = false,
        hiddenTextNodeID: String? = nil,
        hiddenLabelEdgeID: String? = nil,
        hiddenTitleGroupID: String? = nil,
        flowBranches: [String: FlowTrace.Branch] = [:],
        flowDistance: CGFloat = 0
    ) {
        if fillBackground {
            theme.canvas.setFill()
            NSBezierPath(rect: bounds).fill()
        }

        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }

        let cg = context.cgContext
        cg.translateBy(x: transform.pan.x, y: transform.pan.y)
        cg.scaleBy(x: transform.zoom, y: transform.zoom)

        let topLeft = transform.documentPoint(bounds.origin)
        let bottomRight = transform.documentPoint(CGPoint(x: bounds.maxX, y: bounds.maxY))
        let viewport = CanvasInteraction.marquee(from: topLeft, to: bottomRight)
        let visible = viewport.insetBy(dx: -18, dy: -18)
        let selectionWidth = 1.5 / transform.zoom
        let selectionPhase = selectionDashPhase(distance: flowDistance, zoom: transform.zoom)
        let cachedGraph = (!document.graph.edges.isEmpty) ? cache?.cachedGraphData(for: document.graph) : nil
        let nodesByID: [String: Node] = cachedGraph?.nodesByID ?? (document.graph.edges.isEmpty ? [:] : document.graph.nodesByID)
        drawGroups(document.graph, theme: theme, visible: visible, selection: selection,
                   selectionWidth: selectionWidth, selectionPhase: selectionPhase,
                   hiddenTitleGroupID: hiddenTitleGroupID, zoom: transform.zoom)
        drawEdges(document.graph, nodesByID: nodesByID, precomputedRoutes: cachedGraph?.routes,
                  theme: theme, visible: visible, cache: cache,
                  selection: selection, selectionWidth: selectionWidth, selectionPhase: selectionPhase,
                  hiddenLabelEdgeID: hiddenLabelEdgeID,
                  flowBranches: flowBranches, flowDistance: flowDistance, zoom: transform.zoom)
        drawNodes(document.graph.nodes, theme: theme, visible: visible,
                  cache: cache, selectableText: selectableText, hiddenTextNodeID: hiddenTextNodeID,
                  selection: selection, selectionWidth: selectionWidth, selectionPhase: selectionPhase,
                  zoom: transform.zoom)
    }

    // MARK: 分组 / 泳道

    private static func drawGroups(
        _ graph: Graph, theme: Theme, visible: CGRect, selection: Set<String>,
        selectionWidth: CGFloat, selectionPhase: CGFloat, hiddenTitleGroupID: String?, zoom: CGFloat
    ) {
        let groupBounds = GraphGrouping.bounds(in: graph)
        let selectedDash: [CGFloat] = selectionDashPattern.map { $0 / zoom }
        let unselectedDash: [CGFloat] = [5 / zoom, 4 / zoom]
        for group in graph.groups {
            guard let bounds = groupBounds[group.id], visible.intersects(bounds) else { continue }
            let path = NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10)
            theme.laneFill.setFill()
            path.fill()
            let selected = selection.contains(group.id)
            (selected ? theme.selection : theme.groupStroke).setStroke()
            path.lineWidth = selected ? max(1, selectionWidth) : 1
            path.lineCapStyle = .round
            if selected {
                path.setLineDash(selectedDash, count: selectedDash.count, phase: selectionPhase)
            } else {
                path.setLineDash(unselectedDash, count: unselectedDash.count, phase: 0)
            }
            path.stroke()

            if group.id != hiddenTitleGroupID, let title = group.title, !title.isEmpty {
                let rect = GraphGrouping.titleRect(in: bounds)
                guard rect.width > 0 else { continue }
                drawText(title, in: rect, font: .systemFont(ofSize: labelFontSize, weight: .semibold),
                         color: theme.groupTitle, alignment: .left)
            }
        }
    }

    // MARK: 边

    public static func flowTraceBounds(
        in graph: Graph, branches: [String: FlowTrace.Branch], cache: Cache
    ) -> CGRect {
        guard !branches.isEmpty else { return .null }
        let nodes = graph.nodesByID
        let routes = cache.routes(for: graph)
        var bounds = CGRect.null
        for edge in graph.edges where branches[edge.id] != nil {
            guard let from = nodes[edge.from.node], let to = nodes[edge.to.node] else { continue }
            let pts = routes[edge.id] ?? EdgeGeometry.polyline(for: edge, from: from, to: to, obstacles: graph.nodes)
            let layout = cache.edgeLayout(for: edge, from: from, to: to, points: pts)
            let path = layout.blockCenterline ?? layout.stroke
            if !path.isEmpty { bounds = bounds.union(path.bounds) }
        }
        return bounds
    }

    public static func selectionAnimationBounds(
        in graph: Graph, selection: Set<String>, cache: Cache? = nil
    ) -> CGRect {
        guard !selection.isEmpty else { return .null }
        var bounds = CGRect.null
        for node in graph.nodes where selection.contains(node.id) {
            let outline = nodeOutline(for: node, expansion: 4, in: graph.nodes)
            if !outline.isEmpty { bounds = bounds.union(outline.bounds) }
        }
        let groupBounds = GraphGrouping.bounds(in: graph)
        for group in graph.groups where selection.contains(group.id) {
            if let rect = groupBounds[group.id] {
                bounds = bounds.union(rect)
            }
        }
        if !graph.edges.isEmpty {
            let nodes = graph.nodesByID
            let routes = cache?.routes(for: graph) ?? EdgeGeometry.polylines(in: graph)
            for edge in graph.edges where selection.contains(edge.id) {
                guard let from = nodes[edge.from.node], let to = nodes[edge.to.node] else { continue }
                let pts = routes[edge.id] ?? EdgeGeometry.polyline(for: edge, from: from, to: to, obstacles: graph.nodes)
                let layout = cache?.edgeLayout(for: edge, from: from, to: to, points: pts)
                    ?? makeEdgeLayout(edge, from: from, to: to, points: pts)
                if !layout.stroke.isEmpty { bounds = bounds.union(layout.stroke.bounds) }
                if let arrow = layout.startArrow, !arrow.isEmpty { bounds = bounds.union(arrow.bounds) }
                if let arrow = layout.endArrow, !arrow.isEmpty { bounds = bounds.union(arrow.bounds) }
            }
        }
        return bounds
    }

    @inline(__always)
    private static func lineCount(of text: String?) -> Int {
        guard let text, !text.isEmpty else { return 0 }
        var lines = 1
        for byte in text.utf8 where byte == 0x0A {
            lines &+= 1
        }
        return lines
    }

    private static func drawEdges(
        _ graph: Graph, nodesByID nodes: [String: Node], precomputedRoutes: [String: [CGPoint]]? = nil,
        theme: Theme, visible: CGRect, cache: Cache?, selection: Set<String>,
        selectionWidth: CGFloat, selectionPhase: CGFloat,
        hiddenLabelEdgeID: String?,
        flowBranches: [String: FlowTrace.Branch], flowDistance: CGFloat, zoom: CGFloat
    ) {
        guard !graph.edges.isEmpty else { return }
        var branchColors: [FlowTrace.Branch: NSColor] = [:]
        let flowDash: [CGFloat] = [7 / zoom, 5 / zoom]
        let flowPhase = -flowDistance.truncatingRemainder(dividingBy: 12) / zoom
        let selectionDash: [CGFloat] = selectionDashPattern.map { $0 / zoom }
        let routes = precomputedRoutes ?? cache?.routes(for: graph) ?? EdgeGeometry.polylines(in: graph)
        for edge in graph.edges {
            guard let from = nodes[edge.from.node], let to = nodes[edge.to.node] else { continue }
            let pts = routes[edge.id] ?? EdgeGeometry.polyline(for: edge, from: from, to: to, obstacles: graph.nodes)
            let layout = cache?.edgeLayout(for: edge, from: from, to: to, points: pts)
                ?? makeEdgeLayout(edge, from: from, to: to, points: pts)
            let labelCount = max(edge.label?.utf16.count ?? 0, edge.sourceLabel?.utf16.count ?? 0,
                                 edge.targetLabel?.utf16.count ?? 0)
            let labelLines = max(
                lineCount(of: edge.label),
                lineCount(of: edge.sourceLabel),
                lineCount(of: edge.targetLabel)
            )
            let labelAllowanceX = CGFloat(labelCount) * labelFontSize
            let labelAllowanceY: CGFloat = labelLines > 0 ? CGFloat(labelLines) * (labelFontSize + edgeLabelLineSpacing + 6) : 0
            guard visible.intersects(layout.hitBounds.insetBy(dx: -labelAllowanceX, dy: -labelAllowanceY)) else { continue }
            let selected = selection.contains(edge.id)
            let appearance = MermaidAppearance(style: edge.style)
            let width = appearance.width ?? 1.2
            if let branch = flowBranches[edge.id] {
                let color = branchColors[branch] ?? theme.flowBranchColor(branch)
                branchColors[branch] = color
                let path = layout.blockCenterline ?? layout.stroke
                path.setLineDash(flowDash, count: flowDash.count, phase: flowPhase)
                if layout.blockCenterline != nil {
                    layout.stroke.setLineDash([], count: 0, phase: 0)
                    color.setStroke()
                    path.lineWidth = 2.5 / zoom
                    path.stroke()
                }
                drawEdgeStroke(layout, ornament: edge.ornament, color: color, background: theme.canvas,
                               lineWidth: layout.blockCenterline == nil ? 2.5 / zoom : width)
            } else if selected {
                layout.stroke.lineCapStyle = .round
                layout.stroke.setLineDash(selectionDash, count: selectionDash.count, phase: selectionPhase)
                drawEdgeStroke(layout, ornament: edge.ornament, color: theme.selection,
                               background: theme.canvas, lineWidth: max(width, selectionWidth))
            } else {
                let dash = appearance.dash ?? edge.ornament?.dash ?? []
                layout.stroke.setLineDash(dash, count: dash.count, phase: 0)
                drawEdgeStroke(layout, ornament: edge.ornament,
                               color: appearance.color("stroke") ?? theme.edge,
                               background: theme.canvas, lineWidth: width)
            }
            let labelColor = appearance.color("color") ?? theme.edgeLabel
            let centerLabel = edge.id == hiddenLabelEdgeID ? nil : edge.label
            for (label, point) in [(centerLabel, EdgeGeometry.labelPosition(for: edge, at: layout.labelPoint)),
                                   (edge.sourceLabel, layout.endpoints.source),
                                   (edge.targetLabel, layout.endpoints.target)] {
                guard let label, !label.isEmpty else { continue }
                let metrics = cache?.label(for: label, color: labelColor)
                    ?? makeLabelLayout(label, color: labelColor)
                drawEdgeLabel(metrics, at: point, background: theme.edgeLabelBackground)
            }
        }
    }

    public static func drawEdgePreview(_ edge: Edge, from source: Node, to target: Node,
                                       obstacles: [Node] = [],
                                       color: NSColor, background: NSColor) {
        let layout = makeEdgeLayout(edge, from: source, to: target, obstacles: obstacles)
        layout.stroke.setLineDash([6, 4], count: 2, phase: 0)
        drawEdgeStroke(layout, ornament: edge.ornament, color: color, background: background)
    }

    private static func drawEdgeStroke(_ layout: EdgeLayout, ornament: EdgeOrnament?,
                                       color: NSColor, background: NSColor, lineWidth: CGFloat = 1.2) {
        color.setStroke()
        layout.stroke.lineWidth = lineWidth
        layout.stroke.stroke()
        color.setFill()
        layout.endArrow?.fill()
        layout.startArrow?.fill()
        if ornament == .message {
            let icon = EdgeGeometry.messageIcon(at: layout.labelPoint)
            let outline = NSBezierPath(cgPath: icon.outline)
            background.setFill()
            outline.fill()
            outline.stroke()
            NSBezierPath(cgPath: icon.fold).stroke()
        }
    }

    private static func makeEdgeLayout(
        _ edge: Edge, from source: Node, to target: Node, obstacles: [Node] = []
    ) -> EdgeLayout {
        let points = EdgeGeometry.polyline(for: edge, from: source, to: target, obstacles: obstacles)
        return makeEdgeLayout(edge, from: source, to: target, points: points)
    }

    private static func makeEdgeLayout(
        _ edge: Edge, from source: Node, to target: Node, points: [CGPoint]
    ) -> EdgeLayout {
        let arrow = edge.effectiveArrow
        let trimmed = EdgeGeometry.trimmed(points, start: arrow == .both ? 6.0 : 0, end: arrow == .none ? 0 : 6.0)
        // A route always contains both endpoints, even when they coincide.
        let last = points[points.count - 1]
        let block = edge.ornament == .block || edge.ornament == .link
        let stroke = block
            ? NSBezierPath(cgPath: EdgeGeometry.blockPath(from: points[0], to: last, arrow: arrow))
            : edgePath(for: trimmed, cornerRadius: edge.effectiveKind == .orthogonal && edge.ornament != .curve ? 6 : 0)
        stroke.lineJoinStyle = .round
        let dash = edge.ornament?.dash ?? []
        if !dash.isEmpty { stroke.setLineDash(dash, count: dash.count, phase: 0) }
        let label = EdgeGeometry.midpoint(of: points)
        let bounds = EdgeGeometry.hitBounds(for: edge, points: points)
        return EdgeLayout(
            stroke: stroke,
            blockCenterline: block ? edgePath(for: trimmed) : nil,
            startArrow: !block && arrow == .both
                ? arrowOutline(at: points[0], direction: EdgeGeometry.direction(from: points[1], to: points[0]))
                : nil,
            endArrow: !block && arrow != .none
                ? arrowOutline(at: last, direction: EdgeGeometry.direction(from: points[points.count - 2], to: last))
                : nil,
            labelPoint: label,
            endpoints: EdgeGeometry.endpointLabelPositions(points),
            hitBounds: bounds.isNull ? source.rect.cgRect.union(target.rect.cgRect) : bounds
        )
    }

    public static func edgePath(for points: [CGPoint], cornerRadius: CGFloat = 6) -> NSBezierPath {
        var clean: [CGPoint] = []
        for point in points {
            if let last = clean.last, hypot(point.x - last.x, point.y - last.y) <= 0.01 { continue }
            clean.append(point)
        }
        let path = NSBezierPath()
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        guard let first = clean.first, clean.count >= 2 else { return path }
        path.move(to: first)
        if cornerRadius > 0.5, clean.count >= 3 {
            for index in 1 ..< clean.count - 1 {
                let prev = clean[index - 1]
                let curr = clean[index]
                let next = clean[index + 1]
                let len1 = hypot(curr.x - prev.x, curr.y - prev.y)
                let len2 = hypot(next.x - curr.x, next.y - curr.y)
                let radius = min(cornerRadius, len1 / 2, len2 / 2)
                if radius > 0.5 {
                    let entry = CGPoint(
                        x: curr.x - (curr.x - prev.x) / len1 * radius,
                        y: curr.y - (curr.y - prev.y) / len1 * radius
                    )
                    let exit = CGPoint(
                        x: curr.x + (next.x - curr.x) / len2 * radius,
                        y: curr.y + (next.y - curr.y) / len2 * radius
                    )
                    path.line(to: entry)
                    path.curve(to: exit, controlPoint1: curr, controlPoint2: curr)
                } else {
                    path.line(to: curr)
                }
            }
            path.line(to: clean.last!)
        } else {
            for point in clean.dropFirst() { path.line(to: point) }
        }
        return path
    }

    private static func arrowOutline(at point: CGPoint, direction: CGVector) -> NSBezierPath {
        let points = EdgeGeometry.arrowHead(at: point, direction: direction)
        let head = NSBezierPath()
        guard let first = points.first else { return head }
        head.move(to: first)
        for vertex in points.dropFirst() { head.line(to: vertex) }
        head.close()
        return head
    }

    static func visualBounds(of document: FlowDocument, appearance: Appearance) -> CGRect {
        var bounds = document.contentBounds
        let graph = document.graph
        let nodes = graph.nodesByID
        let theme = Theme.resolve(document.themeId, appearance: appearance)
        for node in graph.nodes {
            let padding = (MermaidAppearance(style: node.style).width ?? 1.15) / 2 + (theme.nodeShadow == nil ? 0 : 7)
            let baseRect = node.effectiveShape == .note
                ? nodeOutline(for: node, in: graph.nodes).bounds
                : node.rect.cgRect
            bounds = bounds.union(baseRect.insetBy(dx: -padding, dy: -padding))
        }
        let routes = EdgeGeometry.polylines(in: graph)
        for edge in graph.edges {
            guard let from = nodes[edge.from.node], let to = nodes[edge.to.node] else { continue }
            let pts = routes[edge.id] ?? EdgeGeometry.polyline(for: edge, from: from, to: to, obstacles: graph.nodes)
            let layout = makeEdgeLayout(edge, from: from, to: to, points: pts)
            let width = (MermaidAppearance(style: edge.style).width ?? 1.2) / 2
            bounds = bounds.union(layout.stroke.bounds.insetBy(dx: -width, dy: -width))
            if let arrow = layout.startArrow { bounds = bounds.union(arrow.bounds) }
            if let arrow = layout.endArrow { bounds = bounds.union(arrow.bounds) }
            if edge.ornament == .message {
                bounds = bounds.union(EdgeGeometry.messageIcon(at: layout.labelPoint).outline.boundingBoxOfPath)
            }
            for (label, point) in [(edge.label, EdgeGeometry.labelPosition(for: edge, at: layout.labelPoint)),
                                   (edge.sourceLabel, layout.endpoints.source), (edge.targetLabel, layout.endpoints.target)] {
                if let label, !label.isEmpty {
                    bounds = bounds.union(labelRect(makeLabelLayout(label, color: theme.edgeLabel).size, at: point))
                }
            }
        }
        return bounds
    }

    public static func edgeLabelAttributes(color: NSColor, zoom: CGFloat = 1) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = edgeLabelLineSpacing * zoom
        return [
            .font: NSFont.systemFont(ofSize: labelFontSize * zoom, weight: .medium),
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
    }

    private struct EdgeLabelSizeKey: Hashable {
        let text: String
        let zoom: CGFloat
    }

    private final class EdgeLabelSizeCache: @unchecked Sendable {
        private let lock = NSLock()
        private var sizes: [EdgeLabelSizeKey: CGSize] = [:]
        private let storage = NSTextStorage()
        private let layout = NSLayoutManager()
        private let container: NSTextContainer

        init() {
            container = NSTextContainer(
                size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            )
            container.lineFragmentPadding = 0
            container.widthTracksTextView = false
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
        }

        func size(for text: String, zoom: CGFloat) -> CGSize {
            let key = EdgeLabelSizeKey(text: text, zoom: zoom)
            lock.lock()
            defer { lock.unlock() }
            if let cached = sizes[key] { return cached }
            let content = text.isEmpty ? " " : (text.hasSuffix("\n") ? text + " " : text)
            let string = NSAttributedString(string: content, attributes: Renderer.edgeLabelAttributes(color: .labelColor, zoom: zoom))
            storage.setAttributedString(string)
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container)
            let result = CGSize(width: ceil(used.width), height: ceil(used.height))
            if sizes.count >= 4096 { sizes.removeAll(keepingCapacity: true) }
            sizes[key] = result
            return result
        }
    }

    private static let edgeLabelSizeCache = EdgeLabelSizeCache()

    /// 测量连线标签尺寸（支持手动换行 `\n` 多行居中，画布绘制、命中检测与内联编辑共用）。
    public static func edgeLabelSize(for text: String, zoom: CGFloat = 1) -> CGSize {
        edgeLabelSizeCache.size(for: text, zoom: zoom)
    }

    private static func makeLabelLayout(_ text: String, color: NSColor) -> LabelLayout {
        let string = NSAttributedString(string: text, attributes: edgeLabelAttributes(color: color))
        return LabelLayout(text: string, size: edgeLabelSize(for: text))
    }

    /// 返回连线所有可见装饰（中段标签、起止端点标签与消息图标）的画布包围盒，用于交互手柄避让。
    public static func edgeDecorationRects(for edge: Edge, points: [CGPoint]) -> [CGRect] {
        guard !points.isEmpty else { return [] }
        let midpoint = EdgeGeometry.midpoint(of: points)
        let endpoints = EdgeGeometry.endpointLabelPositions(points)
        var rects: [CGRect] = []
        if edge.ornament == .message {
            rects.append(EdgeGeometry.messageIcon(at: midpoint).outline.boundingBoxOfPath)
        }
        for (label, point) in [(edge.label, EdgeGeometry.labelPosition(for: edge, at: midpoint)),
                               (edge.sourceLabel, endpoints.source),
                               (edge.targetLabel, endpoints.target)] {
            guard let label, !label.isEmpty else { continue }
            rects.append(labelRect(edgeLabelSize(for: label), at: point))
        }
        return rects
    }

    private static func labelRect(_ size: CGSize, at point: CGPoint) -> CGRect {
        CGRect(
            x: point.x - size.width / 2 - 4,
            y: point.y - size.height / 2 - 2,
            width: size.width + 8,
            height: size.height + 4
        )
    }

    private static func drawEdgeLabel(_ label: LabelLayout, at point: CGPoint, background: NSColor) {
        let rect = labelRect(label.size, at: point)
        background.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
        let textRect = CGRect(x: rect.minX + 4, y: rect.minY + 2, width: label.size.width, height: label.size.height)
        label.text.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    // MARK: 节点

    private static func drawNodes(
        _ nodes: [Node], theme: Theme, visible: CGRect,
        cache: Cache?, selectableText: Bool, hiddenTextNodeID: String?,
        selection: Set<String>, selectionWidth: CGFloat, selectionPhase: CGFloat, zoom: CGFloat
    ) {
        let selectionDash: [CGFloat] = selectionDashPattern.map { $0 / zoom }
        let sharedShadow: NSShadow? = theme.nodeShadow.map { color in
            let drop = NSShadow()
            drop.shadowColor = color
            drop.shadowOffset = NSSize(width: 0, height: -1.5)
            drop.shadowBlurRadius = 5
            return drop
        }
        for node in nodes {
            let rect = node.rect.cgRect
            let cullRect = node.effectiveShape == .note ? rect.insetBy(dx: -12, dy: -12) : rect
            guard visible.intersects(cullRect) else { continue }
            let colors = theme.nodeColors(for: node.nodeColor, customHex: node.customColorHex, isNote: node.effectiveShape == .note)
            let appearance = MermaidAppearance(style: node.style)
            let effectiveFill = appearance.color("fill") ?? colors.fill
            let nodeText = appearance.color("color") ?? (node.customColorHex != nil ? theme.contrastingText(on: effectiveFill) : theme.nodeText)
            let bubbleTarget = speechBubbleTargetRect(for: node, in: nodes)
            let shapeOutline = drawShapeReturningOutline(
                for: node, fill: effectiveFill, stroke: appearance.color("stroke") ?? colors.stroke,
                lineWidth: appearance.width ?? 1.15, shadow: sharedShadow, dash: appearance.dash ?? [],
                speechBubbleTarget: bubbleTarget
            )
            if selection.contains(node.id), node.id != hiddenTextNodeID {
                let outline = nodeOutline(for: node, expansion: 2.5 / zoom, speechBubbleTarget: bubbleTarget)
                theme.selection.setStroke()
                outline.lineJoinStyle = .round
                outline.lineCapStyle = .round
                outline.lineWidth = max(1, selectionWidth)
                outline.setLineDash(selectionDash, count: selectionDash.count, phase: selectionPhase)
                outline.stroke()
            }

            guard node.id != hiddenTextNodeID, !node.text.isEmpty else { continue }
            let inset = node.effectiveShape.labelArea(in: rect).insetBy(dx: textInset, dy: TextMeasurer.insetY)
            guard inset.width > 1, inset.height > 1 else { continue }
            let style = node.textStyle
            let block = cache?.block(for: node, width: inset.width, color: nodeText)
                ?? TextLayout.Block(node.text, width: inset.width, style: style, color: nodeText)
            let topAligned = node.effectiveShape.alignsLabelToTop
            let clipToOutline = !shapeOutline.isEmpty
            if clipToOutline, let context = NSGraphicsContext.current {
                context.saveGraphicsState()
                context.cgContext.addPath(shapeOutline)
                context.cgContext.clip()
            }
            if selectableText {
                // AppKit serializes the character runs for correct PDF text extraction.
                drawText(node.text, in: inset, style: style, color: nodeText,
                         alignment: block.resolvedAlignment(topAligned: topAligned), topAligned: topAligned)
            } else {
                block.draw(in: inset, topAligned: topAligned)
            }
            if clipToOutline, let context = NSGraphicsContext.current {
                context.restoreGraphicsState()
            }
        }
    }

    public enum SpeechBubbleTailSide: Equatable {
        case top, right, bottom, left
    }

    public struct SpeechBubbleGeometry {
        public let rect: CGRect
        public let cornerRadius: CGFloat
        public let tailSide: SpeechBubbleTailSide
        public let tailStart: CGFloat
        public let tailEnd: CGFloat
        public let tailTip: CGPoint
        public var hasTail: Bool { tailEnd > tailStart }
        public var tailLeft: CGFloat { tailStart }
        public var tailRight: CGFloat { tailEnd }
    }

    /// 为注释气泡（`.note`）查找最近的非注释、非容器流程框，用于自动调整尾巴朝向。
    public static func speechBubbleTargetRect(for node: Node, in nodes: [Node]) -> CGRect? {
        guard node.effectiveShape == .note else { return nil }
        let source = node.rect.cgRect
        var best: (rect: CGRect, edgeDist: CGFloat, centerDist: CGFloat)?
        for candidate in nodes where candidate.id != node.id {
            let shape = candidate.effectiveShape
            guard candidate.type != .note, !shape.isContainer,
                  shape != .note, shape != .text, shape != .textBox,
                  shape != .foldedNote, shape != .wedgeCallout else { continue }
            let target = candidate.rect.cgRect
            let dx = max(0, max(source.minX - target.maxX, target.minX - source.maxX))
            let dy = max(0, max(source.minY - target.maxY, target.minY - source.maxY))
            let edgeDist = hypot(dx, dy)
            let centerDist = hypot(source.midX - target.midX, source.midY - target.midY)
            if let current = best {
                if edgeDist < current.edgeDist - 0.01
                    || (abs(edgeDist - current.edgeDist) <= 0.01 && centerDist < current.centerDist) {
                    best = (target, edgeDist, centerDist)
                }
            } else {
                best = (target, edgeDist, centerDist)
            }
        }
        return best?.rect
    }

    public static func speechBubbleGeometry(
        in rect: CGRect, expansion: CGFloat = 0, pointingAt targetRect: CGRect? = nil
    ) -> SpeechBubbleGeometry {
        let radius = min(10 + expansion, rect.height / 2, rect.width / 2)
        let tailHeight = 7 + expansion * 0.5
        guard let target = targetRect else {
            let availableBottom = rect.width - radius * 2
            guard availableBottom >= 10 else {
                return SpeechBubbleGeometry(rect: rect, cornerRadius: radius, tailSide: .bottom,
                                            tailStart: 0, tailEnd: 0, tailTip: .zero)
            }
            let tailWidth = min(11, availableBottom * 0.35)
            let tailLeft = rect.minX + radius + min(8, (availableBottom - tailWidth) * 0.25)
            let tailRight = tailLeft + tailWidth
            let tailTip = CGPoint(x: tailLeft - 2.5, y: rect.maxY + tailHeight)
            return SpeechBubbleGeometry(
                rect: rect, cornerRadius: radius, tailSide: .bottom,
                tailStart: tailLeft, tailEnd: tailRight, tailTip: tailTip
            )
        }

        let leftGap = rect.minX - target.maxX
        let rightGap = target.minX - rect.maxX
        let topGap = rect.minY - target.maxY
        let bottomGap = target.minY - rect.maxY
        let hGap = max(leftGap, rightGap)
        let vGap = max(topGap, bottomGap)
        var side: SpeechBubbleTailSide
        if hGap > 0 || vGap > 0 {
            if hGap >= vGap {
                side = leftGap >= rightGap ? .left : .right
            } else {
                side = topGap >= bottomGap ? .top : .bottom
            }
        } else {
            let nx = (target.midX - rect.midX) / max(rect.width, 1)
            let ny = (target.midY - rect.midY) / max(rect.height, 1)
            if abs(nx) >= abs(ny) {
                side = nx < 0 ? .left : .right
            } else {
                side = ny < 0 ? .top : .bottom
            }
        }

        if (side == .left || side == .right), (rect.height - radius * 2) < 6 {
            side = target.midY < rect.midY ? .top : .bottom
        }

        switch side {
        case .left, .right:
            let available = rect.height - radius * 2
            guard available >= 6 else {
                return SpeechBubbleGeometry(rect: rect, cornerRadius: radius, tailSide: side,
                                            tailStart: 0, tailEnd: 0, tailTip: .zero)
            }
            let tailWidth = min(10, available * 0.65)
            let overlapMin = max(rect.minY, target.minY)
            let overlapMax = min(rect.maxY, target.maxY)
            let aimY = overlapMin <= overlapMax ? (overlapMin + overlapMax) / 2 : target.midY
            let minCenter = rect.minY + radius + tailWidth / 2
            let maxCenter = rect.maxY - radius - tailWidth / 2
            let centerY = min(max(aimY, minCenter), maxCenter)
            let lean = min(max((target.midY - centerY) * 0.15, -3.0), 3.0)
            let tipX = side == .left ? rect.minX - tailHeight : rect.maxX + tailHeight
            return SpeechBubbleGeometry(
                rect: rect, cornerRadius: radius, tailSide: side,
                tailStart: centerY - tailWidth / 2,
                tailEnd: centerY + tailWidth / 2,
                tailTip: CGPoint(x: tipX, y: centerY + lean)
            )
        case .top, .bottom:
            let available = rect.width - radius * 2
            guard available >= 10 else {
                return SpeechBubbleGeometry(rect: rect, cornerRadius: radius, tailSide: side,
                                            tailStart: 0, tailEnd: 0, tailTip: .zero)
            }
            let tailWidth = min(11, available * 0.35)
            let overlapMin = max(rect.minX, target.minX)
            let overlapMax = min(rect.maxX, target.maxX)
            let aimX = overlapMin <= overlapMax ? (overlapMin + overlapMax) / 2 : target.midX
            let minCenter = rect.minX + radius + tailWidth / 2
            let maxCenter = rect.maxX - radius - tailWidth / 2
            let centerX = min(max(aimX, minCenter), maxCenter)
            let lean = min(max((target.midX - centerX) * 0.15, -3.0), 3.0)
            let tipY = side == .top ? rect.minY - tailHeight : rect.maxY + tailHeight
            return SpeechBubbleGeometry(
                rect: rect, cornerRadius: radius, tailSide: side,
                tailStart: centerX - tailWidth / 2,
                tailEnd: centerX + tailWidth / 2,
                tailTip: CGPoint(x: centerX + lean, y: tipY)
            )
        }
    }

    public static func speechBubblePath(
        in rect: CGRect, expansion: CGFloat = 0, pointingAt targetRect: CGRect? = nil
    ) -> NSBezierPath {
        let bubble = speechBubbleGeometry(in: rect, expansion: expansion, pointingAt: targetRect)
        let r = bubble.cornerRadius
        let k = r * 0.5522847498
        let path = NSBezierPath()
        path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        if bubble.hasTail, bubble.tailSide == .top {
            path.line(to: CGPoint(x: bubble.tailStart, y: rect.minY))
            path.line(to: bubble.tailTip)
            path.line(to: CGPoint(x: bubble.tailEnd, y: rect.minY))
        }
        path.line(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.curve(
            to: CGPoint(x: rect.maxX, y: rect.minY + r),
            controlPoint1: CGPoint(x: rect.maxX - r + k, y: rect.minY),
            controlPoint2: CGPoint(x: rect.maxX, y: rect.minY + r - k)
        )
        if bubble.hasTail, bubble.tailSide == .right {
            path.line(to: CGPoint(x: rect.maxX, y: bubble.tailStart))
            path.line(to: bubble.tailTip)
            path.line(to: CGPoint(x: rect.maxX, y: bubble.tailEnd))
        }
        path.line(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.curve(
            to: CGPoint(x: rect.maxX - r, y: rect.maxY),
            controlPoint1: CGPoint(x: rect.maxX, y: rect.maxY - r + k),
            controlPoint2: CGPoint(x: rect.maxX - r + k, y: rect.maxY)
        )
        if bubble.hasTail, bubble.tailSide == .bottom {
            path.line(to: CGPoint(x: bubble.tailEnd, y: rect.maxY))
            path.line(to: bubble.tailTip)
            path.line(to: CGPoint(x: bubble.tailStart, y: rect.maxY))
        }
        path.line(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.curve(
            to: CGPoint(x: rect.minX, y: rect.maxY - r),
            controlPoint1: CGPoint(x: rect.minX + r - k, y: rect.maxY),
            controlPoint2: CGPoint(x: rect.minX, y: rect.maxY - r + k)
        )
        if bubble.hasTail, bubble.tailSide == .left {
            path.line(to: CGPoint(x: rect.minX, y: bubble.tailEnd))
            path.line(to: bubble.tailTip)
            path.line(to: CGPoint(x: rect.minX, y: bubble.tailStart))
        }
        path.line(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.curve(
            to: CGPoint(x: rect.minX + r, y: rect.minY),
            controlPoint1: CGPoint(x: rect.minX, y: rect.minY + r - k),
            controlPoint2: CGPoint(x: rect.minX + r - k, y: rect.minY)
        )
        path.close()
        return path
    }

    public static func nodeOutline(
        for node: Node, expansion: CGFloat = 0, in nodes: [Node] = []
    ) -> NSBezierPath {
        nodeOutline(for: node, expansion: expansion, speechBubbleTarget: speechBubbleTargetRect(for: node, in: nodes))
    }

    public static func nodeOutline(
        for node: Node, expansion: CGFloat = 0, speechBubbleTarget: CGRect?
    ) -> NSBezierPath {
        let rect = node.rect.cgRect.insetBy(dx: -expansion, dy: -expansion)
        if node.effectiveShape == .note {
            return speechBubblePath(in: rect, expansion: expansion, pointingAt: speechBubbleTarget)
        }
        if node.effectiveShape == .roundRect {
            let base = ShapeGeometry.roundRectCornerRadius(in: node.rect.cgRect)
            let radius = min(base + expansion, rect.height / 2, rect.width / 2)
            return NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        }
        let path = ShapeGeometry.make(node.effectiveShape, in: rect).outline
        return path.isEmpty ? NSBezierPath(rect: rect) : NSBezierPath(cgPath: path)
    }

    public static func shapePaths(_ shape: NodeShape, in rect: CGRect) -> (outline: CGPath, details: CGPath) {
        let geometry = ShapeGeometry.make(shape, in: rect)
        return (geometry.outline, geometry.details)
    }

    public static func drawShape(
        for node: Node, fill: NSColor, stroke: NSColor, lineWidth: CGFloat = 1.15,
        shadow: NSColor? = nil, dash: [CGFloat] = [], in nodes: [Node] = []
    ) {
        let drop: NSShadow? = shadow.map { color in
            let s = NSShadow()
            s.shadowColor = color
            s.shadowOffset = NSSize(width: 0, height: -1.5)
            s.shadowBlurRadius = 5
            return s
        }
        let target = speechBubbleTargetRect(for: node, in: nodes)
        _ = drawShapeReturningOutline(for: node, fill: fill, stroke: stroke, lineWidth: lineWidth,
                                      shadow: drop, dash: dash, speechBubbleTarget: target)
    }

    private static func drawShapeReturningOutline(
        for node: Node, fill: NSColor, stroke: NSColor, lineWidth: CGFloat = 1,
        shadow: NSShadow? = nil, dash: [CGFloat] = [], speechBubbleTarget: CGRect? = nil
    ) -> CGPath {
        let shape = node.effectiveShape
        let outlinePath: CGPath
        let detailsPath: CGPath
        if shape == .note {
            outlinePath = speechBubblePath(in: node.rect.cgRect, pointingAt: speechBubbleTarget).cgPath
            detailsPath = CGMutablePath()
        } else {
            let geometry = ShapeGeometry.make(shape, in: node.rect.cgRect)
            outlinePath = geometry.outline
            detailsPath = geometry.details
        }
        guard let context = NSGraphicsContext.current else { return outlinePath }
        let cg = context.cgContext
        stroke.setStroke()
        if !outlinePath.isEmpty {
            if shape.drawsFill {
                if let shadow {
                    context.saveGraphicsState()
                    shadow.set()
                    fill.setFill()
                    cg.addPath(outlinePath)
                    cg.fillPath()
                    context.restoreGraphicsState()
                } else {
                    fill.setFill()
                    cg.addPath(outlinePath)
                    cg.fillPath()
                }
            }
            cg.setLineWidth(lineWidth)
            cg.setLineJoin(.round)
            cg.setLineDash(phase: 0, lengths: dash)
            cg.addPath(outlinePath)
            cg.strokePath()
            if !dash.isEmpty {
                cg.setLineDash(phase: 0, lengths: [])
            }
        }
        if !detailsPath.isEmpty {
            cg.setLineWidth(lineWidth)
            cg.setLineJoin(.round)
            cg.setLineCap(.round)
            cg.addPath(detailsPath)
            cg.strokePath()
        }
        return outlinePath
    }

    public static func contains(_ point: CGPoint, in node: Node, tolerance: CGFloat) -> Bool {
        let rect = node.rect.cgRect
        guard rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { return false }
        let shape = node.effectiveShape
        if shape.isContainer {
            let geometry = ShapeGeometry.make(shape, in: rect)
            return !rect.insetBy(dx: 2 * tolerance, dy: 2 * tolerance).contains(point)
                || shape.labelArea(in: rect).contains(point) && shape != .container
                || (!geometry.details.isEmpty &&
                    geometry.details.copy(strokingWithWidth: 2 * tolerance, lineCap: .round,
                                          lineJoin: .round, miterLimit: 1).contains(point))
        }
        guard shape.isExtended else { return rect.contains(point) }
        let outline = ShapeGeometry.make(shape, in: rect).outline
        return outline.isEmpty ? rect.contains(point) : outline.contains(point)
    }

    // MARK: 文本

    public static func drawText(
        _ text: String,
        in rect: CGRect,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment,
        topAligned: Bool = false
    ) {
        var attributes = TextMeasurer.attributes(font: font, alignment: alignment)
        attributes[.foregroundColor] = color
        drawAttributedText(NSAttributedString(string: text, attributes: attributes), in: rect, topAligned: topAligned)
    }

    public static func drawText(
        _ text: String,
        in rect: CGRect,
        style: NodeTextStyle,
        color: NSColor,
        alignment: NSTextAlignment,
        topAligned: Bool = false
    ) {
        let string = style.attributedString(for: text, alignment: alignment, color: color)
        drawAttributedText(string, in: rect, topAligned: topAligned)
    }

    private static func drawAttributedText(_ string: NSAttributedString, in rect: CGRect, topAligned: Bool) {
        let measured = string.boundingRect(
            with: CGSize(width: rect.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin]
        )
        let height = min(measured.height, rect.height)
        let target = CGRect(
            x: rect.minX,
            y: topAligned ? rect.minY : rect.midY - height / 2,
            width: rect.width,
            height: height
        )
        string.draw(with: target, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
