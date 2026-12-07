import AppKit
import Compression
import CryptoKit
import Foundation

public struct ImportIssue: Equatable, Sendable {
    public let message: String
    public let nodeID: String?
}

public struct ImportReport: Equatable, Sendable {
    public var format: String
    public var nodeCount: Int
    public var edgeCount: Int
    public var groupCount: Int
    public var notices: [String]
    public var issues: [ImportIssue]
    public var warnings: [String] { notices + issues.map(\.message) }

    public var summary: String {
        FlowrrStrings.format("import.summary", fallback: "%1$@：%2$ld 节点 / %3$ld 连线 / %4$ld 分组",
                             format, nodeCount, edgeCount, groupCount)
    }
}

public struct ImportedDocument {
    public var document: FlowDocument
    public var report: ImportReport
    fileprivate var source: (name: String, data: Data)?

    init(document: FlowDocument, report: ImportReport) {
        self.document = document
        self.report = report
    }

    public func sourceFiles() -> [String: FileWrapper] {
        guard let source else { return [:] }
        return [FlowdocPackage.assetsDirectoryName: FileWrapper(directoryWithFileWrappers: [
            source.name: FileWrapper(regularFileWithContents: source.data)
        ])]
    }
}

public enum ImportError: LocalizedError {
    case compressed
    case unreadable(String)
    case empty

    public var errorDescription: String? {
        switch self {
        case .compressed:
            return FlowrrStrings.text("该 .drawio 使用了压缩格式。请在 draw.io 的「文件 → 属性」里关闭压缩后重试。")
        case .unreadable(let reason):
            return FlowrrStrings.format("import.error", fallback: "无法解析 draw.io 文件：%@", reason)
        case .empty:
            return FlowrrStrings.text("文件里没有可导入的图形")
        }
    }
}

/// draw.io（mxGraph XML）首页子集，保留普通层级、坐标和连线。
public enum DrawioImporter {
    public static func importDocument(from data: Data, sourceName: String? = nil) throws -> ImportedDocument {
        var parser = DrawioXMLParser()
        var xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse() else {
            throw ImportError.unreadable(parser.failureReason ?? FlowrrStrings.text("XML 解析失败"))
        }

        let pageCount = parser.pageCount
        var wasCompressed = false
        // 压缩形态：`<diagram>` 里是 base64(deflateRaw(encodeURIComponent(xml)))
        // 老版本 draw.io 不写 compressed="true"，只能靠"有文本、无单元格"判断。
        if parser.cells.isEmpty, let payload = parser.firstDiagramText?.trimmingCharacters(in: .whitespacesAndNewlines), !payload.isEmpty {
            guard let inflated = DrawioInflate.decode(payload) else {
                // 明确标了 compressed 却解不开：提示用户关压缩；否则视为损坏
                throw parser.compressed ? ImportError.compressed
                    : ImportError.unreadable(FlowrrStrings.text("压缩内容解压失败"))
            }
            let wrapped = "<mxfile><diagram>\(inflated)</diagram></mxfile>"
            let second = DrawioXMLParser()
            let secondXML = XMLParser(data: Data(wrapped.utf8))
            secondXML.delegate = second
            guard secondXML.parse(), !second.cells.isEmpty else {
                throw ImportError.unreadable(FlowrrStrings.text("解压后仍无图形"))
            }
            parser = second
            xml = secondXML
            wasCompressed = true
        }

        guard !parser.cells.isEmpty else { throw ImportError.empty }
        var result = try build(from: parser, pageCount: pageCount, wasCompressed: wasCompressed)
        if let sourceName {
            let name = (sourceName as NSString).lastPathComponent
            result.document.meta?.title = (name as NSString).deletingPathExtension
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            result.document.ext["app.flowrr.importSHA256"] = .string(hash)
            if data.count <= 1_048_576 {
                let assetName = "\(hash).drawio"
                result.document.importInfo = ImportInfo(format: "drawio", sourceName: name,
                                                        asset: "assets/\(assetName)")
                result.source = (assetName, data)
            } else {
                result.document.importInfo = ImportInfo(format: "drawio", sourceName: name)
                result.report.notices.append(FlowrrStrings.text("原文件超过 1 MiB，已记录文件名和 SHA-256。"))
            }
        }
        return result
    }

    // MARK: 组装

