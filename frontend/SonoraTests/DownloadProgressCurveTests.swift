import XCTest
@testable import Sonora

final class DownloadProgressCurveTests: XCTestCase {
    func testStartsAtZeroAndGrowsSteadily() {
        XCTAssertEqual(DownloadProgressCurve.displayed(elapsedSeconds: 0, realFraction: nil), 0)
        let early = DownloadProgressCurve.displayed(elapsedSeconds: 3, realFraction: nil)
        let later = DownloadProgressCurve.displayed(elapsedSeconds: 10, realFraction: nil)
        XCTAssertGreaterThan(early, 0.2)
        XCTAssertGreaterThan(later, early)
    }

    func testNeverPassesHoldPointOnItsOwn() {
        let veryLate = DownloadProgressCurve.displayed(elapsedSeconds: 600, realFraction: nil)
        XCTAssertLessThanOrEqual(veryLate, DownloadProgressCurve.holdFraction)
        XCTAssertGreaterThan(veryLate, 0.94)
    }

    func testUsesRealProgressWhenItIsAhead() {
        let shown = DownloadProgressCurve.displayed(elapsedSeconds: 1, realFraction: 0.8)
        XCTAssertEqual(shown, 0.8 * DownloadProgressCurve.holdFraction, accuracy: 0.0001)
    }

    func testRealProgressIsCappedAtHoldPoint() {
        let shown = DownloadProgressCurve.displayed(elapsedSeconds: 1, realFraction: 1.5)
        XCTAssertEqual(shown, DownloadProgressCurve.holdFraction, accuracy: 0.0001)
    }
}
