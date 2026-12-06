import Foundation

// MARK: - 枚举

public enum ThemeID: String, Codable, CaseIterable {
    case mono, paper, contrast

    public static let fallback: ThemeID = .mono
}

public enum NodeType: String, Codable, CaseIterable {
    case process, decision, actor, system, note
}

public enum NodeShape: String, Codable, CaseIterable {
    case roundRect, rect, diamond, ellipse, stadium, note
    case square, circle, triangle, cloud, cube, trapezoid
    case predefinedProcess, data, preparation, database, document, internalStorage
    case step, tape, foldedNote, card, wedgeCallout, actor, orGate, andGate, storedData
    case container, verticalContainer, horizontalContainer, list, listItem, text, textBox
    case manualInput, manualOperation, offPage, display, multiDocument, merge

    // The v1 shape enum is frozen. Older readers use this fallback and preserve style.
    var legacyFallback: Self {
        switch self {
        case .roundRect, .rect, .diamond, .ellipse, .stadium, .note: self
        case .circle, .cloud, .database: .ellipse
        case .foldedNote, .wedgeCallout: .note
        default: .rect
        }
    }

    var isExtended: Bool { legacyFallback != self }
}

public enum WidthMode: String, Codable, CaseIterable {
    case auto, fixed, minmax
}

public enum EdgeKind: String, Codable, CaseIterable {
    case straight, orthogonal
}

public enum ArrowStyle: String, Codable, CaseIterable {
    case end, both, none
}

public enum GroupKind: String, Codable, CaseIterable {
    case group, lane, frame
}

public enum LayoutEngine: String, Codable, CaseIterable {
    case manual, layered, tree
}

public enum LayoutDirection: String, Codable, CaseIterable {
    case TB, LR
}

public enum Port: String, Codable, CaseIterable {
    case n, s, e, w, auto
}

// MARK: - 文档结构

public struct Meta: Codable, Equatable {
    public var title: String?
    public var createdAt: String?

    public init(title: String? = nil, createdAt: String? = nil) {
        self.title = title
        self.createdAt = createdAt
    }
}

public enum NodeColor: String, CaseIterable, Codable, Equatable {
    case `default`
    case slate
    case blue
    case green
    case amber
    case red
    case purple
}

public struct LayoutSpec: Codable, Equatable {
    public var engine: LayoutEngine?
    public var direction: LayoutDirection?
    public var spacing: Double?

    public init(engine: LayoutEngine? = nil, direction: LayoutDirection? = nil, spacing: Double? = nil) {
        self.engine = engine
        self.direction = direction
        self.spacing = spacing
    }

    public static let manual = LayoutSpec(engine: .manual, direction: .TB)
}

public struct Node: Codable, Equatable, Identifiable {
    public var id: String
    public var type: NodeType
    private var legacyShape: NodeShape?
    private static let shapeStyleKey = "app.flowrr.shape"
    private static let colorStyleKey = "app.flowrr.color"
    private static let customColorStyleKey = "app.flowrr.customColor"

    private enum CodingKeys: String, CodingKey {
        case id, type, text, pos, size, widthMode, parent, pinned, style, meta
        case legacyShape = "shape"
    }

    public var shape: NodeShape? {
        get {
            style?[Self.shapeStyleKey]?.stringValue.flatMap(NodeShape.init(rawValue:)) ?? legacyShape
        }
        set {
            legacyShape = newValue?.legacyFallback
            if let newValue, newValue.isExtended {
                var values = style ?? [:]
                values[Self.shapeStyleKey] = .string(newValue.rawValue)
                style = values
            } else if style?.removeValue(forKey: Self.shapeStyleKey) != nil, style?.isEmpty == true {
                style = nil
            }
        }
    }
    public var nodeColor: NodeColor {
        get {
            style?[Self.colorStyleKey]?.stringValue.flatMap(NodeColor.init(rawValue:)) ?? .default
        }
        set {
            style?.removeValue(forKey: Self.customColorStyleKey)
            if newValue == .default {
                style?.removeValue(forKey: Self.colorStyleKey)
                if style?.isEmpty == true { style = nil }
            } else {
                var values = style ?? [:]
                values[Self.colorStyleKey] = .string(newValue.rawValue)
                style = values
            }
        }
    }