    private static func build(from parser: DrawioXMLParser, pageCount: Int, wasCompressed: Bool) throws -> ImportedDocument {
        var notices: [String] = []
        var issues: [ImportIssue] = []
        if wasCompressed {
            notices.append(FlowrrStrings.text("文件使用 draw.io 压缩格式，已自动解压"))
        }
        if pageCount > 1 {
            notices.append(FlowrrStrings.format("import.pages", fallback: "文件有 %ld 页，仅导入第 1 页", pageCount))
        }

        typealias Cell = DrawioXMLParser.RawCell
        var byID: [String: Cell] = [:]
        let cells = parser.cells.filter { cell in
            guard let id = cell.id else { return false }
            guard byID[id] == nil else {
                let message = FlowrrStrings.format("import.duplicate", fallback: "跳过重复的 draw.io ID %@。", id)
                issues.append(ImportIssue(message: message, nodeID: nil))
                return false
            }
            byID[id] = cell
            return true
        }

        func ancestors(of cell: Cell) -> [Cell] {
            var chain: [Cell] = []
            var seen = Set([cell.id].compactMap { $0 })
            var parentID = cell.parent
            while let pid = parentID, pid != "0", pid != "1" {
                guard let parent = byID[pid] else { break }
                guard seen.insert(pid).inserted else {
                    let message = FlowrrStrings.format("import.cycle", fallback: "draw.io 对象 %@ 的分组循环已断开。",
                                                      cell.id ?? "")
                    issues.append(ImportIssue(message: message, nodeID: nil))
                    return []
                }
                chain.append(parent)
                parentID = parent.parent
            }
            return chain
        }

        func absoluteOrigin(of cell: Cell, ancestry: [Cell]) -> Vec2 {
            let origin = ancestry.reduce(Vec2(x: cell.x ?? 0, y: cell.y ?? 0)) { point, parent in
                point + Vec2(x: parent.x ?? 0, y: parent.y ?? 0)
            }
            return origin.quantized()
        }

        var nodes: [Node] = []
        var idMap: [String: String] = [:]
        let vertices = cells.filter { $0.isVertex && $0.id != "0" && $0.id != "1" && $0.parent != "0" }
        let groupCells = vertices.compactMap { cell -> (Cell, GroupKind)? in
            guard let kind = groupKind(cell.style) else { return nil }
            return (cell, kind)
        }
        let groupIDs = Dictionary(uniqueKeysWithValues: groupCells.enumerated().compactMap { index, entry in
            entry.0.id.map { ($0, "g\(index + 1)") }
        })
        var members: [String: [String]] = [:]
        var groups: [Group] = []
        for (cell, kind) in groupCells {
            guard let oldID = cell.id, let id = groupIDs[oldID] else { continue }
            let chain = ancestors(of: cell)
            let pos = absoluteOrigin(of: cell, ancestry: chain)
            let bounds = cell.w.flatMap { width in
                cell.h.map { Rect2(x: pos.x, y: pos.y, w: width.quantizedSafe(), h: $0.quantizedSafe()) }
            }
            let title = plainText(cell.value)
            groups.append(Group(id: id, kind: kind, title: title.isEmpty ? nil : title, children: [], bounds: bounds))
            if let parent = chain.compactMap({ $0.id.flatMap { groupIDs[$0] } }).first {
                members[parent, default: []].append(id)
            }
        }

        for cell in vertices {
            guard let oldID = cell.id, groupIDs[oldID] == nil else { continue }
            guard cell.w != nil || cell.h != nil else {
                let message = FlowrrStrings.format("import.noSize", fallback: "跳过缺少尺寸的 draw.io 节点 %@。", oldID)
                issues.append(ImportIssue(message: message, nodeID: nil))
                continue
            }
            let text = plainText(cell.value)
            let newID = "n\(nodes.count + 1)"
            idMap[oldID] = newID
            let chain = ancestors(of: cell)
            let parent = chain.compactMap { $0.id.flatMap { groupIDs[$0] } }.first
            let hasW = cell.w.map { $0 > 0 } ?? false
            let hasH = cell.h.map { $0 > 0 } ?? false
            let fallbackSize = (hasW && hasH) ? Size2(w: 0, h: 0) : TextMeasurer.measure(text: text)
            let shape = mapShape(cell.style)
            let node = Node(
                id: newID,
                type: mapType(cell.style),
                shape: shape,
                text: text,
                pos: absoluteOrigin(of: cell, ancestry: chain),
                size: Size2(
                    w: (hasW ? cell.w! : fallbackSize.w).quantizedSafe(),
                    h: (hasH ? cell.h! : fallbackSize.h).quantizedSafe()
                ),
                widthMode: .fixed,
                parent: parent
            )
            nodes.append(node)
            if let parent { members[parent, default: []].append(newID) }
            if (cell.value ?? "").contains("<") {
                let message = FlowrrStrings.format("import.html", fallback: "%@ 的 HTML 样式已转为纯文本。", newID)
                issues.append(ImportIssue(message: message, nodeID: newID))
            }
            if (cell.style ?? "").localizedCaseInsensitiveContains("image") {
                let message = FlowrrStrings.format("import.image", fallback: "%@ 的图片已降级为普通节点。", newID)
                issues.append(ImportIssue(message: message, nodeID: newID))
            }
        }
        for index in groups.indices {
            groups[index].children = members[groups[index].id] ?? []
        }

        var edges: [Edge] = []
        let sourceIDs = Dictionary(uniqueKeysWithValues: idMap.map { ($0.value, $0.key) })
        for cell in cells where cell.isEdge {
            // 单端连线：用 geometry 里的端点坐标就近吸附到形状
            var sourceOld = cell.source
            var targetOld = cell.target
            let offset = absoluteOrigin(of: cell, ancestry: ancestors(of: cell))
            if sourceOld == nil, let point = cell.sourcePoint {
                sourceOld = nearestVertex(to: Vec2(x: point.0, y: point.1) + offset, among: nodes)
                    .flatMap { sourceIDs[$0] }
            }
            if targetOld == nil, let point = cell.targetPoint {
                targetOld = nearestVertex(to: Vec2(x: point.0, y: point.1) + offset, among: nodes)
                    .flatMap { sourceIDs[$0] }
            }
            guard let source = sourceOld, let target = targetOld,
                  let from = idMap[source], let to = idMap[target], from != to else {
                let nodeID = sourceOld.flatMap { idMap[$0] } ?? targetOld.flatMap { idMap[$0] }
                let message = FlowrrStrings.format("import.edgeSkipped",
                    fallback: "跳过无法连接两个节点的 draw.io 连线 %@。", cell.id ?? "")
                issues.append(ImportIssue(message: message, nodeID: nodeID))
                continue
            }
            let id = "e\(edges.count + 1)"
            if cell.source == nil || cell.target == nil {
                let message = FlowrrStrings.format("import.inferredEndpoint", fallback: "%@ 的缺失端点已按位置补全。", id)
                issues.append(ImportIssue(message: message, nodeID: from))
            }
            let label = plainText(cell.value)
            if (cell.value ?? "").contains("<") {
                let message = FlowrrStrings.format("import.edgeHTML", fallback: "%@ 的 HTML 标签已转为纯文本。", id)
                issues.append(ImportIssue(message: message, nodeID: from))
            }
            edges.append(
                Edge(
                    id: id,
                    from: Endpoint(node: from, port: .auto),
                    to: Endpoint(node: to, port: .auto),
                    label: label.isEmpty ? nil : label,
                    kind: .orthogonal
                )
            )
        }

        guard !nodes.isEmpty || !groups.isEmpty else { throw ImportError.empty }
        if nodes.count > 100 {
            notices.append(FlowrrStrings.format("import.large", fallback: "此图有 %ld 个节点，超过 Flowrr 的 100 节点性能目标。",
                                                nodes.count))
        }

        let document = FlowDocument(
            meta: Meta(title: FlowrrStrings.text("导入的 draw.io 图"), createdAt: ISO8601DateFormatter().string(from: Date())),
            themeId: .mono,
            layout: .manual,
            graph: Graph(nodes: nodes, edges: edges, groups: groups)
        )

        return ImportedDocument(
            document: document,
            report: ImportReport(
                format: "draw.io",
                nodeCount: nodes.count,
                edgeCount: edges.count,
                groupCount: groups.count,
                notices: notices,
                issues: issues
            )
        )
    }


