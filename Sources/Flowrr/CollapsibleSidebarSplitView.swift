import AppKit
import SwiftUI

/// Pure layout & opacity math for an animated collapsible leading sidebar.
struct CollapsibleSidebarMetrics: Equatable {
    static let dividerWidth: CGFloat = 1
    static let visibilityThreshold: CGFloat = 0.001

    let expandedWidth: CGFloat
    let progress: CGFloat
    let isExpanded: Bool
    let reduceMotion: Bool

    var clampedProgress: CGFloat {
        Swift.max(0, Swift.min(1, progress))
    }

    /// Total leading slot width including the 1pt trailing divider.
    var totalExpandedWidth: CGFloat {
        expandedWidth + Self.dividerWidth
    }

    var visibleWidth: CGFloat {
        if reduceMotion {
            return isExpanded ? totalExpandedWidth : 0
        }
        return totalExpandedWidth * clampedProgress
    }

    var shouldMountSidebar: Bool {
        if reduceMotion {
            return isExpanded
        }
        return isExpanded || clampedProgress > Self.visibilityThreshold
    }

    var contentOpacity: Double {
        if reduceMotion {
            return isExpanded ? Double(clampedProgress) : 0
        }
        return Double(Swift.min(1, clampedProgress * 1.35))
    }

    var dividerOpacity: Double {
        if reduceMotion {
            return isExpanded ? Double(clampedProgress) : 0
        }
        return Double(Swift.min(1, clampedProgress * 6))
    }

    var allowsResize: Bool {
        isExpanded && (reduceMotion || clampedProgress > 0.99)
    }

    static func clampedWidth(_ width: CGFloat, min minWidth: CGFloat, max maxWidth: CGFloat) -> CGFloat {
        Swift.min(maxWidth, Swift.max(minWidth, width))
    }
}

/// Resizable two-pane split container with a smooth spring slide collapse/expand
/// animation for the leading sidebar, replacing SwiftUI's non-animating `HSplitView`.
struct CollapsibleSidebarSplitView<Sidebar: View, Content: View>: View {
    let isExpanded: Bool
    @Binding var sidebarWidth: Double
    let minWidth: CGFloat
    let defaultWidth: CGFloat
    let maxWidth: CGFloat
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    private var clampedSidebarWidth: CGFloat {
        CollapsibleSidebarMetrics.clampedWidth(CGFloat(sidebarWidth), min: minWidth, max: maxWidth)
    }

    private var toggleAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.14)
            : .spring(duration: 0.28, bounce: 0)
    }

    var body: some View {
        let width = clampedSidebarWidth
        let isRTL = layoutDirection == .rightToLeft
        HStack(spacing: 0) {
            sidebar()
                .modifier(CollapsibleSidebarDrawerModifier(
                    progress: isExpanded ? 1 : 0,
                    expandedWidth: width,
                    isExpanded: isExpanded,
                    reduceMotion: reduceMotion,
                    isRightToLeft: isRTL,
                    minWidth: minWidth,
                    maxWidth: maxWidth,
                    onResize: { next in
                        sidebarWidth = Double(CollapsibleSidebarMetrics.clampedWidth(
                            next, min: minWidth, max: maxWidth
                        ))
                    },
                    onReset: {
                        sidebarWidth = Double(defaultWidth)
                    }
                ))
                .animation(toggleAnimation, value: isExpanded)
                .zIndex(1)

            content()
                .layoutPriority(1)
        }
    }
}

private struct CollapsibleSidebarDrawerModifier: ViewModifier, Animatable {
    var progress: CGFloat
    let expandedWidth: CGFloat
    let isExpanded: Bool
    let reduceMotion: Bool
    let isRightToLeft: Bool
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let onResize: (CGFloat) -> Void
    let onReset: () -> Void

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let metrics = CollapsibleSidebarMetrics(
            expandedWidth: expandedWidth,
            progress: progress,
            isExpanded: isExpanded,
            reduceMotion: reduceMotion
        )

