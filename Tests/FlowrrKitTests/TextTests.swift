import XCTest
@testable import FlowrrKit

final class TextTests: XCTestCase {
    func testAdaptiveAlignmentFollowsActualWrappingAndExplicitLineBreaks() {
        XCTAssertFalse(TextLayout.prefersLeading("取件", width: 100))
        XCTAssertFalse(TextLayout.prefersLeading("Start", width: 100))
        XCTAssertTrue(TextLayout.prefersLeading("中文\n語言", width: 200))
        XCTAssertTrue(TextLayout.prefersLeading("Automatic alignment for a long line", width: 80))
        XCTAssertTrue(TextLayout.prefersLeading("混排中文、English 和 emoji 🧭", width: 80))
    }
    func testNarrowFixedWidthAndUserDefinedLimits() throws {
        let fixed = TextMeasurer.measure(text: "文字换行", widthMode: .fixed, fixedWidth: 48)
        XCTAssertEqual(fixed.w, 48)
        var document = FlowDocument.starter
        document.graph.nodes[0].widthMode = .minmax
        document.graph.nodes[0].textWidthLimits = TextWidthLimits(minimum: 104, maximum: 132)
        let reloaded = try FlowdocJSON.decode(FlowdocJSON.encode(document))
        let node = reloaded.graph.nodes[0]
        XCTAssertEqual(TextMeasurer.measure(text: "短", for: node).w, 104)
        XCTAssertEqual(TextMeasurer.measure(text: String(repeating: "测试", count: 30), for: node).w, 132)
    }
    func testEmptyTextStillHasHeight() {
        let size = TextMeasurer.measure(text: "")
        XCTAssertGreaterThanOrEqual(size.w, Double(TextMeasurer.minNodeWidth))
        XCTAssertGreaterThan(size.h, 0)
    }

    func testShortTextUsesMinimumWidth() {
        let size = TextMeasurer.measure(text: "开始")
        XCTAssertEqual(size.w, Double(TextMeasurer.minNodeWidth), accuracy: 0.5)
    }

    func testLongChineseTextWrapsWithinMaxWidth() {
        let text = String(repeating: "提交订单并校验库存", count: 6)
        let size = TextMeasurer.measure(text: text)
        XCTAssertLessThanOrEqual(size.w, Double(TextMeasurer.maxNodeWidth))
        let singleLine = TextMeasurer.measure(text: "提交")
        XCTAssertGreaterThan(size.h, singleLine.h, "长文本必须换行，高度要增加")
    }

    func testFixedWidthIsRespected() {
        let size = TextMeasurer.measure(text: "提交订单", widthMode: .fixed, fixedWidth: 200)
        XCTAssertEqual(size.w, 200, accuracy: 0.5)
    }

    func testExplicitPlacedRectDoesNotCollapseBelowPlacementSizeWhenEditing() {
        let placed = Node(id: "r1", type: .process, shape: .rect, text: "", pos: .zero, size: NodeShape.rect.placementSize)
        let edited = TextMeasurer.measure(text: "这是什么意思", for: placed)
        XCTAssertGreaterThanOrEqual(edited.w, NodeShape.rect.placementSize.w)
        XCTAssertGreaterThanOrEqual(edited.h, NodeShape.rect.placementSize.h)

        let resized = Node(id: "r2", type: .process, shape: .rect, text: "", pos: .zero,
                           size: Size2(w: 200, h: 100), widthMode: .fixed)
        let fixedEdited = TextMeasurer.measure(text: "短", for: resized)
        XCTAssertEqual(fixedEdited.w, 200, accuracy: 0.5)
        XCTAssertEqual(fixedEdited.h, 100, accuracy: 0.5)
    }

    func testMeasureIsQuantized() {
        let size = TextMeasurer.measure(text: "提交订单并校验库存后通知用户")
        XCTAssertEqual(size.w * 2, (size.w * 2).rounded(), accuracy: 0.0001)
        XCTAssertEqual(size.h * 2, (size.h * 2).rounded(), accuracy: 0.0001)
    }

    func testSetNodeTextUndoRestoresTextAndSize() {
        var document = FlowDocument.starter
        let node = try! XCTUnwrap(document.graph.node("n2"))
        let originalCenterX = node.pos.x + node.size.w / 2
        let newSize = TextMeasurer.measure(text: "提交订单并校验库存", widthMode: .auto)

        let command = SetNodeText(
            nodeID: node.id,
            oldText: node.text,
            newText: "提交订单并校验库存",
            oldSize: node.size,
            newSize: newSize
        )

        command.apply(to: &document)
        let updated = try! XCTUnwrap(document.graph.node("n2"))
        XCTAssertEqual(updated.text, "提交订单并校验库存")
        XCTAssertEqual(updated.size, newSize)
        XCTAssertEqual(updated.pos.y, node.pos.y, "纵坐标应保持顶部锚定")
        XCTAssertEqual(updated.pos.x + updated.size.w / 2, originalCenterX, accuracy: 0.25, "输入文字变宽时应保持水平中心不变、向两边对称扩展")

        var reverted = document
        command.revert(in: &reverted)
        XCTAssertEqual(reverted.graph.node("n2")?.text, node.text)
        XCTAssertEqual(reverted.graph.node("n2")?.size, node.size)
        XCTAssertEqual(reverted.graph.node("n2")?.pos, node.pos, "撤销时应精确恢复原位置")
    }

