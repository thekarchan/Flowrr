import AppKit
import PDFKit
import XCTest
@testable import FlowrrKit

final class NodeStyleAndLayerTests: XCTestCase {
    func testNodeStylesResizeAndRoundTripWithoutLosingOtherStyles() throws {
        var document = FlowDocument.starter
        document.graph.nodes[0].text = "User"
        document.graph.nodes[0].style = [
            "custom": .bool(true),
            "app.flowrr.textStyle": .object(["extension": .string("preserved")])
        ]
        let before = document
        let change = try XCTUnwrap(GraphEditing.nodeTextStyleEdit(ids: ["n1"], in: document.graph, name: "Style") {
            $0.size = 32
            $0.face = .boldItalic
            $0.alignment = .right
        })
        change.apply(to: &document)
        let node = try XCTUnwrap(document.graph.node("n1"))
        XCTAssertEqual(node.textStyle, NodeTextStyle(size: 32, face: .boldItalic, alignment: .right))
        XCTAssertGreaterThan(node.size.h, before.graph.nodes[0].size.h)
        XCTAssertEqual(node.style?["custom"], .bool(true))
        if case .object(let style) = node.style?["app.flowrr.textStyle"] {
            XCTAssertEqual(style["extension"], .string("preserved"))
        } else {
            XCTFail("Missing stored text style")
        }
        XCTAssertEqual(try FlowdocJSON.decode(FlowdocJSON.encode(document)), document.quantized())
        change.revert(in: &document)
        XCTAssertEqual(document, before)
        change.apply(to: &document)
        XCTAssertEqual(document.graph.node("n1")?.textStyle, node.textStyle)
    }

    func testChineseOnlyNodesRejectItalicAndKeepBold() throws {
        var document = FlowDocument.starter
        XCTAssertNil(GraphEditing.nodeTextStyleEdit(ids: ["n1"], in: document.graph, name: "Italic") {
            $0.face = .italic
        })

        let boldEdit = try XCTUnwrap(GraphEditing.nodeTextStyleEdit(ids: ["n1"], in: document.graph, name: "BoldItalic") {
            $0.face = .boldItalic
        })
        boldEdit.apply(to: &document)
        XCTAssertEqual(document.graph.node("n1")?.textStyle.face, .bold)

        // Live editor draft containing English can enable italic even before committing text.
        let draftEdit = try XCTUnwrap(GraphEditing.nodeTextStyleEdit(
            ids: ["n1"],
            in: document.graph,
            name: "DraftItalic",
            effectiveText: { _ in "用户 User" }
        ) {
            $0.face = .boldItalic
        })
        draftEdit.apply(to: &document)
        XCTAssertEqual(document.graph.node("n1")?.textStyle.face, .boldItalic)

        // Continuing with pure Chinese clears italic automatically.
        let continuation = try XCTUnwrap(GraphEditing.continuing(from: "n1", committing: "仅中文", sibling: false, in: document))
        XCTAssertEqual(continuation.graph.node("n1")?.textStyle.face, .bold)
    }

    func testItalicAppliesOnlyToEnglishRunsInAttributesAndSVG() throws {
        let italic = NodeTextStyle(size: 16, face: .italic)
        let boldItalic = NodeTextStyle(size: 16, face: .boldItalic)

        // Pure Chinese, CJK punctuation, and standalone digits stay completely upright.
        for sample in ["提交订单", "第 1 步", "说明——备注……", "“重要”提示"] {
            XCTAssertFalse(NodeTextStyle.containsEnglish(sample))
            let attributed = italic.attributedString(for: sample, alignment: .center)
            attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
                let font = value as? NSFont
                XCTAssertFalse(font?.fontDescriptor.symbolicTraits.contains(.italic) ?? true, "Expected upright font for \(sample)")
            }
        }

        // Mixed Chinese & English italicizes only English segments.
        let mixed = "提交 Order 订单"
        let runs = italic.runs(for: mixed).map { (String(mixed[$0.range]), $0.isItalic) }
        XCTAssertEqual(runs.count, 3)
        XCTAssertEqual(runs[0].0, "提交 ")
        XCTAssertFalse(runs[0].1)
        XCTAssertEqual(runs[1].0, "Order")
        XCTAssertTrue(runs[1].1)
        XCTAssertEqual(runs[2].0, " 订单")
        XCTAssertFalse(runs[2].1)