    /// 端点坐标 → 最近的顶点 id（阈值 80pt，避免乱连）。
    private static func nearestVertex(to point: Vec2, among candidates: [Node]) -> String? {
        var best: (id: String, distance: Double)?
        for node in candidates {
            let dx = node.rect.cgRect.midX - point.x
            let dy = node.rect.cgRect.midY - point.y
            let distance = (dx * dx + dy * dy).squareRoot()
            if distance < (best?.distance ?? .infinity) {
                best = (node.id, distance)
            }
        }
        guard let best, best.distance <= 80 else { return nil }
        return best.id
    }

    private static func groupKind(_ style: String?) -> GroupKind? {
        let tokens = Set((style ?? "").lowercased().split(separator: ";"))
        if tokens.contains("swimlane") || tokens.contains("shape=swimlane") { return .lane }
        if tokens.contains("group") || tokens.contains("shape=group") || tokens.contains("container=1") { return .group }
        return nil
    }

    private static func mapType(_ style: String?) -> NodeType {
        let style = (style ?? "").lowercased()
        if style.contains("rhombus") { return .decision }
        if style.contains("ellipse") { return .actor }
        if style.contains("text") { return .note }
        if style.contains("cylinder") || style.contains("database") { return .system }
        return .process
    }

    private static func mapShape(_ style: String?) -> NodeShape? {
        let style = (style ?? "").lowercased()
        if style.contains("rhombus") { return .diamond }
        if style.contains("ellipse") { return .ellipse }
        if style.contains("rounded=1") { return .roundRect }
        if style.contains("text") { return .note }
        return nil
    }

