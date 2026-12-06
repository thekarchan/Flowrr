public enum CanvasTool: Hashable {
    case node(NodeType)
    case connect
    case shape(NodeShape)

    public static let all: [CanvasTool] = [
        .node(.actor), .node(.process), .node(.decision), .node(.system), .node(.note), .connect
    ]

    public var shortcut: String {
        switch self {
        case .node(.actor): "1"
        case .node(.process): "2"
        case .node(.decision): "3"
        case .node(.system): "4"
        case .node(.note): "5"
        case .connect: "C"
        case .shape: ""
        }
    }

    public var isLibraryTool: Bool {
        switch self {
        case .shape: true
        default: false
        }
    }

    public var isDraggable: Bool {
        switch self {
        case .node, .shape: true
        case .connect: false
        }
    }

    public var dragPayload: String? {
        switch self {
        case .node(let type): "flowrr-tool:node:\(type.rawValue)"
        case .shape(let shape): "flowrr-tool:shape:\(shape.rawValue)"
        case .connect: nil
        }
    }

    public static func fromDragPayload(_ raw: String) -> CanvasTool? {
        let prefix = "flowrr-tool:"
        guard raw.hasPrefix(prefix) else { return nil }
        let rest = raw.dropFirst(prefix.count)
        let parts = rest.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "node":
            return NodeType(rawValue: parts[1]).map(CanvasTool.node)
        case "shape":
            return NodeShape(rawValue: parts[1]).map(CanvasTool.shape)
        default:
            return nil
        }
    }

    public var title: String {
        switch self {
        case .node(.process): "流程"
        case .node(.decision): "判断"
        case .node(.actor): "角色"
        case .node(.system): "系统"
        case .node(.note): "注释"
        case .connect: "连线"
        case .shape(let shape): shape.titleKey
        }
    }

    public var intent: CanvasIntent {
        switch self {
        case .node(let type): .place(type)
        case .connect: .connect
        case .shape(let shape): .placeShape(shape)
        }
    }

    var commandID: String {
        switch self {
        case .node(let type): "node.create.\(type.rawValue)"
        case .connect: "edge.connect"
        case .shape(let shape): "node.shape.\(shape.rawValue)"
        }
    }

    var commandTitle: String {
        switch self {
        case .node(.process): "新建流程节点"
        case .node(.decision): "新建判断节点"
        case .node(.actor): "新建角色节点"
        case .node(.system): "新建系统节点"
        case .node(.note): "新建注释"
        case .connect: "连线工具"
        case .shape: title
        }
    }
}
