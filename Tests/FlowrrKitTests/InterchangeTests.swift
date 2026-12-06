import Compression
import XCTest
@testable import FlowrrKit

final class InterchangeTests: XCTestCase {
    func testSVGAdaptsShortAndWrappedNodeText() {
        var doc = FlowDocument.starter
        doc.graph.nodes[0].text = "短句"
        doc.graph.nodes[1].text = "这是一段会在固定节点宽度内持续自动折行的中文文字"
        doc.graph.nodes[1].size = Size2(w: 90, h: 220)

        let svg = SVGExporter.svg(document: doc)
        XCTAssertTrue(svg.split(separator: "\n").contains { $0.contains("短句") && $0.contains("text-anchor=\"middle\"") })
        XCTAssertTrue(svg.split(separator: "\n").contains { $0.contains("这是") && $0.contains("text-anchor=\"start\"") })
    }
    private var document: FlowDocument { .starter }

    // MARK: SVG

    func testSVGContainsShapesAndText() {
        let svg = SVGExporter.svg(document: document)
        XCTAssertTrue(svg.hasPrefix("<?xml"))
        XCTAssertTrue(svg.contains("<svg "))
        XCTAssertTrue(svg.contains("<text "))
        XCTAssertTrue(svg.contains("用户"))
        XCTAssertTrue(svg.contains("<polyline"))
        XCTAssertTrue(svg.contains("<polygon"))
        XCTAssertTrue(svg.contains("</svg>"))
    }

    func testSVGEscapesSpecialCharacters() {
        var doc = document
        doc.graph.nodes[0].text = "A&B <x>"
        let svg = SVGExporter.svg(document: doc)
        XCTAssertTrue(svg.contains("A&amp;B &lt;x&gt;"))
        XCTAssertFalse(svg.contains("<x>"), "标签必须被转义")
    }

    // MARK: Markdown

    func testMermaidOutput() {
        let markdown = MermaidExporter.markdown(document: document)
        XCTAssertTrue(markdown.contains("title: \"未命名\""))
        XCTAssertTrue(markdown.contains("```mermaid"))
        XCTAssertTrue(markdown.contains("flowchart TD"))
        XCTAssertTrue(markdown.contains("n1"))
        XCTAssertTrue(markdown.contains("-->"))
    }

    func testMarkdownQuotesTitlesThatContainYAMLDelimiters() throws {
        for title in ["Order: checkout # 1", "---", "A \"quoted\" \\ title", "第一行\n第二行🙂", "  indented  "] {
            var doc = document
            doc.meta?.title = title
            let header = try XCTUnwrap(MermaidExporter.markdown(document: doc).components(separatedBy: "\n").dropFirst().first)
            XCTAssertTrue(header.hasPrefix("title: \""))
            let scalar = Data(header.dropFirst("title: ".count).utf8)
            XCTAssertEqual(try JSONDecoder().decode(String.self, from: scalar), title)
        }
    }

    func testMermaidEdgeLabel() {
        var doc = document
        doc.graph.edges[0].label = "是"
        let mermaid = MermaidExporter.mermaid(document: doc)
        XCTAssertTrue(mermaid.contains("-->|是|"))
    }

    // MARK: draw.io 导入

    func testFlowchartImportRecognizesExternalExtensions() {
        for suffix in ["DRAWIO", "dio", "xml"] {
            XCTAssertEqual(FlowchartImportFormat(filenameExtension: suffix), .drawio)
        }
        for suffix in ["mmd", "mermaid", "md", "MARKDOWN"] {
            XCTAssertEqual(FlowchartImportFormat(filenameExtension: suffix), .mermaid)
        }
        XCTAssertNil(FlowchartImportFormat(filenameExtension: "flowdoc"))
        XCTAssertNil(FlowchartImportFormat(filenameExtension: "vsdx"))
    }

    func testMarkdownFlowchartImportPreservesEditableSourceAndTitle() throws {
        let source = "# Order review\n\n```mermaid\nflowchart LR\nA[Receive] --> B[Review]\n```\n"
        let imported = try FlowchartImportFormat.mermaid.read(Data(source.utf8), sourceName: "Order review.md")
        XCTAssertEqual(imported.document.meta?.title, "Order review")
        XCTAssertEqual(imported.document.importInfo?.sourceName, "Order review.md")
        XCTAssertEqual(imported.document.graph.nodes.map(\.text), ["Receive", "Review"])
        XCTAssertEqual(imported.document.graph.edges.count, 1)
        XCTAssertEqual(imported.document.layout?.direction, .LR)
        let saved = try FlowdocJSON.decode(FlowdocJSON.encode(imported.document))
        XCTAssertEqual(MermaidCode(document: saved).text, source)
    }

