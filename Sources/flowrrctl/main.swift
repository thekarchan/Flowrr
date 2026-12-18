import AppKit
import Foundation
import FlowrrKit

/// 无 UI 的文档工具：CI / 排查用。
func usage() -> Never {
    let text = """
    flowrrctl — .flowdoc 工具

    用法：
      flowrrctl json <operation>             JSON in via stdin, JSON out
      flowrrctl mcp --root <directory>       local MCP stdio server
      flowrrctl version                      version and document format
      flowrrctl capabilities                 available tools and schemas
      flowrrctl info <path.flowdoc>          打印结构统计与校验结果
      flowrrctl canonicalize <path.flowdoc>  按规范重写 document.json
      flowrrctl roundtrip <path.flowdoc>     读 → 写 → 读，验证无字段丢失
      flowrrctl render <path.flowdoc> <out.png>  离屏渲染成 PNG（视觉基线用）
      flowrrctl export <path.flowdoc> <out.pdf|png|svg|md> [scale|--pages]  按内容包围盒导出，PDF 可按页面分页
      flowrrctl import <in.drawio|mmd|md> <out.flowdoc>            导入流程图
      flowrrctl bench [nodes]                                      生成 N 节点并计时（默认 100）
      flowrrctl baseline <outdir>                                  输出 3 主题 × 亮暗 的视觉基线 PNG
      flowrrctl layout <path.flowdoc> <out.flowdoc>          套用 v0 分层布局后另存
    """
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(2)
}

let args = CommandLine.arguments
guard args.count >= 2 else { usage() }
let command = args[1]
switch command {
case "json":
    guard args.count == 3 else { usage() }
    runJSON(args[2])
case "version", "capabilities":
    guard args.count == 2 else { usage() }
    let operation: FlowrrAutomation.Operation = command == "version" ? .version : .capabilities
    do {
        print(JSONWriter.string(from: try AutomationService().run(operation, arguments: [:])))
        exit(0)
    } catch {
        print(JSONWriter.string(from: automationFailure(error)))
        exit(1)
    }
case "mcp":
    guard args.count == 4, args[2] == "--root" else { usage() }
    do {
        var server = MCPServer(service: try AutomationService(root: URL(fileURLWithPath: args[3])))
        server.run()
        exit(0)
    } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(1)
    }
default: break
}
let url = args.count >= 3 ? URL(fileURLWithPath: args[2]) : URL(fileURLWithPath: ".")