    /// 用户自定义填充色（#RRGGBB），存储在 style 扩展字段中以保持 flowdoc v1 兼容。
    public var customColorHex: String? {
        get {
            guard let raw = style?[Self.customColorStyleKey]?.stringValue else { return nil }
            return Self.normalizedHex(raw)
        }
        set {
            if let newValue, let normalized = Self.normalizedHex(newValue) {
                var values = style ?? [:]
                values.removeValue(forKey: Self.colorStyleKey)
                values[Self.customColorStyleKey] = .string(normalized)
                style = values
            } else {
                style?.removeValue(forKey: Self.customColorStyleKey)
                if style?.isEmpty == true { style = nil }
            }
        }
    }

    private static func normalizedHex(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        let digits = trimmed.dropFirst()
        guard digits.count == 6, UInt32(digits, radix: 16) != nil else { return nil }
        return "#\(digits.uppercased())"
    }

    public var text: String
    public var pos: Vec2
    public var size: Size2
    public var widthMode: WidthMode?
    public var parent: String?
    public var pinned: Bool?
    public var style: [String: JSONValue]?
    public var meta: [String: JSONValue]?

    public init(
        id: String,
        type: NodeType,
        shape: NodeShape? = nil,
        text: String,
        pos: Vec2,
        size: Size2,
        widthMode: WidthMode? = nil,
        parent: String? = nil,
        pinned: Bool? = nil,
        style: [String: JSONValue]? = nil,
        meta: [String: JSONValue]? = nil
    ) {
        self.id = id
        self.type = type
        self.legacyShape = nil
        self.text = text
        self.pos = pos
        self.size = size
        self.widthMode = widthMode
        self.parent = parent
        self.pinned = pinned
        self.style = style
        self.meta = meta
        if let shape { self.shape = shape }
    }

    /// 未显式指定形状时，由语义类型推导。
    public var effectiveShape: NodeShape {
        if let shape { return shape }
        switch type {
        case .decision: return .diamond
        case .actor: return .stadium
        case .note: return .note
        case .system: return .rect
        case .process: return .roundRect
        }
    }

    public var rect: Rect2 { Rect2(x: pos.x, y: pos.y, w: size.w, h: size.h) }
}

public struct Endpoint: Codable, Equatable {
    public var node: String
    public var port: Port?

    public init(node: String, port: Port? = nil) {
        self.node = node
        self.port = port
    }
}

public struct Edge: Codable, Equatable, Identifiable {
    public var id: String
    public var from: Endpoint
    public var to: Endpoint
    public var label: String?
    public var kind: EdgeKind?
    public var arrow: ArrowStyle?
    public var style: [String: JSONValue]?

    public init(
        id: String,
        from: Endpoint,
        to: Endpoint,
        label: String? = nil,
        kind: EdgeKind? = nil,
        arrow: ArrowStyle? = nil,
        style: [String: JSONValue]? = nil
    ) {
        self.id = id
        self.from = from
        self.to = to
        self.label = label
        self.kind = kind
        self.arrow = arrow
        self.style = style
    }

    public var effectiveKind: EdgeKind { kind ?? .orthogonal }
    public var effectiveArrow: ArrowStyle { arrow ?? .end }
}

public struct Group: Codable, Equatable, Identifiable {
    public var id: String
    public var kind: GroupKind
    public var title: String?
    public var children: [String]
    public var bounds: Rect2?

    public init(
        id: String,
        kind: GroupKind,
        title: String? = nil,
        children: [String],
        bounds: Rect2? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.children = children
        self.bounds = bounds
    }
}

public struct Graph: Codable, Equatable {
    public var nodes: [Node]
    public var edges: [Edge]
    public var groups: [Group]

    public init(nodes: [Node] = [], edges: [Edge] = [], groups: [Group] = []) {
        self.nodes = nodes
        self.edges = edges
        self.groups = groups
    }

