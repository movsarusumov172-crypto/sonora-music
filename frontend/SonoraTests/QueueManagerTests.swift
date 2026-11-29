import XCTest
@testable import Sonora

final class QueueManagerTests: XCTestCase {
    private let tracks = TestData.tracks(5)

    private func makeQueue(startAt index: Int = 0) -> QueueManager {
        var queue = QueueManager()
        queue.replace(with: tracks, startAt: index)
        return queue
    }

    func testAdvancesThroughQueueAndStopsAtEndWithoutRepeat() {
        var queue = makeQueue(startAt: 3)
        XCTAssertEqual(queue.advance(userInitiated: false), tracks[4])
        XCTAssertNil(queue.advance(userInitiated: false))
        XCTAssertEqual(queue.currentTrack, tracks[4], "в конце очереди текущий трек не меняется")
        XCTAssertFalse(queue.hasNext)
    }

    func testRepeatAllWrapsAround() {
        var queue = makeQueue(startAt: 4)
        queue.repeatMode = .all
        XCTAssertTrue(queue.hasNext)
        XCTAssertEqual(queue.advance(userInitiated: false), tracks[0])
    }

    func testRepeatOneHoldsTrackUnlessUserSkips() {
        var queue = makeQueue(startAt: 1)
        queue.repeatMode = .one
        XCTAssertEqual(queue.advance(userInitiated: false), tracks[1])
        XCTAssertEqual(queue.advance(userInitiated: true), tracks[2])
    }

    func testRepeatOneDoesNotWrapToStartOnUserSkip() {
        var queue = makeQueue(startAt: 4)
        queue.repeatMode = .one
        XCTAssertFalse(queue.hasNext)
        XCTAssertNil(queue.advance(userInitiated: true), "«Далее» не должно прыгать на первый трек")
        XCTAssertEqual(queue.currentTrack, tracks[4])
    }

    func testGoBackStaysOnFirstTrackWithoutRepeat() {
        var queue = makeQueue(startAt: 0)
        XCTAssertEqual(queue.goBack(), tracks[0])
        queue.repeatMode = .all
        XCTAssertEqual(queue.goBack(), tracks[4])
    }

    func testShuffleKeepsCurrentTrackFirstAndRestoresOrder() {
        var queue = makeQueue(startAt: 2)
        var generator = SeededGenerator(seed: 7)
        queue.setShuffle(true, using: &generator)

        XCTAssertTrue(queue.isShuffled)
        XCTAssertEqual(queue.currentIndex, 0)
        XCTAssertEqual(queue.currentTrack, tracks[2])
        XCTAssertEqual(Set(queue.entries.map(\.track.id)), Set(tracks.map(\.id)))

        queue.setShuffle(false, using: &generator)
        XCTAssertEqual(queue.entries.map(\.track), tracks)
        XCTAssertEqual(queue.currentIndex, 2)
        XCTAssertEqual(queue.currentTrack, tracks[2])
    }

    func testInsertNextPlacesTrackAfterCurrent() {
        var queue = makeQueue(startAt: 1)
        let extra = TestData.track(99)
        queue.insertNext(extra)
        XCTAssertEqual(queue.upcomingEntries.first?.track, extra)
        XCTAssertEqual(queue.entries.count, 6)
    }

    func testSameTrackCanAppearTwice() {
        var queue = makeQueue()
        queue.append(tracks[0])
        XCTAssertEqual(queue.entries.filter { $0.track.id == tracks[0].id }.count, 2)
        XCTAssertEqual(Set(queue.entries.map(\.id)).count, 6, "у каждого элемента свой id")
    }

    func testRemovingEarlierEntryKeepsCurrentTrack() {
        var queue = makeQueue(startAt: 3)
        queue.remove(entryID: queue.entries[1].id)
        XCTAssertEqual(queue.currentTrack, tracks[3])
        XCTAssertEqual(queue.currentIndex, 2)
    }

    func testCurrentEntryCannotBeRemoved() {
        var queue = makeQueue(startAt: 2)
        let currentID = queue.entries[2].id
        queue.remove(entryID: currentID)
        XCTAssertEqual(queue.entries.count, 5)
    }

    func testMoveFollowsOnMoveSemanticsAndTracksCurrent() {
        var queue = makeQueue(startAt: 1)
        queue.move(from: 0, to: 3)
        let expectedOrder = [tracks[1], tracks[2], tracks[0], tracks[3], tracks[4]]
        XCTAssertEqual(queue.entries.map(\.track), expectedOrder)
        XCTAssertEqual(queue.currentTrack, tracks[1])
        XCTAssertEqual(queue.currentIndex, 0)
    }

    func testRemoveEntriesWithTrackIDKeepsCurrentOccurrence() {
        var queue = makeQueue(startAt: 0)
        queue.append(tracks[0])
        queue.removeEntries(withTrackID: tracks[0].id)
        XCTAssertEqual(queue.entries.count, 5)
        XCTAssertEqual(queue.currentTrack, tracks[0])
    }

    func testServerWindowKeepsCurrentTrackInsideLimit() {
        var queue = QueueManager()
        queue.replace(with: TestData.tracks(12), startAt: 10)
        let state = QueueState.serverWindow(of: queue, limit: 5)

        XCTAssertEqual(state.trackIDs.count, 5)
        XCTAssertEqual(state.currentIndex.map { state.trackIDs[$0] }, queue.currentTrack?.id)
    }

    func testRestoresQueueFromServerSkippingUnknownTracks() {
        let known = TestData.tracks(3)
        let unknownID = UUID()
        let state = QueueState(
            trackIDs: [known[0].id, unknownID, known[1].id, known[2].id],
            currentIndex: 2,
            shuffle: true,
            repeatMode: .all
        )
        let lookup = Dictionary(uniqueKeysWithValues: known.map { ($0.id, $0) })
        let queue = QueueManager.restored(from: state) { lookup[$0] }

        XCTAssertEqual(queue.entries.map(\.track), known)
        XCTAssertEqual(queue.currentTrack, known[1])
        XCTAssertTrue(queue.isShuffled)
        XCTAssertEqual(queue.repeatMode, .all)
    }

    func testEmptyUpdateForQueueWithoutTrack() {
        let update = PlaybackUpdate.current(trackID: nil, positionSeconds: 42, isPlaying: true)
        XCTAssertEqual(update, .empty)
    }
}

/// Детерминированный генератор, чтобы shuffle в тестах был воспроизводимым.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