do {
    // baseline 不需要输入文件，但需要样例文档路径作为第一个参数？不：用 samples/hello.flowdoc
    if command == "baseline" {
        guard args.count >= 3 else { usage() }
        let outputDir = URL(fileURLWithPath: args[2])
        let sample = URL(fileURLWithPath: "samples/hello.flowdoc")
        let (base, _) = try FlowdocPackage.read(from: sample)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let combos: [(ThemeID, Appearance, String)] = [
            (.mono, .light, "mono-light"),
            (.mono, .dark, "mono-dark"),
            (.paper, .light, "paper-light"),
            (.paper, .dark, "paper-dark"),
            (.contrast, .light, "contrast-light"),
            (.contrast, .dark, "contrast-dark")
        ]
        for (theme, appearance, name) in combos {
            var document = base
            document.themeId = theme
            let data = try Exporter.png(document: document, options: ExportOptions(scale: 2, appearance: appearance))
            try data.write(to: outputDir.appendingPathComponent("\(name).png"))
            print("  \(name).png")
        }
        print("baselines written to \(outputDir.path)")
        exit(0)
    }

    // bench 不需要输入文件
    if command == "bench" {
        let count = args.count >= 3 ? (Int(args[2]) ?? 100) : 100
        try benchmark(nodeCount: count)
        exit(0)
    }

    // 外部格式统一走导入，不走原生文档读取。
    if command == "import" {
        guard args.count >= 4 else { usage() }
        let outputURL = URL(fileURLWithPath: args[3])
        let result = try AutomationService().run(.importDocument,
                                                arguments: ["input": .string(url.path), "path": .string(outputURL.path)])
        print(JSONWriter.string(from: result))
        exit(0)
    }

    let (document, view) = try FlowdocPackage.read(from: url)
    switch command {
    case "info":
        print("title:    \(document.meta?.title ?? "-")")
        print("version:  \(document.version)")
        print("theme:    \(document.themeId.rawValue)")
        print("nodes:    \(document.graph.nodes.count)")
        print("edges:    \(document.graph.edges.count)")
        print("groups:   \(document.graph.groups.count)")
        print("zoom:     \(view.zoom)")
        let issues = DocumentValidator.issues(in: document)
        print("issues:   \(issues.count)")
        for issue in issues { print("  - \(issue)") }
        exit(issues.isEmpty ? 0 : 1)

    case "canonicalize":
        let data = try FlowdocJSON.encode(document)
        if url.hasDirectoryPath {
            try FlowdocPackage.write(document, view: view, to: url)
        } else {
            try data.write(to: url, options: .atomic)
        }
        print("canonicalized: \(data.count) bytes")
        exit(0)

    case "roundtrip":
        let first = try FlowdocJSON.encode(document)
        let decoded = try FlowdocJSON.decode(first)
        let second = try FlowdocJSON.encode(decoded)
        guard first == second else {
            FileHandle.standardError.write(Data("roundtrip mismatch\n".utf8))
            exit(1)
        }
        let issues = DocumentValidator.issues(in: decoded)
        print("roundtrip ok: \(second.count) bytes, \(issues.count) issues")
        exit(issues.isEmpty ? 0 : 1)

    case "layout":
        guard args.count >= 4 else { usage() }
        let outputURL = URL(fileURLWithPath: args[3])
        let positions = LayeredLayout.positions(for: document.graph)
        var updated = document
        for index in updated.graph.nodes.indices {
            if let position = positions[updated.graph.nodes[index].id] {
                updated.graph.nodes[index].pos = position
            }
        }
        let source = try FileWrapper(url: url, options: .immediate)
        var files = try FlowdocPackage.open(source).otherFiles
        files[FlowdocPackage.previewFileName] = nil
        try FlowdocPackage.write(updated, view: view, to: outputURL, preserving: files)
        print("layout applied: \(positions.count) nodes -> \(outputURL.path)")
        exit(0)

    case "export":
        guard args.count >= 4 else { usage() }
        let outputURL = URL(fileURLWithPath: args[3])
        let scale = args.count >= 5 ? CGFloat(Double(args[4]) ?? 2) : 2
        let data: Data
        switch outputURL.pathExtension.lowercased() {
        case "pdf":
            data = try Exporter.pdf(document: document, paginateFrames: args.dropFirst(4).contains("--pages"))
        case "png":
            data = try Exporter.png(document: document, options: ExportOptions(scale: scale))
        case "svg":
            data = Data(SVGExporter.svg(document: document).utf8)
        case "mmd", "mermaid":
            data = Data(MermaidExporter.mermaid(document: document).utf8)
        case "md", "markdown":
            data = Data(MermaidExporter.markdown(document: document).utf8)
        default:
            FileHandle.standardError.write(Data("不支持的扩展名\n".utf8))
            exit(2)
        }
        try data.write(to: outputURL)
        print("exported: \(outputURL.path) (\(data.count) bytes)")
        exit(0)

    case "render":
        guard args.count >= 4 else { usage() }
        let outputURL = URL(fileURLWithPath: args[3])
        try renderPNG(document: document, to: outputURL)
        print("rendered: \(outputURL.path)")
        exit(0)

    default:
        usage()
    }
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}

/// 离屏渲染：坐标系与 NSView 一致（y 向下），2x 输出。
func renderPNG(document: FlowDocument, to url: URL) throws {
    let bounds = document.contentBounds.insetBy(dx: -40, dy: -40)
    let scale: CGFloat = 2
    let width = Int(bounds.width * scale)
    let height = Int(bounds.height * scale)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: height,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw FlowdocError.notADocument("无法创建位图")
    }
    rep.size = NSSize(width: bounds.width, height: bounds.height)

    guard let base = NSGraphicsContext(bitmapImageRep: rep) else {
        throw FlowdocError.notADocument("无法创建绘图上下文")
    }
    // rep.size 已按点设置，NSGraphicsContext 自带 2x 缩放；这里只做 y 轴翻转。
    let cg = base.cgContext
    cg.translateBy(x: 0, y: bounds.height)
    cg.scaleBy(x: 1, y: -1)

    let flipped = NSGraphicsContext(cgContext: cg, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = flipped

    let theme = Theme.resolve(document.themeId, appearance: .light)
    Renderer.draw(
        document: document,
        theme: theme,
        selection: [],
        transform: CanvasTransform(zoom: 1, pan: CGPoint(x: -bounds.minX, y: -bounds.minY)),
        in: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height)
    )

    NSGraphicsContext.restoreGraphicsState()

    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw FlowdocError.notADocument("PNG 编码失败")
    }
    try data.write(to: url)
}

