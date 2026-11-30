import XCTest
@testable import Sonora

/// Поиск: источник и режим намерения уходят на сервер как есть.
@MainActor
final class SearchViewModelTests: XCTestCase {
    func testRecognizesOnlySpotifyPlaylistLinks() {
        let id = "37i9dQZEVXbMDoHDwVN2tF"
        XCTAssertEqual(SearchViewModel.spotifyPlaylistID(from: "https://open.spotify.com/playlist/\(id)?si=test"), id)
        XCTAssertNil(SearchViewModel.spotifyPlaylistID(from: "https://open.spotify.com.evil.test/playlist/\(id)"))
        XCTAssertNil(SearchViewModel.spotifyPlaylistID(from: "https://open.spotify.com/track/\(id)"))
    }

    func testRecognizesDeezerPlaylistLinks() async {
        XCTAssertEqual(
            SearchViewModel.deezerPlaylistID(from: "https://www.deezer.com/ru/playlist/908622995"),
            "908622995"
        )
        XCTAssertNil(SearchViewModel.deezerPlaylistID(from: "https://evil.example/playlist/123"))
        XCTAssertNil(SearchViewModel.deezerPlaylistID(from: "https://deezer.com/playlist/12abc"))
        XCTAssertTrue(SearchViewModel.isDeezerShortLink("https://deezer.page.link/example"))
        XCTAssertFalse(SearchViewModel.isDeezerShortLink("https://deezer.page.link.evil.test/abc"))
    }

    func testSendsSourceAndModeToServer() async throws {
        let api = TestMusicAPI()
        var capturedSource: SearchSource?
        var capturedMode: SearchMode?
        api.onSearch = { _, source, mode, _, _ in
            capturedSource = source
            capturedMode = mode
            return TestData.page([])
        }

        let model = SearchViewModel(api: api, historyStore: SearchHistoryStore())
        model.source = .youtube
        model.searchMode = .phonk
        model.query = "drift"

        try await waitUntil { capturedMode != nil }
        XCTAssertEqual(capturedSource, .youtube)
        XCTAssertEqual(capturedMode, .phonk)
    }

    func testModeChangeTriggersNewSearch() async throws {
        let api = TestMusicAPI()
        var requests = 0
        api.onSearch = { _, _, _, _, _ in
            requests += 1
            return TestData.page([])
        }

        let model = SearchViewModel(api: api, historyStore: SearchHistoryStore())
        model.query = "drift"
        try await waitUntil { requests == 1 }

        model.searchMode = .remix
        try await waitUntil { requests == 2 }
    }

    func testAllModesAreSupported() {
        let values = Set(SearchMode.allCases.map(\.rawValue))

        XCTAssertEqual(
            values,
            ["all", "tracks", "remix", "slowed", "sped_up", "phonk", "videos"]
        )
    }

    func testParsesPublicYouTubePlaylistLink() {
        let playlistID = SearchViewModel.youtubePlaylistID(
            from: "https://www.youtube.com/playlist?list=PL1234567890&si=share"
        )

        XCTAssertEqual(playlistID, "PL1234567890")
    }

    func testRejectsNonYouTubePlaylistLinks() {
        XCTAssertNil(
            SearchViewModel.youtubePlaylistID(
                from: "https://youtube.com.evil.example/playlist?list=PL1234567890"
            )
        )
        XCTAssertNil(
            SearchViewModel.youtubePlaylistID(from: "https://www.youtube.com/watch?v=abcdefghijk")
        )
    }
}
