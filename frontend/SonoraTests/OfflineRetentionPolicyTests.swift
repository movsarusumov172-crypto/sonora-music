import XCTest
@testable import Sonora

final class OfflineRetentionPolicyTests: XCTestCase {
    func testRemovesOnlyAfterSevenDaysAndNeverCurrentTrack() {
        let now = Date()
        let week = OfflineRetentionPolicy.unusedInterval
        XCTAssertFalse(OfflineRetentionPolicy.canRemove(
            lastUsed: now.addingTimeInterval(-week + 1), now: now, isCurrent: false
        ))
        XCTAssertTrue(OfflineRetentionPolicy.canRemove(
            lastUsed: now.addingTimeInterval(-week), now: now, isCurrent: false
        ))
        XCTAssertFalse(OfflineRetentionPolicy.canRemove(
            lastUsed: now.addingTimeInterval(-week), now: now, isCurrent: true
        ))
    }
}
