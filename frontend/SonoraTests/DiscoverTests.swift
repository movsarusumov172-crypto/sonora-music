import XCTest
@testable import Sonora

// Методы классов @MainActor объявляем только async: SwiftPM на Linux собирает список
// тестов приведением типа, и синхронный @MainActor-метод роняет весь прогон.

/// Профиль прослушиваний: что и откуда слушает пользователь.
@MainActor
final class ListeningProfileTests: XCTestCase {
    private let ruHits = DiscoverCategory(
        id: "ru_hits",
        title: "Русские хиты",
        language: .ru,
        mood: "hits"
    )
    private let foreignHits = DiscoverCategory(
        id: "foreign_hits",
        title: "Зарубежные хиты",
        language: .foreign,
        mood: "hits"
    )

    func testPlayFromCategoryOutweighsPlainLanguageMatch() async {
        var profile = ListeningProfile()
        profile.recordPlay(categoryID: "ru_hits", language: .ru)
        profile.recordPlay(categoryID: nil, language: .foreign)
        profile.recordPlay(categoryID: nil, language: .foreign)

        let ranked = profile.ranked([foreignHits, ruHits])

        XCTAssertEqual(ranked.map(\.id), ["ru_hits", "foreign_hits"])
    }

    func testOrderOfServerIsKeptWhenScoresAreEqual() async {
        var profile = ListeningProfile()
        profile.recordPlay(categoryID: nil, language: .ru)

        let ranked = profile.ranked([ruHits, foreignHits])

        XCTAssertEqual(ranked.map(\.id), ["ru_hits", "foreign_hits"])
    }

    func testLanguageIsDetectedByCyrillicInTitle() async {
        XCTAssertEqual(MusicLanguage.detect(title: "Кино", artist: "Группа"), .ru)
        XCTAssertEqual(MusicLanguage.detect(title: "Yellow", artist: "Coldplay"), .foreign)
    }

    func testStoreKeepsCategoryOfLastPlay() async throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("listening-profile-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let store = ListeningProfileStore(fileURL: fileURL)
        let result = Self.makeResult(title: "Кино", artist: "Группа")
        store.recordYouTubePlay(result, categoryID: "ru_hits")

        XCTAssertEqual(store.profile.categoryPlays["ru_hits"], 1)
        XCTAssertEqual(store.profile.languagePlays[MusicLanguage.ru.rawValue], 1)

        let reloaded = ListeningProfileStore(fileURL: fileURL)
        XCTAssertEqual(reloaded.profile.categoryPlays["ru_hits"], 1)
    }

    func testOldProfileCanBeReadAndNewListeningIsSaved() async throws {
        let old = Data(#"{"categoryPlays":{"ru_hits":1},"languagePlays":{"ru":1}}"#.utf8)
        var profile = try JSONDecoder().decode(ListeningProfile.self, from: old)
        let track = TestData.track(1, artist: "Miyagi")
        profile.recordListened(track)
        let restored = try JSONDecoder().decode(
            ListeningProfile.self, from: JSONEncoder().encode(profile)
        )
        XCTAssertEqual(restored.listenedTracks?.first?.id, track.id)
        XCTAssertEqual(restored.categoryPlays["ru_hits"], 1)
    }

    private static func makeResult(title: String, artist: String) -> SearchResult {
        SearchResult(
            id: "youtube:abc",
            title: title,
            artist: artist,
            durationSeconds: 200,
            artworkURL: nil,
            source: "youtube",
            sourceID: "abc",
            sourceURL: nil,
            trackID: nil,
            availableLocally: false,
            canImport: true
        )
    }
}

@MainActor
final class PersonalRecommendationsTests: XCTestCase {
    func testFindsNewArtistsAndKeepsOnlyMatchingSongs() async {
        let api = TestMusicAPI()
        let heard = SearchResult(
            id: "heard", title: "Miyagi - Kosandra (Official Audio)", artist: "Hajime",
            durationSeconds: 200, artworkURL: nil, source: "youtube",
            sourceID: "abcdefghijk", sourceURL: nil, trackID: nil,
            availableLocally: false, canImport: true
        )
        let newSong = SearchResult(
            id: "new", title: "Скриптонит - Песня", artist: "Musica36",
            durationSeconds: 180, artworkURL: nil, source: "youtube",
            sourceID: "lmnopqrstuv", sourceURL: nil, trackID: nil,
            availableLocally: false, canImport: true
        )
        api.onSimilarArtists = { artist, title in
            XCTAssertEqual(artist, "Miyagi")
            XCTAssertEqual(title, "Kosandra")
            return ["Скриптонит"]
        }
        api.onSearch = { query, _, _, _, _ in
            query == "Скриптонит" ? TestData.page([heard, newSong]) : TestData.page([heard])
        }
        let store = PersonalRecommendations(api: api)
        await store.refresh(listened: [Track.remoteYouTube(heard)], serverHistory: [])
        XCTAssertEqual(store.discoveryItems.map(\.sourceID), ["lmnopqrstuv"])
    }

