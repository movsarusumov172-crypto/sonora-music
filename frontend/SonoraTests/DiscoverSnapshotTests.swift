import XCTest
@testable import Sonora

/// Подборки сохраняются на устройстве и не пропадают из-за неудачного обновления.
@MainActor
final class DiscoverSnapshotTests: XCTestCase {
    /// XCTest создаёт новый экземпляр класса на каждый тест, поэтому файл у каждого свой.
    private let snapshotURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("discover-\(UUID().uuidString).json")

    private let ruHits = DiscoverCategory(
        id: "ru_hits",
        title: "Русские хиты",
        language: .ru,
        mood: "hits"
    )
    private let foreignSad = DiscoverCategory(
        id: "foreign_sad",
        title: "Зарубежные грустные",
        language: .foreign,
        mood: "sad"
    )

    private func removeSnapshotAfterTest() {
        let url = snapshotURL
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func testRestoresShelvesAfterRestartWithoutNetwork() async {
        removeSnapshotAfterTest()
        let api = TestMusicAPI()
        api.onDiscoverCategories = { TestData.page([self.ruHits]) }
        api.onDiscoverItems = { _ in TestData.page([Self.result("Песня")]) }
        let firstLaunch = DiscoverStore(api: api, snapshotURL: snapshotURL)
        await firstLaunch.load()

        let secondLaunch = DiscoverStore(api: TestMusicAPI(), snapshotURL: snapshotURL)
        secondLaunch.loadCachedSnapshot()

        XCTAssertEqual(secondLaunch.categories.map(\.id), ["ru_hits"])
        XCTAssertEqual(secondLaunch.items["ru_hits"]?.first?.title, "Песня")
    }

    func testFailedCategoryKeepsPreviousSongs() async {
        removeSnapshotAfterTest()
        let api = TestMusicAPI()
        api.onDiscoverCategories = { TestData.page([self.ruHits, self.foreignSad]) }
        api.onDiscoverItems = { categoryID in TestData.page([Self.result("Старая \(categoryID)")]) }
        let store = DiscoverStore(api: api, snapshotURL: snapshotURL)
        await store.load()

        api.onDiscoverItems = { categoryID in
            if categoryID == "foreign_sad" {
                throw TestFailure(message: "YouTube недоступен")
            }
            return TestData.page([Self.result("Новая \(categoryID)")])
        }
        await store.load()

        XCTAssertEqual(store.items["ru_hits"]?.first?.title, "Новая ru_hits")
        XCTAssertEqual(store.items["foreign_sad"]?.first?.title, "Старая foreign_sad")
        XCTAssertNotNil(store.errorMessage)
    }

    private static func result(_ title: String) -> SearchResult {
        SearchResult(
            id: "youtube:\(title)",
            title: title,
            artist: "Исполнитель",
            durationSeconds: 200,
            artworkURL: nil,
            source: "youtube",
            sourceID: "abcdefghijk",
            sourceURL: nil,
            trackID: nil,
            availableLocally: false,
            canImport: true
        )
    }
}
