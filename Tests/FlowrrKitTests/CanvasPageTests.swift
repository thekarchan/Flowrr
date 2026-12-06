import CoreGraphics
import XCTest
@testable import FlowrrKit

final class CanvasPageTests: XCTestCase {
    func testInfiniteAndPaperPresetsComputeExpectedSizes() {
        XCTAssertNil(CanvasPageSetup.infinite.pageSize)
        XCTAssertFalse(CanvasPageSetup.infinite.isPaged)

        let a4Portrait = CanvasPageSetup(preset: .a4, orientation: .portrait)
        XCTAssertEqual(a4Portrait.pageSize, Size2(w: 595, h: 842))

        let a4Landscape = CanvasPageSetup(preset: .a4, orientation: .landscape)
        XCTAssertEqual(a4Landscape.pageSize, Size2(w: 842, h: 595))

        let letter = CanvasPageSetup(preset: .letter, orientation: .portrait)
        XCTAssertEqual(letter.pageSize, Size2(w: 612, h: 792))
    }

    func testCustomSizeClampsAndRoundTripsStorageEncoding() {
        let custom = CanvasPageSetup(preset: .custom, orientation: .portrait, customWidth: 1280, customHeight: 720)
        XCTAssertEqual(custom.pageSize, Size2(w: 1280, h: 720))

        let encoded = custom.encoded()
        let decoded = CanvasPageSetup.decoded(from: encoded)
        XCTAssertEqual(decoded, custom)

        let clamped = CanvasPageSetup(preset: .custom, customWidth: 50, customHeight: 99999)
        XCTAssertEqual(clamped.pageSize, Size2(w: CanvasPageSetup.minCustomDimension,
                                               h: CanvasPageSetup.maxCustomDimension))
        XCTAssertEqual(CanvasPageSetup.decoded(from: "invalid-json"), .infinite)
    }

    func testSinglePageWhenEmptyOrWithinFirstSheet() {
        let a4 = Size2(w: 595, h: 842)
        let empty = CanvasPageLayout.layout(pageSize: a4, contentBounds: nil)
        XCTAssertEqual(empty.columns, 1)
        XCTAssertEqual(empty.rows, 1)
        XCTAssertEqual(empty.pageCount, 1)
        XCTAssertEqual(empty.sheetBounds, CGRect(x: 0, y: 0, width: 595, height: 842))

        let inside = CanvasPageLayout.layout(pageSize: a4, contentBounds: CGRect(x: 40, y: 60, width: 400, height: 500))
        XCTAssertEqual(inside.pageCount, 1)
        XCTAssertEqual(inside.sheetBounds, CGRect(x: 0, y: 0, width: 595, height: 842))

        // Exactly touching the right/bottom boundary does not create a spurious extra page.
        let exact = CanvasPageLayout.layout(pageSize: a4, contentBounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        XCTAssertEqual(exact.pageCount, 1)
    }

    func testAutoTilesAdditionalPagesWhenContentExceedsSheetInAnyDirection() {
        let a4 = Size2(w: 595, h: 842)

        // Exceeds right edge → 2x1 horizontal splice
        let rightOverflow = CanvasPageLayout.layout(
            pageSize: a4,
            contentBounds: CGRect(x: 100, y: 100, width: 600, height: 100)
        )
        XCTAssertEqual(rightOverflow.columns, 2)
        XCTAssertEqual(rightOverflow.rows, 1)
        XCTAssertEqual(rightOverflow.pageCount, 2)
        XCTAssertEqual(rightOverflow.sheetBounds, CGRect(x: 0, y: 0, width: 1190, height: 842))

        // Exceeds bottom edge → 1x2 vertical splice
        let bottomOverflow = CanvasPageLayout.layout(
            pageSize: a4,
            contentBounds: CGRect(x: 100, y: 800, width: 120, height: 120)
        )
        XCTAssertEqual(bottomOverflow.columns, 1)
        XCTAssertEqual(bottomOverflow.rows, 2)
        XCTAssertEqual(bottomOverflow.pageCount, 2)

        // Exceeds left and top edges (negative coordinates) → splices to (-1, -1)...(0, 0)
        let negativeOverflow = CanvasPageLayout.layout(
            pageSize: a4,
            contentBounds: CGRect(x: -40, y: -20, width: 200, height: 120)
        )
        XCTAssertEqual(negativeOverflow.minCol, -1)
        XCTAssertEqual(negativeOverflow.maxCol, 0)
        XCTAssertEqual(negativeOverflow.minRow, -1)
        XCTAssertEqual(negativeOverflow.maxRow, 0)
        XCTAssertEqual(negativeOverflow.pageCount, 4)
        XCTAssertEqual(negativeOverflow.tiles.count, 4)
        XCTAssertEqual(negativeOverflow.tiles.first?.index, 1)
        XCTAssertEqual(negativeOverflow.tiles.last?.index, 4)
    }
}