    public func node(_ id: String) -> Node? { nodes.first { $0.id == id } }

    public var nodesByID: [String: Node] {
        Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public var indexOfNode: [String: Int] {
        Dictionary(nodes.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

public struct Presentation: Codable, Equatable {
    public var order: [String]?
    public var notes: [String: String]?

    public init(order: [String]? = nil, notes: [String: String]? = nil) {
        self.order = order
        self.notes = notes
    }
}

public struct ImportInfo: Codable, Equatable {
    public var format: String
    public var sourceName: String?
    public var asset: String?

    public init(format: String, sourceName: String? = nil, asset: String? = nil) {
        self.format = format
        self.sourceName = sourceName
        self.asset = asset
    }
}

// MARK: - 根文档

public struct FlowDocument: Codable, Equatable {
    public var version: Int
    public var id: UUID
    public var meta: Meta?
    public var themeId: ThemeID
    public var layout: LayoutSpec?
    public var graph: Graph
    public var presentation: Presentation?
    public var importInfo: ImportInfo?
    /// 文档的显式扩展数据。
    public var ext: [String: JSONValue]
    var unknownFields: [String: JSONValue] = [:]

    public init(
        version: Int = 1,
        id: UUID = UUID(),
        meta: Meta? = nil,
        themeId: ThemeID = .mono,
        layout: LayoutSpec? = .manual,
        graph: Graph = Graph(),
        presentation: Presentation? = nil,
        importInfo: ImportInfo? = nil,
        ext: [String: JSONValue] = [:]
    ) {
        self.version = version
        self.id = id
        self.meta = meta
        self.themeId = themeId
        self.layout = layout
        self.graph = graph
        self.presentation = presentation
        self.importInfo = importInfo
        self.ext = ext
    }

    private enum CodingKeys: String, CodingKey {
        case version, id, meta, themeId, layout, graph, presentation, ext
        case importInfo = "import"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        meta = try container.decodeIfPresent(Meta.self, forKey: .meta)
        let rawTheme = try container.decodeIfPresent(String.self, forKey: .themeId) ?? ThemeID.fallback.rawValue
        themeId = ThemeID(rawValue: rawTheme) ?? .fallback
        layout = try container.decodeIfPresent(LayoutSpec.self, forKey: .layout)
        graph = try container.decodeIfPresent(Graph.self, forKey: .graph) ?? Graph()
        presentation = try container.decodeIfPresent(Presentation.self, forKey: .presentation)
        importInfo = try container.decodeIfPresent(ImportInfo.self, forKey: .importInfo)
        ext = try container.decodeIfPresent([String: JSONValue].self, forKey: .ext) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(meta, forKey: .meta)
        try container.encode(themeId, forKey: .themeId)
        try container.encodeIfPresent(layout, forKey: .layout)
        try container.encode(graph, forKey: .graph)
        try container.encodeIfPresent(presentation, forKey: .presentation)
        try container.encodeIfPresent(importInfo, forKey: .importInfo)
        try container.encode(ext, forKey: .ext)
    }

    /// 写盘前把几何值量化到 0.5pt。
    public func quantized(_ step: Double = 0.5) -> FlowDocument {
        var copy = self
        copy.graph.nodes = graph.nodes.map { node in
            var node = node
            node.pos = node.pos.quantized(step)
            node.size = node.size.quantized(step)
            return node
        }
        copy.graph.groups = graph.groups.map { group in
            var group = group
            group.bounds = group.bounds?.quantized(step)
            return group
        }
        return copy
    }
}

// MARK: - 内容包围盒

public extension FlowDocument {
    /// 内容包围盒（无内容时给一个默认画布）。
    var contentBounds: CGRect {
        var rects: [CGRect] = graph.nodes.map { $0.rect.cgRect }
        rects += GraphGrouping.bounds(in: graph).values
        guard var union = rects.first else {
            return CGRect(x: 0, y: 0, width: 800, height: 600)
        }
        for rect in rects.dropFirst() {
            union = union.union(rect)
        }
        return union
    }
}