/// 性能基线：生成 N 节点图，分别计时 文本测量 / 连线路由 / 框选 / 编码 / 解码 / 布局 / 校验。
func benchmark(nodeCount count: Int) throws {
    let measureStart = CFAbsoluteTimeGetCurrent()
    var nodes: [Node] = []
    var edges: [Edge] = []
    let n = max(count, 2)
    nodes.reserveCapacity(n)
    edges.reserveCapacity(n)
    for index in 1...n {
        let text = "步骤 \(index)"
        nodes.append(
            Node(
                id: "n\(index)",
                type: .process,
                text: text,
                pos: Vec2(x: Double(index % 10) * 180, y: Double(index / 10) * 120),
                size: TextMeasurer.measure(text: text)
            )
        )
        if index > 1 {
            let label = index % 3 == 0 ? "条件 \(index)" : nil
            edges.append(Edge(id: "e\(index - 1)", from: Endpoint(node: "n\(index - 1)"), to: Endpoint(node: "n\(index)"), label: label))
        }
        if index > 10 && index % 10 == 0 {
            edges.append(Edge(id: "eb\(index)", from: Endpoint(node: "n\(index)"), to: Endpoint(node: "n\(index - 9)"), label: "重试"))
        }
    }
    let measureTime = CFAbsoluteTimeGetCurrent() - measureStart
    let document = FlowDocument(graph: Graph(nodes: nodes, edges: edges, groups: []))

    let measureWarmStart = CFAbsoluteTimeGetCurrent()
    for node in nodes {
        _ = TextMeasurer.measure(text: node.text)
    }
    let measureWarmTime = CFAbsoluteTimeGetCurrent() - measureWarmStart

    let polylinesStart = CFAbsoluteTimeGetCurrent()
    _ = EdgeGeometry.polylines(in: document.graph)
    let polylinesTime = CFAbsoluteTimeGetCurrent() - polylinesStart

    let edgeLabelsStart = CFAbsoluteTimeGetCurrent()
    for _ in 0..<5 {
        for edge in document.graph.edges {
            if let label = edge.label, !label.isEmpty {
                _ = Renderer.edgeLabelSize(for: label)
            }
        }
    }
    let edgeLabelsTime = (CFAbsoluteTimeGetCurrent() - edgeLabelsStart) / 5

    let marqueeRect = CGRect(x: 0, y: 0, width: 900, height: 600)
    let marqueeStart = CFAbsoluteTimeGetCurrent()
    _ = CanvasInteraction.objectIDs(in: marqueeRect, graph: document.graph)
    let marqueeTime = CFAbsoluteTimeGetCurrent() - marqueeStart

    let cachedRoutes = EdgeGeometry.polylines(in: document.graph)
    let marqueeCachedStart = CFAbsoluteTimeGetCurrent()
    _ = CanvasInteraction.objectIDs(in: marqueeRect, graph: document.graph, routes: cachedRoutes)
    let marqueeCachedTime = CFAbsoluteTimeGetCurrent() - marqueeCachedStart

    let encodeStart = CFAbsoluteTimeGetCurrent()
    let data = (try? FlowdocJSON.encode(document)) ?? Data()
    let encodeTime = CFAbsoluteTimeGetCurrent() - encodeStart

    let decodeStart = CFAbsoluteTimeGetCurrent()
    let decoded = (try? FlowdocJSON.decode(data)) ?? document
    let decodeTime = CFAbsoluteTimeGetCurrent() - decodeStart

    let layoutStart = CFAbsoluteTimeGetCurrent()
    _ = LayeredLayout.positions(for: decoded.graph)
    let layoutTime = CFAbsoluteTimeGetCurrent() - layoutStart

    let validateStart = CFAbsoluteTimeGetCurrent()
    let issues = DocumentValidator.issues(in: decoded)
    let validateTime = CFAbsoluteTimeGetCurrent() - validateStart

    print("nodes:     \(decoded.graph.nodes.count)  edges: \(decoded.graph.edges.count)")
    print("json:      \(data.count) bytes")
    print(String(format: "measure1:  %.2f ms (cold)", measureTime * 1000))
    print(String(format: "measure2:  %.2f ms (warm)", measureWarmTime * 1000))
    print(String(format: "polylines: %.2f ms", polylinesTime * 1000))
    print(String(format: "edgeLabel: %.2f ms (1 pass)", edgeLabelsTime * 1000))
    print(String(format: "marquee:   %.2f ms (cold) / %.2f ms (cached)", marqueeTime * 1000, marqueeCachedTime * 1000))
    print(String(format: "encode:    %.2f ms", encodeTime * 1000))
    print(String(format: "decode:    %.2f ms", decodeTime * 1000))
    print(String(format: "layout:    %.2f ms", layoutTime * 1000))
    print(String(format: "validate:  %.2f ms", validateTime * 1000))
    print("issues:    \(issues.count)")
    try benchmarkMermaid(document: document)
}
