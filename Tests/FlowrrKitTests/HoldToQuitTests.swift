import XCTest
@testable import FlowrrKit

final class HoldToQuitTests: XCTestCase {
    func testHoldingForTwoSecondsTriggersQuitExactlyOnce() {
        let tracker = HoldToQuitTracker(requiredDuration: 2.0)
        XCTAssertFalse(tracker.isHolding)
        XCTAssertEqual(tracker.beginHold(at: 10.0), .holding(progress: 0))
        XCTAssertTrue(tracker.isHolding)

        // Repeat keyDown does not reset the start timestamp.
        XCTAssertEqual(tracker.beginHold(at: 10.5), .holding(progress: 0.25))
        XCTAssertEqual(tracker.tick(at: 11.5), .holding(progress: 0.75))
        if case .holding(let progress) = tracker.tick(at: 11.99) {
            XCTAssertEqual(progress, 0.995, accuracy: 0.0001)
        } else {
            XCTFail("Should still be holding before 2.0s")
        }

        // Reaching 2.0s triggers quit.
        XCTAssertEqual(tracker.tick(at: 12.0), .triggered)
        XCTAssertFalse(tracker.isHolding)
        // Subsequent ticks stay triggered without resetting.
        XCTAssertEqual(tracker.tick(at: 12.5), .triggered)
    }

    func testReleasingEarlyCancelsAndResetsForNextHold() {
        let tracker = HoldToQuitTracker(requiredDuration: 2.0)
        XCTAssertEqual(tracker.beginHold(at: 1.0), .holding(progress: 0))
        XCTAssertEqual(tracker.tick(at: 2.4), .holding(progress: 0.7))

        tracker.cancel()
        XCTAssertFalse(tracker.isHolding)
        XCTAssertEqual(tracker.tick(at: 5.0), .idle)

        // A fresh hold starts from 0 again.
        XCTAssertEqual(tracker.beginHold(at: 5.0), .holding(progress: 0))
        XCTAssertEqual(tracker.tick(at: 6.0), .holding(progress: 0.5))
        XCTAssertEqual(tracker.tick(at: 7.0), .triggered)
    }
}