    private static let htmlTagRegex = try! NSRegularExpression(pattern: "<[^>]+>")

    static func plainText(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        if !raw.contains("<") && !raw.contains("&") {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var text = raw
        for token in ["<br>", "<br/>", "<br />"] {
            text = text.replacingOccurrences(of: token, with: "\n", options: .caseInsensitive)
        }
        if text.contains("<") {
            let ns = text as NSString
            text = htmlTagRegex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        }
        if text.contains("&") {
            text = text.replacingOccurrences(of: "&nbsp;", with: " ")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension Double {
    func quantizedSafe(_ step: Double = 0.5) -> Double {
        max((self / step).rounded() * step, 8)
    }
}

/// 只收集 mxCell 的轻量解析器。
final class DrawioXMLParser: NSObject, XMLParserDelegate {
    struct RawCell {
        var id: String?
        var parent: String?
        var value: String?
        var style: String?
        var source: String?
        var target: String?
        var isVertex = false
        var isEdge = false
        var x: Double?
        var y: Double?
        var w: Double?
        var h: Double?
        var targetPoint: (Double, Double)?
        var sourcePoint: (Double, Double)?
    }

    private(set) var cells: [RawCell] = []
    private(set) var pageCount = 0
    private(set) var compressed = false
    private(set) var failureReason: String?

    private var diagramIndex = 0
    private var inDiagram = false
    private var buffer = ""
    private(set) var firstDiagramText: String?
    private var current: RawCell?
    private var wrapperID: String?
    private var wrapperLabel: String?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        switch elementName {
        case "mxfile":
            compressed = attributeDict["compressed"] == "true"
        case "diagram":
            pageCount += 1
            diagramIndex += 1
            inDiagram = true
            buffer = ""
            if attributeDict["compressed"] == "true" {
                compressed = true
            }
        case "UserObject", "object":
            wrapperID = attributeDict["id"]
            wrapperLabel = attributeDict["label"]
        case "mxCell":
            var cell = RawCell()
            cell.id = attributeDict["id"] ?? wrapperID
            cell.parent = attributeDict["parent"]
            cell.value = attributeDict["value"] ?? wrapperLabel
            cell.style = attributeDict["style"]
            cell.source = attributeDict["source"]
            cell.target = attributeDict["target"]
            cell.isVertex = attributeDict["vertex"] == "1"
            cell.isEdge = attributeDict["edge"] == "1"
            current = cell
        case "mxPoint":
            guard let px = attributeDict["x"].flatMap(Double.init),
                  let py = attributeDict["y"].flatMap(Double.init) else { break }
            switch attributeDict["as"] {
            case "targetPoint": current?.targetPoint = (px, py)
            case "sourcePoint": current?.sourcePoint = (px, py)
            default: break
            }
        case "mxGeometry":
            current?.x = attributeDict["x"].flatMap(Double.init)
            current?.y = attributeDict["y"].flatMap(Double.init)
            current?.w = attributeDict["width"].flatMap(Double.init)
            current?.h = attributeDict["height"].flatMap(Double.init)
        default:
            break
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "mxCell":
            // 只收第一页（多页文件其余页在报告里提示）
            if let current, diagramIndex <= 1 { cells.append(current) }
            current = nil
            wrapperID = nil
            wrapperLabel = nil
        case "UserObject", "object":
            wrapperID = nil
            wrapperLabel = nil
        case "diagram":
            inDiagram = false
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if diagramIndex == 1, !trimmed.isEmpty {
                firstDiagramText = trimmed
            }
            buffer = ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inDiagram, diagramIndex == 1 else { return }
        buffer += string
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        failureReason = parseError.localizedDescription
    }
}

/// draw.io 的压缩形态：base64 → raw deflate → URI 解码。
enum DrawioInflate {
    static func decode(_ payload: String) -> String? {
        guard let raw = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
              let inflated = inflate(raw) else { return nil }
        guard let text = String(data: inflated, encoding: .utf8) else { return nil }
        return text.removingPercentEncoding ?? text
    }

    static func inflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        var capacity = max(data.count * 8, 64 * 1024)
        let limit = 64 * 1024 * 1024
        while capacity <= limit {
            var output = Data(count: capacity)
            let written: Int = output.withUnsafeMutableBytes { destination in
                data.withUnsafeBytes { source in
                    guard let dst = destination.bindMemory(to: UInt8.self).baseAddress,
                          let src = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(dst, capacity, src, data.count, nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0, written < capacity {
                return output.prefix(written)
            }
            capacity *= 2
        }
        return nil
    }
}