    func testFlowchartImportRejectsOrdinaryMarkdownAndInvalidEncoding() {
        XCTAssertThrowsError(try FlowchartImportFormat.mermaid.read(Data("# Notes\nPlain text.".utf8), sourceName: "Notes.md"))
        XCTAssertThrowsError(try FlowchartImportFormat.mermaid.read(Data([0xff, 0xfe, 0xff]), sourceName: "Broken.mmd"))
    }

    private let drawioXML = """
    <mxfile host="test"><diagram name="Page-1" id="d1"><mxGraphModel><root>
    <mxCell id="0"/><mxCell id="1" parent="0"/>
    <UserObject id="2" label="用户"><mxCell style="ellipse;whiteSpace=wrap;html=1;" vertex="1" parent="1"><mxGeometry x="40" y="40" width="120" height="60" as="geometry"/></mxCell></UserObject>
    <mxCell id="3" value="&lt;b&gt;提交&lt;/b&gt;订单" style="rounded=1;whiteSpace=wrap;html=1;" vertex="1" parent="1"><mxGeometry x="40" y="160" width="120" height="60" as="geometry"/></mxCell>
    <mxCell id="4" value="是" style="edgeStyle=orthogonalEdgeStyle;" edge="1" parent="1" source="2" target="3"><mxGeometry relative="1" as="geometry"/></mxCell>
    </root></mxGraphModel></diagram></mxfile>
    """

    func testDrawioImport() throws {
        let imported = try DrawioImporter.importDocument(from: Data(drawioXML.utf8))
        XCTAssertEqual(imported.report.nodeCount, 2)
        XCTAssertEqual(imported.report.edgeCount, 1)
        XCTAssertEqual(imported.report.format, "draw.io")

        let text = imported.document.graph.nodes.map(\.text)
        XCTAssertEqual(text, ["用户", "提交订单"], "UserObject 的 label 与 HTML 标签都要处理")
        XCTAssertEqual(imported.document.graph.edges.first?.label, "是")
        XCTAssertFalse(imported.report.warnings.isEmpty, "HTML 样式丢弃要进报告")
    }

    func testDrawioCompressedIsRejected() {
        let xml = "<mxfile compressed=\"true\"><diagram>abc</diagram></mxfile>"
        XCTAssertThrowsError(try DrawioImporter.importDocument(from: Data(xml.utf8))) { error in
            guard case ImportError.compressed = error else {
                return XCTFail("应抛 compressed，实际 \(error)")
            }
        }
    }

    func testDrawioMultiPageWarning() throws {
        let xml = """
        <mxfile><diagram id="a"><mxGraphModel><root><mxCell id="0"/><mxCell id="1" parent="0"/>
        <mxCell id="2" value="A" vertex="1" parent="1"><mxGeometry x="0" y="0" width="80" height="40" as="geometry"/></mxCell>
        </root></mxGraphModel></diagram><diagram id="b"><mxGraphModel><root><mxCell id="0"/><mxCell id="1" parent="0"/></root></mxGraphModel></diagram></mxfile>
        """
        let imported = try DrawioImporter.importDocument(from: Data(xml.utf8))
        XCTAssertTrue(imported.report.warnings.contains { $0.contains("2 页") })
    }

    /// 老版本 draw.io 不写 compressed="true"，只能靠"有文本、无单元格"识别
    func testDrawioCompressedPayloadIsInflated() throws {
        let inner = """
        <mxGraphModel><root><mxCell id="0"/><mxCell id="1" parent="0"/>
        <mxCell id="2" value="A" vertex="1" parent="1"><mxGeometry x="0" y="0" width="80" height="40" as="geometry"/></mxCell>
        <mxCell id="3" value="B" vertex="1" parent="1"><mxGeometry x="0" y="100" width="80" height="40" as="geometry"/></mxCell>
        <mxCell id="4" edge="1" parent="1" source="2" target="3"><mxGeometry relative="1" as="geometry"/></mxCell>
        </root></mxGraphModel>
        """
        let compressed = try XCTUnwrap(deflate(Data(inner.utf8)))
        let payload = compressed.base64EncodedString()
        let file = "<mxfile><diagram id=\"p\">\(payload)</diagram></mxfile>"

        let imported = try DrawioImporter.importDocument(from: Data(file.utf8))
        XCTAssertEqual(imported.report.nodeCount, 2)
        XCTAssertEqual(imported.report.edgeCount, 1)
        XCTAssertTrue(imported.report.notices.contains { $0.contains("已自动解压") })

        let multiPage = file.replacingOccurrences(of: "</mxfile>", with: "<diagram id=\"second\"/></mxfile>")
        let firstPage = try DrawioImporter.importDocument(from: Data(multiPage.utf8))
        XCTAssertTrue(firstPage.report.notices.contains { $0.contains("2 页") })
    }