        Group {
            if metrics.shouldMountSidebar {
                HStack(spacing: 0) {
                    content
                        .frame(width: expandedWidth)
                        .frame(maxHeight: .infinity)
                        .opacity(metrics.contentOpacity)
                    Divider()
                        .opacity(metrics.dividerOpacity)
                }
                .frame(width: metrics.totalExpandedWidth)
                .frame(maxHeight: .infinity)
            }
        }
        .frame(width: metrics.visibleWidth, alignment: .trailing)
        .frame(maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipped()
        .allowsHitTesting(isExpanded)
        .accessibilityHidden(!isExpanded)
        .overlay(alignment: .trailing) {
            if metrics.allowsResize {
                SidebarResizeHandle(
                    currentWidth: expandedWidth,
                    minWidth: minWidth,
                    maxWidth: maxWidth,
                    isRightToLeft: isRightToLeft,
                    onResize: onResize,
                    onReset: onReset
                )
                .frame(width: 8)
                .offset(x: isRightToLeft ? -3.5 : 3.5)
            }
        }
    }
}

/// Native AppKit split-divider hit strip for 1:1 dragging, double-click width reset,
/// and leak-free cursor rects matching `NSSplitView`.
private struct SidebarResizeHandle: NSViewRepresentable {
    let currentWidth: CGFloat
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let isRightToLeft: Bool
    let onResize: (CGFloat) -> Void
    let onReset: () -> Void

    func makeNSView(context: Context) -> DividerHitView {
        let view = DividerHitView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: DividerHitView, context: Context) {
        let oldCursorKind = nsView.cursorKind
        nsView.currentWidth = currentWidth
        nsView.minWidth = minWidth
        nsView.maxWidth = maxWidth
        nsView.isRightToLeft = isRightToLeft
        nsView.onResize = onResize
        nsView.onReset = onReset
        if oldCursorKind != nsView.cursorKind {
            nsView.window?.invalidateCursorRects(for: nsView)
        }
    }

    final class DividerHitView: NSView {
        enum CursorKind: Equatable {
            case leftRight, leftOnly, rightOnly

            var cursor: NSCursor {
                switch self {
                case .leftRight: .resizeLeftRight
                case .leftOnly: .resizeLeft
                case .rightOnly: .resizeRight
                }
            }
        }

        var currentWidth: CGFloat = 244
        var minWidth: CGFloat = 232
        var maxWidth: CGFloat = 304
        var isRightToLeft = false
        var onResize: ((CGFloat) -> Void)?
        var onReset: (() -> Void)?

        private var dragStartWindowX: CGFloat?
        private var dragStartWidth: CGFloat = 0
        private var pushedCursor = false

        var cursorKind: CursorKind {
            let atMin = currentWidth <= minWidth + 0.5
            let atMax = currentWidth >= maxWidth - 0.5
            if atMin && !atMax {
                return isRightToLeft ? .leftOnly : .rightOnly
            }
            if atMax && !atMin {
                return isRightToLeft ? .rightOnly : .leftOnly
            }
            return .leftRight
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: cursorKind.cursor)
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                onReset?()
                return
            }
            dragStartWindowX = event.locationInWindow.x
            dragStartWidth = currentWidth
            if !pushedCursor {
                NSCursor.resizeLeftRight.push()
                pushedCursor = true
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let startX = dragStartWindowX else { return }
            let dx = event.locationInWindow.x - startX
            let signedDelta = isRightToLeft ? -dx : dx
            onResize?(dragStartWidth + signedDelta)
        }

        override func mouseUp(with event: NSEvent) {
            endDrag()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                endDrag()
            }
        }

        private func endDrag() {
            dragStartWindowX = nil
            if pushedCursor {
                NSCursor.pop()
                pushedCursor = false
            }
            window?.invalidateCursorRects(for: self)
        }
    }
}
