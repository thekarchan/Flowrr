import Foundation

/// 命令执行后产生的效果。UI 层负责解释，FlowrrKit 不依赖 SwiftUI/AppKit。
public enum CommandEffect: Equatable {
    case canvas(CanvasIntent)
    case selectAll
    case clearSelection
    case cycleTheme
    case toggleGrid
    case toggleCoordinates
    case present
    case showCheatsheet
}

/// 需要画布（AppKit 视图）执行的动作。
public enum CanvasIntent: Equatable {
    case fit
    case returnToOrigin
    case zoomActual
    case zoomBy(Double)
    case editSelection
    case deleteSelection
    case place(NodeType)
    case placeShape(NodeShape)
    case connect
    case advance
    case clearSelection
    case layout
    case align(AlignAxis)
    case distribute(DistributionAxis)
    case group(GroupKind)
    case ungroup
    case duplicate
}

public enum CommandCategory: String, CaseIterable {
    case create = "创建"
    case edit = "编辑"
    case select = "选择"
    case arrange = "排列"
    case view = "视图"
}

/// 判断命令是否可用所需的最小上下文。
public struct CommandContext: Equatable {
    public var selectionCount: Int
    public var selectedNodeCount: Int
    public var selectedGroupCount: Int
    public var nodeCount: Int
    public var edgeCount: Int

    public init(
        selectionCount: Int = 0, selectedNodeCount: Int? = nil, selectedGroupCount: Int = 0,
        nodeCount: Int = 0, edgeCount: Int = 0
    ) {
        self.selectionCount = selectionCount
        self.selectedNodeCount = selectedNodeCount ?? selectionCount
        self.selectedGroupCount = selectedGroupCount
        self.nodeCount = nodeCount
        self.edgeCount = edgeCount
    }

    public var hasSelection: Bool { selectionCount > 0 }
}

/// 一条命令：面板、菜单、画布单键、速查卡共用同一份数据。
public struct CommandSpec: Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let category: CommandCategory
    /// 画布单键（不含修饰键）。nil 表示只能从面板/菜单触发。
    public let singleKey: String?
    public let isEnabled: (CommandContext) -> Bool
    public let effect: (CommandContext) -> CommandEffect?

    private static let pinyinCache: NSCache<NSString, NSArray> = {
        let cache = NSCache<NSString, NSArray>()
        cache.countLimit = 128
        return cache
    }()

    public init(
        id: String,
        title: String,
        subtitle: String = "",
        category: CommandCategory,
        singleKey: String? = nil,
        isEnabled: @escaping (CommandContext) -> Bool = { _ in true },
        effect: @escaping (CommandContext) -> CommandEffect?
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.category = category
        self.singleKey = singleKey
        self.isEnabled = isEnabled
        self.effect = effect
    }

    public func matches(
        _ query: String,
        localizedTitle: String? = nil,
        localizedCategory: String? = nil
    ) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let candidates = searchableCandidates(
            localizedTitle: localizedTitle,
            localizedCategory: localizedCategory
        )

        let normalizedQuery = Self.normalize(trimmed)
        let compactQuery = normalizedQuery.filter { !$0.isWhitespace }
        if !compactQuery.isEmpty, Self.matchesAny(compactQuery, in: candidates) {
            return true
        }

        let tokens = normalizedQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return true }
        return tokens.allSatisfy { token in
            Self.matchesAny(token, in: candidates)
        }
    }

    private func searchableCandidates(
        localizedTitle: String?,
        localizedCategory: String?
    ) -> [String] {
        var raw: [String] = [title, category.rawValue, id]
        if let localizedTitle, localizedTitle != title {
            raw.append(localizedTitle)
        }
        if let localizedCategory, localizedCategory != category.rawValue {
            raw.append(localizedCategory)
        }
        if !subtitle.isEmpty {
            raw.append(subtitle)
            raw.append(contentsOf: Self.shortcutAliases(for: subtitle))
        }

        var normalized = raw.map(Self.normalize)
        normalized.append(contentsOf: Self.pinyin(for: title))
        normalized.append(contentsOf: Self.pinyin(for: category.rawValue))
        return normalized.filter { !$0.isEmpty }
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    private static func matchesAny(_ token: String, in candidates: [String]) -> Bool {
        for candidate in candidates {
            if candidate.contains(token) || isSubsequence(token, of: candidate) {
                return true
            }
        }
        return false
    }

    private static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
        guard !needle.isEmpty else { return true }
        var needleIndex = needle.startIndex
        for char in haystack {
            if char == needle[needleIndex] {
                needleIndex = needle.index(after: needleIndex)
                if needleIndex == needle.endIndex {
                    return true
                }
            }
        }
        return false
    }

    private static func shortcutAliases(for shortcut: String) -> [String] {
        let replacements: [(String, [String])] = [
            ("⌘", ["cmd", "command"]),
            ("⇧", ["shift"]),
            ("⌥", ["opt", "option", "alt"]),
            ("⌃", ["ctrl", "control"]),
            ("⏎", ["return", "enter"]),
            ("⌫", ["delete", "backspace"]),
        ]
        var expanded = [shortcut]
        var spaceParts: [String] = []
        var plusParts: [String] = []
        var compact = ""

        for ch in shortcut {
            let s = String(ch)
            if let match = replacements.first(where: { $0.0 == s }) {
                spaceParts.append(match.1.joined(separator: " "))
                plusParts.append(match.1[0])
                compact.append(match.1[0])
            } else {
                spaceParts.append(s)
                plusParts.append(s)
                compact.append(s)
            }
        }

        let spaced = spaceParts.joined(separator: " ")
        let plussed = plusParts.joined(separator: "+")
        if spaced != shortcut { expanded.append(spaced) }
        if plussed != shortcut { expanded.append(plussed) }
        if compact != shortcut { expanded.append(compact) }
        return expanded
    }

    private static func pinyin(for text: String) -> [String] {
        let key = text as NSString
        if let cached = Self.pinyinCache.object(forKey: key) as? [String] { return cached }
        let syllables = (text.applyingTransform(.mandarinToLatin, reverse: false) ?? "")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split { !$0.isLetter }
        let tokens = [syllables.joined(), String(syllables.compactMap(\.first))]
        Self.pinyinCache.setObject(tokens as NSArray, forKey: key)
        return tokens
    }
}

