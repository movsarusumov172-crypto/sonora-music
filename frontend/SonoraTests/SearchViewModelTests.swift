import XCTest
@testable import Sonora

/// Поиск: источник и режим намерения уходят на сервер как есть.
@MainActor
final class SearchViewModelTests: XCTestCase {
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
}
