import XCTest
@testable import Sonora

/// Быстрый поиск песни на YouTube с главной.
@MainActor
final class YouTubeQuickSearchTests: XCTestCase {
    func testSearchesYouTubeSourceAndKeepsResults() async throws {
        let api = TestMusicAPI()
        var requestedSource: SearchSource?
        var requestedQuery: String?
        api.onSearch = { query, source, _, _, _ in
            requestedQuery = query
            requestedSource = source
            return TestData.page([Self.makeResult(title: "Найдено")])
        }

        let model = YouTubeQuickSearchModel(api: api)
        model.query = "кино"
        model.submit()

        try await waitUntil { model.results.count == 1 }
        XCTAssertEqual(requestedQuery, "кино")
        XCTAssertEqual(requestedSource, .youtube)
        XCTAssertEqual(model.results.first?.title, "Найдено")
    }

    func testEmptyQueryClearsResults() async throws {
        let api = TestMusicAPI()
        api.onSearch = { _, _, _, _, _ in TestData.page([Self.makeResult(title: "Найдено")]) }

        let model = YouTubeQuickSearchModel(api: api)
        model.query = "кино"
        model.submit()
        try await waitUntil { model.results.count == 1 }

        model.query = ""

        XCTAssertTrue(model.results.isEmpty)
        XCTAssertEqual(model.state, .idle)
    }

    func testResetStartsFromCleanSheet() async throws {
        let api = TestMusicAPI()
        api.onSearch = { _, _, _, _, _ in TestData.page([Self.makeResult(title: "Найдено")]) }

        let model = YouTubeQuickSearchModel(api: api)
        model.query = "кино"
        model.submit()
        try await waitUntil { model.results.count == 1 }

        model.reset()

        XCTAssertEqual(model.query, "")
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertEqual(model.state, .idle)
    }

    func testFailureIsReported() async throws {
        let api = TestMusicAPI()
        api.onSearch = { _, _, _, _, _ in throw TestFailure(message: "YouTube недоступен") }

        let model = YouTubeQuickSearchModel(api: api)
        model.query = "кино"
        model.submit()

        try await waitUntil {
            if case .failed = model.state {
                return true
            }
            return false
        }
        guard case .failed(let message) = model.state else {
            return XCTFail("ожидалась ошибка поиска")
        }
        XCTAssertTrue(message.contains("YouTube недоступен"))
    }

    private static func makeResult(title: String) -> SearchResult {
        SearchResult(
            id: "youtube:abc",
            title: title,
            artist: "Исполнитель",
            durationSeconds: 200,
            artworkURL: nil,
            source: "youtube",
            sourceID: "abc",
            sourceURL: nil,
            trackID: nil,
            availableLocally: false,
            canImport: false
        )
    }
}