/// 快捷键速查卡中的一个分类分组。
public struct CheatsheetSection: Identifiable {
    public let category: CommandCategory
    public let commands: [CommandSpec]

    public var id: CommandCategory { category }

    public init(category: CommandCategory, commands: [CommandSpec]) {
        self.category = category
        self.commands = commands
    }
}

/// 全局命令表。新增命令只改这里。
public enum CommandRegistry {
    public static let all: [CommandSpec] = CanvasTool.all.map { tool in
        CommandSpec(
            id: tool.commandID, title: tool.commandTitle, subtitle: tool.shortcut,
            category: .create, singleKey: tool.shortcut.lowercased()
        ) { _ in .canvas(tool.intent) }
    } + [
        CommandSpec(
            id: "view.fit", title: "适应画布", subtitle: "⇧⌘1", category: .view
        ) { _ in
            .canvas(.fit)
        },
        CommandSpec(
            id: "view.returnToOrigin", title: "回到坐标原点", subtitle: "⇧⌘0", category: .view
        ) { _ in
            .canvas(.returnToOrigin)
        },
        CommandSpec(id: "view.actual", title: "实际大小", subtitle: "⌘0", category: .view) { _ in
            .canvas(.zoomActual)
        },
        CommandSpec(id: "view.zoomIn", title: "放大画布", subtitle: "⌘+", category: .view) { _ in
            .canvas(.zoomBy(1.25))
        },
        CommandSpec(id: "view.zoomOut", title: "缩小画布", subtitle: "⌘-", category: .view) { _ in
            .canvas(.zoomBy(0.8))
        },
        CommandSpec(id: "view.toggleGrid", title: "显示或隐藏网格", category: .view) { _ in
            .toggleGrid
        },
        CommandSpec(id: "view.toggleCoordinates", title: "显示或隐藏坐标", category: .view) { _ in
            .toggleCoordinates
        },
        CommandSpec(id: "view.present", title: "全屏预览", subtitle: "⇧⌘F", category: .view) { _ in
            .present
        },
        CommandSpec(id: "help.cheatsheet", title: "快捷键速查", subtitle: "⌘/", category: .view) { _ in
            .showCheatsheet
        },
        CommandSpec(
            id: "node.edit", title: "编辑所选文本", subtitle: "⏎", category: .edit,
            singleKey: "\r",
            isEnabled: { $0.selectionCount == 1 }
        ) { _ in
            .canvas(.editSelection)
        },
        CommandSpec(
            id: "node.advance", title: "续写下一个节点", subtitle: "Tab", category: .create,
            singleKey: "\t"
        ) { _ in
            .canvas(.advance)
        },
        CommandSpec(
            id: "node.delete", title: "删除所选", subtitle: "⌫", category: .edit,
            singleKey: "\u{7f}",
            isEnabled: { $0.hasSelection }
        ) { _ in
            .canvas(.deleteSelection)
        },
        CommandSpec(
            id: "group.create", title: "新建分组", subtitle: "⌘G", category: .create,
            singleKey: "g", isEnabled: { $0.selectedNodeCount > 0 }
        ) { _ in
            .canvas(.group(.group))
        },
        CommandSpec(id: "group.lane", title: "新建泳道", category: .create,
                    isEnabled: { $0.selectedNodeCount > 0 }) { _ in
            .canvas(.group(.lane))
        },
        CommandSpec(id: "group.frame", title: "新建页面", category: .create,
                    isEnabled: { $0.selectedNodeCount > 0 }) { _ in
            .canvas(.group(.frame))
        },
        CommandSpec(id: "group.ungroup", title: "取消分组", subtitle: "⇧⌘G", category: .edit,
                    isEnabled: { $0.selectedGroupCount > 0 }) { _ in
            .canvas(.ungroup)
        },
        CommandSpec(id: "edit.duplicate", title: "复制所选对象", subtitle: "⌘D", category: .edit,
                    isEnabled: { $0.hasSelection }) { _ in
            .canvas(.duplicate)
        },
        CommandSpec(
            id: "arrange.layout", title: "整理布局", subtitle: "⌘L", category: .arrange,
            isEnabled: { $0.nodeCount >= 2 }
        ) { _ in
            .canvas(.layout)
        },
        CommandSpec(
            id: "arrange.align.left", title: "左对齐", category: .arrange,
            isEnabled: { $0.selectedNodeCount >= 2 }
        ) { _ in
            .canvas(.align(.left))
        },
        CommandSpec(
            id: "arrange.align.centerX", title: "水平居中", category: .arrange,
            isEnabled: { $0.selectedNodeCount >= 2 }
        ) { _ in
            .canvas(.align(.centerX))
        },
        CommandSpec(
            id: "arrange.align.right", title: "右对齐", category: .arrange,
            isEnabled: { $0.selectedNodeCount >= 2 }
        ) { _ in
            .canvas(.align(.right))
        },
        CommandSpec(
            id: "arrange.align.top", title: "顶对齐", category: .arrange,
            isEnabled: { $0.selectedNodeCount >= 2 }
        ) { _ in
            .canvas(.align(.top))
        },
        CommandSpec(
            id: "arrange.align.centerY", title: "垂直居中", category: .arrange,
            isEnabled: { $0.selectedNodeCount >= 2 }
        ) { _ in
            .canvas(.align(.centerY))
        },
        CommandSpec(
            id: "arrange.align.bottom", title: "底对齐", category: .arrange,
            isEnabled: { $0.selectedNodeCount >= 2 }
        ) { _ in
            .canvas(.align(.bottom))
        },
        CommandSpec(
            id: "arrange.distribute.horizontal", title: "水平等距", category: .arrange,
            isEnabled: { $0.selectedNodeCount >= 3 }
        ) { _ in
            .canvas(.distribute(.horizontal))
        },
        CommandSpec(
            id: "arrange.distribute.vertical", title: "垂直等距", category: .arrange,
            isEnabled: { $0.selectedNodeCount >= 3 }
        ) { _ in
            .canvas(.distribute(.vertical))
        },
        CommandSpec(
            id: "selection.clear", title: "取消选择", subtitle: "Esc", category: .select,
            singleKey: "\u{1b}"
        ) { _ in
            .canvas(.clearSelection)
        },
        CommandSpec(
            id: "select.all", title: "全选节点", subtitle: "⌘A", category: .select,
            isEnabled: { $0.nodeCount > 0 }
        ) { _ in
            .selectAll
        },
        CommandSpec(
            id: "theme.next", title: "切换画布主题", subtitle: "", category: .view
        ) { _ in
            .cycleTheme
        }
    ]

