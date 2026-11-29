import XCTest
@testable import Sonora

final class RemoteYouTubeTrackTests: XCTestCase {
    private func result(_ videoID: String, source: String = "youtube") -> SearchResult {
        SearchResult(
            id: "youtube:\(videoID)",
            title: "Песня \(videoID)",
            artist: "Канал",
            durationSeconds: 200,
            artworkURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg",
            source: source,
            sourceID: videoID,
            sourceURL: nil,
            trackID: nil,
            availableLocally: false,
            canImport: true
        )
    }

    func testSameVideoGetsSameIdentifier() {
        let first = Track.remoteYouTube(result("abcdefghijk"))
        let second = Track.remoteYouTube(result("abcdefghijk"))
        let other = Track.remoteYouTube(result("zyxwvutsrqp"))

        XCTAssertEqual(first.id, second.id)
        XCTAssertNotEqual(first.id, other.id)
        XCTAssertTrue(first.isRemoteYouTube)
        XCTAssertEqual(first.youtubeVideoID, "abcdefghijk")
    }

    func testRoundTripsToSearchResultForDownload() throws {
        let track = Track.remoteYouTube(result("abcdefghijk"))
        let back = try XCTUnwrap(track.youtubeSearchResult)

        XCTAssertEqual(back.importKey, "youtube:abcdefghijk")
        XCTAssertEqual(back.title, track.title)
        XCTAssertNil(TestData.track(1).youtubeSearchResult, "песня медиатеки — не YouTube")
    }

    func testOnlyValidYouTubeResultsBecomeTracks() {
        let tracks = YouTubeListening.tracks(for: [
            result("abcdefghijk"),
            result("short"),
            result("abcdefghijk", source: "library"),
        ])
        XCTAssertEqual(tracks.map(\.youtubeVideoID), ["abcdefghijk"])
    }

    func testServerQueueSkipsYouTubeSongs() {
        let library = TestData.tracks(2)
        let youtube = Track.remoteYouTube(result("abcdefghijk"))
        var queue = QueueManager()
        queue.replace(with: [library[0], youtube, library[1]], startAt: 2)

        let state = QueueState.serverWindow(of: queue, limit: 1000)

        XCTAssertEqual(state.trackIDs, library.map(\.id))
        XCTAssertEqual(state.currentIndex, 1, "текущая песня медиатеки сохраняет свой номер")
    }

    func testServerQueueHasNoCurrentWhenYouTubeSongPlays() {
        let library = TestData.tracks(1)
        var queue = QueueManager()
        queue.replace(with: [library[0], Track.remoteYouTube(result("abcdefghijk"))], startAt: 1)

        let state = QueueState.serverWindow(of: queue, limit: 1000)

        XCTAssertEqual(state.trackIDs, [library[0].id])
        XCTAssertNil(state.currentIndex)
    }
}
