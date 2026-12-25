import AppKit
import FlowrrKit

/// 画布宿主：AppKit 自绘 + 浮层文本编辑 + 模态（放置/连线）。
final class CanvasNSView: NSView {
    // MARK: 状态

    enum InteractionHint {
        case idle, placing, choosingSource, choosingTarget, panning
    }

    struct EditingNodeState: Equatable {
        let nodeID: String
        let allowsItalic: Bool
    }

    private enum Mode {
        case idle
        case place(NodeType, NodeShape?)
        case chooseConnectionSource
        case connect(source: String, candidates: [String], index: Int)

        var tool: CanvasTool? {
            switch self {
            case .idle: nil
            case .place(let type, let shape): shape.map(CanvasTool.shape) ?? .node(type)
            case .chooseConnectionSource, .connect: .connect
            }
        }
    }

    var flow = FlowDocument() {
        didSet {
            if oldValue.themeId != flow.themeId { updateEditorColors() }
            if let editingNodeID,
               let oldNode = oldValue.graph.node(editingNodeID),
               let newNode = flow.graph.node(editingNodeID),
               oldNode.textStyle != newNode.textStyle {
                refreshNodeEditorStyle(for: newNode)
            }
            if !selection.isEmpty, oldValue.graph != flow.graph { updateFlowBranches() }
            needsDisplay = true
        }
    }
    var viewState: ViewState = .default {
        didSet { needsDisplay = true }
    }
    var selection: Set<String> = [] {
        didSet {
            needsDisplay = true
            if oldValue != selection {
                updateFlowBranches()
                if !accessibilityGraphElements.isEmpty {
                    NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
                }
            }
        }
    }

    var onSelectionChange: ((Set<String>) -> Void)?
    var onViewStateChange: ((ViewState) -> Void)?
    var onCommand: ((EditCommand) -> Void)?
    var onWindowActivation: (() -> Void)?
    var onEscapeOverlay: (() -> Bool)?
    var onToolChange: ((CanvasTool?) -> Void)?
    var onToggleGrid: (() -> Void)?
    var onInteractionHintChange: ((InteractionHint) -> Void)?
    var onEditingNodeChange: ((EditingNodeState?) -> Void)?
    var onFeedback: ((String) -> Void)?
    var onCopySelection: ((Bool) -> Void)?
    private var publishedEditingNodeState: EditingNodeState?
    private var keyboardMonitor: Any?
    private var revealTimer: Timer?
    private var flowBranches: [String: FlowTrace.Branch] = [:]
    private var flowBounds = CGRect.null
    private var flowTimer: Timer?

    private var mode: Mode = .idle {
        didSet {
            if oldValue.tool != mode.tool {
                onToolChange?(mode.tool)
                window?.invalidateCursorRects(for: self)
            }
            if case .place = mode { hoveredID = nil }
            publishInteractionHint()
        }
    }
    private var ghostPosition: CGPoint = .zero
    private var draggedTool: (type: NodeType, shape: NodeShape?)?
    private var pointerViewLocation: CGPoint?
    private var hoveredResizeHandle: CanvasInteraction.ResizeHandle? {
        didSet {
            if oldValue != hoveredResizeHandle {
                window?.invalidateCursorRects(for: self)
            }
        }
    }
    private var hoveredEdgeSegmentOrientation: EdgeGeometry.SegmentOrientation? {
        didSet {
            if oldValue != hoveredEdgeSegmentOrientation {
                window?.invalidateCursorRects(for: self)
            }
        }
    }
    private var toolTracking: NSTrackingArea?
    private var hoveredID: String? {
        didSet {
            guard oldValue != hoveredID else { return }
            for id in [oldValue, hoveredID].compactMap({ $0 }) {
                guard let path = hoverOutline(for: id) else { continue }
                let zoom = transform.zoom
                var rect = path.bounds.insetBy(dx: -6 / zoom, dy: -6 / zoom)
                if let node = flow.graph.node(id) {
                    rect = rect.union(CanvasInteraction.portHandleRedrawBounds(for: node, zoom: zoom))
                }
                let size = CGSize(width: rect.width * zoom, height: rect.height * zoom)
                setNeedsDisplay(CGRect(origin: transform.viewPoint(rect.origin), size: size))
            }
        }
    }
    private static let placementSize = TextMeasurer.measure(text: "")
    private let renderCache = Renderer.Cache()

    var options = CanvasOptions() {
        didSet {
            if oldValue.showCoordinates != options.showCoordinates {
                let oldInset = oldValue.showCoordinates ? Double(CanvasCoordinates.rulerThickness) : 0
                let newInset = options.showCoordinates ? Double(CanvasCoordinates.rulerThickness) : 0
                if abs(viewState.pan.x - oldInset) < 0.5 && abs(viewState.pan.y - oldInset) < 0.5 {
                    viewState = ViewState(zoom: viewState.zoom, pan: Vec2(x: newInset, y: newInset))
                    onViewStateChange?(viewState)
                }
                window?.invalidateCursorRects(for: self)
            }
            if oldValue.pageSetup != options.pageSetup,
               options.pageSetup.isPaged,
               flow.graph.nodes.isEmpty,
               bounds.width > 0, bounds.height > 0 {
                fitToContent()
            }
            needsDisplay = true
        }
    }

    private struct NodeDrag {
        let origin: CGPoint
        let positions: [String: Vec2]
        let groupBounds: [String: Rect2]
        let bounds: CGRect
        let stationary: [CGRect]
        var guides: CanvasInteraction.DragGuides?
        var adjustment: CanvasInteraction.DragAdjustment?
    }

    private enum PointerGesture {
        case nodes(NodeDrag)
        case resize(nodeID: String, handle: CanvasInteraction.ResizeHandle, startRect: CGRect, currentRect: CGRect)
        case resizeGroup(groupID: String, handle: CanvasInteraction.ResizeHandle, startRect: CGRect, currentRect: CGRect)
        case placeDrag(type: NodeType, shape: NodeShape?, origin: CGPoint, current: CGPoint, dragged: Bool)
        case connectDrag(sourceID: String, sourcePort: FlowrrKit.Port, currentPoint: CGPoint, snappedTargetID: String?, snappedPort: FlowrrKit.Port?)
        case reconnectEdge(edgeID: String, isStart: Bool, currentPoint: CGPoint, snappedTargetID: String?, snappedPort: FlowrrKit.Port?)
        case dragEdgeSegment(
            edgeID: String,
            segmentIndex: Int,
            initialPoints: [CGPoint],
            fromPort: FlowrrKit.Port,
            toPort: FlowrrKit.Port,
            origin: CGPoint,
            currentWaypoints: [Vec2]?,
            dragged: Bool
        )
        case marquee(start: CGPoint, original: Set<String>, additive: Bool, rect: CGRect)
        case pan(start: CGPoint, viewport: ViewState)
    }

    private var pointerGesture: PointerGesture? {
        didSet {
            let wasPanning: Bool
            if case .pan = oldValue { wasPanning = true } else { wasPanning = false }
            let isPanning: Bool
            if case .pan = pointerGesture { isPanning = true } else { isPanning = false }
            let wasResizing: Bool
            switch oldValue {
            case .resize, .resizeGroup, .dragEdgeSegment: wasResizing = true
            default: wasResizing = false
            }
            let isResizing: Bool
            switch pointerGesture {
            case .resize, .resizeGroup, .dragEdgeSegment: isResizing = true
            default: isResizing = false
            }
            if wasPanning != isPanning || wasResizing != isResizing {
                window?.invalidateCursorRects(for: self)
                publishInteractionHint()
            }
        }
    }
    private var spacePressed = false {
        didSet {
            if oldValue != spacePressed {
                window?.invalidateCursorRects(for: self)
                publishInteractionHint()
            }
        }
    }
    private var currentHint: InteractionHint = .idle

    private func publishInteractionHint() {
        let hint: InteractionHint
        if case .pan = pointerGesture {
            hint = .panning
        } else if spacePressed {
            hint = .panning
        } else {
            switch mode {
            case .idle: hint = .idle
            case .place: hint = .placing
            case .chooseConnectionSource: hint = .choosingSource
            case .connect: hint = .choosingTarget
            }
        }
        guard currentHint != hint else { return }
        currentHint = hint
        onInteractionHintChange?(hint)
    }
    var fitOnFirstLayout = true

