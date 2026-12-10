import AppKit
import CoreText
import FlowrrKit
import SwiftUI

struct ToolDragHandler {
    let onDrag: (CanvasTool, CGPoint) -> Void
    let onDrop: (CanvasTool, CGPoint) -> Void
    let onCancel: () -> Void
}

/// 原生 AppKit 鼠标按压/拖拽捕获层：解决 SwiftUI Button 与 onDrag 在侧边栏冲突的问题，
/// 同时支持单击选中、长按/直接拖拽工具到画板并实时更新预览。
struct ToolDragOverlay: NSViewRepresentable {
    let isDraggable: Bool
    let onHover: (Bool) -> Void
    let onPress: (Bool) -> Void
    let onClick: () -> Void
    let onDrag: (CGPoint) -> Void
    let onDrop: (CGPoint) -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.isDraggable = isDraggable
        nsView.onHover = onHover
        nsView.onPress = onPress
        nsView.onClick = onClick
        nsView.onDrag = onDrag
        nsView.onDrop = onDrop
        nsView.onCancel = onCancel
    }

    final class CatcherView: NSView {
        var isDraggable = true
        var onHover: ((Bool) -> Void)?
        var onPress: ((Bool) -> Void)?
        var onClick: (() -> Void)?
        var onDrag: ((CGPoint) -> Void)?
        var onDrop: ((CGPoint) -> Void)?
        var onCancel: (() -> Void)?

        private var trackingArea: NSTrackingArea?
        private var downLocation: CGPoint?
        private var isDragging = false

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            onHover?(true)
        }

        override func mouseExited(with event: NSEvent) {
            if downLocation == nil { onHover?(false) }
        }

        override func mouseDown(with event: NSEvent) {
            downLocation = event.locationInWindow
            isDragging = false
            onPress?(true)
        }

        override func mouseDragged(with event: NSEvent) {
            guard isDraggable, let down = downLocation else { return }
            let loc = event.locationInWindow
            if !isDragging {
                guard hypot(loc.x - down.x, loc.y - down.y) >= 4 else { return }
                isDragging = true
                NSCursor.closedHand.push()
            }
            onDrag?(loc)
        }

        override func mouseUp(with event: NSEvent) {
            let isInside = bounds.contains(convert(event.locationInWindow, from: nil))
            defer {
                downLocation = nil
                onPress?(false)
                if !isInside { onHover?(false) }
            }
            if isDragging {
                isDragging = false
                NSCursor.pop()
                onDrop?(event.locationInWindow)
            } else if downLocation != nil, isInside {
                onClick?()
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil, isDragging {
                isDragging = false
                NSCursor.pop()
                onCancel?()
            }
        }
    }
}

