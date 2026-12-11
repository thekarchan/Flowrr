import SwiftUI
import FlowrrKit

/// 选中节点 / 连线 / 分组时在画布顶部浮现的轻量上下文操作条。
struct FloatingActionBar: View {
    let flow: FlowDocument
    let selection: Set<String>
    var editingNode: CanvasNSView.EditingNodeState? = nil
    var liveText: ((String) -> String?)? = nil
    let apply: (EditCommand) -> Void
    let onCanvasIntent: (CanvasIntent) -> Void

    private var isEditingText: Bool { editingNode != nil }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.locale) private var locale

    private var selectedNodes: [Node] {
        flow.graph.nodes.filter { selection.contains($0.id) }
    }

    private var selectedEdge: FlowrrKit.Edge? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return flow.graph.edges.first { $0.id == id }
    }

    private var selectedGroup: FlowrrKit.Group? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return flow.graph.groups.first { $0.id == id }
    }

    var body: some View {
        let _ = locale
        if !selectedNodes.isEmpty {
            if showsTypographyControls(for: selectedNodes) {
                let theme = Theme.resolve(flow.themeId, appearance: colorScheme == .dark ? .dark : .light,
                                          increasedContrast: colorSchemeContrast == .increased)
                bar(textTheme: theme) {
                    textControls(selectedNodes)
                }
            } else {
                bar {
                    nodeControls(selectedNodes)
                }
            }
        } else if let edge = selectedEdge {
            bar {
                edgeControls(edge)
            }
        } else if selectedGroup != nil {
            bar {
                groupControls
            }
        }
    }

    @ViewBuilder
    private func bar<Content: View>(textTheme: Theme? = nil, @ViewBuilder content: () -> Content) -> some View {
        let controls = HStack(spacing: 6) {
            content()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)

        if let textTheme {
            let strongBorder = textTheme.id == .contrast || colorSchemeContrast == .increased
            let border = strongBorder ? textTheme.nodeStroke : textTheme.nodeText.withAlphaComponent(0.10)
            controls
                .background {
                    Capsule()
                        .fill(Color(nsColor: textTheme.nodeFill))
                        .shadow(color: .black.opacity(textTheme.appearance == .dark ? 0.24 : 0.09), radius: 4, y: 2)
                }
                .overlay {
                    Capsule().strokeBorder(Color(nsColor: border), lineWidth: strongBorder ? 1 : 0.75)
                }
        } else {
            controls
                .background(.regularMaterial, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.10), radius: 10, y: 3)
        }
    }

    private func showsTypographyControls(for nodes: [Node]) -> Bool {
        isEditingText || nodes.allSatisfy { $0.effectiveShape.isTextShape }
    }

    @ViewBuilder
    private func textControls(_ nodes: [Node]) -> some View {
        let ids = Set(nodes.map(\.id))
        let uniqueSizes = Set(nodes.map { $0.textStyle.size })
        let sharedSize = uniqueSizes.count == 1 ? uniqueSizes.first : nil
        let referenceSize = sharedSize ?? nodes.first?.textStyle.size ?? TextMeasurer.fontSize
        let allBold = nodes.allSatisfy { $0.textStyle.face.isBold }
        let italicNodes = nodes.filter { node in
            if let editingNode, editingNode.nodeID == node.id {
                return editingNode.allowsItalic
            }
            return NodeTextStyle.containsEnglish(node.text)
        }
        let italicEnabled = !italicNodes.isEmpty
        let allItalic = italicEnabled && italicNodes.allSatisfy { $0.textStyle.face.isItalic }
        let uniqueAlignments = Set(nodes.map { $0.textStyle.alignment })
        let sharedAlignment = uniqueAlignments.count == 1 ? uniqueAlignments.first : nil

        // 1. 字号（缩小 / 预设菜单 / 放大）
        HStack(spacing: 2) {
            iconButton("minus", help: L("text.style.size")) {
                let next = NodeTextStyle.steppedSize(from: referenceSize, direction: -1)
                updateTextStyle(ids: ids) { $0.size = next }
            }

            Menu {
                ForEach(NodeTextStyle.presetSizes, id: \.self) { size in
                    Button {
                        updateTextStyle(ids: ids) { $0.size = size }
                    } label: {
                        if sharedSize == size {
                            Label("\(Int(size))", systemImage: "checkmark")
                        } else {
                            Text("\(Int(size))")
                        }
                    }
                }
            } label: {
                Text(sharedSize.map { "\(Int($0.rounded()))" } ?? L("混合"))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary)
                    .frame(minWidth: 26, minHeight: 22)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("text.style.size"))
            .accessibilityLabel(L("text.style.size"))

            iconButton("plus", help: L("text.style.size")) {
                let next = NodeTextStyle.steppedSize(from: referenceSize, direction: 1)
                updateTextStyle(ids: ids) { $0.size = next }
            }
        }

        barDivider

        // 2. 字形（粗体 / 斜体，仅支持英文斜体）
        HStack(spacing: 2) {
            iconButton("bold", help: L("text.style.face.bold"), active: allBold) {
                updateTextStyle(ids: ids) { $0.face = allBold ? ($0.face.isItalic ? .italic : .regular) : ($0.face.isItalic ? .boldItalic : .bold) }
            }
            iconButton("italic", help: L("text.style.face.italic"), active: allItalic, disabled: !italicEnabled) {
                updateTextStyle(ids: ids) { $0.face = allItalic ? ($0.face.isBold ? .bold : .regular) : ($0.face.isBold ? .boldItalic : .italic) }
            }
        }

        barDivider

        // 3. 排版对齐（左 / 居中 / 右）
        HStack(spacing: 2) {
            let alignments: [(NodeTextStyle.Alignment, String, String)] = [
                (.left, "text.alignleft", "text.style.alignment.left"),
                (.center, "text.aligncenter", "text.style.alignment.center"),
                (.right, "text.alignright", "text.style.alignment.right")
            ]
            ForEach(alignments, id: \.0) { alignment, symbol, key in
                iconButton(symbol, help: L(key), active: sharedAlignment == alignment) {
                    updateTextStyle(ids: ids) { $0.alignment = sharedAlignment == alignment ? .automatic : alignment }
                }
            }
        }

        if !isEditingText {
            selectionActionButtons(canGroup: nodes.count >= 2)
        }
    }

    @ViewBuilder
    private func selectionActionButtons(canGroup: Bool) -> some View {
        barDivider
        HStack(spacing: 2) {
            iconButton("plus.square.on.square", help: L("复制所选")) { onCanvasIntent(.duplicate) }
            if canGroup {
                iconButton("rectangle.3.group", help: L("新建分组")) { onCanvasIntent(.group(.group)) }
            }
        }
        barDivider
        iconButton("trash", help: L("删除所选"), destructive: true) { onCanvasIntent(.deleteSelection) }
    }

    private func updateTextStyle(ids: Set<String>, _ update: (inout NodeTextStyle) -> Void) {
        if let command = GraphEditing.nodeTextStyleEdit(
            ids: ids,
            in: flow.graph,
            name: L("text.style.edit"),
            effectiveText: { node in liveText?(node.id) ?? node.text },
            update: update
        ) {
            apply(command)
        }
    }

    @ViewBuilder
    private func nodeControls(_ nodes: [Node]) -> some View {
        let resolved = Theme.resolve(flow.themeId, appearance: colorScheme == .dark ? .dark : .light)
        let ids = Set(nodes.map(\.id))
        let sharedColor = sharedNodeColor(in: nodes)
        let sharedCustomHex = sharedCustomColorHex(in: nodes)

        // 1. 颜色（马卡龙预设 + 自定义选色）
        HStack(spacing: 3) {
            ForEach(NodeColor.allCases, id: \.self) { color in
                let style = resolved.nodeColors(for: color)
                let isSelected = sharedCustomHex == nil && sharedColor == color
                Button {
                    updateNodes(ids: ids, name: L("修改配色")) { $0.nodeColor = color }
                } label: {
                    ZStack {
                        if isSelected {
                            Circle()
                                .strokeBorder(Color.accentColor, lineWidth: 1.5)
                                .frame(width: 20, height: 20)
                        }
                        Circle()
                            .fill(Color(nsColor: resolved.swatchColor(for: color)))
                            .frame(width: 14, height: 14)
                            .overlay {
                                Circle()
                                    .strokeBorder(
                                        Color(nsColor: style.stroke).opacity(color == .default ? 0.9 : 0.45),
                                        lineWidth: color == .default ? 1.0 : 0.6
                                    )
                            }
                    }
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(color.localizedTitle)
                .accessibilityLabel(color.localizedTitle)
            }

            customColorButton(ids: ids, sharedCustomHex: sharedCustomHex, fallback: resolved.nodeFill)
        }

        barDivider

        // 2. 图形
        HStack(spacing: 2) {
            shapeButton(.roundRect, symbol: "rectangle", help: L("流程"), nodes: nodes)
            shapeButton(.diamond, symbol: "diamond", help: L("判断"), nodes: nodes)
            shapeButton(.stadium, symbol: "capsule", help: L("角色"), nodes: nodes)
            shapeButton(.rect, symbol: "square", help: L("系统"), nodes: nodes)
            shapeButton(.note, symbol: "bubble.left", help: L("注释"), nodes: nodes)
        }

        selectionActionButtons(canGroup: nodes.count >= 2)
    }

    private func customColorButton(ids: Set<String>, sharedCustomHex: String?, fallback: NSColor) -> some View {
        let isSelected = sharedCustomHex != nil
        let currentNSColor = sharedCustomHex.flatMap(Theme.parseHex) ?? fallback
        let binding = Binding<Color>(
            get: { Color(nsColor: currentNSColor) },
            set: { newColor in
                if let hex = Theme.hexString(for: NSColor(newColor)) {
                    updateNodes(ids: ids, name: L("修改配色")) { $0.customColorHex = hex }
                }
            }
        )
        return ZStack {
            if isSelected {
                Circle()
                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
                    .frame(width: 20, height: 20)
            }
            Circle()
                .fill(isSelected ? Color(nsColor: currentNSColor) : Color.clear)
                .frame(width: 14, height: 14)
                .overlay {
                    Circle()
                        .strokeBorder(
                            AngularGradient(
                                colors: [
                                    Color(red: 0.97, green: 0.65, blue: 0.72),
                                    Color(red: 0.98, green: 0.82, blue: 0.55),
                                    Color(red: 0.56, green: 0.85, blue: 0.72),
                                    Color(red: 0.61, green: 0.78, blue: 0.97),
                                    Color(red: 0.77, green: 0.69, blue: 0.96),
                                    Color(red: 0.97, green: 0.65, blue: 0.72),
                                ],
                                center: .center
                            ),
                            lineWidth: isSelected ? 1.4 : 2.2
                        )
                }
            ColorPicker("", selection: binding, supportsOpacity: false)
                .labelsHidden()
                .opacity(0.02)
                .frame(width: 20, height: 20)
        }
        .frame(width: 20, height: 20)
        .contentShape(Circle())
        .help(L("自定义颜色"))
        .accessibilityLabel(L("自定义颜色"))
    }

    @ViewBuilder
    private func edgeControls(_ edge: FlowrrKit.Edge) -> some View {
        let kind = edge.effectiveKind
        let arrow = edge.effectiveArrow

        HStack(spacing: 2) {
            iconButton("arrow.turn.down.right", help: L("正交"), active: kind == .orthogonal) {
                updateEdge(id: edge.id, name: L("修改连线")) { $0.kind = .orthogonal }
            }
            iconButton("line.diagonal", help: L("直线"), active: kind == .straight) {
                updateEdge(id: edge.id, name: L("修改连线")) { $0.kind = .straight }
            }
        }

        barDivider

        HStack(spacing: 2) {
            iconButton("arrow.right", help: L("单向"), active: arrow == .end) {
                updateEdge(id: edge.id, name: L("修改连线")) { $0.arrow = .end }
            }
            iconButton("arrow.left.and.right", help: L("双向"), active: arrow == .both) {
                updateEdge(id: edge.id, name: L("修改连线")) { $0.arrow = .both }
            }
            iconButton("minus", help: L("无箭头"), active: arrow == .none) {
                updateEdge(id: edge.id, name: L("修改连线")) { $0.arrow = ArrowStyle.none }
            }
        }

        barDivider

        HStack(spacing: 2) {
            iconButton("text.bubble", help: L("标签")) {
                onCanvasIntent(.editSelection)
            }
        }

        barDivider

        iconButton("trash", help: L("删除所选"), destructive: true) {
            onCanvasIntent(.deleteSelection)
        }
    }

    @ViewBuilder
    private var groupControls: some View {
        iconButton("square.on.square", help: L("解散分组")) {
            onCanvasIntent(.ungroup)
        }

        barDivider

        iconButton("trash", help: L("删除所选"), destructive: true) {
            onCanvasIntent(.deleteSelection)
        }
    }

    private var barDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.14))
            .frame(width: 1, height: 16)
            .padding(.horizontal, 3)
    }

    private func shapeButton(_ shape: NodeShape, symbol: String, help: String, nodes: [Node]) -> some View {
        let active = nodes.allSatisfy { $0.effectiveShape == shape }
        return iconButton(symbol, help: help, active: active) {
            let ids = Set(nodes.map(\.id))
            if let command = GraphEditing.nodeShapeEdit(shape, ids: ids, in: flow.graph, name: L("修改形状")) {
                apply(command)
            }
        }
    }

    private func iconButton(
        _ symbol: String,
        help: String,
        active: Bool = false,
        destructive: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 0) {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(destructive ? .red : (active && !disabled ? Color.accentColor : .primary))
                    .opacity(disabled ? 0.35 : 1)
                    .frame(width: 24, height: 22)
                    .background(active && !disabled ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .accessibilityLabel(help)
        }
        .help(help)
    }

    private func sharedNodeColor(in nodes: [Node]) -> NodeColor? {
        guard let first = nodes.first, first.customColorHex == nil else { return nil }
        return nodes.allSatisfy { $0.customColorHex == nil && $0.nodeColor == first.nodeColor } ? first.nodeColor : nil
    }

    private func sharedCustomColorHex(in nodes: [Node]) -> String? {
        guard let first = nodes.first?.customColorHex else { return nil }
        return nodes.allSatisfy { $0.customColorHex == first } ? first : nil
    }

    private func updateNodes(ids: Set<String>, name: String, _ transform: (inout Node) -> Void) {
        let before = flow.graph
        var after = before
        for index in after.nodes.indices where ids.contains(after.nodes[index].id) {
            transform(&after.nodes[index])
        }
        if after != before { apply(GraphEdit(name: name, before: before, after: after)) }
    }

    private func updateEdge(id: String, name: String, _ transform: (inout FlowrrKit.Edge) -> Void) {
        let before = flow.graph
        var after = before
        guard let index = after.edges.firstIndex(where: { $0.id == id }) else { return }
        transform(&after.edges[index])
        if after != before { apply(GraphEdit(name: name, before: before, after: after)) }
    }
}
