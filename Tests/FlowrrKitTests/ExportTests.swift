import AppKit
import PDFKit
import XCTest
@testable import FlowrrKit

final class ExportTests: XCTestCase {
    func testCachedEdgeRenderingMatchesFreshDrawingAfterEdits() throws {
        let size = Size2(w: 76, h: 42)
        let first = Node(id: "n1", type: .process, text: "Start", pos: Vec2(x: 30, y: 40), size: size)
        let second = Node(id: "n2", type: .decision, text: "通过？", pos: Vec2(x: 226, y: 125), size: size)
        let edge = Edge(id: "e1", from: Endpoint(node: first.id, port: .e),
                        to: Endpoint(node: second.id, port: .n), label: "Continue / 继续")
        var document = FlowDocument(graph: Graph(nodes: [first, second], edges: [edge]))
        let cache = Renderer.Cache()
        let light = Theme.resolve(.mono, appearance: .light)
        let dark = Theme.resolve(.paper, appearance: .dark)
        XCTAssertEqual(try render(document, theme: light, selection: [first.id], cache: cache),
                       try render(document, theme: light, selection: [first.id]))

        document.graph.nodes[1].pos = Vec2(x: 195, y: 76)
        document.graph.edges[0].to.port = .w
        document.graph.edges[0].kind = .straight
        document.graph.edges[0].arrow = .both
        document.graph.edges[0].label = "Renamed / 改名"
        XCTAssertEqual(try render(document, theme: light, selection: [edge.id], cache: cache),
                       try render(document, theme: light, selection: [edge.id]))
        XCTAssertEqual(try render(document, theme: dark, selection: [second.id], cache: cache),
                       try render(document, theme: dark, selection: [second.id]))
    }

    func testMultipleSelectionHighlightsIndividualNodesAndEdges() throws {
        let size = Size2(w: 76, h: 42)
        let first = Node(id: "n1", type: .process, text: "", pos: Vec2(x: 35, y: 72), size: size)
        let second = Node(id: "n2", type: .system, text: "", pos: Vec2(x: 232, y: 72), size: size)
        let edge = Edge(id: "e1", from: Endpoint(node: first.id), to: Endpoint(node: second.id))
        let document = FlowDocument(graph: Graph(nodes: [first, second], edges: [edge]))
        let theme = Theme.resolve(.mono, appearance: .dark)
        let cache = Renderer.Cache()

        func image(_ selection: Set<String>) throws -> NSBitmapImageRep {
            try XCTUnwrap(NSBitmapImageRep(data: render(document, theme: theme, selection: selection, cache: cache)))
        }
        func column(_ x: Int, of image: NSBitmapImageRep) -> [NSColor?] {
            (0..<image.pixelsHigh).map { image.colorAt(x: x, y: $0) }
        }

        let plain = try image([])
        let selectedNodes = try image([first.id, second.id])
        XCTAssertNotEqual(column(70, of: selectedNodes), column(70, of: plain))
        XCTAssertNotEqual(column(270, of: selectedNodes), column(270, of: plain))
        XCTAssertEqual(column(170, of: selectedNodes), column(170, of: plain))

        let selectedEdge = try image([first.id, edge.id])
        XCTAssertNotEqual(column(170, of: selectedEdge), column(170, of: plain))
        XCTAssertEqual(column(270, of: selectedEdge), column(270, of: plain))
        let cleared = try image([])
        XCTAssertEqual(column(170, of: cleared), column(170, of: plain))
    }