    func testSearchUsesHistoryAndExcludesHeardVideos() async {
        let api = TestMusicAPI()
        let heard = SearchResult(
            id: "heard", title: "Miyagi - Track", artist: "Hajime",
            durationSeconds: 200, artworkURL: nil, source: "youtube",
            sourceID: "abcdefghijk", sourceURL: nil, trackID: nil,
            availableLocally: false, canImport: true
        )
        let fresh = SearchResult(
            id: "fresh", title: "Miyagi - New", artist: "Hajime",
            durationSeconds: 180, artworkURL: nil, source: "youtube",
            sourceID: "lmnopqrstuv", sourceURL: nil, trackID: nil,
            availableLocally: false, canImport: true
        )
        api.onSearch = { query, _, _, _, _ in
            XCTAssertEqual(query, "Miyagi")
            return TestData.page([heard, fresh, fresh])
        }
        let store = PersonalRecommendations(api: api)
        await store.refresh(listened: [Track.remoteYouTube(heard)], serverHistory: [])
        XCTAssertEqual(store.items.map(\.sourceID), ["lmnopqrstuv"])
    }
}

/// Загрузка подборок с сервера.
@MainActor
final class DiscoverStoreTests: XCTestCase {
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

    func testLoadsCategoriesWithTheirItems() async {
        let api = TestMusicAPI()
        api.onDiscoverCategories = { TestData.page([self.ruHits, self.foreignSad]) }
        api.onDiscoverItems = { categoryID in
            TestData.page([Self.makeResult(title: "Песня \(categoryID)")])
        }

        let store = DiscoverStore(api: api)
        await store.load()

        XCTAssertEqual(store.categories.map(\.id), ["ru_hits", "foreign_sad"])
        XCTAssertEqual(store.items["ru_hits"]?.count, 1)
        XCTAssertEqual(store.items["foreign_sad"]?.count, 1)
        XCTAssertNil(store.errorMessage)
    }

    func testOneFailedCategoryDoesNotBreakOthers() async {
        let api = TestMusicAPI()
        api.onDiscoverCategories = { TestData.page([self.ruHits, self.foreignSad]) }
        api.onDiscoverItems = { categoryID in
            if categoryID == "foreign_sad" {
                throw TestFailure(message: "YouTube недоступен")
            }
            return TestData.page([Self.makeResult(title: "Песня")])
        }

        let store = DiscoverStore(api: api)
        await store.load()

        XCTAssertEqual(store.items["ru_hits"]?.count, 1)
        XCTAssertNil(store.items["foreign_sad"])
        XCTAssertNotNil(store.errorMessage)
    }

    func testRankingHidesCategoriesWithoutItems() async {
        let api = TestMusicAPI()
        api.onDiscoverCategories = { TestData.page([self.ruHits, self.foreignSad]) }
        api.onDiscoverItems = { categoryID in
            categoryID == "ru_hits" ? TestData.page([Self.makeResult(title: "Песня")]) : TestData.page([])
        }

        let store = DiscoverStore(api: api)
        await store.load()

        var profile = ListeningProfile()
        profile.recordPlay(categoryID: "foreign_sad", language: .foreign)

        let ranked = store.rankedCategories(using: profile)

        XCTAssertEqual(ranked.map(\.id), ["ru_hits"])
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
            canImport: true
        )
    }
}