    func testIncreasingFontSizeKeepsHorizontalCenterStable() throws {
        let graph = FlowDocument.starter.graph
        let node = try XCTUnwrap(graph.node("n2"))
        let originalCenterX = node.pos.x + node.size.w / 2
        let edit = try XCTUnwrap(
            GraphEditing.nodeTextStyleEdit(ids: [node.id], in: graph, name: "字号") {
                $0.size = 36
            }
        )
        let updated = try XCTUnwrap(edit.after.node(node.id))
        XCTAssertGreaterThan(updated.size.w, node.size.w)
        XCTAssertEqual(updated.pos.y, node.pos.y)
        XCTAssertEqual(updated.pos.x + updated.size.w / 2, originalCenterX, accuracy: 0.25)
    }

    func testBaselineOffsetCentersGlyphsVerticallyWithinLineHeight() throws {
        let attributes = TextMeasurer.attributes()
        let font = try XCTUnwrap(attributes[.font] as? NSFont)
        let offset = try XCTUnwrap(attributes[.baselineOffset] as? CGFloat)
        let expected = (TextMeasurer.fontSize * TextMeasurer.lineHeightRatio - (font.ascender - font.descender + font.leading)) / 2
        XCTAssertGreaterThan(offset, 0)
        XCTAssertEqual(offset, expected, accuracy: 0.01)
    }

    func testOverflowDetectionReportsBottomAndHorizontalOverflow() {
        let fitBlock = TextLayout.Block("短文本", width: 100)
        XCTAssertTrue(fitBlock.overflow(in: CGRect(x: 0, y: 0, width: 100, height: 40)).isEmpty)

        let tallBlock = TextLayout.Block("Live local\nsecond line\nthird line", width: 90)
        let tallOverflow = tallBlock.overflow(in: CGRect(x: 0, y: 0, width: 90, height: 28))
        XCTAssertTrue(tallOverflow.bottom)
        XCTAssertFalse(tallOverflow.trailing)

        let wideBlock = TextLayout.Block("Wide horizontal text", width: 120, alignment: .left)
        let wideOverflow = wideBlock.overflow(in: CGRect(x: 0, y: 0, width: 40, height: 40))
        XCTAssertTrue(wideOverflow.trailing)
    }

    func testOverflowingTextFadesOutAtBottomEdge() throws {
        let width = 100
        let height = 34
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let block = TextLayout.Block("MMMMMM\nMMMMMM\nMMMMMM", width: CGFloat(width), color: .black)
        XCTAssertTrue(block.overflow(in: rect).bottom)

        let rep = try XCTUnwrap(NSBitmapImageRep(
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
        ))
        rep.size = rect.size

        let base = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        let cg = base.cgContext
        cg.saveGState()
        cg.translateBy(x: 0, y: CGFloat(height))
        cg.scaleBy(x: 1, y: -1)
        let flipped = NSGraphicsContext(cgContext: cg, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = flipped
        block.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        cg.restoreGState()

        func maxAlpha(inRowRange rows: Range<Int>) -> CGFloat {
            var best: CGFloat = 0
            for y in rows {
                for x in 0..<width {
                    if let color = rep.colorAt(x: x, y: y) {
                        best = max(best, color.alphaComponent)
                    }
                }
            }
            return best
        }

        let topLineAlpha = maxAlpha(inRowRange: 4..<16)
        let bottomEdgeAlpha = maxAlpha(inRowRange: (height - 2)..<height)
        XCTAssertGreaterThan(topLineAlpha, 0.8, "顶部完整行应保持高不透明度")
        XCTAssertLessThan(bottomEdgeAlpha, 0.25, "超出框底部的文本应渐隐接近透明")
    }

    func testDiamondAutoSizingFitsTextInsideLabelAreaWithoutOverflow() {
        let text = "登录密码正确？还有什么"
        let node = Node(id: "d1", type: .decision, text: text, pos: .zero, size: NodeShape.diamond.placementSize)
        let size = TextMeasurer.measure(text: text, for: node)
        XCTAssertLessThanOrEqual(size.w, 220, "菱形自动扩宽应保持均衡比例并适时折行")
        XCTAssertGreaterThanOrEqual(size.h, 100, "两行文本的菱形应具备足够高度以避免压边")

        let rect = CGRect(x: 0, y: 0, width: size.w, height: size.h)
        let inset = NodeShape.diamond.labelArea(in: rect).insetBy(dx: TextMeasurer.insetX, dy: TextMeasurer.insetY)
        let block = TextLayout.Block(text, width: inset.width, font: node.textStyle.font(), alignment: node.textStyle.alignment)
        XCTAssertTrue(block.overflow(in: inset).isEmpty, "自适应尺寸后的菱形文本应完整落在安全区内")
    }

    func testTextShapeClassificationAndTypographyHelpers() {
        XCTAssertTrue(NodeShape.text.isTextShape)
        XCTAssertTrue(NodeShape.textBox.isTextShape)
        XCTAssertTrue(NodeShape.listItem.isTextShape)
        XCTAssertFalse(NodeShape.roundRect.isTextShape)
        XCTAssertFalse(NodeShape.diamond.isTextShape)
        XCTAssertFalse(NodeShape.actor.isTextShape)

        XCTAssertEqual(NodeTextStyle.Face.regular.togglingBold(), .bold)
        XCTAssertEqual(NodeTextStyle.Face.italic.togglingBold(), .boldItalic)
        XCTAssertEqual(NodeTextStyle.Face.boldItalic.togglingItalic(), .bold)
        XCTAssertEqual(NodeTextStyle.steppedSize(from: 13, direction: 1), 14)
        XCTAssertEqual(NodeTextStyle.steppedSize(from: 13, direction: -1), 12)
        XCTAssertEqual(NodeTextStyle.steppedSize(from: 72, direction: 1), 72)
        XCTAssertEqual(NodeTextStyle.steppedSize(from: 8, direction: -1), 8)
    }
}