    func testFlowDashesUseBranchColorsAndMoveTowardTheTarget() throws {
        let size = Size2(w: 60, h: 40)
        let nodes = [
            Node(id: "root", type: .process, text: "", pos: Vec2(x: 145, y: 65), size: size),
            Node(id: "a", type: .process, text: "", pos: Vec2(x: 265, y: 65), size: size),
            Node(id: "b", type: .process, text: "", pos: Vec2(x: 25, y: 65), size: size),
            Node(id: "c", type: .process, text: "", pos: Vec2(x: 140, y: 165), size: size),
            Node(id: "d", type: .process, text: "", pos: Vec2(x: 240, y: 165), size: size)
        ]
        let edges = [
            Edge(id: "a", from: Endpoint(node: "root", port: .e), to: Endpoint(node: "a", port: .w), kind: .straight),
            Edge(id: "b", from: Endpoint(node: "root", port: .w), to: Endpoint(node: "b", port: .e), kind: .straight),
            Edge(id: "c", from: Endpoint(node: "c", port: .e), to: Endpoint(node: "d", port: .w), kind: .straight)
        ]
        let graph = Graph(nodes: nodes, edges: edges)
        let document = FlowDocument(graph: graph)
        let theme = Theme.resolve(.mono, appearance: .light)
        let cache = Renderer.Cache()

        func image(at distance: CGFloat, branches: [String: FlowTrace.Branch]) throws -> NSBitmapImageRep {
            let data = try render(document, theme: theme, selection: [], cache: cache,
                                  flowBranches: branches, flowDistance: distance)
            return try XCTUnwrap(NSBitmapImageRep(data: data))
        }
        func pixel(_ image: NSBitmapImageRep, x: Int, y: Int) -> String? {
            image.colorAt(x: x, y: image.pixelsHigh - y - 1).flatMap(Theme.hexString(for:))
        }

        let branches = FlowTrace.branches(for: ["root"], in: graph)
        let first = try image(at: 0, branches: branches)
        let shifted = try image(at: 3, branches: branches)
        let cleared = try image(at: 0, branches: [:])
        XCTAssertNotEqual(pixel(first, x: 208, y: 85), pixel(first, x: 142, y: 85))
        for x in 217..<250 {
            XCTAssertEqual(pixel(first, x: x, y: 85), pixel(shifted, x: x + 3, y: 85))
        }
        for x in 100..<132 {
            XCTAssertEqual(pixel(first, x: x, y: 85), pixel(shifted, x: x - 3, y: 85))
        }
        XCTAssertNotEqual(pixel(first, x: 214, y: 85), pixel(shifted, x: 214, y: 85))
        XCTAssertNotEqual(pixel(first, x: 208, y: 85), pixel(cleared, x: 208, y: 85))
        XCTAssertNotEqual(pixel(first, x: 142, y: 85), pixel(cleared, x: 142, y: 85))
        XCTAssertEqual(pixel(first, x: 215, y: 185), pixel(cleared, x: 215, y: 185))
    }

    private func render(
        _ document: FlowDocument, theme: Theme, selection: Set<String>, cache: Renderer.Cache? = nil,
        flowBranches: [String: FlowTrace.Branch] = [:], flowDistance: CGFloat = 0
    ) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 350, pixelsHigh: 225, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        Renderer.draw(document: document, theme: theme, selection: selection, transform: CanvasTransform(),
                      in: CGRect(x: 0, y: 0, width: 350, height: 225), cache: cache,
                      flowBranches: flowBranches, flowDistance: flowDistance)
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testPagedPDFUsesPresentationOrderAndIncludesEachPagesText() throws {
        let size = Size2(w: 100, h: 40)
        let first = Node(id: "n1", type: .process, text: "首页", pos: Vec2(x: 20, y: 20), size: size)
        let second = Node(id: "n2", type: .process, text: "第二页", pos: Vec2(x: 420, y: 20), size: size)
        let document = FlowDocument(
            graph: Graph(nodes: [first, second], groups: [
                Group(id: "g1", kind: .frame, children: ["n1"], bounds: Rect2(x: 0, y: 0, w: 200, h: 100)),
                Group(id: "g2", kind: .frame, children: ["n2"], bounds: Rect2(x: 400, y: 0, w: 220, h: 110))
            ]),
            presentation: Presentation(order: ["g2", "missing", "g2"])
        )
        let data = try Exporter.pdf(document: document, paginateFrames: true)
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(pdf.pageCount, 2)
        let firstPage = try XCTUnwrap(pdf.page(at: 0))
        let secondPage = try XCTUnwrap(pdf.page(at: 1))
        XCTAssertEqual(firstPage.bounds(for: .mediaBox).width, 284)
        XCTAssertTrue(firstPage.string?.contains("第二页") == true)
        XCTAssertFalse(firstPage.string?.contains("首页") == true)
        XCTAssertTrue(secondPage.string?.contains("首页") == true)
    }

