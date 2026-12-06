import Foundation

/// 不变量检查（PRD §6.3）。打开文件时跑一遍，能修的就修，不能修的进报告。
public struct ValidationIssue: Equatable, CustomStringConvertible {
    public enum Kind: String, Equatable {
        case duplicateID
        case danglingEdge
        case selfLoop
        case missingParent
        case missingGroupChild
        case groupCycle
        case nonPositiveSize
        case offGrid
    }

    public let kind: Kind
    public let detail: String

    public init(kind: Kind, detail: String) {
        self.kind = kind
        self.detail = detail
    }

    public var description: String { "[\(kind.rawValue)] \(detail)" }
}

public enum DocumentValidator {
    static func checkStructure(of document: FlowDocument) throws {
        if let issue = issues(in: document).first(where: {
            $0.kind == .duplicateID || $0.kind == .groupCycle
        }) {
            throw FlowdocError.notADocument(issue.detail)
        }
    }

    public static func issues(in document: FlowDocument) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        let graph = document.graph

        // 重复 id
        var seen = Set<String>()
        for node in graph.nodes where !seen.insert(node.id).inserted {
            let detail = FlowrrStrings.format("validation.duplicateNode", fallback: "节点 id 重复：%@", node.id)
            issues.append(ValidationIssue(kind: .duplicateID, detail: detail))
        }
        for edge in graph.edges where !seen.insert(edge.id).inserted {
            let detail = FlowrrStrings.format("validation.duplicateEdge", fallback: "连线 id 重复：%@", edge.id)
            issues.append(ValidationIssue(kind: .duplicateID, detail: detail))
        }
        for group in graph.groups where !seen.insert(group.id).inserted {
            let detail = FlowrrStrings.format("validation.duplicateGroup", fallback: "组 id 重复：%@", group.id)
            issues.append(ValidationIssue(kind: .duplicateID, detail: detail))
        }

        let nodeIDs = Set(graph.nodes.map(\.id))
        let groupIDs = Set(graph.groups.map(\.id))

        // 边的端点
        for edge in graph.edges {
            if !nodeIDs.contains(edge.from.node) {
                let detail = FlowrrStrings.format("validation.missingSource", fallback: "%1$@ 的起点不存在：%2$@",
                                                  edge.id, edge.from.node)
                issues.append(ValidationIssue(kind: .danglingEdge, detail: detail))
            }
            if !nodeIDs.contains(edge.to.node) {
                let detail = FlowrrStrings.format("validation.missingTarget", fallback: "%1$@ 的终点不存在：%2$@",
                                                  edge.id, edge.to.node)
                issues.append(ValidationIssue(kind: .danglingEdge, detail: detail))
            }
            if edge.from.node == edge.to.node {
                let detail = FlowrrStrings.format("validation.selfLoop", fallback: "%@ 是自环", edge.id)
                issues.append(ValidationIssue(kind: .selfLoop, detail: detail))
            }
        }

        // 归属
        for node in graph.nodes {
            if let parent = node.parent, !groupIDs.contains(parent) {
                let detail = FlowrrStrings.format("validation.missingParent", fallback: "%1$@ 的父组不存在：%2$@",
                                                  node.id, parent)
                issues.append(ValidationIssue(kind: .missingParent, detail: detail))
            }
            if node.size.w <= 0 || node.size.h <= 0 {
                let detail = FlowrrStrings.format("validation.invalidSize", fallback: "%@ 尺寸非正", node.id)
                issues.append(ValidationIssue(kind: .nonPositiveSize, detail: detail))
            }
            if !isOnGrid(node.pos.x) || !isOnGrid(node.pos.y) {
                let detail = FlowrrStrings.format("validation.offGrid", fallback: "%@ 坐标未落在 0.5 网格", node.id)
                issues.append(ValidationIssue(kind: .offGrid, detail: detail))
            }
        }

        // 组子项
        for group in graph.groups {
            for child in group.children where !nodeIDs.contains(child) && !groupIDs.contains(child) {
                let detail = FlowrrStrings.format("validation.missingChild", fallback: "%1$@ 的子项不存在：%2$@",
                                                  group.id, child)
                issues.append(ValidationIssue(kind: .missingGroupChild, detail: detail))
            }
        }

        // A topological walk detects cycles without recursing through user documents.
        var incoming = Dictionary(groupIDs.map { ($0, 0) }, uniquingKeysWith: { first, _ in first })
        var childrenByGroup: [String: [String]] = [:]
        for group in graph.groups {
            let groupChildren = group.children.filter { groupIDs.contains($0) }
            childrenByGroup[group.id, default: []].append(contentsOf: groupChildren)
            for child in groupChildren { incoming[child, default: 0] += 1 }
        }
        var roots = incoming.compactMap { $0.value == 0 ? $0.key : nil }
        while let id = roots.popLast() {
            incoming.removeValue(forKey: id)
            for child in childrenByGroup[id] ?? [] {
                incoming[child, default: 0] -= 1
                if incoming[child] == 0 { roots.append(child) }
            }
        }
        if !incoming.isEmpty {
            let ids = incoming.keys.sorted().prefix(5).joined(separator: "、")
            let detail = FlowrrStrings.format("validation.groupCycle", fallback: "分组归属形成循环，涉及：%@", ids)
            issues.append(ValidationIssue(kind: .groupCycle, detail: detail))
        }

        return issues
    }

    private static func isOnGrid(_ value: Double, step: Double = 0.5) -> Bool {
        abs((value / step).rounded() * step - value) < 0.0001
    }

    /// 自动修复能安全修的项（悬空边 → 删除；缺失父组 → 置空），返回修好的文档与处理说明。
    public static func repair(_ document: FlowDocument) -> (FlowDocument, [String]) {
        var doc = document
        var notes: [String] = []
        let nodeIDs = Set(doc.graph.nodes.map(\.id))
        let groupIDs = Set(doc.graph.groups.map(\.id))

        let before = doc.graph.edges.count
        doc.graph.edges.removeAll { !nodeIDs.contains($0.from.node) || !nodeIDs.contains($0.to.node) || $0.from.node == $0.to.node }
        if doc.graph.edges.count != before {
            notes.append("移除了 \(before - doc.graph.edges.count) 条悬空/自环连线")
        }

        for index in doc.graph.nodes.indices {
            if let parent = doc.graph.nodes[index].parent, !groupIDs.contains(parent) {
                doc.graph.nodes[index].parent = nil
                notes.append("\(doc.graph.nodes[index].id) 的父组不存在，已置空")
            }
        }

        for index in doc.graph.groups.indices {
            let count = doc.graph.groups[index].children.count
            doc.graph.groups[index].children.removeAll { !nodeIDs.contains($0) && !groupIDs.contains($0) }
            if doc.graph.groups[index].children.count != count {
                notes.append("\(doc.graph.groups[index].id) 移除了不存在的子项")
            }
        }

        return (doc, notes)
    }
}