struct CanvasToolsView: View {
    let selected: CanvasTool?
    let choose: (CanvasTool) -> Void
    var dragHandler: ToolDragHandler? = nil
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .caption) private var tooltipFontSize: CGFloat = 11
    @State private var hoveredTool: CanvasTool?
    @State private var pressedTool: CanvasTool?
    @State private var tooltipTool: CanvasTool?
    private let toolSize: CGFloat = 26

    private var tooltipTarget: CanvasTool? {
        guard controlActiveState != .inactive, pressedTool == nil else { return nil }
        return hoveredTool
    }

    var body: some View {
        let _ = locale
        let tools = CanvasTool.all
        let tooltipTarget = tooltipTarget
        HStack(spacing: 0) {
            ForEach(Array(tools.enumerated()), id: \.element) { index, tool in
                if index > 0 {
                    Spacer(minLength: 0)
                }
                if tool == .connect {
                    Divider()
                        .frame(height: 14)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                let active = tool == selected
                let emphasized = controlActiveState != .inactive
                let tint = active && emphasized ? Color.accentColor : Color.primary
                let isPressed = pressedTool == tool
                let isHovered = emphasized && hoveredTool == tool
                let fill = isPressed ? 0.27 : active ? (contrast == .increased ? 0.26 : 0.15) : isHovered ? 0.08 : 0
                let title = L(tool.title)
                let detail = tool == .connect ? L("connector.help") : nil
                let shortcutHint = L("tool.shortcut.hint", tool.shortcut)
                let showsTooltip = tooltipTarget == tool && tooltipTool == tool
                let tooltipAlignment: HorizontalAlignment = index == 0 ? .leading : tool == .connect ? .trailing : .center

                Image(systemName: Self.symbol(for: tool))
                    .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(foregroundStyle(active: active, emphasized: emphasized))
                    .frame(width: toolSize, height: toolSize)
                    .background {
                        Circle()
                            .fill(tint.opacity(fill))
                            .padding(2)
                        if active && contrast == .increased {
                            Circle().strokeBorder(tint.opacity(0.75), lineWidth: 1)
                        }
                    }
                    .overlay {
                        ToolDragOverlay(
                            isDraggable: tool.isDraggable && dragHandler != nil,
                            onHover: { hovering in
                                if hovering { hoveredTool = tool }
                                else if hoveredTool == tool { hoveredTool = nil }
                            },
                            onPress: { pressing in
                                if pressing { pressedTool = tool }
                                else if pressedTool == tool { pressedTool = nil }
                            },
                            onClick: { choose(tool) },
                            onDrag: { point in dragHandler?.onDrag(tool, point) },
                            onDrop: { point in dragHandler?.onDrop(tool, point) },
                            onCancel: { dragHandler?.onCancel() }
                        )
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(title)
                    .accessibilityHint(detail.map { "\(shortcutHint) \($0)" } ?? shortcutHint)
                    .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { choose(tool) }
                    .overlay(alignment: Alignment(horizontal: tooltipAlignment, vertical: .top)) {
                        if showsTooltip {
                            toolTooltip(title, shortcut: tool.shortcut, detail: detail, alignment: tooltipAlignment)
                                .offset(y: toolSize)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .zIndex(showsTooltip ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("画板工具"))
        .task(id: tooltipTarget) {
            tooltipTool = nil
            guard let tooltipTarget else { return }
            do {
                try await Task.sleep(for: .milliseconds(500))
                tooltipTool = tooltipTarget
            } catch {
                // Leaving or pressing the tool cancels the pending tooltip.
            }
        }
    }

    private func toolTooltip(_ title: String, shortcut: String, detail: String?, alignment: HorizontalAlignment) -> some View {
        let outline = ToolTooltipOutline(pointerAlignment: alignment, edgeInset: toolSize / 2)
        let key = RoundedRectangle(cornerRadius: 2)
        let font = NSFont.systemFont(ofSize: tooltipFontSize)
        let titleLine = CTLineCreateWithAttributedString(NSAttributedString(string: title, attributes: [.font: font]))
        let titleHeight = CTLineGetBoundsWithOptions(titleLine, .useGlyphPathBounds).height
        let keyHeight = titleHeight * 1.2

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title)
                Text(shortcut)
                    .font(.system(size: keyHeight * 0.84, weight: .medium, design: .monospaced))
                    .frame(width: keyHeight + 2, height: keyHeight)
                    .background(Color.primary.opacity(0.08), in: key)
                    .overlay(key.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.32 : 0.18), lineWidth: 0.75))
            }
            if let detail {
                Text(detail)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: tooltipFontSize))
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .padding(.top, ToolTooltipOutline.pointerHeight)
        .background(Color(nsColor: .windowBackgroundColor), in: outline)
        .overlay(outline.stroke(Color.primary.opacity(contrast == .increased ? 0.3 : 0.12),
                                style: StrokeStyle(lineWidth: 1, lineJoin: .round)))
        .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
        .fixedSize()
    }

    private func foregroundStyle(active: Bool, emphasized: Bool) -> Color {
        if !emphasized {
            return active ? .primary : .secondary
        }
        return active ? .accentColor : .primary
    }

    static func symbol(for tool: CanvasTool) -> String {
        switch tool {
        case .node(.process): "rectangle"
        case .node(.decision): "diamond"
        case .node(.actor): "capsule"
        case .node(.system): "square"
        case .node(.note): "bubble.left"
        case .connect: "arrow.up.right"
        case .shape: "square.on.circle"
        }
    }
}

private struct ToolTooltipOutline: Shape {
    static let pointerHeight: CGFloat = 4
    let pointerAlignment: HorizontalAlignment
    let edgeInset: CGFloat

    var layoutDirectionBehavior: LayoutDirectionBehavior { .mirrors }

    func path(in rect: CGRect) -> Path {
        let pointerX = switch pointerAlignment {
        case .leading: rect.minX + edgeInset
        case .trailing: rect.maxX - edgeInset
        default: rect.midX
        }
        let body = CGRect(x: rect.minX, y: rect.minY + Self.pointerHeight,
                          width: rect.width, height: rect.height - Self.pointerHeight)
        let roundedBody = RoundedRectangle(cornerRadius: 6).path(in: body)
        let pointerBase = Self.pointerHeight + 1
        let pointer = Path { path in
            path.move(to: CGPoint(x: pointerX, y: rect.minY))
            path.addLine(to: CGPoint(x: pointerX + pointerBase, y: rect.minY + pointerBase))
            path.addLine(to: CGPoint(x: pointerX - pointerBase, y: rect.minY + pointerBase))
            path.closeSubpath()
        }
        return roundedBody.union(pointer)
    }
}
