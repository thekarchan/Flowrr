import Foundation

public enum ShapeCategory: String, CaseIterable {
    case basic, flowchart, logic, annotations

    public var titleKey: String { "library.category.\(rawValue)" }
}

/// 左侧图形库侧边栏的有序分组，按分类顺序展开。
public enum ShapeLibrarySection: Hashable, Identifiable {
    case category(ShapeCategory)

    public static let allCases: [ShapeLibrarySection] =
        ShapeCategory.allCases.map(ShapeLibrarySection.category)

    public var id: String {
        switch self {
        case .category(let category): category.rawValue
        }
    }

    public var titleKey: String {
        switch self {
        case .category(let category): category.titleKey
        }
    }

    public var shapes: [NodeShape] {
        switch self {
        case .category(let category): NodeShape.libraryShapes(in: category)
        }
    }

    public static func decodeCollapsedIDs(from raw: String) -> Set<String> {
        let valid = Set(allCases.map(\.id))
        return Set(raw.split(separator: ",").map(String.init).filter { valid.contains($0) })
    }

    public static func encodeCollapsedIDs(_ ids: Set<String>) -> String {
        let valid = Set(allCases.map(\.id))
        return ids.filter { valid.contains($0) }.sorted().joined(separator: ",")
    }
}

public extension NodeShape {
    var titleKey: String { "library.shape.\(rawValue)" }
    var detailKey: String { titleKey + ".detail" }

    /// 是否为纯文本/文本框类图形（选中时优先展示字体与排版操作条）。
    var isTextShape: Bool {
        switch self {
        case .text, .textBox, .listItem: true
        default: false
        }
    }

    /// 文本驱动尺寸变化时是否固定左边界向右延伸（文本、文本框、列表与注释/标注类图形）。
    var anchorsLeadingOnTextResize: Bool {
        switch self {
        case .text, .textBox, .list, .listItem, .note, .foldedNote, .wedgeCallout: true
        default: false
        }
    }

    static func libraryShapes(in category: ShapeCategory) -> [NodeShape] {
        switch category {
        case .basic: [.rect, .roundRect, .ellipse, .square, .circle, .triangle, .cloud, .cube, .trapezoid]
        case .flowchart:
            [.stadium, .diamond, .predefinedProcess, .data, .preparation, .database, .document,
             .internalStorage, .step, .tape, .card, .storedData, .manualInput, .manualOperation,
             .offPage, .display, .multiDocument, .merge]
        case .logic: [.orGate, .andGate]
        case .annotations:
            [.text, .textBox, .foldedNote, .note, .wedgeCallout, .actor, .container,
             .verticalContainer, .horizontalContainer, .list]
        }
    }

    var placementType: NodeType {
        switch self {
        case .diamond: .decision
        case .actor: .actor
        case .text, .textBox, .listItem, .foldedNote, .note, .wedgeCallout: .note
        case .database, .storedData, .internalStorage, .cube, .container,
             .verticalContainer, .horizontalContainer, .list: .system
        default: .process
        }
    }

    var placementSize: Size2 {
        switch self {
        case .square, .circle, .database, .foldedNote, .card: Size2(w: 88, h: 88)
        case .diamond: Size2(w: 116, h: 58)
        case .tape: Size2(w: 128, h: 88)
        case .actor: Size2(w: 88, h: 136)
        case .offPage, .merge, .triangle, .orGate, .andGate: Size2(w: 100, h: 72)
        case .container: Size2(w: 420, h: 280)
        case .verticalContainer: Size2(w: 300, h: 480)
        case .horizontalContainer: Size2(w: 640, h: 220)
        case .list: Size2(w: 140, h: 110)
        case .textBox, .multiDocument: Size2(w: 150, h: 80)
        case .text, .listItem: Size2(w: 100, h: 38)
        default: Size2(w: 128, h: 64)
        }
    }
}