        let attributedMixed = boldItalic.attributedString(for: mixed, alignment: .center)
        let nsMixed = mixed as NSString
        let cnFont = try XCTUnwrap(attributedMixed.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let enFont = try XCTUnwrap(attributedMixed.attribute(.font, at: nsMixed.range(of: "Order").location, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(cnFont.fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertFalse(cnFont.fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertTrue(enFont.fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertTrue(enFont.fontDescriptor.symbolicTraits.contains(.italic))

        // Punctuation and contractions edge cases.
        let colonSample = "第 1 步: Submit"
        let colonRuns = italic.runs(for: colonSample).map { (String(colonSample[$0.range]), $0.isItalic) }
        XCTAssertEqual(colonRuns.map(\.0), ["第 1 步: ", "Submit"])
        XCTAssertEqual(colonRuns.map(\.1), [false, true])

        let curlyQuoteSample = "“Flowrr”工具"
        let curlyRuns = italic.runs(for: curlyQuoteSample).map { (String(curlyQuoteSample[$0.range]), $0.isItalic) }
        XCTAssertEqual(curlyRuns.map(\.0), ["“", "Flowrr", "”工具"])
        XCTAssertEqual(curlyRuns.map(\.1), [false, true, false])

        let contractionSample = "don’t stop"
        let contractionRuns = italic.runs(for: contractionSample).map { (String(contractionSample[$0.range]), $0.isItalic) }
        XCTAssertEqual(contractionRuns.map(\.0), ["don’t stop"])
        XCTAssertEqual(contractionRuns.map(\.1), [true])

        // SVG export never puts font-style="italic" on Chinese text, only on English runs.
        var chineseDoc = FlowDocument.starter
        chineseDoc.graph.nodes[0].text = "提交订单"
        chineseDoc.graph.nodes[0].size = Size2(w: 180, h: 60)
        chineseDoc.graph.nodes[0].textStyle = NodeTextStyle(size: 16, face: .italic)
        let chineseSVG = SVGExporter.svg(document: chineseDoc)
        XCTAssertFalse(chineseSVG.contains("font-style=\"italic\""))
        XCTAssertTrue(chineseSVG.contains(">提交订单</text>"))

        var mixedDoc = FlowDocument.starter
        mixedDoc.graph.nodes[0].text = "提交 Order 订单"
        mixedDoc.graph.nodes[0].size = Size2(w: 220, h: 60)
        mixedDoc.graph.nodes[0].textStyle = NodeTextStyle(size: 16, face: .italic)
        let mixedSVG = SVGExporter.svg(document: mixedDoc)
        XCTAssertTrue(mixedSVG.contains(">提交 <tspan font-style=\"italic\">Order</tspan> 订单</text>"))
        XCTAssertFalse(mixedSVG.contains("font-style=\"italic\" fill="))
    }

    func testStyledTextReachesLayoutAndVisualExports() throws {
        var document = FlowDocument.starter
        document.graph.nodes[0].text = "Styled"
        document.graph.nodes[0].size = Size2(w: 180, h: 70)
        document.graph.nodes[0].textStyle = NodeTextStyle(size: 24, face: .boldItalic, alignment: .right)
        let node = document.graph.nodes[0]
        let font = node.textStyle.font()
        XCTAssertEqual(font.pointSize, 24, accuracy: 0.01)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertEqual(TextLayout.alignment(for: node, width: 160), .right)

        let svg = SVGExporter.svg(document: document)
        XCTAssertTrue(svg.contains("font-size=\"24\" text-anchor=\"end\" font-weight=\"700\" font-style=\"italic\""))
        let pdf = try XCTUnwrap(PDFDocument(data: Exporter.pdf(document: document)))
        XCTAssertTrue(pdf.string?.contains("Styled") == true)
        XCTAssertNotNil(NSBitmapImageRep(data: try Exporter.png(document: document)))
    }

    func testLayerOrderPreservesRelativeOrderAndSurvivesSave() throws {
        let nodes = (1...4).map { id in
            Node(id: "n\(id)", type: .process, text: "", pos: .zero, size: Size2(w: 120, h: 48))
        }
        var document = FlowDocument(graph: Graph(nodes: nodes))
        let front = try XCTUnwrap(GraphEditing.layerEdit(.front, ids: ["n1", "n3"], in: document.graph, name: "Front"))
        front.apply(to: &document)
        XCTAssertEqual(document.graph.nodes.map(\.id), ["n2", "n4", "n1", "n3"])
        XCTAssertEqual(try FlowdocJSON.decode(FlowdocJSON.encode(document)).graph.nodes, document.graph.nodes)
        XCTAssertNil(GraphEditing.layerEdit(.front, ids: ["n1", "n3"], in: document.graph, name: "Front"))

        let back = try XCTUnwrap(GraphEditing.layerEdit(.back, ids: ["n1", "n3"], in: document.graph, name: "Back"))
        back.apply(to: &document)
        XCTAssertEqual(document.graph.nodes.map(\.id), ["n1", "n3", "n2", "n4"])
        XCTAssertEqual(document.graph.nodes.first?.pos, Vec2.zero)
        back.revert(in: &document)
        front.revert(in: &document)
        XCTAssertEqual(document.graph.nodes, nodes)
    }

    func testLayersKeepPresentationPageOrder() throws {
        let bounds = Rect2(x: 30, y: 30, w: 250, h: 200)
        let groups = [
            Group(id: "g1", kind: .frame, children: [], bounds: bounds),
            Group(id: "g2", kind: .group, children: [], bounds: bounds),
            Group(id: "g3", kind: .frame, children: [], bounds: bounds),
        ]
        var document = FlowDocument(graph: Graph(groups: groups))
        let edit = try XCTUnwrap(GraphEditing.layerEdit(.front, ids: ["g1", "g2"], in: document.graph, name: "Front"))
        edit.apply(to: &document)
        XCTAssertEqual(document.graph.groups.map(\.id), ["g1", "g3", "g2"])
        XCTAssertEqual(PresentationPage.pages(in: document).compactMap(\.frameID), ["g1", "g3"])
    }

}