    public static func command(id: String) -> CommandSpec? {
        all.first { $0.id == id }
    }

    /// 画布单键查表（调用方负责先过滤修饰键）。
    public static func command(forSingleKey key: String) -> CommandSpec? {
        all.first { $0.singleKey == key.lowercased() }
    }

    public static func available(in context: CommandContext) -> [CommandSpec] {
        all.filter { $0.isEnabled(context) }
    }

    /// 按分类返回快捷键速查卡的匹配项（仅包含有快捷键的命令，自动省略空分组）。
    public static func cheatsheetSections(
        matching query: String = "",
        localizedTitle: (CommandSpec) -> String = \.title,
        localizedCategory: (CommandCategory) -> String = \.rawValue
    ) -> [CheatsheetSection] {
        CommandCategory.allCases.compactMap { category in
            let categoryName = localizedCategory(category)
            let specs = all.filter {
                $0.category == category
                    && !$0.subtitle.isEmpty
                    && $0.matches(
                        query,
                        localizedTitle: localizedTitle($0),
                        localizedCategory: categoryName
                    )
            }
            return specs.isEmpty ? nil : CheatsheetSection(category: category, commands: specs)
        }
    }

    /// 同一单键被注册两次时返回冲突的键（测试用）。
    public static func duplicateSingleKeys() -> [String] {
        var seen = Set<String>()
        var duplicates: [String] = []
        for spec in all {
            guard let key = spec.singleKey else { continue }
            if !seen.insert(key).inserted { duplicates.append(key) }
        }
        return duplicates
    }
}
