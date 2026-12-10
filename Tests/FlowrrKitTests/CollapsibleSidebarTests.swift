import XCTest

final class CollapsibleSidebarTests: XCTestCase {
    func testExpandedAndCollapsedMetricsWithMotionEnabled() {
        let expanded = CollapsibleSidebarMetrics(
            expandedWidth: 244, progress: 1, isExpanded: true, reduceMotion: false
        )
        XCTAssertEqual(expanded.visibleWidth, 245)
        XCTAssertTrue(expanded.shouldMountSidebar)
        XCTAssertEqual(expanded.contentOpacity, 1, accuracy: 0.0001)
        XCTAssertEqual(expanded.dividerOpacity, 1, accuracy: 0.0001)
        XCTAssertTrue(expanded.allowsResize)

        let midCollapse = CollapsibleSidebarMetrics(
            expandedWidth: 244, progress: 0.5, isExpanded: false, reduceMotion: false
        )
        XCTAssertEqual(midCollapse.visibleWidth, 122.5, accuracy: 0.0001)
        XCTAssertTrue(midCollapse.shouldMountSidebar)
        XCTAssertGreaterThan(midCollapse.contentOpacity, 0)
        XCTAssertLessThan(midCollapse.contentOpacity, 1)
        XCTAssertEqual(midCollapse.dividerOpacity, 1, accuracy: 0.0001)
        XCTAssertFalse(midCollapse.allowsResize)

        let collapsed = CollapsibleSidebarMetrics(
            expandedWidth: 244, progress: 0, isExpanded: false, reduceMotion: false
        )
        XCTAssertEqual(collapsed.visibleWidth, 0)
        XCTAssertFalse(collapsed.shouldMountSidebar)
        XCTAssertEqual(collapsed.contentOpacity, 0)
        XCTAssertEqual(collapsed.dividerOpacity, 0)
        XCTAssertFalse(collapsed.allowsResize)
    }

    func testExpandStartMountsSidebarImmediatelyForSmoothEntry() {
        let expandStart = CollapsibleSidebarMetrics(
            expandedWidth: 244, progress: 0, isExpanded: true, reduceMotion: false
        )
        XCTAssertEqual(expandStart.visibleWidth, 0)
        XCTAssertTrue(expandStart.shouldMountSidebar)
        XCTAssertFalse(expandStart.allowsResize)
    }

    func testOvershootProgressClampsSafely() {
        let negative = CollapsibleSidebarMetrics(
            expandedWidth: 244, progress: -0.2, isExpanded: false, reduceMotion: false
        )
        XCTAssertEqual(negative.visibleWidth, 0)
        XCTAssertFalse(negative.shouldMountSidebar)

        let overflow = CollapsibleSidebarMetrics(
            expandedWidth: 244, progress: 1.2, isExpanded: true, reduceMotion: false
        )
        XCTAssertEqual(overflow.visibleWidth, 245)
        XCTAssertEqual(overflow.contentOpacity, 1)
    }

    func testReduceMotionAvoidsHorizontalSlide() {
        let expanding = CollapsibleSidebarMetrics(
            expandedWidth: 244, progress: 0.4, isExpanded: true, reduceMotion: true
        )
        XCTAssertEqual(expanding.visibleWidth, 245)
        XCTAssertTrue(expanding.shouldMountSidebar)
        XCTAssertEqual(expanding.contentOpacity, 0.4, accuracy: 0.0001)
        XCTAssertTrue(expanding.allowsResize)

        let collapsed = CollapsibleSidebarMetrics(
            expandedWidth: 244, progress: 0.4, isExpanded: false, reduceMotion: true
        )
        XCTAssertEqual(collapsed.visibleWidth, 0)
        XCTAssertFalse(collapsed.shouldMountSidebar)
        XCTAssertEqual(collapsed.contentOpacity, 0)
        XCTAssertFalse(collapsed.allowsResize)
    }

    func testClampedWidthRespectsBounds() {
        XCTAssertEqual(CollapsibleSidebarMetrics.clampedWidth(180, min: 232, max: 304), 232)
        XCTAssertEqual(CollapsibleSidebarMetrics.clampedWidth(260, min: 232, max: 304), 260)
        XCTAssertEqual(CollapsibleSidebarMetrics.clampedWidth(400, min: 232, max: 304), 304)
    }
}
