import FlowrrKit
import SwiftUI

struct ShapeLibraryView: View {
    static let minWidth: CGFloat = 232
    static let defaultWidth: CGFloat = 244
    static let maxWidth: CGFloat = 304

    let selected: CanvasTool?
    let choose: (CanvasTool) -> Void
    var dragHandler: ToolDragHandler? = nil

    @Environment(\.locale) private var locale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("shapeLibraryCollapsedSections") private var collapsedSectionsStorage = ""
    @State private var hovered: CanvasTool?
    @State private var pressed: CanvasTool?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top), count: 3)

    private var collapsedIDs: Set<String> {
        ShapeLibrarySection.decodeCollapsedIDs(from: collapsedSectionsStorage)
    }

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 10) {
            CanvasToolsView(selected: selected, choose: choose, dragHandler: dragHandler)
                .frame(maxWidth: .infinity)
                .zIndex(1)
            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(ShapeLibrarySection.allCases) { section in
                        sectionView(section)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(10)
        .frame(minWidth: Self.minWidth, idealWidth: Self.defaultWidth, maxWidth: Self.maxWidth, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("library.title"))
    }

    private func isExpanded(_ section: ShapeLibrarySection) -> Bool {
        !collapsedIDs.contains(section.id)
    }

    private func toggle(_ section: ShapeLibrarySection) {
        var next = collapsedIDs
        if next.contains(section.id) {
            next.remove(section.id)
        } else {
            next.insert(section.id)
        }
        let encoded = ShapeLibrarySection.encodeCollapsedIDs(next)
        if reduceMotion {
            collapsedSectionsStorage = encoded
        } else {
            withAnimation(.easeInOut(duration: 0.16)) {
                collapsedSectionsStorage = encoded
            }
        }
    }

    private func sectionView(_ section: ShapeLibrarySection) -> some View {
        let expanded = isExpanded(section)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                toggle(section)
            } label: {
                HStack(spacing: 6) {
                    Text(L(section.titleKey))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 12, height: 12)
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L(section.titleKey))

            if expanded {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(section.shapes, id: \.self) { shape in
                        tile(.shape(shape), detail: shape.detailKey) { ShapeIcon(shape: shape) }
                    }
                }
            }
        }
    }

    private func tile<Icon: View>(_ tool: CanvasTool, detail: String, @ViewBuilder icon: () -> Icon) -> some View {
        let title = L(tool.title)
        let purpose = L(detail)
        let isSelected = selected == tool
        let isPressed = pressed == tool
        let emphasized = controlActiveState != .inactive
        let background = isPressed ? Color.primary.opacity(0.20)
            : isSelected ? Color.primary.opacity(emphasized ? (contrast == .increased ? 0.24 : 0.14) : 0.09)
            : Color.primary.opacity(hovered == tool ? 0.07 : 0)
        return VStack(spacing: 5) {
            icon()
                .frame(width: 40, height: 25)
                .accessibilityHidden(true)
            Text(title)
                .font(.caption2)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        .padding(.top, 7)
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity)
        .frame(height: 64, alignment: .top)
        .background(background, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            if isSelected && contrast == .increased {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Color.primary.opacity(emphasized ? 0.65 : 0.4), lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
        .foregroundStyle(.primary)
        .overlay {
            ToolDragOverlay(
                isDraggable: tool.isDraggable && dragHandler != nil,
                onHover: { hovering in
                    if hovering { hovered = tool }
                    else if hovered == tool { hovered = nil }
                },
                onPress: { pressing in
                    if pressing { pressed = tool }
                    else if pressed == tool { pressed = nil }
                },
                onClick: { choose(tool) },
                onDrag: { point in dragHandler?.onDrag(tool, point) },
                onDrop: { point in dragHandler?.onDrop(tool, point) },
                onCancel: { dragHandler?.onCancel() }
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(purpose)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { choose(tool) }
        .help("\(title) · \(purpose)")
    }
}

private struct ShapeIcon: View {
    let shape: NodeShape

    var body: some View {
        switch shape {
        case .text: Image(systemName: "textformat")
        case .textBox: Image(systemName: "text.alignleft")
        case .listItem: Image(systemName: "list.bullet")
        case .list: Image(systemName: "list.bullet.rectangle")
        default:
            Canvas { context, size in
                let preferred = shape.placementSize
                let rawRect = CGRect(x: 0, y: 0, width: preferred.w, height: preferred.h)
                let rawPaths = Renderer.shapePaths(shape, in: rawRect)
                var bounds = rawPaths.outline.boundingBoxOfPath
                if !rawPaths.details.isEmpty {
                    bounds = bounds.union(rawPaths.details.boundingBoxOfPath)
                }
                guard !bounds.isNull, bounds.width > 0.01, bounds.height > 0.01 else { return }

                let padding: CGFloat = 2.5
                let availableW = max(1, size.width - padding * 2)
                let availableH = max(1, size.height - padding * 2)
                let scale = min(availableW / bounds.width, availableH / bounds.height)
                let fittedW = bounds.width * scale
                let fittedH = bounds.height * scale
                let offsetX = (size.width - fittedW) / 2 - bounds.minX * scale
                let offsetY = (size.height - fittedH) / 2 - bounds.minY * scale

                var transform = CGAffineTransform(translationX: offsetX, y: offsetY)
                    .scaledBy(x: scale, y: scale)
                let stroke = StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round)
                if let outline = rawPaths.outline.copy(using: &transform) {
                    context.stroke(Path(outline), with: .foreground, style: stroke)
                }
                if !rawPaths.details.isEmpty, let details = rawPaths.details.copy(using: &transform) {
                    context.stroke(Path(details), with: .foreground, style: stroke)
                }
            }
        }
    }
}
