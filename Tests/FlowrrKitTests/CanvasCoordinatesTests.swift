import CoreGraphics
import XCTest
@testable import FlowrrKit

final class CanvasCoordinatesTests: XCTestCase {
    func testCenteredTransformPlacesOriginAtViewportCenterAndPreservesZoom() {
        let size = CGSize(width: 800, height: 600)
        let transform = CanvasTransform.centered(on: .zero, in: size, zoom: 1.5)
        XCTAssertEqual(transform.zoom, 1.5, accuracy: 1e-6)
        XCTAssertEqual(transform.viewPoint(.zero).x, 400, accuracy: 1e-6)
        XCTAssertEqual(transform.viewPoint(.zero).y, 300, accuracy: 1e-6)
        XCTAssertEqual(transform.documentPoint(CGPoint(x: 400, y: 300)).x, 0, accuracy: 1e-6)
        XCTAssertEqual(transform.documentPoint(CGPoint(x: 400, y: 300)).y, 0, accuracy: 1e-6)
    }

    func testCenteredTransformClampsExtremeZoom() {
        let size = CGSize(width: 500, height: 400)
        XCTAssertEqual(CanvasTransform.centered(on: .zero, in: size, zoom: 0.01).zoom, 0.1, accuracy: 1e-6)
        XCTAssertEqual(CanvasTransform.centered(on: .zero, in: size, zoom: 20).zoom, 8, accuracy: 1e-6)
        XCTAssertEqual(CanvasTransform.centered(on: .zero, in: size, zoom: .nan).zoom, 1, accuracy: 1e-6)
    }

    func testMajorStepAdaptsCleanlyAcrossZoomLevels() {
        XCTAssertEqual(CanvasCoordinates.majorStep(forZoom: 1.0), 100)
        XCTAssertEqual(CanvasCoordinates.majorStep(forZoom: 2.0), 50)
        XCTAssertEqual(CanvasCoordinates.majorStep(forZoom: 4.0), 20)
        XCTAssertEqual(CanvasCoordinates.majorStep(forZoom: 0.5), 200)
        XCTAssertEqual(CanvasCoordinates.majorStep(forZoom: 0.1), 1000)
    }

    func testTicksIncludeOriginAndMajorLabelsAcrossNegativeAndPositiveRange() {
        let ticks = CanvasCoordinates.ticks(viewMin: 20, viewMax: 620, pan: 320, zoom: 1.0)
        let majors = ticks.filter(\.isMajor)
        XCTAssertTrue(majors.contains { $0.label == "0" && abs($0.viewPosition - 320) < 1e-6 })
        XCTAssertTrue(majors.contains { $0.label == "-200" && abs($0.viewPosition - 120) < 1e-6 })
        XCTAssertTrue(majors.contains { $0.label == "200" && abs($0.viewPosition - 520) < 1e-6 })
        XCTAssertTrue(ticks.contains { !$0.isMajor && $0.label == nil })
    }

    func testFormatCoordinateNormalizesNegativeZeroAndIntegers() {
        XCTAssertEqual(CanvasCoordinates.formatCoordinate(-0.0), "0")
        XCTAssertEqual(CanvasCoordinates.formatCoordinate(0.0), "0")
        XCTAssertEqual(CanvasCoordinates.formatCoordinate(100.0), "100")
        XCTAssertEqual(CanvasCoordinates.formatCoordinate(-250.0), "-250")
    }

    func testAlignedTopLeftPlacesOriginAtTopLeftInsetAndPreservesZoom() {
        let inset = CGPoint(x: CanvasCoordinates.rulerThickness, y: CanvasCoordinates.rulerThickness)
        let transform = CanvasTransform.alignedTopLeft(at: .zero, inset: inset, zoom: 1.5)
        XCTAssertEqual(transform.zoom, 1.5, accuracy: 1e-6)
        XCTAssertEqual(transform.viewPoint(.zero).x, 20, accuracy: 1e-6)
        XCTAssertEqual(transform.viewPoint(.zero).y, 20, accuracy: 1e-6)
        XCTAssertEqual(transform.documentPoint(inset).x, 0, accuracy: 1e-6)
        XCTAssertEqual(transform.documentPoint(inset).y, 0, accuracy: 1e-6)

        let noInset = CanvasTransform.alignedTopLeft(at: .zero, inset: .zero, zoom: 1)
        XCTAssertEqual(noInset.pan, .zero)
        XCTAssertEqual(noInset.documentPoint(.zero), .zero)
    }

    func testAlignedTopLeftClampsExtremeZoom() {
        XCTAssertEqual(CanvasTransform.alignedTopLeft(at: .zero, inset: .zero, zoom: 0.01).zoom, 0.1, accuracy: 1e-6)
        XCTAssertEqual(CanvasTransform.alignedTopLeft(at: .zero, inset: .zero, zoom: 20).zoom, 8, accuracy: 1e-6)
        XCTAssertEqual(CanvasTransform.alignedTopLeft(at: .zero, inset: .zero, zoom: .nan).zoom, 1, accuracy: 1e-6)
    }

    func testCanvasOptionsDefaultsHideCoordinates() {
        let options = CanvasOptions()
        XCTAssertTrue(options.showGrid)
        XCTAssertFalse(options.showCoordinates)
    }
}
