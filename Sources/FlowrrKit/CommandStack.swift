import Foundation

/// 可撤销命令。文本与画布共用同一条栈（PRD §7.8）。
public protocol EditCommand {
    var name: String { get }
    func apply(to document: inout FlowDocument)
    func revert(in document: inout FlowDocument)
}

public struct SetDocumentTitle: EditCommand {
    public let name: String
    private let before: Meta?
    private let after: Meta

    public init(title: String?, in document: FlowDocument, name: String) {
        self.name = name
        before = document.meta
        var metadata = document.meta ?? Meta()
        metadata.title = title
        after = metadata
    }

    public func apply(to document: inout FlowDocument) {
        document.meta = after
    }

    public func revert(in document: inout FlowDocument) {
        document.meta = before
    }
}

public struct SetDocumentTheme: EditCommand {
    public let name: String
    private let before: ThemeID
    private let after: ThemeID

    public init(from before: ThemeID, to after: ThemeID, name: String) {
        self.name = name
        self.before = before
        self.after = after
    }

    public func apply(to document: inout FlowDocument) {
        document.themeId = after
    }

    public func revert(in document: inout FlowDocument) {
        document.themeId = before
    }
}

/// 移动节点（一次拖拽 = 一条命令）。
public struct MoveNodes: EditCommand {
    public let name: String
    public let from: [String: Vec2]
    public let to: [String: Vec2]

    public init(from: [String: Vec2], to: [String: Vec2], name: String = "移动节点") {
        self.name = name
        self.from = from
        self.to = to
    }

    public func apply(to document: inout FlowDocument) {
        Self.set(document: &document, positions: to)
    }

    public func revert(in document: inout FlowDocument) {
        Self.set(document: &document, positions: from)
    }

    private static func set(document: inout FlowDocument, positions: [String: Vec2]) {
        for index in document.graph.nodes.indices {
            let id = document.graph.nodes[index].id
            if let position = positions[id] {
                document.graph.nodes[index].pos = position
            }
        }
    }
}

/// 自建命令栈：只存命令，不存整份文档快照。
public final class CommandStack {
    private let limit: Int
    private(set) var undoStack: [EditCommand] = []
    private(set) var redoStack: [EditCommand] = []

    public init(limit: Int = 200) {
        self.limit = max(limit, 1)
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoName: String? { undoStack.last?.name }
    public var redoName: String? { redoStack.last?.name }

    public func execute(_ command: EditCommand, on document: inout FlowDocument) {
        command.apply(to: &document)
        undoStack.append(command)
        if undoStack.count > limit {
            undoStack.removeFirst(undoStack.count - limit)
        }
        redoStack.removeAll()
    }

    public func undo(on document: inout FlowDocument) {
        guard let command = undoStack.popLast() else { return }
        command.revert(in: &document)
        redoStack.append(command)
    }

    public func redo(on document: inout FlowDocument) {
        guard let command = redoStack.popLast() else { return }
        command.apply(to: &document)
        undoStack.append(command)
    }

    public func removeAll() {
        undoStack.removeAll()
        redoStack.removeAll()
    }
}

/// 编辑节点文本（一次提交 = 一条命令；尺寸随文本重算）。
public struct SetNodeText: EditCommand {
    public let name: String
    public let nodeID: String
    public let oldText: String
    public let newText: String
    public let oldSize: Size2
    public let newSize: Size2

    public init(nodeID: String, oldText: String, newText: String, oldSize: Size2, newSize: Size2) {
        self.name = "编辑文本"
        self.nodeID = nodeID
        self.oldText = oldText
        self.newText = newText
        self.oldSize = oldSize
        self.newSize = newSize
    }

    public func apply(to document: inout FlowDocument) {
        Self.set(
            document: &document,
            nodeID: nodeID,
            text: newText,
            size: newSize,
            deltaX: -TextMeasurer.centeredResizeOffset(from: oldSize, to: newSize)
        )
    }

    public func revert(in document: inout FlowDocument) {
        Self.set(
            document: &document,
            nodeID: nodeID,
            text: oldText,
            size: oldSize,
            deltaX: TextMeasurer.centeredResizeOffset(from: oldSize, to: newSize)
        )
    }

