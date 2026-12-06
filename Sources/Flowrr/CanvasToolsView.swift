import AppKit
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
            defer {
                downLocation = nil
                onPress?(false)
            }
            if isDragging {
                isDragging = false
                NSCursor.pop()
                onDrop?(event.locationInWindow)
                if !bounds.contains(convert(event.locationInWindow, from: nil)) {
                    onHover?(false)
                }
            } else if downLocation != nil, bounds.contains(convert(event.locationInWindow, from: nil)) {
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
    @State private var hoveredTool: CanvasTool?
    @State private var pressedTool: CanvasTool?

    var body: some View {
        let _ = locale
        let tools = CanvasTool.all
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

                Image(systemName: Self.symbol(for: tool))
                    .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(foregroundStyle(active: active, emphasized: emphasized))
                    .frame(width: 26, height: 26)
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
                    .accessibilityLabel(L(tool.title))
                    .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { choose(tool) }
                    .help(tool == .connect ? L("connector.help") : "\(L(tool.title)) · \(tool.shortcut)")
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("画板工具"))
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