    private func deflate(_ data: Data) -> Data? {
        var capacity = max(data.count * 4 + 1024, 4096)
        let limit = 8 * 1024 * 1024
        while capacity <= limit {
            var output = Data(count: capacity)
            let written: Int = output.withUnsafeMutableBytes { destination in
                data.withUnsafeBytes { source in
                    guard let dst = destination.bindMemory(to: UInt8.self).baseAddress,
                          let src = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_encode_buffer(dst, capacity, src, data.count, nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0, written < capacity { return output.prefix(written) }
            capacity *= 2
        }
        return nil
    }

    func testDrawioNestedCoordinatesAreFlattened() throws {
        let xml = """
        <mxfile><diagram id="a"><mxGraphModel><root><mxCell id="0"/><mxCell id="1" parent="0"/>
        <mxCell id="g" vertex="1" parent="1"><mxGeometry x="100" y="50" width="200" height="200" as="geometry"/></mxCell>
        <mxCell id="2" value="内层" vertex="1" parent="g"><mxGeometry x="10" y="20" width="80" height="40" as="geometry"/></mxCell>
        </root></mxGraphModel></diagram></mxfile>
        """
        let imported = try DrawioImporter.importDocument(from: Data(xml.utf8))
        let node = try XCTUnwrap(imported.document.graph.nodes.last)
        XCTAssertEqual(node.pos.x, 110, accuracy: 0.5)
        XCTAssertEqual(node.pos.y, 70, accuracy: 0.5)
    }

    func testDrawioKeepsNestedGroupsAndSourceAsset() throws {
        let xml = """
        <mxfile><diagram><mxGraphModel><root>
        <mxCell id="0"/><mxCell id="1" parent="0"/>
        <mxCell id="lane" style="swimlane;" value="Lane" vertex="1" parent="1">
          <mxGeometry x="100" y="200" width="500" height="400" as="geometry"/>
        </mxCell>
        <mxCell id="group" style="group;" vertex="1" parent="lane">
          <mxGeometry x="20" y="30" width="150" height="120" as="geometry"/>
        </mxCell>
        <mxCell id="task" style="image;" value="&lt;b&gt;Task&lt;/b&gt;" vertex="1" parent="group">
          <mxGeometry x="40" y="50" width="80" height="40" as="geometry"/>
        </mxCell>
        </root></mxGraphModel></diagram></mxfile>
        """
        let source = Data(xml.utf8)
        let imported = try DrawioImporter.importDocument(from: source, sourceName: "Example.drawio")
        XCTAssertEqual(imported.report.nodeCount, 1)
        XCTAssertEqual(imported.report.groupCount, 2)
        XCTAssertEqual(imported.document.graph.groups.map(\.kind), [.lane, .group])
        XCTAssertEqual(imported.document.graph.groups.map(\.children), [["g2"], ["n1"]])
        XCTAssertEqual(imported.document.graph.nodes.first?.parent, "g2")
        XCTAssertEqual(imported.document.graph.nodes.first?.pos, Vec2(x: 160, y: 280))
        XCTAssertTrue(imported.report.issues.contains { $0.nodeID == "n1" && $0.message.contains("图片") })
        XCTAssertEqual(imported.document.meta?.title, "Example")
        let asset = try XCTUnwrap(imported.document.importInfo?.asset)
        let filename = URL(fileURLWithPath: asset).lastPathComponent
        XCTAssertEqual(imported.sourceFiles()["assets"]?.fileWrappers?[filename]?.regularFileContents, source)
    }

    func testMermaidImporterParsesFlowchartSubgraphsAndLabels() throws {
        let code = """
        ```mermaid
        flowchart LR
          A([开始]) --> B[处理请求]
          B --> C{是否有效}
          subgraph 后端
            C -->|是| D[(数据库)]
            C -->|否| E[返回错误]
          end
        ```
        """
        let doc = try XCTUnwrap(MermaidImporter.parse(code))
        XCTAssertEqual(doc.layout?.direction, .LR)
        XCTAssertEqual(doc.graph.nodes.count, 5)
        XCTAssertEqual(doc.graph.edges.count, 4)
        XCTAssertEqual(doc.graph.groups.count, 1)
        XCTAssertEqual(doc.graph.groups.first?.title, "后端")
        XCTAssertEqual(doc.graph.node("A")?.effectiveShape, .stadium)
        XCTAssertEqual(doc.graph.node("C")?.effectiveShape, .diamond)
        XCTAssertEqual(doc.graph.node("D")?.effectiveShape, .database)
        XCTAssertEqual(doc.graph.edges.first { $0.to.node == "D" }?.label, "是")
        XCTAssertNil(MermaidImporter.parse("just plain text without mermaid header"))
    }
}