    func testQuickLookRendersSavedContentWithoutRelyingOnCachedPreview() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("Legacy.flowdoc", isDirectory: true)
        let updated = root.appendingPathComponent("Updated.flowdoc", isDirectory: true)
        var document = FlowDocument.starter
        document.graph.nodes[0].text = "Original"
        try FlowdocPackage.write(document, view: .default, to: legacy)

        let cachedPreview = try Exporter.thumbnail(document: document)
        document.graph.nodes[0].text = "Updated"
        try FlowdocPackage.write(document, view: .default, to: updated, preserving: [
            FlowdocPackage.previewFileName: FileWrapper(regularFileWithContents: cachedPreview)
        ])

        let originalPDF = try XCTUnwrap(PDFDocument(data: Exporter.previewPDF(at: legacy)))
        let updatedPDF = try XCTUnwrap(PDFDocument(data: Exporter.previewPDF(at: updated)))
        XCTAssertTrue(originalPDF.string?.contains("Original") == true)
        XCTAssertTrue(updatedPDF.string?.contains("Updated") == true)
        XCTAssertFalse(updatedPDF.string?.contains("Original") == true)
        XCTAssertEqual(updatedPDF.pageCount, 1)
        XCTAssertEqual(try Data(contentsOf: updated.appendingPathComponent(FlowdocPackage.previewFileName)), cachedPreview)
    }

    func testSelectionExportKeepsOnlyInternalConnections() {
        let graph = FlowDocument.starter.graph
        let selection = GraphOperations.selectedGraph(["n1"], in: graph)
        XCTAssertEqual(selection.nodes.map(\.id), ["n1"])
        XCTAssertTrue(selection.edges.isEmpty)
        let edgeSelection = GraphOperations.selectedGraph(["e1"], in: graph)
        XCTAssertEqual(edgeSelection.nodes.map(\.id), ["n1", "n2"])
        XCTAssertEqual(edgeSelection.edges.map(\.id), ["e1"])
    }
    func testThumbnailIsSquareAndOversizedPNGIsRejected() throws {
        var document = FlowDocument.starter
        let data = try Exporter.thumbnail(document: document)
        let image = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual(image.pixelsWide, 512)
        XCTAssertEqual(image.pixelsHigh, 512)

        document.graph.nodes[0].pos.x = 1e20
        XCTAssertThrowsError(try Exporter.png(document: document))
    }
    private var document: FlowDocument { .starter }

    func testExportBoundsAddsPadding() {
        let content = document.contentBounds
        let bounds = Exporter.exportBounds(document, padding: 32)
        XCTAssertEqual(bounds.width, content.width + 64, accuracy: 1)
        XCTAssertEqual(bounds.height, content.height + 64, accuracy: 1)
    }

    func testPDFHasHeaderAndIsNotEmpty() throws {
        let data = try Exporter.pdf(document: document)
        XCTAssertGreaterThan(data.count, 500)
        let header = String(data: data.prefix(5), encoding: .ascii)
        XCTAssertEqual(header, "%PDF-")
    }

    func testPNGRespectsScale() throws {
        let bounds = Exporter.exportBounds(document, padding: 32)

        let png2x = try Exporter.png(document: document, options: ExportOptions(scale: 2))
        let rep2 = try XCTUnwrap(NSBitmapImageRep(data: png2x))
        XCTAssertEqual(rep2.pixelsWide, Int((bounds.width * 2).rounded()))
        XCTAssertEqual(rep2.pixelsHigh, Int((bounds.height * 2).rounded()))

        let png3x = try Exporter.png(document: document, options: ExportOptions(scale: 3))
        let rep3 = try XCTUnwrap(NSBitmapImageRep(data: png3x))
        XCTAssertEqual(rep3.pixelsWide, Int((bounds.width * 3).rounded()))
    }

    func testTransparentBackgroundKeepsAlpha() throws {
        let options = ExportOptions(scale: 1, fillBackground: false)
        let data = try Exporter.png(document: document, options: options)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertTrue(rep.hasAlpha)
        // 左上角在无背景时应为透明
        let color = rep.colorAt(x: 0, y: 0)
        XCTAssertEqual(color?.alphaComponent ?? 1, 0, accuracy: 0.02)
    }

    func testOpaqueBackgroundSupportsSquareAndRoundedCornersInPNGAndSVG() throws {
        let squarePNG = try Exporter.png(
            document: document,
            options: ExportOptions(scale: 1, fillBackground: true, backgroundCornerRadius: ExportBackgroundCorner.square.cornerRadius)
        )
        let squareRep = try XCTUnwrap(NSBitmapImageRep(data: squarePNG))
        XCTAssertEqual(squareRep.colorAt(x: 0, y: 0)?.alphaComponent ?? 0, 1, accuracy: 0.02)

        let roundedPNG = try Exporter.png(
            document: document,
            options: ExportOptions(scale: 1, fillBackground: true, backgroundCornerRadius: ExportBackgroundCorner.rounded.cornerRadius)
        )
        let roundedRep = try XCTUnwrap(NSBitmapImageRep(data: roundedPNG))
        XCTAssertEqual(roundedRep.colorAt(x: 0, y: 0)?.alphaComponent ?? 1, 0, accuracy: 0.02)
        XCTAssertEqual(roundedRep.colorAt(x: 20, y: 20)?.alphaComponent ?? 0, 1, accuracy: 0.02)

        let roundedSVG = SVGExporter.svg(
            document: document,
            options: ExportOptions(fillBackground: true, backgroundCornerRadius: ExportBackgroundCorner.rounded.cornerRadius)
        )
        XCTAssertTrue(roundedSVG.contains(#"rx="16" ry="16""#))

        let squareSVG = SVGExporter.svg(
            document: document,
            options: ExportOptions(fillBackground: true, backgroundCornerRadius: ExportBackgroundCorner.square.cornerRadius)
        )
        XCTAssertFalse(squareSVG.contains(#"rx="16" ry="16""#))
    }

    func testCopyImagePreferencesResolveBackgroundAndCorners() {
        let opaqueRounded = ExportPreferences.copyImageOptions(
            appearance: .dark,
            transparentBackground: false,
            backgroundCorner: .rounded
        )
        XCTAssertTrue(opaqueRounded.fillBackground)
        XCTAssertEqual(opaqueRounded.backgroundCornerRadius, 16)
        XCTAssertEqual(opaqueRounded.padding, 24)

        let opaqueSquare = ExportPreferences.copyImageOptions(
            appearance: .light,
            transparentBackground: false,
            backgroundCorner: .square
        )
        XCTAssertTrue(opaqueSquare.fillBackground)
        XCTAssertEqual(opaqueSquare.backgroundCornerRadius, 0)
        XCTAssertEqual(opaqueSquare.padding, 24)

        let transparent = ExportPreferences.copyImageOptions(
            appearance: .light,
            transparentBackground: true,
            backgroundCorner: .rounded
        )
        XCTAssertFalse(transparent.fillBackground)
        XCTAssertEqual(transparent.backgroundCornerRadius, 0)
        XCTAssertEqual(transparent.padding, 2)
    }

    func testThemeAdaptsToIncreasedContrastAndInactiveWindowEmphasis() {
        let standard = Theme.resolve(.mono, appearance: .light)
        let highContrast = Theme.resolve(.mono, appearance: .light, increasedContrast: true)
        let inactive = Theme.resolve(.mono, appearance: .dark, isEmphasized: false)

        XCTAssertNotEqual(standard.nodeStroke, highContrast.nodeStroke)
        XCTAssertNotEqual(standard.edge, highContrast.edge)
        XCTAssertEqual(standard.edge.alphaComponent, 1, accuracy: 0.001)
        XCTAssertNotEqual(Theme.resolve(.mono, appearance: .dark, isEmphasized: true).selection, inactive.selection)
    }

    func testNoteNodeExportsAsSpeechBubbleInSVG() {
        let note = Node(id: "n1", type: .note, text: "自由标注", pos: .zero, size: TextMeasurer.measure(text: "自由标注"))
        let doc = FlowDocument(graph: Graph(nodes: [note]))
        let svg = SVGExporter.svg(document: doc, options: ExportOptions(fillBackground: false))
        XCTAssertTrue(svg.contains("自由标注"))
        XCTAssertTrue(svg.contains("<path d="))
        XCTAssertFalse(svg.contains("<rect"))
    }

    func testSemanticNodeColorRoundTripsAndExportsInSVG() throws {
        var node = Node(id: "n1", type: .process, text: "重点步骤", pos: .zero, size: TextMeasurer.measure(text: "重点步骤"))
        XCTAssertEqual(node.nodeColor, .default)
        XCTAssertNil(node.style)

        node.nodeColor = .blue
        XCTAssertEqual(node.nodeColor, .blue)
        let doc = FlowDocument(graph: Graph(nodes: [node]))
        let data = try FlowdocJSON.encode(doc)
        let decoded = try FlowdocJSON.decode(data)
        XCTAssertEqual(decoded.graph.nodes.first?.nodeColor, .blue)

        let svg = SVGExporter.svg(document: decoded, options: ExportOptions(fillBackground: false))
        let blue = Theme.resolve(.mono, appearance: .light).nodeColors(for: .blue)
        XCTAssertTrue(svg.contains(try XCTUnwrap(Theme.hexString(for: blue.fill))))
        XCTAssertTrue(svg.contains(try XCTUnwrap(Theme.hexString(for: blue.stroke))))

        node.customColorHex = "#FFD6E0"
        let customSVG = SVGExporter.svg(document: FlowDocument(graph: Graph(nodes: [node])),
                                        options: ExportOptions(fillBackground: false))
        XCTAssertTrue(customSVG.contains("#FFD6E0"))

        node.nodeColor = .default
        XCTAssertNil(node.style)
    }

    func testSelectionMarchingAntsPhaseAndBoundsCoverNodesGroupsAndEdges() throws {
        XCTAssertEqual(Renderer.selectionDashPhase(distance: 0, zoom: 1), 0, accuracy: 0.0001)
        XCTAssertEqual(Renderer.selectionDashPhase(distance: 4, zoom: 1), -3, accuracy: 0.0001)
        XCTAssertEqual(Renderer.selectionDashPhase(distance: 4, zoom: 2), -1.5, accuracy: 0.0001)
        XCTAssertEqual(Renderer.selectionDashPhase(distance: 8 / 0.75, zoom: 1), 0, accuracy: 0.0001)

        let a = Node(id: "a", type: .process, text: "A", pos: Vec2(x: 30, y: 40), size: Size2(w: 80, h: 40))
        let b = Node(id: "b", type: .process, text: "B", pos: Vec2(x: 200, y: 40), size: Size2(w: 80, h: 40))
        let edge = Edge(id: "e1", from: Endpoint(node: "a", port: .e), to: Endpoint(node: "b", port: .w), kind: .straight)
        let group = Group(id: "g1", kind: .frame, title: "Group", children: ["a"], bounds: Rect2(x: 16, y: 16, w: 112, h: 80))
        let graph = Graph(nodes: [a, b], edges: [edge], groups: [group])
        let document = FlowDocument(graph: graph)
        let theme = Theme.resolve(.mono, appearance: .light)
        let cache = Renderer.Cache()

        XCTAssertTrue(Renderer.selectionAnimationBounds(in: graph, selection: [], cache: cache).isNull)
        let nodeBounds = Renderer.selectionAnimationBounds(in: graph, selection: ["a"], cache: cache)
        XCTAssertTrue(nodeBounds.contains(a.rect.cgRect))
        let edgeBounds = Renderer.selectionAnimationBounds(in: graph, selection: ["e1"], cache: cache)
        XCTAssertFalse(edgeBounds.isNull)
        let groupBounds = Renderer.selectionAnimationBounds(in: graph, selection: ["g1"], cache: cache)
        XCTAssertFalse(groupBounds.isNull)

        for selection in [Set(["a"]), Set(["e1"]), Set(["g1"]), Set(["a", "b", "e1", "g1"])] {
            let frame0 = try render(document, theme: theme, selection: selection, cache: cache, flowDistance: 0)
            let frame1 = try render(document, theme: theme, selection: selection, cache: cache, flowDistance: 4)
            XCTAssertNotEqual(frame0, frame1, "Expected marching ants animation for selection \(selection)")
        }
    }
}
