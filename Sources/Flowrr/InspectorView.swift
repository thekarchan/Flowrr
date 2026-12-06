import SwiftUI
import FlowrrKit

struct InspectorView: View {
    let flow: FlowDocument
    let selection: Set<String>
    let inspectRequest: Int
    let apply: (EditCommand) -> Void
    var createGroup: ((GroupKind) -> Void)? = nil

    @State private var draft = InspectorTextDraft()
    @FocusState private var editingText: Bool
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme

    private var selectedID: String? { selection.count == 1 ? selection.first : nil }
    private var currentNode: Node? { selectedID.flatMap(flow.graph.node) }
    private var currentEdge: FlowrrKit.Edge? { flow.graph.edges.first { $0.id == selectedID } }
    private var currentGroup: FlowrrKit.Group? { flow.graph.groups.first { $0.id == selectedID } }
    private var selectedNodes: [Node] { flow.graph.nodes.filter { selection.contains($0.id) } }

    var body: some View {
        let _ = locale
        Group {
            if !selectedNodes.isEmpty {
                inspectorForm {
                    textSection(selectedNodes)
                    shapeSection(selectedNodes)
                    arrangementSection(selectedNodes)
                }
            } else if let edge = currentEdge {
                inspectorForm {
                    edgeSection(edge)
                    layerSection
                }
            } else if let group = currentGroup {
                inspectorForm {
                    groupSection(group)
                    if group.kind != .frame { layerSection }
                }
            } else if selection.isEmpty {
                ContentUnavailableView(
                    L("未选择对象"),
                    systemImage: "sidebar.trailing"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    L("inspector.multiSelection", selection.count),
                    systemImage: "square.on.square.dashed",
                    description: Text(L("请选择单个对象"))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            syncDraft()
            if inspectRequest > 0, currentEdge != nil || currentGroup != nil { editingText = true }
        }
        .onChange(of: selectedID) { _, _ in
            commitDraft()
            syncDraft()
        }
        .onChange(of: flow) { _, _ in
            if !editingText, !draft.hasChange { syncDraft() }
        }
        .onChange(of: editingText) { wasEditing, isEditing in
            if wasEditing, !isEditing { commitDraft() }
        }
        .onChange(of: inspectRequest) { _, _ in
            if currentEdge != nil || currentGroup != nil { editingText = true }
        }
    }

    private func inspectorForm<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        Form {
            content()
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .controlSize(.small)
    }

    private enum MultiShapeChoice: Hashable {
        case mixed
        case auto
        case explicit(NodeShape)
    }

    private func textSection(_ nodes: [Node]) -> some View {
        let size = textStyleBinding(\.size, for: nodes)
        let face = textStyleBinding(\.face, for: nodes)
        let alignment = textStyleBinding(\.alignment, for: nodes)
        let sizes = Set([8.0, 10, 12, 13, 14, 16, 18, 20, 24, 28, 32, 36, 48, 64, 72] + nodes.map { $0.textStyle.size })

        return Section(L("text.style.title")) {
            if currentNode != nil {
                TextField(L("文本"), text: $draft.text, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($editingText)
                    .onSubmit { commitDraft() }
            }
            Picker(L("text.style.size"), selection: size) {
                if size.wrappedValue == nil { Text(L("混合")).tag(nil as Double?) }
                ForEach(sizes.sorted(), id: \.self) { value in
                    Text(value, format: .number).tag(Optional(value))
                }
            }
            Picker(L("text.style.face"), selection: face) {
                if face.wrappedValue == nil { Text(L("混合")).tag(nil as NodeTextStyle.Face?) }
                ForEach(NodeTextStyle.Face.allCases, id: \.self) { value in
                    Text(L(value.titleKey)).tag(Optional(value))
                }
            }
            Picker(L("text.style.alignment"), selection: alignment) {
                if alignment.wrappedValue == nil { Text(L("混合")).tag(nil as NodeTextStyle.Alignment?) }
                ForEach(NodeTextStyle.Alignment.allCases, id: \.self) { value in
                    Text(L(value.titleKey)).tag(Optional(value))
                }
            }
        }
    }

    private func textStyleBinding<Value: Hashable>(
        _ key: WritableKeyPath<NodeTextStyle, Value>, for nodes: [Node]
    ) -> Binding<Value?> {
        let values = Set(nodes.map { $0.textStyle[keyPath: key] })
        let ids = Set(nodes.map(\.id))
        return Binding(get: { values.count == 1 ? values.first : nil }, set: { value in
            guard let value,
                  let command = GraphEditing.nodeTextStyleEdit(ids: ids, in: flow.graph, name: L("text.style.edit"),
                                                               update: { $0[keyPath: key] = value }) else { return }
            apply(command)
        })
    }

    private func shapeSection(_ nodes: [Node]) -> some View {
        let ids = Set(nodes.map(\.id))
        let sharedType = Set(nodes.map(\.type)).count == 1 ? nodes.first?.type : nil
        let shapes = Set(nodes.map(\.shape))
        let shapeChoice: MultiShapeChoice
        if shapes.count == 1, let only = shapes.first {
            shapeChoice = only.map(MultiShapeChoice.explicit) ?? .auto
        } else {
            shapeChoice = .mixed
        }

        return Section(L("shape.style.title")) {
            Picker(L("类型"), selection: Binding(
                get: { sharedType },
                set: { newType in
                    guard let newType else { return }
                    batchUpdateNodes(ids: ids, name: L("修改类型")) { node in
                        node.type = newType
                    }
                }
            )) {
                if sharedType == nil {
                    Text(L("混合")).tag(nil as NodeType?)
                }
                ForEach(NodeType.allCases, id: \.self) { type in
                    Text(typeLabel(type)).tag(Optional(type))
                }
            }

            Picker(L("外观形状"), selection: Binding(
                get: { shapeChoice },
                set: { choice in
                    let newShape: NodeShape?
                    switch choice {
                    case .mixed: return
                    case .auto: newShape = nil
                    case .explicit(let shape): newShape = shape
                    }
                    if let command = GraphEditing.nodeShapeEdit(newShape, ids: ids,
                                                               in: flow.graph, name: L("修改形状")) {
                        apply(command)
                    }
                }
            )) {
                if shapeChoice == .mixed {
                    Text(L("混合")).tag(MultiShapeChoice.mixed)
                }
                Text(L("自动")).tag(MultiShapeChoice.auto)
                ForEach(ShapeCategory.allCases, id: \.self) { category in
                    Section(L(category.titleKey)) {
                        ForEach(NodeShape.libraryShapes(in: category), id: \.self) { shape in
                            Text(shapeLabel(shape)).tag(MultiShapeChoice.explicit(shape))
                        }
                    }
                }
            }

            colorSwatchRow(selected: sharedColor(in: nodes), customHex: sharedCustomColorHex(in: nodes), ids: ids)
        }
    }

    private var layerSection: some View {
        Section(L("排列")) {
            layerButtons
        }
    }

    private var layerButtons: some View {
        HStack {
            ForEach(LayerOrder.allCases, id: \.self) { order in
                let title = L(order.titleKey)
                let command = GraphEditing.layerEdit(order, ids: selection, in: flow.graph, name: title)
                Button(title, systemImage: order == .front ? "square.3.layers.3d.top.filled" : "square.3.layers.3d.bottom.filled") {
                    if let command { apply(command) }
                }
                .disabled(command == nil)
            }
        }
    }

    private func arrangementSection(_ nodes: [Node]) -> some View {
        let allPinned = nodes.allSatisfy { $0.pinned == true }
        return Section(L("排列")) {
            layerButtons
            Toggle(L("固定位置"), isOn: Binding(
                get: { allPinned },
                set: { pinned in
                    batchUpdateNodes(ids: Set(nodes.map(\.id)), name: pinned ? L("固定位置") : L("取消固定")) { node in
                        node.pinned = pinned
                    }
                }
            ))
            if nodes.count >= 2 {
                alignmentControls
            }
            if nodes.count >= 3 {
                LabeledContent(L("等距分布")) {
                    HStack(spacing: 6) {
                        Button {
                            let positions = Arranger.distributedPositions(nodes, axis: .horizontal)
                            if let command = Arranger.moveCommand(for: positions, in: flow.graph, name: L("水平等距")) {
                                apply(command)
                            }
                        } label: {
                            Image(systemName: "distribute.horizontal")
                        }
                        .buttonStyle(.bordered)
                        .help(L("水平等距"))
                        .accessibilityLabel(L("水平等距"))

                        Button {
                            let positions = Arranger.distributedPositions(nodes, axis: .vertical)
                            if let command = Arranger.moveCommand(for: positions, in: flow.graph, name: L("垂直等距")) {
                                apply(command)
                            }
                        } label: {
                            Image(systemName: "distribute.vertical")
                        }
                        .buttonStyle(.bordered)
                        .help(L("垂直等距"))
                        .accessibilityLabel(L("垂直等距"))
                    }
                }
            }
            if nodes.count >= 2, let createGroup {
                LabeledContent(L("容器")) {
                    Menu(L("新建分组")) {
                        Button(L("新建分组")) { createGroup(.group) }
                        Button(L("新建泳道")) { createGroup(.lane) }
                        Button(L("新建页面")) { createGroup(.frame) }
                    }
                }
            }
        }
    }

    private var alignmentControls: some View {
        LabeledContent(L("对齐")) {
            HStack(spacing: 4) {
                alignButton(.left, symbol: "align.horizontal.left")
                alignButton(.centerX, symbol: "align.horizontal.center")
                alignButton(.right, symbol: "align.horizontal.right")
                alignButton(.top, symbol: "align.vertical.top")
                alignButton(.centerY, symbol: "align.vertical.center")
                alignButton(.bottom, symbol: "align.vertical.bottom")
            }
        }
    }

    private func alignButton(_ axis: AlignAxis, symbol: String) -> some View {
        let title = L(axis.title)
        return Button {
            let nodes = selectedNodes
            guard nodes.count >= 2 else { return }
            let positions = Arranger.alignedPositions(nodes, axis: axis)
            if let command = Arranger.moveCommand(for: positions, in: flow.graph, name: title) {
                apply(command)
            }
        } label: {
            Image(systemName: symbol)
        }
        .buttonStyle(.bordered)
        .help(title)
        .accessibilityLabel(title)
    }

    private func sharedColor(in nodes: [Node]) -> NodeColor? {
        guard let first = nodes.first, first.customColorHex == nil else { return nil }
        return nodes.allSatisfy { $0.customColorHex == nil && $0.nodeColor == first.nodeColor } ? first.nodeColor : nil
    }

    private func sharedCustomColorHex(in nodes: [Node]) -> String? {
        guard let first = nodes.first?.customColorHex else { return nil }
        return nodes.allSatisfy { $0.customColorHex == first } ? first : nil
    }

    @ViewBuilder
    private func colorSwatchRow(selected: NodeColor?, customHex: String?, ids: Set<String>) -> some View {
        let resolved = Theme.resolve(flow.themeId, appearance: colorScheme == .dark ? .dark : .light)
        let currentNSColor = customHex.flatMap(Theme.parseHex) ?? resolved.nodeFill
        let customBinding = Binding<Color>(
            get: { Color(nsColor: currentNSColor) },
            set: { newColor in
                if let hex = Theme.hexString(for: NSColor(newColor)) {
                    batchUpdateNodes(ids: ids, name: L("修改配色")) { node in
                        node.customColorHex = hex
                    }
                }
            }
        )
        LabeledContent(L("配色")) {
            HStack(spacing: 3) {
                ForEach(NodeColor.allCases, id: \.self) { color in
                    let isSelected = customHex == nil && selected == color
                    let style = resolved.nodeColors(for: color)
                    Button {
                        batchUpdateNodes(ids: ids, name: L("修改配色")) { node in
                            node.nodeColor = color
                        }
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

                ZStack {
                    if customHex != nil {
                        Circle()
                            .strokeBorder(Color.accentColor, lineWidth: 1.5)
                            .frame(width: 20, height: 20)
                    }
                    Circle()
                        .fill(customHex != nil ? Color(nsColor: currentNSColor) : Color.clear)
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
                                    lineWidth: customHex != nil ? 1.4 : 2.2
                                )
                        }
                    ColorPicker("", selection: customBinding, supportsOpacity: false)
                        .labelsHidden()
                        .opacity(0.02)
                        .frame(width: 20, height: 20)
                }
                .frame(width: 20, height: 20)
                .contentShape(Circle())
                .help(L("自定义颜色"))
                .accessibilityLabel(L("自定义颜色"))
            }
        }
    }

    private func batchUpdateNodes(ids: Set<String>, name: String, _ transform: (inout Node) -> Void) {
        let before = flow.graph
        var after = before
        for index in after.nodes.indices where ids.contains(after.nodes[index].id) {
            transform(&after.nodes[index])
        }
        if after != before { apply(GraphEdit(name: name, before: before, after: after)) }
    }

    @ViewBuilder
    private func edgeSection(_ edge: FlowrrKit.Edge) -> some View {
        Section(L("edge.appearance")) {
            Picker(L("library.lineStyle"), selection: Binding(
                get: { edge.ornament },
                set: { style in changeEdge(id: edge.id, name: L("library.lineStyle")) { $0.ornament = style } }
            )) {
                Text(L("library.lineStyle.solid")).tag(nil as EdgeOrnament?)
                ForEach(EdgeOrnament.allCases, id: \.self) { style in
                    Text(L(style.titleKey)).tag(Optional(style))
                }
            }
            if edge.ornament != .curve && edge.ornament != .block && edge.ornament != .link {
                Picker(L("线路"), selection: Binding(
                    get: { edge.effectiveKind },
                    set: { kind in changeEdge(id: edge.id, name: L("修改线路")) { $0.kind = kind } }
                )) {
                    Text(L("直线")).tag(EdgeKind.straight)
                    Text(L("正交")).tag(EdgeKind.orthogonal)
                }
            }
            Picker(L("edge.arrow.direction"), selection: Binding(
                get: { edge.effectiveArrow },
                set: { arrow in changeEdge(id: edge.id, name: L("修改箭头")) { $0.arrow = arrow } }
            )) {
                Text(L("无")).tag(ArrowStyle.none)
                Text(L("终点")).tag(ArrowStyle.end)
                Text(L("双向")).tag(ArrowStyle.both)
            }
        }

        Section(L("连线")) {
            TextField(L("标签"), text: $draft.text)
                .focused($editingText)
                .onSubmit { commitDraft() }

            endpointPicker(L("起点"), node: edge.from.node, port: edge.from.port) { port in
                changeEdge(id: edge.id, name: L("修改起点端口")) { $0.from.port = port }
            }
            endpointPicker(L("终点"), node: edge.to.node, port: edge.to.port) { port in
                changeEdge(id: edge.id, name: L("修改终点端口")) { $0.to.port = port }
            }

            DisclosureGroup(L("library.endpointLabels")) {
                EndpointLabelField(title: L("library.label.source"), value: edge.sourceLabel ?? "") { value in
                    changeEdge(id: edge.id, name: L("library.endpointLabels")) { $0.sourceLabel = value }
                }
                EndpointLabelField(title: L("library.label.target"), value: edge.targetLabel ?? "") { value in
                    changeEdge(id: edge.id, name: L("library.endpointLabels")) { $0.targetLabel = value }
                }
            }
            .id(edge.id)

            Button(L("反转连线"), systemImage: "arrow.left.arrow.right") {
                if let command = GraphEditing.reverseEdgeEdit(id: edge.id, in: flow.graph, name: L("反转连线")) {
                    apply(command)
                }
            }
        }
    }

    private func endpointPicker(
        _ title: String, node: String, port: FlowrrKit.Port?, update: @escaping (FlowrrKit.Port) -> Void
    ) -> some View {
        let nodeTitle = (flow.graph.node(node)?.text).flatMap { $0.isEmpty ? nil : $0 } ?? node
        return VStack(alignment: .leading, spacing: 3) {
            Picker(title, selection: Binding(get: { port ?? .auto }, set: update)) {
                Text(L("自动")).tag(FlowrrKit.Port.auto)
                Text(L("上")).tag(FlowrrKit.Port.n)
                Text(L("下")).tag(FlowrrKit.Port.s)
                Text(L("左")).tag(FlowrrKit.Port.w)
                Text(L("右")).tag(FlowrrKit.Port.e)
            }
            Text(nodeTitle)
                .font(.caption)
                .lineLimit(1)
                .foregroundStyle(.secondary)
        }
    }

    private func groupSection(_ group: FlowrrKit.Group) -> some View {
        Section(L("容器")) {
            TextField(L("名称"), text: $draft.text)
                .focused($editingText)
                .onSubmit { commitDraft() }
            Picker(L("类型"), selection: Binding(
                get: { group.kind },
                set: { kind in changeGroup(id: group.id, name: L("修改容器类型")) { $0.kind = kind } }
            )) {
                Text(L("分组")).tag(GroupKind.group)
                Text(L("泳道")).tag(GroupKind.lane)
                Text(L("页面")).tag(GroupKind.frame)
            }
        }
    }

    private func changeEdge(id: String, name: String, _ transform: (inout FlowrrKit.Edge) -> Void) {
        let before = flow.graph
        guard let index = before.edges.firstIndex(where: { $0.id == id }) else { return }
        var after = before
        transform(&after.edges[index])
        if after != before { apply(GraphEdit(name: name, before: before, after: after)) }
    }

    private func changeGroup(id: String, name: String, _ transform: (inout FlowrrKit.Group) -> Void) {
        let before = flow.graph
        guard let index = before.groups.firstIndex(where: { $0.id == id }) else { return }
        var after = before
        transform(&after.groups[index])
        if after != before { apply(GraphEdit(name: name, before: before, after: after)) }
    }

    private func commitDraft() {
        guard let (id, text) = draft.takeChange() else { return }
        if let node = flow.graph.node(id) {
            guard text != node.text else { return }
            let size = TextMeasurer.measure(text: text, for: node)
            apply(SetNodeText(nodeID: id, oldText: node.text, newText: text, oldSize: node.size, newSize: size))
        } else if flow.graph.edges.contains(where: { $0.id == id }) {
            changeEdge(id: id, name: L("编辑连线标签")) { $0.label = text.isEmpty ? nil : text }
        } else {
            changeGroup(id: id, name: L("重命名容器")) { $0.title = text.isEmpty ? nil : text }
        }
    }

    private func syncDraft() {
        draft.load(id: selectedID, text: currentNode?.text ?? currentEdge?.label ?? currentGroup?.title ?? "")
    }

    private func typeLabel(_ type: NodeType) -> String {
        switch type {
        case .process: return L("流程")
        case .decision: return L("判断")
        case .actor: return L("角色")
        case .system: return L("系统")
        case .note: return L("注释")
        }
    }

    private func shapeLabel(_ shape: NodeShape) -> String { L(shape.titleKey) }
}


private struct EndpointLabelField: View {
    let title: String
    let value: String
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $draft)
            .focused($focused)
            .onChange(of: value, initial: true) { draft = value }
            .onChange(of: focused) { _, focused in
                if !focused, draft != value { commit(draft) }
            }
            .onSubmit {
                if draft != value { commit(draft) }
            }
    }
}