    private var editor: NodeTextView?
    private var editingNodeID: String?
    private var editingEdgeID: String?
    private var editingGroupID: String?
    private var editingPreviewSize: Size2?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            updateFlowAnimation(canvasFocused: true)
            needsDisplay = true
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            spacePressed = false
            updateFlowAnimation(canvasFocused: false)
            needsDisplay = true
        }
        return accepted
    }

    private var transform: CanvasTransform {
        CanvasTransform(zoom: CGFloat(viewState.zoom), pan: CGPoint(x: viewState.pan.x, y: viewState.pan.y))
    }

    private var theme: Theme {
        Theme.resolve(
            flow.themeId,
            appearance: Appearance.current(in: self),
            increasedContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
            isEmphasized: window == nil || (window?.isKeyWindow == true
                && (window?.firstResponder === self || editor.map { window?.firstResponder === $0 } == true))
        )
    }

    // MARK: 生命周期

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        revealTimer?.invalidate()
        flowTimer?.invalidate()
    }

    private func editSelection() {
        guard selection.count == 1, let id = selection.first else { return }
        if let node = flow.graph.node(id) {
            beginEditing(node: node)
        } else if let edge = flow.graph.edges.first(where: { $0.id == id }) {
            beginEditing(edge: edge)
        }
    }

    func focusCanvas() {
        window?.makeFirstResponder(self)
    }

    func prepareForPaneChange() {
        commitEditing(refocus: false)
        if pointerGesture != nil { cancelPointerGesture() }
        mode = .idle
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateFlowAnimation()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NSWorkspace.shared.notificationCenter.removeObserver(
            self, name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        if let keyboardMonitor {
            NSEvent.removeMonitor(keyboardMonitor)
            self.keyboardMonitor = nil
        }
        guard let window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidResignKey),
            name: NSWindow.didResignKeyNotification, object: window
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidBecomeKey),
            name: NSWindow.didBecomeKeyNotification, object: window
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(accessibilityDisplayDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window,
                  (event.window ?? NSApp.keyWindow) === window, window.attachedSheet == nil else { return event }
            if event.keyCode == 53, self.onEscapeOverlay?() == true { return nil }
            return event
        }
        focusCanvas()
    }

    @objc private func accessibilityDisplayDidChange() {
        updateEditorColors()
        updateFlowAnimation()
        needsDisplay = true
    }

    @objc private func windowDidBecomeKey() {
        onWindowActivation?()
        updateFlowAnimation()
        needsDisplay = true
    }

    @objc private func windowDidResignKey() {
        spacePressed = false
        cancelPointerGesture()
        commitEditing(refocus: false)
        updateFlowAnimation()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if fitOnFirstLayout, bounds.width > 0, bounds.height > 0 {
            fitOnFirstLayout = false
            fitToContent()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateEditorColors()
        needsDisplay = true
    }

    private func updateEditorColors() {
        guard let editor else { return }
        let theme = theme
        editor.drawsBackground = false
        editor.backgroundColor = .clear
        editor.insertionPointColor = editingEdgeID != nil ? theme.edgeLabel : theme.nodeText
        editor.textColor = editingEdgeID != nil ? theme.edgeLabel : theme.nodeText
        if editingEdgeID != nil {
            editor.layer?.backgroundColor = theme.edgeLabelBackground.cgColor
            editor.layer?.borderColor = theme.selection.withAlphaComponent(0.75).cgColor
        }
    }

    private var originTopLeftInset: CGPoint {
        let inset = options.showCoordinates ? CanvasCoordinates.rulerThickness : 0
        return CGPoint(x: inset, y: inset)
    }

    func fitToContent() {
        if let layout = pageLayout(for: flow) {
            fit(layout.sheetBounds)
        } else if flow.graph.nodes.isEmpty && flow.graph.groups.isEmpty {
            let target = CanvasTransform.alignedTopLeft(at: .zero, inset: originTopLeftInset, zoom: 1)
            moveViewport(
                to: ViewState(zoom: Double(target.zoom), pan: Vec2(x: Double(target.pan.x), y: Double(target.pan.y))),
                animated: false
            )
        } else {
            fit(flow.contentBounds)
        }
    }

    func returnToOrigin(animated: Bool = true) {
        let target = CanvasTransform.alignedTopLeft(
            at: .zero,
            inset: originTopLeftInset,
            zoom: CGFloat(viewState.zoom)
        )
        moveViewport(
            to: ViewState(zoom: Double(target.zoom), pan: Vec2(x: Double(target.pan.x), y: Double(target.pan.y))),
            animated: animated
        )
    }

    private func fit(_ content: CGRect, animated: Bool = false) {
        let fitted = CanvasTransform.fit(content: content, in: bounds.size)
        moveViewport(
            to: ViewState(zoom: fitted.zoom, pan: Vec2(x: fitted.pan.x, y: fitted.pan.y)),
            animated: animated
        )
    }

    private func moveViewport(to target: ViewState, animated: Bool) {
        stopRevealing()
        let initial = viewState
        guard initial != target else { return }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            viewState = target
            onViewStateChange?(target)
            return
        }

        let start = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let progress = min((ProcessInfo.processInfo.systemUptime - start) / 0.18, 1)
            let fraction = 1 - pow(1 - progress, 3)
            self.viewState = progress >= 1 ? target : ViewState(
                zoom: initial.zoom + (target.zoom - initial.zoom) * fraction,
                pan: Vec2(x: initial.pan.x + (target.pan.x - initial.pan.x) * fraction,
                          y: initial.pan.y + (target.pan.y - initial.pan.y) * fraction)
            )
            self.onViewStateChange?(self.viewState)
            if progress >= 1 { self.stopRevealing() }
        }
        revealTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopRevealing() {
        revealTimer?.invalidate()
        revealTimer = nil
    }

    private func updateFlowBranches() {
        flowBranches = FlowTrace.branches(for: selection, in: flow.graph)
        let traceBounds = Renderer.flowTraceBounds(in: flow.graph, branches: flowBranches, cache: renderCache)
        let selectedBounds = Renderer.selectionAnimationBounds(in: flow.graph, selection: selection, cache: renderCache)
        flowBounds = traceBounds.union(selectedBounds)
        updateFlowAnimation()
    }

    private func updateFlowAnimation(canvasFocused: Bool? = nil) {
        guard !flowBounds.isNull, let window, window.isKeyWindow,
              canvasFocused ?? (window.firstResponder === self),
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            flowTimer?.invalidate()
            flowTimer = nil
            return
        }
        guard flowTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.redrawFlowAnimation()
        }
        flowTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func redrawFlowAnimation() {
        guard !isHiddenOrHasHiddenAncestor else { return }
        if pointerGesture != nil {
            // A drag preview can move the paths outside their committed bounds.
            needsDisplay = true
            return
        }
        let transform = transform
        let rect = CGRect(origin: transform.viewPoint(flowBounds.origin),
                          size: CGSize(width: flowBounds.width * transform.zoom, height: flowBounds.height * transform.zoom))
        let visible = rect.insetBy(dx: -8, dy: -8).intersection(visibleRect)
        if !visible.isEmpty { setNeedsDisplay(visible) }
    }

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current else { return }
        let theme = theme
        let previewDoc = documentForDrawing
        if let layout = pageLayout(for: previewDoc, includeGhost: true) {
            drawPagedBackground(layout, in: dirtyRect, theme: theme, context: context)
        } else {
            theme.canvas.setFill()
            NSBezierPath(rect: dirtyRect).fill()
            if options.showGrid { drawGrid(in: dirtyRect, theme: theme) }
        }
        if options.showCoordinates { drawCoordinateAxes(in: dirtyRect, theme: theme) }

        Renderer.draw(
            document: previewDoc,
            theme: theme,
            selection: selection,
            transform: transform,
            in: dirtyRect,
            fillBackground: false,
            cache: renderCache,
            hiddenTextNodeID: editingNodeID,
            hiddenLabelEdgeID: editingEdgeID,
            hiddenTitleGroupID: editingGroupID,
            flowBranches: flowBranches,
            flowDistance: flowTimer == nil ? 0 : ProcessInfo.processInfo.systemUptime * 32
        )
        drawPointerFeedback(theme: theme)

        context.saveGraphicsState()
        let cg = context.cgContext
        cg.translateBy(x: transform.pan.x, y: transform.pan.y)
        cg.scaleBy(x: transform.zoom, y: transform.zoom)
        drawHover(theme: theme)
        drawDirectHandles(theme: theme)
        drawActiveGesturePreview(theme: theme)
        switch mode {
        case .idle, .chooseConnectionSource:
            if let dragged = draggedTool {
                drawGhost(dragged.type, shape: dragged.shape)
            }
        case .place(let type, let shape):
            drawGhost(type, shape: shape)
        case .connect(let source, let candidates, let index):
            drawConnectPreview(source: source, candidates: candidates, index: index)
        }
        context.restoreGraphicsState()

        if options.showCoordinates { drawCoordinateRulers(in: dirtyRect, theme: theme) }
    }

    private var documentForDrawing: FlowDocument {
        var preview = flow
        var modified = false
        if case .nodes(let drag) = pointerGesture, let adjustment = drag.adjustment {
            for index in preview.graph.nodes.indices {
                let id = preview.graph.nodes[index].id
                if let start = drag.positions[id] {
                    preview.graph.nodes[index].pos = (start + adjustment.delta).quantized()
                    modified = true
                }
            }
            if !drag.groupBounds.isEmpty {
                for index in preview.graph.groups.indices {
                    let id = preview.graph.groups[index].id
                    if let start = drag.groupBounds[id] {
                        let shifted = (Vec2(x: start.x, y: start.y) + adjustment.delta).quantized()
                        preview.graph.groups[index].bounds = Rect2(x: shifted.x, y: shifted.y, w: start.w, h: start.h)
                        modified = true
                    }
                }
            }
        }
        if case .resize(let nodeID, _, _, let currentRect) = pointerGesture,
           let index = preview.graph.nodes.firstIndex(where: { $0.id == nodeID }) {
            preview.graph.nodes[index].pos = Vec2(x: currentRect.minX, y: currentRect.minY)
            preview.graph.nodes[index].size = Size2(w: currentRect.width, h: currentRect.height)
            modified = true
        }
        if case .resizeGroup(let groupID, _, _, let currentRect) = pointerGesture,
           let index = preview.graph.groups.firstIndex(where: { $0.id == groupID }) {
            preview.graph.groups[index].bounds = Rect2(
                x: currentRect.minX, y: currentRect.minY,
                w: currentRect.width, h: currentRect.height
            ).quantized()
            modified = true
        }
        if case .reconnectEdge(let edgeID, let isStart, _, let snappedTargetID, let snappedPort) = pointerGesture,
           let index = preview.graph.edges.firstIndex(where: { $0.id == edgeID }) {
            if let targetID = snappedTargetID {
                let endpoint = Endpoint(node: targetID, port: snappedPort)
                if isStart {
                    preview.graph.edges[index].from = endpoint
                } else {
                    preview.graph.edges[index].to = endpoint
                }
                preview.graph.edges[index].waypoints = nil
            } else {
                // 未吸附到新节点时隐藏原边，避免与蓝色虚线重连预览重叠出现双箭头。
                preview.graph.edges.remove(at: index)
            }
            modified = true
        }
        if case .dragEdgeSegment(let edgeID, _, _, _, _, _, let currentWaypoints, true) = pointerGesture,
           let index = preview.graph.edges.firstIndex(where: { $0.id == edgeID }) {
            preview.graph.edges[index].waypoints = currentWaypoints
            modified = true
        }
        if let editingNodeID, let editingPreviewSize,
           let index = preview.graph.nodes.firstIndex(where: { $0.id == editingNodeID }),
           preview.graph.nodes[index].size != editingPreviewSize {
            let current = preview.graph.nodes[index]
            preview.graph.nodes[index].pos = TextMeasurer.textResizePosition(
                for: current,
                from: current.pos,
                oldSize: current.size,
                newSize: editingPreviewSize
            )
            preview.graph.nodes[index].size = editingPreviewSize
            modified = true
        }
        return modified ? preview : flow
    }

    private func pageLayout(for document: FlowDocument, includeGhost: Bool = false) -> CanvasPageLayout? {
        guard let pageSize = options.pageSetup.pageSize else { return nil }
        var extra: CGRect?
        if includeGhost, case .place(let type, let shape) = mode {
            let customRect: CGRect?
            if case .placeDrag(_, _, let origin, let current, true) = pointerGesture {
                customRect = CanvasInteraction.placementRect(
                    from: origin, to: current, shape: shape, snapToGrid: options.snapToGrid
                )
            } else {
                customRect = nil
            }
            extra = placementNode(id: "", type: type, shape: shape, at: ghostPosition, customRect: customRect).rect.cgRect
        }
        let bounds = CanvasPageLayout.contentBounds(for: document.graph, extra: extra)
        return CanvasPageLayout.layout(pageSize: pageSize, contentBounds: bounds)
    }

    private func pageBackdropColor(for theme: Theme) -> NSColor {
        let fraction: CGFloat = theme.appearance == .dark ? 0.35 : 0.065
        return theme.canvas.blended(withFraction: fraction, of: .black) ?? theme.canvas
    }

    private func drawPagedBackground(
        _ layout: CanvasPageLayout, in dirtyRect: NSRect, theme: Theme, context: NSGraphicsContext
    ) {
        pageBackdropColor(for: theme).setFill()
        NSBezierPath(rect: dirtyRect).fill()

        let sheet = layout.sheetBounds
        let origin = transform.viewPoint(sheet.origin)
        let viewSheet = CGRect(
            x: origin.x,
            y: origin.y,
            width: sheet.width * transform.zoom,
            height: sheet.height * transform.zoom
        )

        context.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(theme.appearance == .dark ? 0.36 : 0.10)
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowBlurRadius = 10
        shadow.set()
        theme.canvas.setFill()
        NSBezierPath(rect: viewSheet).fill()
        context.restoreGraphicsState()

        if options.showGrid {
            let clippedDirty = dirtyRect.intersection(viewSheet)
            if !clippedDirty.isEmpty {
                context.saveGraphicsState()
                NSBezierPath(rect: viewSheet).addClip()
                drawGrid(in: clippedDirty, theme: theme)
                context.restoreGraphicsState()
            }
        }

        // Page seam lines when spliced into multiple pages
        if layout.columns > 1 || layout.rows > 1 {
            let seam = NSBezierPath()
            if layout.columns > 1 {
                for col in (layout.minCol + 1)...layout.maxCol {
                    let x = transform.viewPoint(CGPoint(x: CGFloat(col) * layout.pageSize.w, y: 0)).x
                    seam.move(to: CGPoint(x: x, y: viewSheet.minY))
                    seam.line(to: CGPoint(x: x, y: viewSheet.maxY))
                }
            }
            if layout.rows > 1 {
                for row in (layout.minRow + 1)...layout.maxRow {
                    let y = transform.viewPoint(CGPoint(x: 0, y: CGFloat(row) * layout.pageSize.h)).y
                    seam.move(to: CGPoint(x: viewSheet.minX, y: y))
                    seam.line(to: CGPoint(x: viewSheet.maxX, y: y))
                }
            }
            seam.lineWidth = 1
            seam.setLineDash([6, 4], count: 2, phase: 0)
            theme.nodeStroke.withAlphaComponent(0.45).setStroke()
            seam.stroke()

            if transform.zoom >= 0.35 {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                    .foregroundColor: theme.nodeText.withAlphaComponent(0.28)
                ]
                for tile in layout.tiles {
                    let tileOrigin = transform.viewPoint(tile.rect.origin)
                    let tileRect = CGRect(
                        x: tileOrigin.x, y: tileOrigin.y,
                        width: tile.rect.width * transform.zoom,
                        height: tile.rect.height * transform.zoom
                    )
                    guard tileRect.intersects(dirtyRect) else { continue }
                    let label = NSAttributedString(string: "\(tile.index)", attributes: attrs)
                    let size = label.size()
                    label.draw(at: CGPoint(x: tileRect.maxX - size.width - 8, y: tileRect.maxY - size.height - 6))
                }
            }
        }

        let border = NSBezierPath(rect: viewSheet)
        border.lineWidth = 1
        theme.nodeStroke.withAlphaComponent(0.35).setStroke()
        border.stroke()
    }

    private func drawGrid(in visible: CGRect, theme: Theme) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        var spacing = CanvasInteraction.gridStep * 2 * transform.zoom
        while spacing < 14 { spacing *= 2 }
        while spacing > 36 { spacing /= 2 }
        let pan = transform.pan
        let firstX = floor((visible.minX - pan.x) / spacing) * spacing + pan.x
        let firstY = floor((visible.minY - pan.y) / spacing) * spacing + pan.y
        let dotSize: CGFloat = transform.zoom >= 1.5 ? 2.0 : 1.5
        let half = dotSize / 2
        var rects: [CGRect] = []
        let cols = max(0, Int(ceil((visible.maxX - firstX) / spacing)) + 1)
        let rows = max(0, Int(ceil((visible.maxY - firstY) / spacing)) + 1)
        rects.reserveCapacity(cols * rows)
        for x in stride(from: firstX, through: visible.maxX, by: spacing) {
            for y in stride(from: firstY, through: visible.maxY, by: spacing) {
                rects.append(CGRect(x: x - half, y: y - half, width: dotSize, height: dotSize))
            }
        }
        guard !rects.isEmpty else { return }
        let alpha: CGFloat = theme.id == .contrast ? 0.22 : (theme.appearance == .dark ? 0.14 : 0.13)
        cg.setFillColor(theme.nodeText.withAlphaComponent(alpha).cgColor)
        cg.fill(rects)
    }

    private func drawCoordinateAxes(in visible: CGRect, theme: Theme) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let origin = transform.viewPoint(.zero)
        let axisAlpha: CGFloat = theme.id == .contrast ? 0.30 : (theme.appearance == .dark ? 0.20 : 0.16)
        cg.saveGState()
        cg.setStrokeColor(theme.nodeText.withAlphaComponent(axisAlpha).cgColor)
        cg.setLineWidth(1)

        if origin.x >= visible.minX - 1 && origin.x <= visible.maxX + 1 {
            let x = floor(origin.x) + 0.5
            cg.move(to: CGPoint(x: x, y: visible.minY))
            cg.addLine(to: CGPoint(x: x, y: visible.maxY))
        }
        if origin.y >= visible.minY - 1 && origin.y <= visible.maxY + 1 {
            let y = floor(origin.y) + 0.5
            cg.move(to: CGPoint(x: visible.minX, y: y))
            cg.addLine(to: CGPoint(x: visible.maxX, y: y))
        }
        cg.strokePath()

        let originBounds = CGRect(x: origin.x - 10, y: origin.y - 10, width: 64, height: 28)
        if visible.intersects(originBounds) {
            let cross = NSBezierPath()
            let arm: CGFloat = 5
            let cx = floor(origin.x) + 0.5
            let cy = floor(origin.y) + 0.5
            cross.move(to: CGPoint(x: cx - arm, y: cy))
            cross.line(to: CGPoint(x: cx + arm, y: cy))
            cross.move(to: CGPoint(x: cx, y: cy - arm))
            cross.line(to: CGPoint(x: cx, y: cy + arm))
            cross.lineWidth = 1.5
            theme.selection.withAlphaComponent(0.75).setStroke()
            cross.stroke()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium),
                .foregroundColor: theme.nodeText.withAlphaComponent(theme.id == .contrast ? 0.72 : 0.45)
            ]
            NSAttributedString(string: "(0, 0)", attributes: attrs)
                .draw(at: CGPoint(x: cx + 6, y: cy + 3))
        }
        cg.restoreGState()
    }

    private func drawCoordinateRulers(in dirtyRect: CGRect, theme: Theme) {
        let thickness = CanvasCoordinates.rulerThickness
        guard bounds.width > thickness * 2, bounds.height > thickness * 2,
              let context = NSGraphicsContext.current else { return }

        let cornerRect = CanvasCoordinates.cornerRect(in: bounds)
        let hRect = CanvasCoordinates.horizontalRulerRect(in: bounds)
        let vRect = CanvasCoordinates.verticalRulerRect(in: bounds)
        guard dirtyRect.intersects(cornerRect) || dirtyRect.intersects(hRect) || dirtyRect.intersects(vRect) else {
            return
        }

        let backdrop = (theme.canvas.blended(withFraction: theme.appearance == .dark ? 0.12 : 0.035, of: theme.nodeText)
            ?? theme.canvas).withAlphaComponent(0.94)
        let borderColor = theme.nodeStroke.withAlphaComponent(theme.id == .contrast ? 0.65 : 0.30)
        let majorTickColor = theme.nodeText.withAlphaComponent(theme.id == .contrast ? 0.60 : 0.34)
        let minorTickColor = theme.nodeText.withAlphaComponent(theme.id == .contrast ? 0.35 : 0.18)
        let labelColor = theme.nodeText.withAlphaComponent(theme.id == .contrast ? 0.85 : 0.56)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
        let labelAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: labelColor]
        let originAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: theme.selection
        ]

        // 水平标尺 (X)
        if dirtyRect.intersects(hRect) {
            context.saveGraphicsState()
            NSBezierPath(rect: hRect).addClip()
            backdrop.setFill()
            NSBezierPath(rect: hRect).fill()

            let cg = context.cgContext
            let ticks = CanvasCoordinates.ticks(
                viewMin: hRect.minX, viewMax: hRect.maxX,
                pan: transform.pan.x, zoom: transform.zoom
            )
            for tick in ticks {
                let x = floor(tick.viewPosition) + 0.5
                let isOrigin = tick.isMajor && abs(tick.value) < 1e-6
                let tickHeight: CGFloat = tick.isMajor ? 7 : 3.5
                cg.setStrokeColor((isOrigin ? theme.selection : (tick.isMajor ? majorTickColor : minorTickColor)).cgColor)
                cg.setLineWidth(1)
                cg.move(to: CGPoint(x: x, y: hRect.maxY - tickHeight))
                cg.addLine(to: CGPoint(x: x, y: hRect.maxY))
                cg.strokePath()

                if let text = tick.label {
                    NSAttributedString(string: text, attributes: isOrigin ? originAttrs : labelAttrs)
                        .draw(at: CGPoint(x: x + 3, y: hRect.minY + 2))
                }
            }

            if let pointer = pointerViewLocation, pointer.x >= hRect.minX, pointer.x <= hRect.maxX {
                let px = floor(pointer.x) + 0.5
                cg.setStrokeColor(theme.selection.cgColor)
                cg.setLineWidth(1.5)
                cg.move(to: CGPoint(x: px, y: hRect.minY))
                cg.addLine(to: CGPoint(x: px, y: hRect.maxY))
                cg.strokePath()
            }

            cg.setStrokeColor(borderColor.cgColor)
            cg.setLineWidth(1)
            let bottomY = hRect.maxY - 0.5
            cg.move(to: CGPoint(x: hRect.minX, y: bottomY))
            cg.addLine(to: CGPoint(x: hRect.maxX, y: bottomY))
            cg.strokePath()
            context.restoreGraphicsState()
        }

        // 垂直标尺 (Y)
        if dirtyRect.intersects(vRect) {
            context.saveGraphicsState()
            NSBezierPath(rect: vRect).addClip()
            backdrop.setFill()
            NSBezierPath(rect: vRect).fill()

            let cg = context.cgContext
            let ticks = CanvasCoordinates.ticks(
                viewMin: vRect.minY, viewMax: vRect.maxY,
                pan: transform.pan.y, zoom: transform.zoom
            )
            for tick in ticks {
                let y = floor(tick.viewPosition) + 0.5
                let isOrigin = tick.isMajor && abs(tick.value) < 1e-6
                let tickWidth: CGFloat = tick.isMajor ? 7 : 3.5
                cg.setStrokeColor((isOrigin ? theme.selection : (tick.isMajor ? majorTickColor : minorTickColor)).cgColor)
                cg.setLineWidth(1)
                cg.move(to: CGPoint(x: vRect.maxX - tickWidth, y: y))
                cg.addLine(to: CGPoint(x: vRect.maxX, y: y))
                cg.strokePath()

                if let text = tick.label {
                    let attributed = NSAttributedString(string: text, attributes: isOrigin ? originAttrs : labelAttrs)
                    cg.saveGState()
                    cg.translateBy(x: vRect.minX + 12, y: y + 3)
                    cg.rotate(by: .pi / 2)
                    attributed.draw(at: .zero)
                    cg.restoreGState()
                }
            }

            if let pointer = pointerViewLocation, pointer.y >= vRect.minY, pointer.y <= vRect.maxY {
                let py = floor(pointer.y) + 0.5
                cg.setStrokeColor(theme.selection.cgColor)
                cg.setLineWidth(1.5)
                cg.move(to: CGPoint(x: vRect.minX, y: py))
                cg.addLine(to: CGPoint(x: vRect.maxX, y: py))
                cg.strokePath()
            }

            cg.setStrokeColor(borderColor.cgColor)
            cg.setLineWidth(1)
            let rightX = vRect.maxX - 0.5
            cg.move(to: CGPoint(x: rightX, y: vRect.minY))
            cg.addLine(to: CGPoint(x: rightX, y: vRect.maxY))
            cg.strokePath()
            context.restoreGraphicsState()
        }

        // 左上角定位坐标按钮（点击回到左上角 (0, 0)）
        if dirtyRect.intersects(cornerRect) {
            context.saveGraphicsState()
            backdrop.setFill()
            NSBezierPath(rect: cornerRect).fill()

            let cg = context.cgContext
            let iconColor = theme.nodeText.withAlphaComponent(theme.id == .contrast ? 0.85 : 0.65)
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
                .applying(.init(paletteColors: [iconColor]))
            if let symbol = NSImage(systemSymbolName: "scope", accessibilityDescription: L("回到坐标原点"))?
                .withSymbolConfiguration(symbolConfig) {
                let size = symbol.size
                let iconRect = CGRect(
                    x: cornerRect.midX - size.width / 2 - 0.5,
                    y: cornerRect.midY - size.height / 2 - 0.5,
                    width: size.width,
                    height: size.height
                )
                symbol.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                let cx = floor(cornerRect.midX) + 0.5
                let cy = floor(cornerRect.midY) + 0.5
                cg.setStrokeColor(iconColor.cgColor)
                cg.setLineWidth(1)
                cg.strokeEllipse(in: CGRect(x: cx - 3.5, y: cy - 3.5, width: 7, height: 7))
                cg.move(to: CGPoint(x: cx - 5.5, y: cy))
                cg.addLine(to: CGPoint(x: cx - 2, y: cy))
                cg.move(to: CGPoint(x: cx + 2, y: cy))
                cg.addLine(to: CGPoint(x: cx + 5.5, y: cy))
                cg.move(to: CGPoint(x: cx, y: cy - 5.5))
                cg.addLine(to: CGPoint(x: cx, y: cy - 2))
                cg.move(to: CGPoint(x: cx, y: cy + 2))
                cg.addLine(to: CGPoint(x: cx, y: cy + 5.5))
                cg.strokePath()
            }

            cg.setStrokeColor(borderColor.cgColor)
            cg.setLineWidth(1)
            cg.move(to: CGPoint(x: cornerRect.minX, y: cornerRect.maxY - 0.5))
            cg.addLine(to: CGPoint(x: cornerRect.maxX - 0.5, y: cornerRect.maxY - 0.5))
            cg.addLine(to: CGPoint(x: cornerRect.maxX - 0.5, y: cornerRect.minY))
            cg.strokePath()
            context.restoreGraphicsState()
        }
    }

    private func updateRulerPointer(_ location: CGPoint?) {
        guard options.showCoordinates else {
            pointerViewLocation = nil
            return
        }
        guard pointerViewLocation != location else { return }
        pointerViewLocation = location
        setNeedsDisplay(CanvasCoordinates.horizontalRulerRect(in: bounds))
        setNeedsDisplay(CanvasCoordinates.verticalRulerRect(in: bounds))
    }

    private func drawPointerFeedback(theme: Theme) {
        switch pointerGesture {
        case .marquee(_, _, _, let rect):
            guard !rect.isEmpty else { return }
            let viewRect = CGRect(origin: transform.viewPoint(rect.origin),
                                  size: CGSize(width: rect.width * transform.zoom, height: rect.height * transform.zoom))
            let mask = NSBezierPath(rect: bounds)
            mask.appendRect(viewRect)
            mask.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(0.10).setFill()
            mask.fill()

            if let context = NSGraphicsContext.current {
                context.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.14)
                shadow.shadowOffset = .zero
                shadow.shadowBlurRadius = 2
                shadow.set()
                let border = NSBezierPath(rect: viewRect)
                border.lineWidth = 1.5
                NSColor.white.setStroke()
                border.stroke()
                context.restoreGraphicsState()
            }
        case .nodes(let drag):
            let path = NSBezierPath()
            if let x = drag.adjustment?.guideX {
                let position = transform.viewPoint(CGPoint(x: x, y: 0)).x
                path.move(to: CGPoint(x: position, y: bounds.minY))
                path.line(to: CGPoint(x: position, y: bounds.maxY))
            }
            if let y = drag.adjustment?.guideY {
                let position = transform.viewPoint(CGPoint(x: 0, y: y)).y
                path.move(to: CGPoint(x: bounds.minX, y: position))
                path.line(to: CGPoint(x: bounds.maxX, y: position))
            }
            theme.selection.withAlphaComponent(0.65).setStroke()
            path.lineWidth = 1
            path.stroke()
        default:
            break
        }
    }

    private func placementAnchor(for ghost: Node) -> Node? {
        guard ghost.type != .note, !ghost.effectiveShape.isContainer else { return nil }
        let ghostRect = ghost.rect.cgRect
        let center = CGPoint(x: ghostRect.midX, y: ghostRect.midY)
        guard let nearest = CanvasInteraction.nearestNode(to: center, in: flow.graph.nodes),
              !nearest.rect.cgRect.intersects(ghostRect) else { return nil }
        return nearest
    }

    private func drawGhost(_ type: NodeType, shape: NodeShape?) {
        let customRect: CGRect?
        if case .placeDrag(_, _, let origin, let current, true) = pointerGesture {
            customRect = CanvasInteraction.placementRect(
                from: origin, to: current, shape: shape, snapToGrid: options.snapToGrid
            )
        } else {
            customRect = nil
        }
        let node = placementNode(id: "", type: type, shape: shape, at: ghostPosition, customRect: customRect)
        if let anchor = placementAnchor(for: node) {
            let edge = Edge(id: "", from: Endpoint(node: anchor.id), to: Endpoint(node: node.id),
                            kind: options.defaultEdgeKind, arrow: options.defaultArrowStyle)
            let points = EdgeGeometry.polyline(for: edge, from: anchor, to: node, obstacles: flow.graph.nodes)
            if points.count >= 2 {
                let color = theme.selection.withAlphaComponent(0.85)
                let trimmed = EdgeGeometry.trimmed(
                    points,
                    start: options.defaultArrowStyle == .both ? 6.5 : 0,
                    end: options.defaultArrowStyle != .none ? 6.5 : 0
                )
                let line = Renderer.edgePath(for: trimmed, cornerRadius: options.defaultEdgeKind == .orthogonal ? 6 : 0)
                line.lineWidth = 1.5
                line.setLineDash([6, 4], count: 2, phase: 0)
                color.setStroke()
                line.stroke()

                if options.defaultArrowStyle != .none {
                    let endDir = EdgeGeometry.direction(from: points[points.count - 2], to: points.last!)
                    drawPreviewArrow(at: points.last!, direction: endDir, color: color)
                }
                if options.defaultArrowStyle == .both {
                    let startDir = EdgeGeometry.direction(from: points[1], to: points[0])
                    drawPreviewArrow(at: points[0], direction: startDir, color: color)
                }
            }

            let ring = Renderer.nodeOutline(for: anchor, expansion: 3)
            ring.lineWidth = 1.5
            ring.setLineDash([5, 3], count: 2, phase: 0)
            theme.selection.withAlphaComponent(0.55).setStroke()
            ring.stroke()
        }

        Renderer.drawShape(for: node, fill: (type == .note ? theme.noteFill : theme.nodeFill).withAlphaComponent(0.75),
                           stroke: theme.selection, lineWidth: 1.5, in: flow.graph.nodes)
        if let shape, [.text, .textBox, .listItem].contains(shape) {
            theme.selection.setStroke()
            let border = Renderer.nodeOutline(for: node)
            border.setLineDash([4, 3], count: 2, phase: 0)
            border.stroke()
        }
    }

    private func drawPreviewArrow(at point: CGPoint, direction: CGVector, color: NSColor) {
        let points = EdgeGeometry.arrowHead(at: point, direction: direction)
        let head = NSBezierPath()
        guard let first = points.first else { return }
        head.move(to: first)
        for vertex in points.dropFirst() { head.line(to: vertex) }
        head.close()
        color.setFill()
        head.fill()
    }

    private func drawConnectPreview(source: String, candidates: [String], index: Int) {
        guard let from = flow.graph.node(source), candidates.indices.contains(index),
              let to = flow.graph.node(candidates[index]) else { return }
        let edge = connection(id: "", from: source, to: to.id)
        Renderer.drawEdgePreview(edge, from: from, to: to, obstacles: flow.graph.nodes, color: theme.selection, background: theme.canvas)

        let ring = Renderer.nodeOutline(for: to, expansion: 3)
        ring.lineWidth = 2
        theme.selection.setStroke()
        ring.stroke()
    }

    // MARK: 命中

    private func documentPoint(_ event: NSEvent) -> CGPoint {
        transform.documentPoint(convert(event.locationInWindow, from: nil))
    }

    private func node(at point: CGPoint) -> Node? {
        flow.graph.nodes.last { Renderer.contains(point, in: $0, tolerance: 4 / transform.zoom) }
    }

    private func edgePolyline(for edge: Edge, in graph: Graph) -> [CGPoint] {
        if let cached = renderCache.routes(for: graph)[edge.id] { return cached }
        guard let from = graph.node(edge.from.node), let to = graph.node(edge.to.node) else { return [] }
        return EdgeGeometry.polyline(for: edge, from: from, to: to, obstacles: graph.nodes)
    }

    private func edge(at point: CGPoint) -> Edge? {
        guard !flow.graph.edges.isEmpty else { return nil }
        let routes = renderCache.routes(for: flow.graph)
        var nodesByID: [String: Node]?
        var closest: Edge?
        var distance = 7 / transform.zoom
        for edge in flow.graph.edges.reversed() {
            let points: [CGPoint]
            if let cached = routes[edge.id] {
                points = cached
            } else {
                let nodes = nodesByID ?? flow.graph.nodesByID
                nodesByID = nodes
                guard let from = nodes[edge.from.node], let to = nodes[edge.to.node] else { continue }
                points = EdgeGeometry.polyline(for: edge, from: from, to: to, obstacles: flow.graph.nodes)
            }
            if let label = edge.label, !label.isEmpty {
                let labelPoint = EdgeGeometry.labelPosition(for: edge, at: EdgeGeometry.midpoint(of: points))
                let size = Renderer.edgeLabelSize(for: label)
                let labelRect = CGRect(
                    x: labelPoint.x - size.width / 2 - 6,
                    y: labelPoint.y - size.height / 2 - 4,
                    width: size.width + 12,
                    height: size.height + 8
                )
                if labelRect.contains(point) { return edge }
            }
            guard EdgeGeometry.hitBounds(for: edge, points: points)
                .insetBy(dx: -distance, dy: -distance).contains(point) else { continue }
            let candidate = EdgeGeometry.distance(from: point, to: points)
            if candidate < distance {
                closest = edge
                distance = candidate
            }
        }
        return closest
    }

    private func hoverOutline(for id: String) -> NSBezierPath? {
        let preview = documentForDrawing
        if let node = preview.graph.node(id) {
            return Renderer.nodeOutline(for: node, expansion: 2 / transform.zoom, in: flow.graph.nodes)
        }
        guard let edge = preview.graph.edges.first(where: { $0.id == id }),
              preview.graph.node(edge.from.node) != nil, preview.graph.node(edge.to.node) != nil,
              !selection.contains(id) else { return nil }
        let points = edgePolyline(for: edge, in: preview.graph)
        guard let start = points.first else { return nil }
        let path = NSBezierPath()
        path.move(to: start)
        for point in points.dropFirst() { path.line(to: point) }
        return path
    }

    private var activeHandleNode: Node? {
        guard case .idle = mode, editor == nil else { return nil }
        if selection.count == 1, let id = selection.first, let node = flow.graph.node(id) {
            return node
        }
        if let hoveredID, let node = flow.graph.node(hoveredID) {
            return node
        }
        return nil
    }

    private func drawDirectHandles(theme: Theme) {
        guard case .idle = mode, editor == nil, pointerGesture == nil else { return }
        let zoom = transform.zoom
        let lineWidth = 1.25 / zoom

        // Selected edge endpoint & segment drag handles
        if selection.count == 1, let id = selection.first,
           let edge = flow.graph.edges.first(where: { $0.id == id }),
           flow.graph.node(edge.from.node) != nil, flow.graph.node(edge.to.node) != nil {
            let points = edgePolyline(for: edge, in: flow.graph)
            let segments = EdgeGeometry.draggableSegments(for: edge, points: points)
            let labelObstacles = Renderer.edgeDecorationRects(for: edge, points: points)
            let pillLength = 14.0 / zoom
            let pillThickness = 5.0 / zoom
            let clearance = 8.0 / zoom
            let endpointClearance = 8.0 / zoom
            for segment in segments {
                guard let anchor = EdgeGeometry.segmentHandleAnchor(
                    for: segment,
                    pillLength: pillLength,
                    pillThickness: pillThickness,
                    avoiding: labelObstacles,
                    clearance: clearance,
                    endpointClearance: endpointClearance
                ) else { continue }
                let pillW: CGFloat = segment.orientation == .horizontal ? pillLength : pillThickness
                let pillH: CGFloat = segment.orientation == .horizontal ? pillThickness : pillLength
                let corner = min(pillW, pillH) / 2
                let rect = CGRect(x: anchor.x - pillW / 2, y: anchor.y - pillH / 2, width: pillW, height: pillH)
                let pill = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner)
                theme.canvas.setFill()
                pill.fill()
                theme.selection.setStroke()
                pill.lineWidth = lineWidth
                pill.stroke()
            }
            if let start = points.first, let end = points.last {
                let radius = 4.0 / zoom
                for point in [start, end] {
                    let dot = NSBezierPath(ovalIn: CGRect(x: point.x - radius, y: point.y - radius,
                                                          width: radius * 2, height: radius * 2))
                    theme.canvas.setFill()
                    dot.fill()
                    theme.selection.setStroke()
                    dot.lineWidth = lineWidth
                    dot.stroke()
                }
            }
            return
        }

        // Four-side port handles for hovered or single-selected node (corner resize dots are hidden)
        if let node = activeHandleNode {
            for port in CanvasInteraction.cardinalPorts {
                let frame = CanvasInteraction.portHandleFrame(for: port, of: node, zoom: zoom)
                let dot = NSBezierPath(ovalIn: frame)
                theme.canvas.setFill()
                dot.fill()
                theme.selection.withAlphaComponent(0.8).setStroke()
                dot.lineWidth = lineWidth
                dot.stroke()
            }
        }
    }

    private func drawActiveGesturePreview(theme: Theme) {
        switch pointerGesture {
        case .connectDrag(let sourceID, let sourcePort, let currentPoint, let snappedTargetID, let snappedPort):
            guard let source = flow.graph.node(sourceID) else { return }
            let color = theme.selection
            if let targetID = snappedTargetID, let target = flow.graph.node(targetID) {
                let edge = Edge(
                    id: "", from: Endpoint(node: sourceID, port: sourcePort),
                    to: Endpoint(node: targetID, port: snappedPort ?? .auto),
                    kind: options.defaultEdgeKind, arrow: options.defaultArrowStyle
                )
                let points = EdgeGeometry.polyline(for: edge, from: source, to: target, obstacles: flow.graph.nodes)
                drawDashedConnector(points: points, color: color)
                let ring = Renderer.nodeOutline(for: target, expansion: 3 / transform.zoom)
                ring.lineWidth = 1.5 / transform.zoom
                ring.setLineDash([5 / transform.zoom, 3 / transform.zoom], count: 2, phase: 0)
                color.withAlphaComponent(0.7).setStroke()
                ring.stroke()
            } else {
                let start = EdgeGeometry.anchor(node: source, port: sourcePort, toward: source)
                drawDashedConnector(points: [start, currentPoint], color: color)
            }
        case .reconnectEdge(let edgeID, let isStart, let currentPoint, let snappedTargetID, _):
            guard let edge = flow.graph.edges.first(where: { $0.id == edgeID }) else { return }
            let color = theme.selection
            if let targetID = snappedTargetID, let target = flow.graph.node(targetID) {
                let ring = Renderer.nodeOutline(for: target, expansion: 3 / transform.zoom)
                ring.lineWidth = 1.5 / transform.zoom
                ring.setLineDash([5 / transform.zoom, 3 / transform.zoom], count: 2, phase: 0)
                color.withAlphaComponent(0.7).setStroke()
                ring.stroke()
            } else {
                let anchorNodeID = isStart ? edge.to.node : edge.from.node
                if let fixedNode = flow.graph.node(anchorNodeID) {
                    let points = EdgeGeometry.reconnectionPreview(
                        for: edge, movingStart: isStart, to: currentPoint, fixedNode: fixedNode
                    )
                    drawDashedConnector(points: points, color: color, arrow: edge.effectiveArrow, kind: .straight)
                }
            }
        default:
            break
        }
    }

    private func drawDashedConnector(
        points: [CGPoint], color: NSColor, arrow: ArrowStyle? = nil, kind: EdgeKind? = nil
    ) {
        guard points.count >= 2 else { return }
        let arrowStyle = arrow ?? options.defaultArrowStyle
        let edgeKind = kind ?? options.defaultEdgeKind
        let trimmed = EdgeGeometry.trimmed(
            points,
            start: arrowStyle == .both ? 6.5 : 0,
            end: arrowStyle != .none ? 6.5 : 0
        )
        let line = Renderer.edgePath(for: trimmed, cornerRadius: edgeKind == .orthogonal ? 6 : 0)
        line.lineWidth = 1.5
        line.setLineDash([6, 4], count: 2, phase: 0)
        color.setStroke()
        line.stroke()
        if arrowStyle != .none {
            let endDir = EdgeGeometry.direction(from: points[points.count - 2], to: points.last!)
            drawPreviewArrow(at: points.last!, direction: endDir, color: color)
        }
        if arrowStyle == .both {
            let startDir = EdgeGeometry.direction(from: points[1], to: points[0])
            drawPreviewArrow(at: points[0], direction: startDir, color: color)
        }
    }

    private func drawHover(theme: Theme) {
        guard editor == nil, pointerGesture == nil, let hoveredID, let path = hoverOutline(for: hoveredID) else { return }
        let choosingSource: Bool
        switch mode {
        case .idle: choosingSource = false
        case .chooseConnectionSource: choosingSource = true
        default: return
        }
        if choosingSource {
            path.setLineDash([4 / transform.zoom, 3 / transform.zoom], count: 2, phase: 0)
        }
        theme.selection.withAlphaComponent(choosingSource ? 0.85 : 0.52).setStroke()
        path.lineWidth = 1 / transform.zoom
        path.stroke()
    }

    private func groupBorder(at point: CGPoint) -> Group? {
        let tolerance = 6 / transform.zoom
        let groupBounds = GraphGrouping.bounds(in: flow.graph)
        return flow.graph.groups.last { group in
            guard let bounds = groupBounds[group.id] else { return false }
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
                && !bounds.insetBy(dx: tolerance, dy: tolerance).contains(point)
        }
    }

    private func groupTitle(at point: CGPoint) -> Group? {
        let pad = 4 / transform.zoom
        let groupBounds = GraphGrouping.bounds(in: flow.graph)
        return flow.graph.groups.last { group in
            guard let bounds = groupBounds[group.id] else { return false }
            let titleRect = GraphGrouping.titleRect(in: bounds)
            guard titleRect.width > 0 else { return false }
            return titleRect.insetBy(dx: -pad, dy: -pad).contains(point)
        }
    }

    private func selectedGroupInterior(at point: CGPoint) -> Group? {
        let groupBounds = GraphGrouping.bounds(in: flow.graph)
        return flow.graph.groups.last { group in
            guard selection.contains(group.id), let bounds = groupBounds[group.id] else { return false }
            return bounds.contains(point)
        }
    }

    private func selectedGroupResizeHandle(
        at point: CGPoint
    ) -> (group: Group, bounds: CGRect, handle: CanvasInteraction.ResizeHandle)? {
        guard case .idle = mode, editor == nil else { return nil }
        let groupBounds = GraphGrouping.bounds(in: flow.graph)
        let titleHitID = groupTitle(at: point)?.id
        for group in flow.graph.groups.reversed() where selection.contains(group.id) {
            guard titleHitID != group.id, let bounds = groupBounds[group.id] else { continue }
            if let handle = CanvasInteraction.resizeHandle(at: point, for: bounds, zoom: transform.zoom) {
                return (group, bounds, handle)
            }
        }
        return nil
    }

    private func startSelectionDrag(from point: CGPoint) {
        let included = GraphOperations.includingGroupContents(selection, in: flow.graph)
        let draggedNodes = flow.graph.nodes.filter { included.contains($0.id) }
        let positions = Dictionary(draggedNodes.map { ($0.id, $0.pos) }, uniquingKeysWith: { first, _ in first })
        var groupBounds: [String: Rect2] = [:]
        let resolvedGroups = GraphGrouping.bounds(in: flow.graph)
        var dragBounds = draggedNodes.reduce(CGRect.null) { $0.union($1.rect.cgRect) }
        for group in flow.graph.groups where included.contains(group.id) {
            if let fixed = group.bounds {
                groupBounds[group.id] = fixed
            }
            if let rect = resolvedGroups[group.id] {
                dragBounds = dragBounds.union(rect)
            }
        }
        guard !positions.isEmpty || !groupBounds.isEmpty, !dragBounds.isNull else { return }
        let stationary = flow.graph.nodes.filter { !included.contains($0.id) }.map { $0.rect.cgRect }
        pointerGesture = .nodes(NodeDrag(
            origin: point, positions: positions, groupBounds: groupBounds,
            bounds: dragBounds, stationary: stationary
        ))
    }

    private func selectItem(_ id: String, additive: Bool) {
        if !additive {
            selection = [id]
        } else if selection.contains(id) {
            selection.remove(id)
        } else {
            selection.insert(id)
        }
        onSelectionChange?(selection)
    }

    // MARK: 拖放工具到画板

    private func toolPlacementSpec(for tool: CanvasTool) -> (type: NodeType, shape: NodeShape?)? {
        switch tool {
        case .node(let type):
            return (type, nil)
        case .shape(let shape):
            return (shape.placementType, shape)
        case .connect:
            return nil
        }
    }

    func updateExternalToolDrag(_ tool: CanvasTool, windowPoint: CGPoint) {
        guard let spec = toolPlacementSpec(for: tool) else { return }
        let localPoint = convert(windowPoint, from: nil)
        guard bounds.contains(localPoint) else {
            if draggedTool != nil {
                draggedTool = nil
                updateRulerPointer(nil)
                needsDisplay = true
            }
            return
        }
        if draggedTool == nil {
            commitEditing(refocus: false)
        }
        draggedTool = spec
        ghostPosition = transform.documentPoint(localPoint)
        updateRulerPointer(localPoint)
        needsDisplay = true
    }

    func finishExternalToolDrag(_ tool: CanvasTool, windowPoint: CGPoint) {
        let spec = draggedTool ?? toolPlacementSpec(for: tool)
        draggedTool = nil
        let localPoint = convert(windowPoint, from: nil)
        guard let spec, bounds.contains(localPoint) else {
            updateRulerPointer(nil)
            needsDisplay = true
            return
        }
        ghostPosition = transform.documentPoint(localPoint)
        focusCanvas()
        mode = .place(spec.type, spec.shape)
        commitPlacement()
    }

    func cancelExternalToolDrag() {
        guard draggedTool != nil else { return }
        draggedTool = nil
        updateRulerPointer(nil)
        needsDisplay = true
    }

    // MARK: 鼠标

    override func mouseDown(with event: NSEvent) {
        stopRevealing()
        let priorHoveredID = hoveredID
        hoveredID = nil
        commitEditing()
        focusCanvas()

        if spacePressed {
            pointerGesture = .pan(start: convert(event.locationInWindow, from: nil), viewport: viewState)
            return
        }

        if options.showCoordinates {
            let viewPoint = convert(event.locationInWindow, from: nil)
            if CanvasCoordinates.cornerRect(in: bounds).contains(viewPoint) {
                returnToOrigin(animated: true)
                return
            }
            if CanvasCoordinates.horizontalRulerRect(in: bounds).contains(viewPoint)
                || CanvasCoordinates.verticalRulerRect(in: bounds).contains(viewPoint) {
                return
            }
        }

        let point = documentPoint(event)
        if dispatchToolClick(at: point) { return }

        if event.clickCount == 1, startDirectHandleGesture(at: point, priorHoveredID: priorHoveredID) {
            return
        }

        let additive = event.modifierFlags.contains(.shift)
        guard let hit = node(at: point) else {
            if let edge = edge(at: point) {
                selectItem(edge.id, additive: additive && event.clickCount == 1)
                if event.clickCount >= 2 {
                    beginEditing(edge: edge)
                } else if !additive,
                          let from = flow.graph.node(edge.from.node),
                          let to = flow.graph.node(edge.to.node) {
                    let points = edgePolyline(for: edge, in: flow.graph)
                    if let segment = EdgeGeometry.segmentHit(
                        at: point, for: edge, points: points,
                        tolerance: 7 / transform.zoom, endpointExclusion: 8 / transform.zoom
                    ) {
                        let ports = EdgeGeometry.resolvedPorts(for: edge, from: from, to: to)
                        pointerGesture = .dragEdgeSegment(
                            edgeID: edge.id,
                            segmentIndex: segment.segmentIndex,
                            initialPoints: points,
                            fromPort: ports.from,
                            toPort: ports.to,
                            origin: point,
                            currentWaypoints: edge.waypoints,
                            dragged: false
                        )
                    }
                }
                return
            }
            if let group = groupTitle(at: point) ?? groupBorder(at: point) ?? selectedGroupInterior(at: point) {
                if event.clickCount >= 2,
                   groupTitle(at: point)?.id == group.id || groupBorder(at: point)?.id == group.id {
                    selection = [group.id]
                    onSelectionChange?(selection)
                    beginEditing(group: group)
                    return
                }
                if additive {
                    if selection.contains(group.id) {
                        selection.remove(group.id)
                    } else {
                        selection.insert(group.id)
                    }
                } else if !selection.contains(group.id) {
                    selection = [group.id]
                }
                onSelectionChange?(selection)
                if selection.contains(group.id) {
                    startSelectionDrag(from: point)
                }
                return
            }
            pointerGesture = .marquee(start: point, original: selection, additive: additive, rect: .zero)
            if !additive { selection = [] }
            return
        }

        if event.clickCount >= 2 {
            selection = [hit.id]
            onSelectionChange?(selection)
            beginEditing(node: hit)
            return
        }

        if additive {
            if selection.contains(hit.id) {
                selection.remove(hit.id)
            } else {
                selection.insert(hit.id)
            }
        } else if !selection.contains(hit.id) {
            selection = [hit.id]
        }
        onSelectionChange?(selection)

        guard selection.contains(hit.id) else { return }
        startSelectionDrag(from: point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let toolTracking { removeTrackingArea(toolTracking) }
        let tracking = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil
        )
        addTrackingArea(tracking)
        toolTracking = tracking
    }

    private func startDirectHandleGesture(at point: CGPoint, priorHoveredID: String?) -> Bool {
        let hitRadius = 8.0 / transform.zoom

        // 1. Selected edge endpoint handles & draggable orthogonal segments
        if selection.count == 1, let id = selection.first,
           let edge = flow.graph.edges.first(where: { $0.id == id }),
           let from = flow.graph.node(edge.from.node), let to = flow.graph.node(edge.to.node) {
            let points = edgePolyline(for: edge, in: flow.graph)
            if let start = points.first, hypot(point.x - start.x, point.y - start.y) <= hitRadius {
                pointerGesture = .reconnectEdge(edgeID: edge.id, isStart: true, currentPoint: point,
                                                snappedTargetID: nil, snappedPort: nil)
                return true
            }
            if let end = points.last, hypot(point.x - end.x, point.y - end.y) <= hitRadius {
                pointerGesture = .reconnectEdge(edgeID: edge.id, isStart: false, currentPoint: point,
                                                snappedTargetID: nil, snappedPort: nil)
                return true
            }
            if let segment = EdgeGeometry.segmentHit(
                at: point, for: edge, points: points,
                tolerance: 7 / transform.zoom, endpointExclusion: hitRadius
            ) {
                let ports = EdgeGeometry.resolvedPorts(for: edge, from: from, to: to)
                pointerGesture = .dragEdgeSegment(
                    edgeID: edge.id,
                    segmentIndex: segment.segmentIndex,
                    initialPoints: points,
                    fromPort: ports.from,
                    toPort: ports.to,
                    origin: point,
                    currentWaypoints: edge.waypoints,
                    dragged: false
                )
                return true
            }
        }

        // 2. Port handles on selected or recently hovered node (always prioritized over edge resize)
        let targetNode: Node? = {
            if selection.count == 1, let id = selection.first, let n = flow.graph.node(id) { return n }
            if let priorHoveredID, let n = flow.graph.node(priorHoveredID) { return n }
            return nil
        }()
        if let node = targetNode {
            for port in CanvasInteraction.cardinalPorts {
                let frame = CanvasInteraction.portHandleFrame(for: port, of: node, zoom: transform.zoom)
                if hypot(point.x - frame.midX, point.y - frame.midY) <= hitRadius {
                    pointerGesture = .connectDrag(sourceID: node.id, sourcePort: port, currentPoint: point,
                                                  snappedTargetID: nil, snappedPort: nil)
                    needsDisplay = true
                    return true
                }
            }
        }

        // 3. Edge/corner resize on selected or hovered node
        if let node = targetNode,
           let handle = CanvasInteraction.resizeHandle(at: point, for: node, zoom: transform.zoom) {
            if selection != [node.id] {
                selection = [node.id]
                onSelectionChange?(selection)
            }
            let rect = node.rect.cgRect
            pointerGesture = .resize(nodeID: node.id, handle: handle, startRect: rect, currentRect: rect)
            return true
        }

        // 4. Border/corner resize on selected group
        if let hit = selectedGroupResizeHandle(at: point) {
            pointerGesture = .resizeGroup(
                groupID: hit.group.id, handle: hit.handle, startRect: hit.bounds, currentRect: hit.bounds
            )
            return true
        }
        return false
    }

    override func mouseMoved(with event: NSEvent) {
        updateRulerPointer(convert(event.locationInWindow, from: nil))
        let point = documentPoint(event)
        switch mode {
        case .idle:
            if let direct = node(at: point)?.id {
                hoveredID = direct
            } else if let current = hoveredID, let node = flow.graph.node(current),
                      node.rect.cgRect.insetBy(dx: -16 / transform.zoom, dy: -16 / transform.zoom).contains(point) {
                // Keep port handles visible while moving slightly outside node edge to grab them
            } else {
                hoveredID = edge(at: point)?.id
            }
            if editor == nil, pointerGesture == nil {
                if let node = activeHandleNode,
                   let handle = CanvasInteraction.resizeHandle(at: point, for: node, zoom: transform.zoom) {
                    hoveredResizeHandle = handle
                    hoveredEdgeSegmentOrientation = nil
                } else if let hit = selectedGroupResizeHandle(at: point) {
                    hoveredResizeHandle = hit.handle
                    hoveredEdgeSegmentOrientation = nil
                } else if selection.count == 1, let id = selection.first,
                          let edge = flow.graph.edges.first(where: { $0.id == id }),
                          flow.graph.node(edge.from.node) != nil, flow.graph.node(edge.to.node) != nil {
                    hoveredResizeHandle = nil
                    let points = edgePolyline(for: edge, in: flow.graph)
                    let hit = EdgeGeometry.segmentHit(
                        at: point, for: edge, points: points,
                        tolerance: 7 / transform.zoom, endpointExclusion: 8 / transform.zoom
                    )
                    hoveredEdgeSegmentOrientation = hit?.orientation
                } else {
                    hoveredResizeHandle = nil
                    hoveredEdgeSegmentOrientation = nil
                }
            } else {
                hoveredResizeHandle = nil
                hoveredEdgeSegmentOrientation = nil
            }
        case .chooseConnectionSource:
            hoveredResizeHandle = nil
            hoveredEdgeSegmentOrientation = nil
            hoveredID = node(at: point)?.id
        case .place:
            hoveredResizeHandle = nil
            hoveredEdgeSegmentOrientation = nil
            setGhost(around: point)
        case .connect(let source, let candidates, let index):
            hoveredResizeHandle = nil
            hoveredEdgeSegmentOrientation = nil
            if let target = node(at: point)?.id, let next = candidates.firstIndex(of: target), next != index {
                mode = .connect(source: source, candidates: candidates, index: next)
                needsDisplay = true
            }
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredID = nil
        hoveredResizeHandle = nil
        hoveredEdgeSegmentOrientation = nil
        updateRulerPointer(nil)
    }

    private func dispatchToolClick(at point: CGPoint) -> Bool {
        switch mode {
        case .idle:
            return false
        case .place(let type, let shape):
            setGhost(around: point)
            pointerGesture = .placeDrag(type: type, shape: shape, origin: point, current: point, dragged: false)
        case .chooseConnectionSource:
            if let node = node(at: point) {
                selectItem(node.id, additive: false)
                beginConnection(from: node.id)
            }
        case .connect(let source, _, _):
            if let target = node(at: point)?.id, source != target {
                connect(from: source, to: target)
            }
        }
        return true
    }

    override func mouseDragged(with event: NSEvent) {
        switch pointerGesture {
        case .nodes(var drag):
            let point = documentPoint(event)
            let delta = Vec2(x: point.x - drag.origin.x, y: point.y - drag.origin.y)
            guard drag.adjustment != nil || hypot(delta.x, delta.y) * viewState.zoom >= 3 else { return }
            if options.smartGuides, drag.guides == nil {
                drag.guides = CanvasInteraction.DragGuides(stationary: drag.stationary)
            }
            drag.adjustment = CanvasInteraction.adjustedDrag(
                delta, bounds: drag.bounds, guides: drag.guides,
                tolerance: 5 / transform.zoom, options: options
            )
            pointerGesture = .nodes(drag)
        case .resize(let nodeID, let handle, let startRect, _):
            let point = documentPoint(event)
            let preserveAspectRatio = event.modifierFlags.contains(.shift)
            let resized: CGRect
            if let node = flow.graph.node(nodeID) {
                resized = CanvasInteraction.resizedNodeRect(
                    for: node, from: startRect, handle: handle, to: point, preserveAspectRatio: preserveAspectRatio
                )
            } else {
                resized = CanvasInteraction.resizedRect(
                    from: startRect, handle: handle, to: point, preserveAspectRatio: preserveAspectRatio
                )
            }
            pointerGesture = .resize(nodeID: nodeID, handle: handle, startRect: startRect, currentRect: resized)
        case .resizeGroup(let groupID, let handle, let startRect, _):
            let point = documentPoint(event)
            let preserveAspectRatio = event.modifierFlags.contains(.shift)
            let resized = CanvasInteraction.resizedRect(
                from: startRect, handle: handle, to: point,
                preserveAspectRatio: preserveAspectRatio,
                minSize: CGSize(width: 80, height: 48)
            )
            pointerGesture = .resizeGroup(groupID: groupID, handle: handle, startRect: startRect, currentRect: resized)
        case .placeDrag(let type, let shape, let origin, _, let wasDragged):
            let point = documentPoint(event)
            let dragged = wasDragged || hypot(point.x - origin.x, point.y - origin.y) * viewState.zoom >= 4
            pointerGesture = .placeDrag(type: type, shape: shape, origin: origin, current: point, dragged: dragged)
        case .connectDrag(let sourceID, let sourcePort, _, _, _):
            let point = documentPoint(event)
            let snap = CanvasInteraction.snapTarget(at: point, excluding: sourceID, in: flow.graph.nodes,
                                                    radius: 16 / transform.zoom)
            pointerGesture = .connectDrag(
                sourceID: sourceID, sourcePort: sourcePort, currentPoint: point,
                snappedTargetID: snap?.node.id, snappedPort: snap?.port
            )
        case .reconnectEdge(let edgeID, let isStart, _, _, _):
            let point = documentPoint(event)
            let fixedID = flow.graph.edges.first { $0.id == edgeID }.map { isStart ? $0.to.node : $0.from.node } ?? ""
            let snap = CanvasInteraction.snapTarget(at: point, excluding: fixedID, in: flow.graph.nodes,
                                                    radius: 16 / transform.zoom)
            pointerGesture = .reconnectEdge(
                edgeID: edgeID, isStart: isStart, currentPoint: point,
                snappedTargetID: snap?.node.id, snappedPort: snap?.port
            )
        case .dragEdgeSegment(let edgeID, let segmentIndex, let initialPoints, let fromPort, let toPort, let origin, _, let wasDragged):
            let point = documentPoint(event)
            let dragged = wasDragged || hypot(point.x - origin.x, point.y - origin.y) * viewState.zoom >= 3
            guard dragged else { return }
            let snapStep: CGFloat = options.snapToGrid ? CGFloat(CanvasInteraction.gridStep) : 0.5
            let waypoints = EdgeGeometry.waypointsByDraggingSegment(
                segmentIndex, in: initialPoints, fromPort: fromPort, toPort: toPort, to: point, snapStep: snapStep
            )
            pointerGesture = .dragEdgeSegment(
                edgeID: edgeID,
                segmentIndex: segmentIndex,
                initialPoints: initialPoints,
                fromPort: fromPort,
                toPort: toPort,
                origin: origin,
                currentWaypoints: waypoints.isEmpty ? nil : waypoints,
                dragged: true
            )
        case .marquee(let start, let original, let additive, _):
            let rect = CanvasInteraction.marquee(from: start, to: documentPoint(event))
            let routes = renderCache.routes(for: flow.graph)
            let enclosed = CanvasInteraction.objectIDs(in: rect, graph: flow.graph, routes: routes)
            selection = additive ? original.union(enclosed) : enclosed
            pointerGesture = .marquee(start: start, original: original, additive: additive, rect: rect)
        case .pan(let start, let viewport):
            let point = convert(event.locationInWindow, from: nil)
            viewState.pan = viewport.pan + Vec2(x: point.x - start.x, y: point.y - start.y)
            onViewStateChange?(viewState)
        case nil:
            return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let completed = pointerGesture
        pointerGesture = nil
        switch completed {
        case .nodes(let drag):
            if let adjustment = drag.adjustment {
                let updatedPositions = drag.positions.mapValues { ($0 + adjustment.delta).quantized() }
                let updatedGroupBounds = drag.groupBounds.mapValues { rect -> Rect2 in
                    let shifted = (Vec2(x: rect.x, y: rect.y) + adjustment.delta).quantized()
                    return Rect2(x: shifted.x, y: shifted.y, w: rect.w, h: rect.h)
                }
                if updatedPositions != drag.positions || updatedGroupBounds != drag.groupBounds {
                    let graph = GraphOperations.movingManually(updatedPositions, groupBounds: updatedGroupBounds, in: flow.graph)
                    commitGraph(graph, selecting: selection, name: L("移动节点"))
                }
            }
        case .resize(let nodeID, _, let startRect, let currentRect):
            if currentRect != startRect,
               let index = flow.graph.nodes.firstIndex(where: { $0.id == nodeID }) {
                var after = flow.graph
                after.nodes[index].pos = Vec2(x: currentRect.minX, y: currentRect.minY)
                after.nodes[index].size = Size2(w: currentRect.width, h: currentRect.height)
                after.nodes[index].widthMode = .fixed
                commitGraph(after, selecting: [nodeID], name: L("调整大小"))
            }
        case .resizeGroup(let groupID, _, let startRect, let currentRect):
            if currentRect != startRect,
               let index = flow.graph.groups.firstIndex(where: { $0.id == groupID }) {
                var after = flow.graph
                after.groups[index].bounds = Rect2(
                    x: currentRect.minX, y: currentRect.minY,
                    w: currentRect.width, h: currentRect.height
                ).quantized()
                if let effective = GraphGrouping.bounds(of: after.groups[index], in: after) {
                    after.groups[index].bounds = Rect2(
                        x: effective.minX, y: effective.minY,
                        w: effective.width, h: effective.height
                    ).quantized()
                }
                commitGraph(after, selecting: [groupID], name: L("调整大小"))
            }
        case .placeDrag(_, let shape, let origin, let current, let dragged):
            if dragged {
                let rect = CanvasInteraction.placementRect(
                    from: origin, to: current, shape: shape, snapToGrid: options.snapToGrid
                )
                commitPlacement(customRect: rect)
            } else {
                setGhost(around: origin)
                commitPlacement()
            }
        case .connectDrag(let sourceID, let sourcePort, let currentPoint, let snappedTargetID, let snappedPort):
            if let targetID = snappedTargetID, targetID != sourceID, flow.graph.node(targetID) != nil {
                var edge = connection(id: GraphEditing.nextEdgeID(in: flow), from: sourceID, to: targetID)
                edge.from.port = sourcePort
                if let snappedPort { edge.to.port = snappedPort }
                let after = GraphEditing.addingEdge(edge, in: flow.graph)
                commitGraph(after, selecting: [targetID], name: L("新建连线"))
            } else if let source = flow.graph.node(sourceID) {
                let start = EdgeGeometry.anchor(node: source, port: sourcePort, toward: source)
                if hypot(currentPoint.x - start.x, currentPoint.y - start.y) >= 24 {
                    let newType: NodeType = source.type == .note ? .process : source.type
                    let newID = GraphEditing.nextNodeID(in: flow)
                    let size = Self.placementSize
                    let pos = Vec2(x: currentPoint.x - size.w / 2, y: currentPoint.y - size.h / 2).quantized()
                    let newNode = Node(id: newID, type: newType, text: "", pos: pos, size: size)
                    var after = flow.graph
                    after.nodes.append(newNode)
                    var edge = connection(id: GraphEditing.nextEdgeID(in: flow), from: sourceID, to: newID)
                    edge.from.port = sourcePort
                    after = GraphEditing.addingEdge(edge, in: after)
                    commitGraph(after, selecting: [newID], name: L("新建节点"))
                    beginEditing(node: newNode)
                }
            }
        case .reconnectEdge(let edgeID, let isStart, _, let snappedTargetID, let snappedPort):
            if let targetID = snappedTargetID,
               let index = flow.graph.edges.firstIndex(where: { $0.id == edgeID }) {
                let otherID = isStart ? flow.graph.edges[index].to.node : flow.graph.edges[index].from.node
                if targetID != otherID {
                    var after = flow.graph
                    let endpoint = Endpoint(node: targetID, port: snappedPort)
                    if isStart {
                        after.edges[index].from = endpoint
                    } else {
                        after.edges[index].to = endpoint
                    }
                    after.edges[index].waypoints = nil
                    if after != flow.graph {
                        commitGraph(after, selecting: [edgeID], name: L("重连连线"))
                    }
                }
            }
        case .dragEdgeSegment(let edgeID, _, _, _, _, _, let currentWaypoints, true):
            if let index = flow.graph.edges.firstIndex(where: { $0.id == edgeID }) {
                var after = flow.graph
                after.edges[index].waypoints = currentWaypoints
                if after != flow.graph {
                    commitGraph(after, selecting: [edgeID], name: L("调整连线路径"))
                }
            }
        case .marquee:
            onSelectionChange?(selection)
        default:
            break
        }
        needsDisplay = true
    }

    private func cancelPointerGesture() {
        switch pointerGesture {
        case .marquee(_, let original, _, _):
            selection = original
        case .pan(_, let viewport):
            viewState = viewport
            onViewStateChange?(viewport)
        default:
            break
        }
        pointerGesture = nil
        needsDisplay = true
    }

    // MARK: 键盘

    override func keyDown(with event: NSEvent) {
        if editor != nil {
            super.keyDown(with: event)
            return
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 53, pointerGesture != nil {
            cancelPointerGesture()
            return
        }
        if modifiers.isEmpty, event.keyCode == 49 {
            spacePressed = true
            return
        }
        if modifiers == .shift, event.keyCode == 18 || event.keyCode == 19 {
            if event.keyCode == 18 {
                fitToContent()
            } else {
                zoom(to: 1, around: CGPoint(x: bounds.midX, y: bounds.midY))
            }
            return
        }
        if event.keyCode == 48, modifiers == .shift, case .idle = mode {
            tabAdvance(sibling: true)
            return
        }
        if modifiers.isDisjoint(with: [.command, .control, .option]), handleModeKey(event) { return }
        if (modifiers.isEmpty || modifiers == .shift), case .idle = mode,
           let delta = nudgeDelta(for: event.keyCode, shifted: modifiers == .shift) {
            if let edit = GraphEditing.nudgeEdit(selection: selection, by: delta, in: flow.graph, name: L("移动节点")) {
                commitGraph(edit.after, selecting: selection, name: edit.name)
            }
            return
        }

        // 带 ⌘/⌃/⌥ 的组合键一律放行给菜单与系统
        let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        guard plain,
              let characters = event.charactersIgnoringModifiers?.lowercased(),
              !characters.isEmpty else {
            super.keyDown(with: event)
            return
        }

        if characters == "v", mode.tool != nil {
            cancelMode()
            return
        }

        // 部分键盘布局的 Delete 是 \u{8}
        let key = characters == "\u{8}" ? "\u{7f}" : characters
        guard let spec = CommandRegistry.command(forSingleKey: key) else {
            super.keyDown(with: event)
            return
        }
        guard spec.isEnabled(commandContext) else {
            NSSound.beep()
            return
        }
        if let effect = spec.effect(commandContext) {
            perform(effect)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            spacePressed = false
        } else {
            super.keyUp(with: event)
        }
    }

    private var commandContext: CommandContext {
        CommandContext(
            selectionCount: selection.count,
            selectedNodeCount: flow.graph.nodes.lazy.filter { self.selection.contains($0.id) }.count,
            selectedGroupCount: flow.graph.groups.lazy.filter { self.selection.contains($0.id) }.count,
            nodeCount: flow.graph.nodes.count,
            edgeCount: flow.graph.edges.count
        )
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if case .place = mode, modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "z" {
            cancelMode()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func selectAll(_ sender: Any?) {
        perform(.selectAll)
    }

    func chooseTool(_ tool: CanvasTool) {
        if mode.tool == tool {
            cancelMode()
        } else {
            perform(.canvas(tool.intent))
        }
    }

    func perform(_ effect: CommandEffect) {
        switch effect {
        case .canvas(.fit):
            fitToContent()
        case .canvas(.returnToOrigin):
            returnToOrigin(animated: true)
        case .canvas(.zoomActual):
            zoom(to: 1, around: CGPoint(x: bounds.midX, y: bounds.midY))
        case .canvas(.zoomBy(let factor)):
            zoom(to: viewState.zoom * factor, around: CGPoint(x: bounds.midX, y: bounds.midY))
        case .canvas(.editSelection):
            editSelection()
        case .canvas(.deleteSelection):
            deleteSelection()
        case .canvas(.place(let type)):
            beginPlacement(type: type)
        case .canvas(.placeShape(let shape)):
            beginPlacement(type: shape.placementType, shape: shape)
        case .canvas(.connect):
            beginConnect()
        case .canvas(.advance):
            tabAdvance()
        case .canvas(.layout):
            applyLayout()
        case .canvas(.align(let axis)):
            applyAlignment(axis)
        case .canvas(.distribute(let axis)):
            applyDistribution(axis)
        case .canvas(.group(let kind)):
            groupSelection(as: kind)
        case .canvas(.ungroup):
            ungroupSelection()
        case .canvas(.duplicate):
            duplicateSelection()
        case .canvas(.clearSelection), .clearSelection:
            selection = []
            onSelectionChange?([])
        case .selectAll:
            selection = Set(flow.graph.nodes.map(\.id))
            onSelectionChange?(selection)
        case .cycleTheme, .toggleGrid, .toggleCoordinates, .present, .showCheatsheet:
            break
        }
    }

    /// 返回 true 表示事件已被模态消费。
    private func handleModeKey(_ event: NSEvent) -> Bool {
        switch mode {
        case .idle:
            return false

        case .place:
            switch event.keyCode {
            case 123: moveGhost(dx: -8, dy: 0); return true
            case 124: moveGhost(dx: 8, dy: 0); return true
            case 125: moveGhost(dx: 0, dy: 8); return true
            case 126: moveGhost(dx: 0, dy: -8); return true
            case 36, 76: commitPlacement(); return true
            case 53: cancelMode(); return true
            default: return false
            }
        case .chooseConnectionSource:
            switch event.keyCode {
            case 123, 124, 125, 126, 48:
                advanceSelection()
                return true
            case 36, 76:
                if let source = selection.first { beginConnection(from: source) }
                return true
            case 53: cancelMode(); return true
            default: return false
            }
        case .connect(let source, let candidates, let index):
            switch event.keyCode {
            case 123, 126:
                if index > 0 { mode = .connect(source: source, candidates: candidates, index: index - 1) }
                needsDisplay = true
                return true
            case 124, 125:
                if index + 1 < candidates.count { mode = .connect(source: source, candidates: candidates, index: index + 1) }
                needsDisplay = true
                return true
            case 36, 76: commitConnect(); return true
            case 53: cancelMode(); return true
            default: return false
            }
        }
    }

    private func moveGhost(dx: CGFloat, dy: CGFloat) {
        redrawGhost(at: CGPoint(x: ghostPosition.x + dx, y: ghostPosition.y + dy))
    }

    private func nudgeDelta(for keyCode: UInt16, shifted: Bool) -> Vec2? {
        let step: Double = shifted ? 10 : 1
        switch keyCode {
        case 123: return Vec2(x: -step, y: 0)
        case 124: return Vec2(x: step, y: 0)
        case 125: return Vec2(x: 0, y: step)
        case 126: return Vec2(x: 0, y: -step)
        default: return nil
        }
    }

    // MARK: 放置

    private func beginPlacement(type: NodeType, shape: NodeShape? = nil) {
        commitEditing()
        var initialViewPoint = CGPoint(x: bounds.midX, y: bounds.midY)
        if let window {
            let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if bounds.contains(pointer) {
                initialViewPoint = pointer
            }
        }
        let target = transform.documentPoint(initialViewPoint)
        mode = .place(type, shape)
        setGhost(around: target)
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func setGhost(around point: CGPoint) {
        guard case .place(_, let shape) = mode else { return }
        let size = shape?.placementSize ?? Self.placementSize
        let step = options.snapToGrid ? CanvasInteraction.gridStep : 0.5
        let origin = Vec2(x: point.x - size.w / 2, y: point.y - size.h / 2).quantized(step)
        redrawGhost(at: origin.cgPoint)
    }

    private func placementNode(
        id: String, type: NodeType, shape: NodeShape?, at point: CGPoint, customRect: CGRect? = nil
    ) -> Node {
        let size = customRect.map { Size2(w: $0.width, h: $0.height) } ?? shape?.placementSize ?? Self.placementSize
        let pos = customRect.map { Vec2(x: $0.minX, y: $0.minY) } ?? Vec2(x: point.x, y: point.y).quantized()
        let text: String
        switch shape {
        case .text: text = L("library.shape.text")
        case .textBox: text = L("library.textBox.sample")
        case .listItem: text = L("library.shape.listItem")
        case .list: text = L("library.list.sample")
        default: text = ""
        }
        return Node(id: id, type: type, shape: shape, text: text,
                    pos: pos, size: size, widthMode: customRect != nil ? .fixed : nil)
    }

    private func redrawGhost(at point: CGPoint) {
        guard point != ghostPosition, case .place(let type, let shape) = mode else { return }
        let oldGhost = placementNode(id: "", type: type, shape: shape, at: ghostPosition)
        let newGhost = placementNode(id: "", type: type, shape: shape, at: point)
        let oldAnchor = placementAnchor(for: oldGhost)
        let newAnchor = placementAnchor(for: newGhost)

        let size = CGSize(width: newGhost.size.w * transform.zoom, height: newGhost.size.h * transform.zoom)
        var redraw = CGRect(origin: transform.viewPoint(ghostPosition), size: size)
            .union(CGRect(origin: transform.viewPoint(point), size: size))
        for anchor in [oldAnchor, newAnchor].compactMap({ $0 }) {
            let rect = anchor.rect.cgRect
            let viewRect = CGRect(
                origin: transform.viewPoint(rect.origin),
                size: CGSize(width: rect.width * transform.zoom, height: rect.height * transform.zoom)
            )
            redraw = redraw.union(viewRect)
        }
        ghostPosition = point
        let margin = max(36, 36 * transform.zoom)
        setNeedsDisplay(redraw.insetBy(dx: -margin, dy: -margin))
    }

    private func cancelMode() {
        mode = .idle
        needsDisplay = true
        window?.makeFirstResponder(self)
    }

    private func commitPlacement(
        customRect: CGRect? = nil, autoConnect: Bool = !NSEvent.modifierFlags.contains(.option)
    ) {
        guard case .place(let type, let shape) = mode else { return }
        let id = GraphEditing.nextNodeID(in: flow)
        let node = placementNode(id: id, type: type, shape: shape, at: ghostPosition, customRect: customRect)
        let anchor = autoConnect ? placementAnchor(for: node) : nil

        let before = flow.graph
        var after = GraphEditing.addingNode(node, in: before)
        if let anchor {
            let edge = Edge(
                id: GraphEditing.nextEdgeID(in: flow),
                from: Endpoint(node: anchor.id),
                to: Endpoint(node: id),
                kind: options.defaultEdgeKind,
                arrow: options.defaultArrowStyle
            )
            after = GraphEditing.addingEdge(edge, in: after)
        }
        flow.graph = after
        selection = [id]
        onSelectionChange?(selection)
        mode = .idle
        onCommand?(GraphEdit(name: L("新建节点"), before: before, after: after))
        beginEditing(node: node)
    }

    // MARK: 连线

    private func beginConnect() {
        commitEditing()
        if selection.count == 1, let source = selection.first, flow.graph.node(source) != nil {
            beginConnection(from: source)
        } else {
            mode = .chooseConnectionSource
        }
        focusCanvas()
        needsDisplay = true
    }

    private func beginConnection(from source: String) {
        guard flow.graph.node(source) != nil else { return }
        let candidates = GraphEditing.connectionCandidates(from: source, in: flow.graph)
        mode = .connect(source: source, candidates: candidates, index: 0)
        needsDisplay = true
    }

    private func commitConnect() {
        guard case .connect(let source, let candidates, let index) = mode, candidates.indices.contains(index) else { return }
        connect(from: source, to: candidates[index])
    }

    private func connect(from source: String, to target: String) {
        guard source != target, flow.graph.node(source) != nil, flow.graph.node(target) != nil else { return }
        let edge = connection(id: GraphEditing.nextEdgeID(in: flow), from: source, to: target)
        let before = flow.graph
        let after = GraphEditing.addingEdge(edge, in: before)
        flow.graph = after
        mode = .idle
        selection = [target]
        onSelectionChange?(selection)
        onCommand?(GraphEdit(name: L("新建连线"), before: before, after: after))
        needsDisplay = true
    }

    // MARK: Tab 续写

    private func connection(id: String, from source: String, to target: String) -> Edge {
        Edge(
            id: id,
            from: Endpoint(node: source), to: Endpoint(node: target),
            kind: options.defaultEdgeKind == .orthogonal ? nil : options.defaultEdgeKind,
            arrow: options.defaultArrowStyle == .end ? nil : options.defaultArrowStyle
        )
    }

    private struct TextContinuation {
        let document: FlowDocument
        let nodeID: String
        let text: String
    }

    private func tabAdvance(sibling: Bool = false, continuing draft: TextContinuation? = nil) {
        let snapshot = draft?.document ?? flow
        guard let id = draft?.nodeID ?? (selection.count == 1 ? selection.first : nil),
              let result = GraphEditing.continuing(
                from: id, committing: draft?.text, sibling: sibling, in: snapshot,
                edgeKind: options.defaultEdgeKind == .orthogonal ? nil : options.defaultEdgeKind,
                arrow: options.defaultArrowStyle == .end ? nil : options.defaultArrowStyle
              ) else {
            advanceSelection()
            return
        }

        let name = result.createdNode ? (sibling ? L("新建同级节点") : L("续写节点")) : L("编辑文本")
        if snapshot.graph != result.graph {
            commitGraph(result.graph, selecting: [result.next.id], name: name, original: snapshot.graph)
        } else {
            selectItem(result.next.id, additive: false)
        }
        if result.createdNode || draft != nil {
            beginEditing(node: result.next)
        } else {
            reveal(result.next)
        }
    }

    func revealSelection(_ ids: Set<String>) {
        guard let id = ids.sorted().first else { return }
        if let node = flow.graph.node(id) {
            reveal(node)
        } else if let group = flow.graph.groups.first(where: { $0.id == id }),
                  let bounds = GraphGrouping.bounds(of: group, in: flow.graph) {
            revealBounds(bounds)
        } else if let edge = flow.graph.edges.first(where: { $0.id == id }),
                  flow.graph.node(edge.from.node) != nil, flow.graph.node(edge.to.node) != nil {
            let mid = EdgeGeometry.midpoint(of: edgePolyline(for: edge, in: flow.graph))
            revealBounds(CGRect(origin: mid, size: CGSize(width: 1, height: 1)))
        }
    }

    private func reveal(_ node: Node) { revealBounds(node.rect.cgRect) }

    private func revealBounds(_ rect: CGRect) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let origin = transform.viewPoint(rect.origin)
        let visible = bounds.insetBy(dx: min(bounds.width / 4, 32), dy: min(bounds.height / 4, 32))
        let width = rect.width * transform.zoom
        let height = rect.height * transform.zoom
        let x = width > visible.width ? visible.midX - width / 2 : min(max(origin.x, visible.minX), visible.maxX - width)
        let y = height > visible.height ? visible.midY - height / 2 : min(max(origin.y, visible.minY), visible.maxY - height)
        guard origin != CGPoint(x: x, y: y) else { return }
        viewState.pan = viewState.pan + Vec2(x: x - origin.x, y: y - origin.y)
        onViewStateChange?(viewState)
    }

    // MARK: 排列

    private func applyLayout() {
        commitEditing()
        let positions = LayeredLayout.positions(for: flow.graph)
        guard let command = Arranger.moveCommand(for: positions, in: flow.graph, name: L("整理布局")) else {
            NSSound.beep()
            return
        }
        command.apply(to: &flow)
        onCommand?(command)
        fitToContent()
    }

    private func applyAlignment(_ axis: AlignAxis) {
        let nodes = flow.graph.nodes.filter { selection.contains($0.id) }
        guard nodes.count >= 2 else {
            NSSound.beep()
            return
        }
        commitEditing()
        let positions = Arranger.alignedPositions(nodes, axis: axis)
        guard let command = Arranger.moveCommand(for: positions, in: flow.graph, name: axis.title) else { return }
        command.apply(to: &flow)
        onCommand?(command)
    }

    private func applyDistribution(_ axis: DistributionAxis) {
        let nodes = flow.graph.nodes.filter { selection.contains($0.id) }
        guard nodes.count >= 3 else {
            NSSound.beep()
            return
        }
        commitEditing()
        let positions = Arranger.distributedPositions(nodes, axis: axis)
        guard let command = Arranger.moveCommand(for: positions, in: flow.graph, name: axis.title) else { return }
        command.apply(to: &flow)
        onCommand?(command)
    }

    // MARK: 删除

    private func deleteSelection() {
        guard !selection.isEmpty else { return }
        let before = flow.graph
        let after = GraphOperations.deleting(selection: selection, in: before)
        guard after != before else { return }
        flow.graph = after
        selection = []
        onSelectionChange?([])
        let name = after.nodes.count == before.nodes.count && after.groups.count == before.groups.count
            ? L("删除连线") : L("删除对象")
        onCommand?(GraphEdit(name: name, before: before, after: after))
    }

    // MARK: 分组与剪贴板

    private func groupSelection(as kind: GroupKind) {
        commitEditing()
        guard let grouped = GraphGrouping.grouping(selection, as: kind, in: flow) else { return }
        let name = grouped.graph.groups.last?.title ?? L("分组")
        commitGraph(grouped.graph, selecting: [grouped.id], name: L("group.create", name))
    }

    private func ungroupSelection() {
        let removed = Set(flow.graph.groups.map(\.id)).intersection(selection)
        let contents = GraphOperations.includingGroupContents(selection, in: flow.graph).subtracting(removed)
        let graph = GraphGrouping.ungrouping(removed, in: flow.graph)
        commitGraph(graph, selecting: contents, name: L("取消分组"))
    }

    @objc func copy(_ sender: Any?) {
        if !copyGraphSelection() { NSSound.beep() }
    }

    @objc func cut(_ sender: Any?) {
        guard copyGraphSelection() else {
            NSSound.beep()
            return
        }
        let contents = GraphOperations.includingGroupContents(selection, in: flow.graph)
        commitGraph(GraphOperations.deleting(selection: contents, in: flow.graph), selecting: [], name: L("剪切"))
    }

    @objc func paste(_ sender: Any?) {
        do {
            guard let content = try GraphPasteboard.content() else { NSSound.beep(); return }
            insertGraph(content.graph, name: L(content.isMermaid ? "粘贴 Mermaid" : "粘贴"),
                        fitIfEmpty: content.isMermaid)
        } catch {
            onFeedback?(error.localizedDescription)
        }
    }

    private func insertGraph(_ graph: Graph, name: String, fitIfEmpty: Bool) {
        let wasEmpty = flow.graph.nodes.isEmpty && flow.graph.groups.isEmpty
        let canvasCenter = transform.documentPoint(CGPoint(x: bounds.midX, y: bounds.midY))
        let fragmentBounds = FlowDocument(graph: graph).contentBounds
        var origin = Vec2(x: canvasCenter.x - fragmentBounds.width / 2, y: canvasCenter.y - fragmentBounds.height / 2)
        if !graph.groups.isEmpty {
            if !selection.isEmpty {
                let nearby = FlowDocument(graph: GraphOperations.selectedGraph(selection, in: flow.graph)).contentBounds
                origin = GraphClipboard.pasteOrigin(for: graph, relativeTo: nearby, in: flow.graph)
            } else if GraphClipboard.intersectsExisting(fragmentBounds, in: flow.graph) {
                origin = GraphClipboard.pasteOrigin(for: graph, relativeTo: fragmentBounds, in: flow.graph)
            }
        } else if !selection.isEmpty {
            let nearby = FlowDocument(graph: GraphOperations.selectedGraph(selection, in: flow.graph)).contentBounds
            origin = Vec2(x: nearby.minX + 24, y: nearby.minY + 24)
        }
        let result = GraphClipboard.inserting(graph, in: flow, at: origin)
        commitGraph(result.graph, selecting: result.selection, name: name)
        if wasEmpty && fitIfEmpty {
            fitToContent()
        }
    }

    private func duplicateSelection() {
        commitEditing()
        guard let result = GraphClipboard.duplicate(selection, in: flow) else { return }
        commitGraph(result.graph, selecting: result.selection, name: L("复制所选对象"))
    }

    private func copyGraphSelection() -> Bool {
        guard !selection.isEmpty else { return false }
        let graph = GraphOperations.selectedGraph(selection, in: flow.graph)
        guard !graph.nodes.isEmpty || !graph.groups.isEmpty else { return false }
        return (try? GraphPasteboard.write(graph)) == true
    }

    private func commitGraph(_ graph: Graph, selecting ids: Set<String>, name: String, original: Graph? = nil) {
        let before = original ?? flow.graph
        guard before != graph else { return }
        let command = GraphEdit(name: name, before: before, after: graph)
        command.apply(to: &flow)
        onCommand?(command)
        selection = ids
        onSelectionChange?(ids)
    }

    // MARK: 缩放 / 平移

    override func scrollWheel(with event: NSEvent) {
        stopRevealing()
        commitEditing()
        if !event.modifierFlags.isDisjoint(with: [.command, .option]) {
            let delta = max(-10, min(10, Double(event.scrollingDeltaY)))
            let rate = event.hasPreciseScrollingDeltas ? 0.025 : 0.16
            zoom(to: viewState.zoom * exp(delta * rate), around: convert(event.locationInWindow, from: nil))
            return
        }
        viewState.pan = Vec2(
            x: viewState.pan.x + Double(event.scrollingDeltaX),
            y: viewState.pan.y + Double(event.scrollingDeltaY)
        )
        onViewStateChange?(viewState)
    }

    override func magnify(with event: NSEvent) {
        commitEditing()
        let anchor = convert(event.locationInWindow, from: nil)
        zoom(to: viewState.zoom * (1 + Double(event.magnification)), around: anchor)
    }

    private func zoom(to zoom: Double, around anchor: CGPoint) {
        stopRevealing()
        let newZoom = min(max(zoom, 0.1), 8)
        let ratio = newZoom / viewState.zoom
        let pan = viewState.pan
        let newPan = Vec2(
            x: Double(anchor.x) - (Double(anchor.x) - pan.x) * ratio,
            y: Double(anchor.y) - (Double(anchor.y) - pan.y) * ratio
        )
        viewState = ViewState(zoom: newZoom, pan: newPan)
        onViewStateChange?(viewState)
    }

    // MARK: 文本编辑

    private func beginEditing(node: Node) {
        endEditingView(refocus: false)
        reveal(node)

        let editor = NodeTextView(frame: .zero)
        editor.minSize = CGSize(width: 0, height: 0)
        editor.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = false
        editor.isHorizontallyResizable = false
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.heightTracksTextView = false
        editor.textContainer?.lineFragmentPadding = 0
        editor.drawsBackground = false
        editor.backgroundColor = .clear
        editor.textColor = theme.nodeText
        editor.insertionPointColor = theme.nodeText
        editor.isRichText = false
        editor.importsGraphics = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        editor.allowsUndo = true
        editor.string = node.text

        let labelWidth = node.effectiveShape.labelArea(in: node.rect.cgRect).width
        let insetX = min(TextMeasurer.insetX, max(0, (labelWidth - 1) / 2))
        let alignment = TextLayout.alignment(for: node, width: max(0, labelWidth - insetX * 2))
        let style = node.textStyle
        editor.automaticallyAlignsText = style.alignment == .automatic && !node.effectiveShape.alignsLabelToTop
        editor.nodeTextStyle = style
        editor.nodeTextScale = transform.zoom
        var attributes = TextMeasurer.attributes(font: style.uprightFont(scale: transform.zoom), alignment: alignment)
        attributes[.foregroundColor] = theme.nodeText
        editor.textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: editor.textStorage?.length ?? 0))
        editor.typingAttributes = attributes
        editor.applyNodeTextStyleAttributes()

        editor.onCommit = { [weak self] in self?.commitEditing() }
        editor.onAdvance = { [weak self] sibling in
            self?.continueFromEditor(sibling: sibling)
        }
        editor.onTextChange = { [weak self] text in
            self?.updateEditingSize(for: text)
        }
        editor.onResignFocus = { [weak self, weak editor] in
            // AppKit is still in makeFirstResponder until this callback returns.
            DispatchQueue.main.async { [weak self, weak editor] in
                guard let self, let editor, self.editor === editor, self.window?.firstResponder !== editor else { return }
                self.commitEditing(refocus: false)
            }
        }

        self.editor = editor
        editingNodeID = node.id
        editingEdgeID = nil
        editingPreviewSize = nil
        addSubview(editor)
        applyEditorGeometry(for: node, text: node.text, size: node.size, to: editor)
        editor.centerTextIfNeeded()
        window?.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        publishEditingNodeState(EditingNodeState(nodeID: node.id, allowsItalic: NodeTextStyle.containsEnglish(node.text)))
        needsDisplay = true
    }

    private func refreshNodeEditorStyle(for node: Node) {
        guard let editor, editingNodeID == node.id else { return }
        let style = node.textStyle
        let labelWidth = node.effectiveShape.labelArea(in: node.rect.cgRect).width
        let insetX = min(TextMeasurer.insetX, max(0, (labelWidth - 1) / 2))
        let alignment = TextLayout.alignment(for: node, width: max(0, labelWidth - insetX * 2))
        editor.automaticallyAlignsText = style.alignment == .automatic && !node.effectiveShape.alignsLabelToTop
        editor.nodeTextStyle = style
        editor.nodeTextScale = transform.zoom
        var attributes = TextMeasurer.attributes(font: style.uprightFont(scale: transform.zoom), alignment: alignment)
        attributes[.foregroundColor] = theme.nodeText
        editor.textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: editor.textStorage?.length ?? 0))
        editor.typingAttributes = attributes
        editor.applyNodeTextStyleAttributes()
        let newSize = TextMeasurer.measure(text: editor.string, for: node)
        editingPreviewSize = newSize
        applyEditorGeometry(for: node, text: editor.string, size: newSize, to: editor)
        editor.centerTextIfNeeded()
        needsDisplay = true
    }

    func liveEditingText(for nodeID: String) -> String? {
        editingNodeID == nodeID ? editor?.string : nil
    }

    private func publishEditingNodeState(_ state: EditingNodeState?) {
        guard publishedEditingNodeState != state else { return }
        publishedEditingNodeState = state
        onEditingNodeChange?(state)
    }

    private func makeLabelEditor(
        text: String, color: NSColor, background: NSColor, weight: NSFont.Weight, alignment: NSTextAlignment
    ) -> NodeTextView {
        let editor = NodeTextView(frame: .zero)
        editor.minSize = CGSize(width: 0, height: 0)
        editor.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = false
        editor.isHorizontallyResizable = false
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.heightTracksTextView = false
        editor.textContainer?.lineFragmentPadding = 0
        editor.drawsBackground = false
        editor.backgroundColor = .clear
        editor.wantsLayer = true
        editor.layer?.backgroundColor = background.cgColor
        editor.layer?.cornerRadius = max(4, 4 * transform.zoom)
        editor.layer?.borderWidth = 1
        editor.layer?.borderColor = theme.selection.withAlphaComponent(0.75).cgColor
        editor.textColor = color
        editor.insertionPointColor = color
        editor.isRichText = false
        editor.importsGraphics = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        editor.allowsUndo = true
        editor.automaticallyAlignsText = false
        editor.string = text

        let font = NSFont.systemFont(ofSize: Renderer.labelFontSize * transform.zoom, weight: weight)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = Renderer.edgeLabelLineSpacing * transform.zoom
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        editor.textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: editor.textStorage?.length ?? 0))
        editor.typingAttributes = attributes

        editor.onCommit = { [weak self] in self?.commitEditing() }
        editor.onAdvance = { [weak self] _ in self?.commitEditing() }
        editor.onTextChange = { [weak self] text in
            self?.updateEditingSize(for: text)
        }
        editor.onResignFocus = { [weak self, weak editor] in
            DispatchQueue.main.async { [weak self, weak editor] in
                guard let self, let editor, self.editor === editor, self.window?.firstResponder !== editor else { return }
                self.commitEditing(refocus: false)
            }
        }

        return editor
    }

    private func beginEditing(edge: Edge) {
        guard let from = flow.graph.node(edge.from.node), let to = flow.graph.node(edge.to.node) else { return }
        endEditingView(refocus: false)

        let points = edgePolyline(for: edge, in: flow.graph)
        let labelPoint = EdgeGeometry.labelPosition(for: edge, at: EdgeGeometry.midpoint(of: points))
        revealBounds(CGRect(x: labelPoint.x - 36, y: labelPoint.y - 16, width: 72, height: 32))

        let editor = makeLabelEditor(text: edge.label ?? "", color: theme.edgeLabel,
                                     background: theme.edgeLabelBackground, weight: .medium, alignment: .center)
        self.editor = editor
        editingNodeID = nil
        editingEdgeID = edge.id
        editingGroupID = nil
        editingPreviewSize = nil
        addSubview(editor)
        applyEdgeEditorGeometry(for: edge, text: editor.string, to: editor)
        editor.centerTextIfNeeded()
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            editor.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                editor.animator().alphaValue = 1
            }
        }
        window?.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
        needsDisplay = true
    }

    private func applyEdgeEditorGeometry(for edge: Edge, text: String, to editor: NodeTextView) {
        guard let from = flow.graph.node(edge.from.node), let to = flow.graph.node(edge.to.node) else { return }
        let points = edgePolyline(for: edge, in: flow.graph)
        let docPoint = EdgeGeometry.labelPosition(for: edge, at: EdgeGeometry.midpoint(of: points))
        let viewCenter = transform.viewPoint(docPoint)
        let zoom = transform.zoom
        let font = NSFont.systemFont(ofSize: Renderer.labelFontSize * zoom, weight: .medium)
        let measured = Renderer.edgeLabelSize(for: text, zoom: zoom)
        let padX: CGFloat = max(8, 8 * zoom)
        let padY: CGFloat = max(4, 4 * zoom)
        let minWidth: CGFloat = max(44, 44 * zoom)
        let textWidth: CGFloat = ceil(measured.width) + padX * 2
        let width: CGFloat = max(minWidth, textWidth)
        let lineHeight: CGFloat = ceil(font.ascender - font.descender)
        let height: CGFloat = max(ceil(measured.height), lineHeight) + padY * 2
        let frame = CGRect(
            x: round(viewCenter.x - width / 2),
            y: round(viewCenter.y - height / 2),
            width: width,
            height: height
        )
        updateLabelEditor(editor, frame: frame, inset: NSSize(width: padX, height: padY))
    }

    private func beginEditing(group: Group) {
        guard let bounds = GraphGrouping.bounds(of: group, in: flow.graph) else { return }
        endEditingView(refocus: false)

        let titleRect = GraphGrouping.titleRect(in: bounds)
        revealBounds(titleRect.insetBy(dx: -16, dy: -12))

        let editor = makeLabelEditor(text: group.title ?? "", color: theme.groupTitle,
                                     background: theme.canvas.withAlphaComponent(0.92), weight: .semibold, alignment: .left)
        self.editor = editor
        editingNodeID = nil
        editingEdgeID = nil
        editingGroupID = group.id
        editingPreviewSize = nil
        addSubview(editor)
        applyGroupEditorGeometry(for: group, text: editor.string, to: editor)
        editor.centerTextIfNeeded()
        window?.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
        needsDisplay = true
    }

    private func applyGroupEditorGeometry(for group: Group, text: String, to editor: NodeTextView) {
        guard let bounds = GraphGrouping.bounds(of: group, in: flow.graph) else { return }
        let titleRect = GraphGrouping.titleRect(in: bounds)
        let viewOrigin = transform.viewPoint(titleRect.origin)
        let zoom = transform.zoom
        let font = NSFont.systemFont(ofSize: Renderer.labelFontSize * zoom, weight: .semibold)
        let sample = text.isEmpty ? " " : text
        let measured = NSAttributedString(string: sample, attributes: [.font: font]).size()
        let padX: CGFloat = max(6, 6 * zoom)
        let padY: CGFloat = max(3, 3 * zoom)
        let minWidth: CGFloat = max(64, min(titleRect.width * zoom, 120 * zoom))
        let maxWidth: CGFloat = max(minWidth, titleRect.width * zoom)
        let width: CGFloat = min(maxWidth, max(minWidth, ceil(measured.width) + padX * 2 + 8))
        let lineHeight: CGFloat = ceil(font.ascender - font.descender)
        let height: CGFloat = max(ceil(measured.height), lineHeight) + padY * 2
        let frame = CGRect(
            x: round(viewOrigin.x - padX * 0.5),
            y: round(viewOrigin.y + (titleRect.height * zoom - height) / 2),
            width: width,
            height: height
        )
        updateLabelEditor(editor, frame: frame, inset: NSSize(width: padX * 0.5, height: padY))
    }

    private func updateLabelEditor(_ editor: NodeTextView, frame: CGRect, inset: NSSize) {
        if editor.frame != frame { editor.frame = frame }
        editor.verticalCenter = frame.midY
        if editor.textContainerInset != inset { editor.textContainerInset = inset }
    }

    private func updateEditingSize(for text: String) {
        guard let editor else { return }
        if let edgeID = editingEdgeID, let edge = flow.graph.edges.first(where: { $0.id == edgeID }) {
            applyEdgeEditorGeometry(for: edge, text: text, to: editor)
            needsDisplay = true
            return
        }
        if let groupID = editingGroupID, let group = flow.graph.groups.first(where: { $0.id == groupID }) {
            applyGroupEditorGeometry(for: group, text: text, to: editor)
            needsDisplay = true
            return
        }
        guard let nodeID = editingNodeID, let node = flow.graph.node(nodeID) else { return }
        publishEditingNodeState(EditingNodeState(nodeID: nodeID, allowsItalic: NodeTextStyle.containsEnglish(text)))
        let newSize = TextMeasurer.measure(text: text, for: node)
        editingPreviewSize = newSize
        applyEditorGeometry(for: node, text: text, size: newSize, to: editor)
        needsDisplay = true
    }

    private func applyEditorGeometry(for node: Node, text: String, size: Size2, to editor: NodeTextView) {
        let pos = TextMeasurer.textResizePosition(for: node, from: node.pos, oldSize: node.size, newSize: size)
        let bounds = CGRect(x: pos.x, y: pos.y, width: size.w, height: size.h)
        let rect = node.effectiveShape.labelArea(in: bounds)
        let origin = transform.viewPoint(rect.origin)
        let frame = CGRect(
            x: origin.x,
            y: origin.y,
            width: rect.width * transform.zoom,
            height: rect.height * transform.zoom
        )
        if editor.frame != frame {
            editor.frame = frame
        }
        let insetX = min(TextMeasurer.insetX, max(0, (rect.width - 1) / 2))
        let topAligned = node.effectiveShape.alignsLabelToTop
        editor.verticalCenter = topAligned ? nil : frame.midY
        var insetY = TextMeasurer.insetY
        if !topAligned {
            let measuredHeight = TextMeasurer.height(for: text, width: rect.width, style: node.textStyle)
            insetY += max(0, (rect.height - measuredHeight) / 2)
        }
        let inset = NSSize(width: insetX * transform.zoom, height: insetY * transform.zoom)
        if editor.textContainerInset != inset {
            editor.textContainerInset = inset
        }
    }

    private func continueFromEditor(sibling: Bool) {
        guard let editor, let nodeID = editingNodeID else { return }
        if editor.hasMarkedText() { editor.unmarkText() }
        let draft = TextContinuation(document: flow, nodeID: nodeID, text: editor.string)
        endEditingView(refocus: true)
        tabAdvance(sibling: sibling, continuing: draft)
    }

    private func commitEditing(refocus: Bool = true) {
        guard let editor else { return }
        if let edgeID = editingEdgeID {
            if editor.hasMarkedText() { editor.unmarkText() }
            let trimmed = editor.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let newLabel: String? = trimmed.isEmpty ? nil : trimmed
            endEditingView(refocus: refocus)
            guard let index = flow.graph.edges.firstIndex(where: { $0.id == edgeID }),
                  flow.graph.edges[index].label != newLabel else { return }
            let before = flow.graph
            var after = before
            after.edges[index].label = newLabel
            commitGraph(after, selecting: [edgeID], name: L("编辑文本"), original: before)
            return
        }
        if let groupID = editingGroupID {
            if editor.hasMarkedText() { editor.unmarkText() }
            let trimmed = editor.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let newTitle: String? = trimmed.isEmpty ? nil : trimmed
            endEditingView(refocus: refocus)
            guard let index = flow.graph.groups.firstIndex(where: { $0.id == groupID }),
                  flow.graph.groups[index].title != newTitle else { return }
            let before = flow.graph
            var after = before
            after.groups[index].title = newTitle
            commitGraph(after, selecting: [groupID], name: L("重命名容器"), original: before)
            return
        }
        guard let nodeID = editingNodeID, let node = flow.graph.node(nodeID) else {
            endEditingView(refocus: refocus)
            return
        }
        if editor.hasMarkedText() { editor.unmarkText() }
        let text = editor.string
        endEditingView(refocus: refocus)
        let clearsItalic = node.textStyle.face.isItalic && !NodeTextStyle.containsEnglish(text)
        guard text != node.text || clearsItalic else { return }
        var styledNode = node
        if clearsItalic {
            styledNode.textStyle.face = styledNode.textStyle.face.withoutItalic
        }
        let newSize = TextMeasurer.measure(text: text, for: styledNode)

        if clearsItalic {
            let before = flow.graph
            var after = before
            if let index = after.nodes.firstIndex(where: { $0.id == nodeID }) {
                let current = after.nodes[index]
                after.nodes[index].pos = TextMeasurer.textResizePosition(
                    for: current,
                    from: current.pos,
                    oldSize: current.size,
                    newSize: newSize
                )
                after.nodes[index].text = text
                after.nodes[index].size = newSize
                after.nodes[index].textStyle.face = current.textStyle.face.withoutItalic
            }
            commitGraph(after, selecting: [nodeID], name: L("编辑文本"), original: before)
            return
        }

        if let index = flow.graph.nodes.firstIndex(where: { $0.id == nodeID }) {
            let current = flow.graph.nodes[index]
            flow.graph.nodes[index].pos = TextMeasurer.textResizePosition(
                for: current,
                from: current.pos,
                oldSize: current.size,
                newSize: newSize
            )
            flow.graph.nodes[index].text = text
            flow.graph.nodes[index].size = newSize
        }
        onCommand?(
            SetNodeText(
                nodeID: nodeID,
                oldText: node.text,
                newText: text,
                oldSize: node.size,
                newSize: newSize
            )
        )
    }

    func textDraft(in document: FlowDocument) -> FlowDocument? {
        guard let editor else { return nil }
        if let edgeID = editingEdgeID,
           let index = document.graph.edges.firstIndex(where: { $0.id == edgeID }) {
            let trimmed = editor.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let newLabel: String? = trimmed.isEmpty ? nil : trimmed
            guard document.graph.edges[index].label != newLabel else { return nil }
            var draft = document
            draft.graph.edges[index].label = newLabel
            return draft
        }
        if let groupID = editingGroupID,
           let index = document.graph.groups.firstIndex(where: { $0.id == groupID }) {
            let trimmed = editor.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let newTitle: String? = trimmed.isEmpty ? nil : trimmed
            guard document.graph.groups[index].title != newTitle else { return nil }
            var draft = document
            draft.graph.groups[index].title = newTitle
            return draft
        }
        guard let id = editingNodeID, let node = document.graph.node(id) else { return nil }
        let text = editor.string
        let clearsItalic = node.textStyle.face.isItalic && !NodeTextStyle.containsEnglish(text)
        guard text != node.text || clearsItalic else { return nil }
        var styledNode = node
        if clearsItalic {
            styledNode.textStyle.face = styledNode.textStyle.face.withoutItalic
        }
        let size = TextMeasurer.measure(text: text, for: styledNode)
        var draft = document
        SetNodeText(nodeID: id, oldText: node.text, newText: text, oldSize: node.size, newSize: size)
            .apply(to: &draft)
        if clearsItalic, let index = draft.graph.indexOfNode[id] {
            draft.graph.nodes[index].textStyle.face = styledNode.textStyle.face
        }
        return draft
    }

    private func endEditingView(refocus: Bool) {
        guard let editor else { return }
        let wasEditingNode = editingNodeID != nil
        self.editor = nil
        editingNodeID = nil
        editingEdgeID = nil
        editingGroupID = nil
        editingPreviewSize = nil
        editor.removeFromSuperview()
        if wasEditingNode { publishEditingNodeState(nil) }
        if refocus { focusCanvas() }
        needsDisplay = true
    }

    /// 简化版"图序下一个"：按 (y, x) 排序取下一个（完整图序在后续遍历器里实现）。
    private func advanceSelection(from current: String? = nil) {
        let ordered = flow.graph.nodes.sorted {
            $0.pos.y == $1.pos.y ? $0.pos.x < $1.pos.x : $0.pos.y < $1.pos.y
        }
        guard !ordered.isEmpty else { return }
        let currentID = current ?? selection.first
        guard let currentID,
              let index = ordered.firstIndex(where: { $0.id == currentID }) else {
            if let first = ordered.first {
                selection = [first.id]
                onSelectionChange?(selection)
            }
            return
        }
        let next = ordered[(index + 1) % ordered.count]
        selection = [next.id]
        onSelectionChange?(selection)
    }

    // MARK: 无障碍

    private var accessibilityGraphElements: [String: CanvasAccessibilityElement] = [:]

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func accessibilityLabel() -> String? { L("画布") }

    override func accessibilityChildren() -> [Any]? {
        let frame: (CGRect) -> CGRect = { [weak self] rect in self?.accessibilityFrameInCanvas(for: rect) ?? .zero }
        let unnamedNode = L("未命名节点")
        let nodeHelp = L("按空格选中该节点")
        var current: [String: CanvasAccessibilityElement] = [:]
        var elements: [CanvasAccessibilityElement] = []
        elements.reserveCapacity(flow.graph.nodes.count + flow.graph.edges.count)

        for node in flow.graph.nodes {
            let id = node.id
            let element = accessibilityGraphElements[id] as? NodeAccessibilityElement ?? NodeAccessibilityElement(
                parent: self, frameInParent: frame,
                selected: { [weak self] in self?.selection.contains(id) == true },
                press: { [weak self] in self?.select(nodeID: id) == true }
            )
            let name = node.shape.map { L($0.titleKey) } ?? unnamedNode
            element.setAccessibilityLabel(node.text.isEmpty ? name : node.text)
            element.setAccessibilityHelp(nodeHelp)
            element.documentBounds = node.rect.cgRect
            current[id] = element
            elements.append(element)
        }

        let nodes = flow.graph.edges.isEmpty ? [:] : flow.graph.nodesByID
        for edge in flow.graph.edges {
            guard let from = nodes[edge.from.node], let to = nodes[edge.to.node] else { continue }
            let id = edge.id
            let element = accessibilityGraphElements[id] ?? CanvasAccessibilityElement(
                parent: self, role: .staticText, frameInParent: frame,
                selected: { [weak self] in self?.selection.contains(id) == true }
            )
            let fromLabel = from.text.isEmpty ? unnamedNode : from.text
            let toLabel = to.text.isEmpty ? unnamedNode : to.text
            let label: String
            if let edgeLabel = edge.label, !edgeLabel.isEmpty {
                label = L("ax.connect-labeled", fromLabel, toLabel, edgeLabel)
            } else {
                label = L("ax.connect", fromLabel, toLabel)
            }
            element.setAccessibilityLabel(label)
            element.documentBounds = from.rect.cgRect.union(to.rect.cgRect)
            current[id] = element
            elements.append(element)
        }
        accessibilityGraphElements = current
        return elements
    }

    override func accessibilitySelectedChildren() -> [Any]? {
        let children = accessibilityChildren() as? [CanvasAccessibilityElement] ?? []
        return children.filter { $0.isAccessibilitySelected() }
    }

    private func accessibilityFrameInCanvas(for docRect: CGRect) -> NSRect {
        let origin = transform.viewPoint(docRect.origin)
        // AppKit's accessibility parent space has its origin at the bottom-left.
        return NSRect(
            x: origin.x - bounds.minX,
            y: bounds.maxY - origin.y - docRect.height * transform.zoom,
            width: docRect.width * transform.zoom,
            height: docRect.height * transform.zoom
        )
    }

    @discardableResult
    func select(nodeID: String) -> Bool {
        guard let node = flow.graph.node(nodeID) else { return false }
        selection = [nodeID]
        onSelectionChange?(selection)
        reveal(node)
        window?.makeFirstResponder(self)
        needsDisplay = true
        return true
    }

    override func resetCursorRects() {
        let cursor: NSCursor
        if case .pan = pointerGesture {
            cursor = .closedHand
        } else if case .resize(_, let handle, _, _) = pointerGesture {
            cursor = resizeCursor(for: handle)
        } else if case .resizeGroup(_, let handle, _, _) = pointerGesture {
            cursor = resizeCursor(for: handle)
        } else if case .dragEdgeSegment(_, let segmentIndex, let points, _, _, _, _, _) = pointerGesture,
                  segmentIndex >= 0, segmentIndex < points.count - 1 {
            let a = points[segmentIndex]
            let b = points[segmentIndex + 1]
            cursor = abs(b.x - a.x) <= abs(b.y - a.y) ? .resizeLeftRight : .resizeUpDown
        } else if spacePressed {
            cursor = .openHand
        } else if mode.tool == nil, editor == nil, let handle = hoveredResizeHandle {
            cursor = resizeCursor(for: handle)
        } else if mode.tool == nil, editor == nil, let orientation = hoveredEdgeSegmentOrientation {
            cursor = orientation == .vertical ? .resizeLeftRight : .resizeUpDown
        } else {
            cursor = mode.tool == nil ? .arrow : .crosshair
        }
        addCursorRect(bounds, cursor: cursor)
        if options.showCoordinates {
            addCursorRect(CanvasCoordinates.cornerRect(in: bounds), cursor: .pointingHand)
        }
    }

    private func resizeCursor(for handle: CanvasInteraction.ResizeHandle) -> NSCursor {
        switch handle {
        case .left, .right:
            return .resizeLeftRight
        case .top, .bottom:
            return .resizeUpDown
        case .topLeft, .bottomRight:
            if #available(macOS 15.0, *) {
                return .frameResize(position: .topLeft, directions: .all)
            }
            return .crosshair
        case .topRight, .bottomLeft:
            if #available(macOS 15.0, *) {
                return .frameResize(position: .topRight, directions: .all)
            }
            return .crosshair
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        commitEditing(refocus: false)
        let point = documentPoint(event)
        let hitNode = node(at: point)
        let hitEdge = hitNode == nil ? edge(at: point) : nil
        let hitGroup = hitNode == nil && hitEdge == nil ? groupBorder(at: point) : nil
        if let hit = hitNode {
            if !selection.contains(hit.id) { selectItem(hit.id, additive: false) }
        } else if let edge = hitEdge {
            if !selection.contains(edge.id) { selectItem(edge.id, additive: false) }
        } else if let group = hitGroup {
            if !selection.contains(group.id) { selectItem(group.id, additive: false) }
        }

        let menu = NSMenu()
        if hitNode != nil || hitEdge != nil || hitGroup != nil {
            if selection.count == 1 {
                menu.addItem(menuItem(L("编辑所选文本"), action: #selector(contextEditSelection)))
                if let node = hitNode {
                    menu.addItem(menuItem(L("连线工具"), action: #selector(contextConnect)))
                    let pin = menuItem(L(node.pinned == true ? "取消固定" : "固定位置"), action: #selector(contextPin(_:)))
                    pin.representedObject = node.id
                    menu.addItem(pin)
                }
                if let edge = hitEdge {
                    let reverse = menuItem(L("反转连线"), action: #selector(contextReverse(_:)))
                    reverse.representedObject = edge.id
                    menu.addItem(reverse)
                    if edge.waypoints != nil {
                        let reset = menuItem(L("重置连线路径"), action: #selector(contextResetEdgeRoute(_:)))
                        reset.representedObject = edge.id
                        menu.addItem(reset)
                    }
                }
                menu.addItem(.separator())
            }
            let selectedNodeCount = flow.graph.nodes.filter { selection.contains($0.id) }.count
            if selectedNodeCount > 0 {
                menu.addItem(menuItem(L("新建分组"), action: #selector(contextGroup)))
            }
            if flow.graph.groups.contains(where: { selection.contains($0.id) }) {
                menu.addItem(menuItem(L("取消分组"), action: #selector(contextUngroup)))
            }
            menu.addItem(.separator())
            menu.addItem(menuItem(L("Copy"), action: #selector(copy(_:)), key: "c"))
            menu.addItem(menuItem(L("复制所选对象"), action: #selector(contextDuplicate), key: "d"))
            menu.addItem(menuItem(L("Copy as Image"), action: #selector(contextCopyImage), key: "c", modifiers: [.command, .shift]))
            menu.addItem(menuItem(L("Copy as Mermaid"), action: #selector(contextCopyCode), key: "c", modifiers: [.command, .option]))
            menu.addItem(menuItem(L("剪切"), action: #selector(cut(_:)), key: "x"))
            if GraphPasteboard.hasContent() {
                menu.addItem(menuItem(L("粘贴"), action: #selector(paste(_:)), key: "v"))
            }
            menu.addItem(menuItem(L("删除所选"), action: #selector(contextDelete)))
        } else {
            let place = NSMenuItem(title: L("放置节点"), action: nil, keyEquivalent: "")
            let shapes = NSMenu()
            for type in NodeType.allCases {
                let title = L(CanvasTool.node(type).title)
                let option = menuItem(title, action: #selector(contextPlace(_:)))
                option.representedObject = ContextPlacement(type: type, point: point)
                shapes.addItem(option)
            }
            place.submenu = shapes
            menu.addItem(place)
            menu.addItem(menuItem(L(options.showGrid ? "隐藏网格" : "显示网格"), action: #selector(contextToggleGrid)))
            menu.addItem(.separator())
            if GraphPasteboard.hasContent() {
                menu.addItem(menuItem(L("粘贴"), action: #selector(paste(_:)), key: "v"))
                menu.addItem(.separator())
            }
            if flow.graph.nodes.count >= 2 {
                menu.addItem(menuItem(L("整理布局"), action: #selector(contextLayout)))
            }
            menu.addItem(menuItem(L("适应画布"), action: #selector(contextFit)))
            menu.addItem(menuItem(L("实际大小"), action: #selector(contextActualSize)))
        }
        return menu
    }

    private func menuItem(_ title: String, action: Selector, key: String = "",
                          modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    private struct ContextPlacement {
        let type: NodeType
        let point: CGPoint
    }

    @objc private func contextPlace(_ sender: NSMenuItem) {
        guard let place = sender.representedObject as? ContextPlacement else { return }
        beginPlacement(type: place.type)
        setGhost(around: place.point)
        commitPlacement(autoConnect: false)
    }

    @objc private func contextPin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let index = flow.graph.indexOfNode[id] else { return }
        var graph = flow.graph
        let pin = graph.nodes[index].pinned != true
        graph.nodes[index].pinned = pin
        commitGraph(graph, selecting: [id], name: L(pin ? "固定位置" : "取消固定"))
    }

    @objc private func contextReverse(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let command = GraphEditing.reverseEdgeEdit(id: id, in: flow.graph, name: L("反转连线")) else { return }
        commitGraph(command.after, selecting: [id], name: command.name)
    }

    @objc private func contextResetEdgeRoute(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let index = flow.graph.edges.firstIndex(where: { $0.id == id }),
              flow.graph.edges[index].waypoints != nil else { return }
        var graph = flow.graph
        graph.edges[index].waypoints = nil
        commitGraph(graph, selecting: [id], name: L("重置连线路径"))
    }

    @objc private func contextToggleGrid() { onToggleGrid?() }
    @objc private func contextEditSelection() { editSelection() }
    @objc private func contextConnect() { beginConnect() }
    @objc private func contextGroup() { groupSelection(as: .group) }
    @objc private func contextUngroup() { ungroupSelection() }
    @objc private func contextCopyImage() { onCopySelection?(true) }
    @objc private func contextCopyCode() { onCopySelection?(false) }
    @objc private func contextDuplicate() { duplicateSelection() }
    @objc private func contextDelete() { deleteSelection() }
    @objc private func contextLayout() { applyLayout() }
    @objc private func contextFit() { fitToContent() }
    @objc private func contextActualSize() { zoom(to: 1, around: CGPoint(x: bounds.midX, y: bounds.midY)) }
}