    private static func set(
        document: inout FlowDocument, nodeID: String, text: String, size: Size2, deltaX: Double
    ) {
        guard let index = document.graph.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        document.graph.nodes[index].pos.x += deltaX
        document.graph.nodes[index].text = text
        document.graph.nodes[index].size = size
    }
}

/// 结构性编辑：整体替换 Graph（结构变更用，粒度够用且不易出错）。
public struct GraphEdit: EditCommand {
    public let name: String
    public let before: Graph
    public let after: Graph

    public init(name: String, before: Graph, after: Graph) {
        self.name = name
        self.before = before
        self.after = after
    }

    public func apply(to document: inout FlowDocument) {
        GraphEditing.preserveIDHistory(of: before, replacingWith: after, in: &document)
        document.graph = after
    }

    public func revert(in document: inout FlowDocument) {
        GraphEditing.preserveIDHistory(of: after, replacingWith: before, in: &document)
        document.graph = before
    }
}

public enum GraphOperations {
    public static func movingManually(
        _ positions: [String: Vec2], groupBounds: [String: Rect2] = [:], in graph: Graph
    ) -> Graph {
        var result = graph
        for index in result.nodes.indices {
            let node = result.nodes[index]
            guard let position = positions[node.id], position != node.pos else { continue }
            result.nodes[index].pos = position
            result.nodes[index].pinned = true
        }
        if !groupBounds.isEmpty {
            for index in result.groups.indices {
                let id = result.groups[index].id
                if let bounds = groupBounds[id], result.groups[index].bounds != bounds {
                    result.groups[index].bounds = bounds
                }
            }
        }
        return result
    }

    public static func selectedGraph(_ selection: Set<String>, in graph: Graph) -> Graph {
        let contents = includingGroupContents(selection, in: graph)
        let edges = graph.edges.filter {
            contents.contains($0.id) || (contents.contains($0.from.node) && contents.contains($0.to.node))
        }
        let included = contents.union(edges.flatMap { [$0.from.node, $0.to.node] })
        return Graph(
            nodes: graph.nodes.filter { included.contains($0.id) }.map { node in
                var node = node
                if let parent = node.parent, !included.contains(parent) { node.parent = nil }
                return node
            },
            edges: edges,
            groups: graph.groups.filter { included.contains($0.id) }
        )
    }

    public static func includingGroupContents(_ selection: Set<String>, in graph: Graph) -> Set<String> {
        var included = selection
        let children = Dictionary(graph.groups.map { ($0.id, $0.children) }, uniquingKeysWith: { first, _ in first })
        var remaining = Array(selection)
        while let id = remaining.popLast() {
            for child in children[id] ?? [] where included.insert(child).inserted {
                remaining.append(child)
            }
        }
        return included
    }

    /// 删除节点，并清掉相关连线与组引用。
    public static func deleting(nodeIDs: Set<String>, in graph: Graph) -> Graph {
        var result = graph
        result.nodes.removeAll { nodeIDs.contains($0.id) }
        result.edges.removeAll { nodeIDs.contains($0.from.node) || nodeIDs.contains($0.to.node) }
        for index in result.groups.indices {
            result.groups[index].children.removeAll { nodeIDs.contains($0) }
        }
        return result
    }

    public static func deleting(selection: Set<String>, in graph: Graph) -> Graph {
        let nodeIDs = Set(graph.nodes.map(\.id)).intersection(selection)
        var result = deleting(nodeIDs: nodeIDs, in: GraphGrouping.ungrouping(selection, in: graph))
        result.edges.removeAll { selection.contains($0.id) }
        return result
    }
}

/// 整份文档替换（导入用），撤销恢复原文档。
public struct ReplaceDocument: EditCommand {
    public let name: String
    public let before: FlowDocument
    public let after: FlowDocument

    public init(name: String, before: FlowDocument, after: FlowDocument) {
        self.name = name
        self.before = before
        self.after = after
    }

    public func apply(to document: inout FlowDocument) { document = after }
    public func revert(in document: inout FlowDocument) { document = before }
}
