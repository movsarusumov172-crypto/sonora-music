import XCTest
@testable import Sonora

// Методы классов @MainActor объявляем только async: SwiftPM на Linux собирает список
// тестов приведением типа, и синхронный @MainActor-метод роняет весь прогон.
@MainActor
final class YouTubeMusicHomeStoreTests: XCTestCase {
    /// XCTest создаёт новый экземпляр класса на каждый тест, поэтому файл у каждого свой.
    private let snapshotURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("ytmusic-home-\(UUID().uuidString).json")

    private let mix = YouTubeMusicPlaylistCard(
        playlistID: "RDTMAK5uy_supermix",
        title: "Мой супермикс",
        subtitle: "Miyagi, Andy Panda",
        artworkURL: nil
    )

    private func removeSnapshotAfterTest() {
        let url = snapshotURL
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func connectedAPI() -> TestMusicAPI {
        let api = TestMusicAPI()
        let home = YouTubeMusicHome(shelves: [
            YouTubeMusicShelf(id: "shelf-0", title: "Миксы для вас", songs: [], playlists: [mix]),
            YouTubeMusicShelf(
                id: "shelf-1",
                title: "Находки дня",
                songs: [Self.song("Kosandra", videoID: "HbkC9qHA6wU")],
                playlists: []
            ),
        ])
        api.onYouTubeMusicAccount = { YouTubeMusicAccount(connected: true) }
        api.onYouTubeMusicHome = { _ in home }
        return api
    }

    func testConnectedAccountLoadsShelvesAndPreparesSongs() async throws {
        removeSnapshotAfterTest()
        let api = connectedAPI()
        let store = YouTubeMusicHomeStore(api: api, snapshotURL: snapshotURL)

        await store.load()

        XCTAssertEqual(store.account, .connected)
        XCTAssertEqual(store.shelves.map(\.title), ["Миксы для вас", "Находки дня"])
        XCTAssertNil(store.errorMessage)
        // Подготовка звука уходит в фоне: ждём, пока задача дойдёт до сервера (до секунды).
        for _ in 0..<100 where api.prefetchedVideoIDs.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(api.prefetchedVideoIDs, ["HbkC9qHA6wU"])
    }

    func testShelvesSurviveRestartWithoutNetwork() async {
        removeSnapshotAfterTest()
        let firstLaunch = YouTubeMusicHomeStore(api: connectedAPI(), snapshotURL: snapshotURL)
        await firstLaunch.load()

        let secondLaunch = YouTubeMusicHomeStore(api: TestMusicAPI(), snapshotURL: snapshotURL)
        secondLaunch.loadCachedSnapshot()

        XCTAssertEqual(secondLaunch.account, .connected)
        XCTAssertEqual(secondLaunch.shelves.first?.playlists.first?.title, "Мой супермикс")
    }

    func testDisconnectedAccountShowsNothingAndForgetsSnapshot() async {
        removeSnapshotAfterTest()
        let api = connectedAPI()
        let store = YouTubeMusicHomeStore(api: api, snapshotURL: snapshotURL)
        await store.load()

        api.onYouTubeMusicAccount = { YouTubeMusicAccount(connected: false) }
        await store.load()

        XCTAssertEqual(store.account, .disconnected)
        XCTAssertTrue(store.shelves.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotURL.path))
    }

    func testFailedRefreshKeepsShelvesAndReportsError() async {
        let api = connectedAPI()
        let store = YouTubeMusicHomeStore(api: api, snapshotURL: nil)
        await store.load()

        api.onYouTubeMusicHome = { _ in throw TestFailure(message: "YouTube Music не ответил") }
        await store.load(refresh: true)

        XCTAssertEqual(store.shelves.count, 2, "старые полки остаются на экране")
        XCTAssertNotNil(store.errorMessage)
    }

    func testMixReturnsOnlyListenableSongs() async {
        let api = connectedAPI()
        api.onYouTubeMusicPlaylist = { id in
            YouTubePlaylist(
                id: id,
                title: "Мой супермикс",
                channel: "YouTube Music",
                artworkURL: nil,
                totalCount: 2,
                truncated: false,
                items: [
                    Self.song("Kosandra", videoID: "HbkC9qHA6wU"),
                    Self.song("Без видео", videoID: "bad"),
                ]
            )
        }
        let store = YouTubeMusicHomeStore(api: api, snapshotURL: nil)

        let songs = await store.songs(of: mix)

        XCTAssertEqual(songs?.map(\.title), ["Kosandra"])
        XCTAssertNil(store.loadingPlaylistID)
    }

    func testEmptyMixReportsError() async {
        let api = connectedAPI()
        api.onYouTubeMusicPlaylist = { id in
            YouTubePlaylist(
                id: id, title: "Пусто", channel: "YouTube Music", artworkURL: nil,
                totalCount: 0, truncated: false, items: []
            )
        }
        let store = YouTubeMusicHomeStore(api: api, snapshotURL: nil)

        let songs = await store.songs(of: mix)

        XCTAssertNil(songs)
        XCTAssertNotNil(store.errorMessage)
    }

    func testConnectRejectsEmptyCookieWithoutCallingServer() async {
        let store = YouTubeMusicHomeStore(api: TestMusicAPI(), snapshotURL: nil)

        let connected = await store.connect(cookie: "   ")

        XCTAssertFalse(connected)
        XCTAssertNotNil(store.connectError)
    }

    func testConnectThenDisconnect() async {
        let api = connectedAPI()
        var sentCookie: String?
        api.onConnectYouTubeMusic = { cookie in
            sentCookie = cookie
            return YouTubeMusicAccount(connected: true)
        }
        let store = YouTubeMusicHomeStore(api: api, snapshotURL: nil)

        let connected = await store.connect(cookie: "  SAPISID=abc; VISITOR=1 \n")

        XCTAssertTrue(connected)
        XCTAssertEqual(sentCookie, "SAPISID=abc; VISITOR=1")
        XCTAssertEqual(store.shelves.count, 2)

        await store.disconnect()

        XCTAssertEqual(api.youtubeMusicDisconnects, 1)
        XCTAssertEqual(store.account, .disconnected)
        XCTAssertTrue(store.shelves.isEmpty)
    }

    func testOnlyVisibleTilesAreKeptOfflineWithoutRepeats() async {
        let api = TestMusicAPI()
        let ids = ["aaaaaaaaaa1", "aaaaaaaaaa2", "aaaaaaaaaa3", "aaaaaaaaaa4", "aaaaaaaaaa5"]
        let firstShelf = ids.map { Self.song($0, videoID: $0) }
        let repeatShelf = [Self.song("Повтор", videoID: ids[0]), Self.song("Без id", videoID: "x")]
        api.onYouTubeMusicAccount = { YouTubeMusicAccount(connected: true) }
        api.onYouTubeMusicHome = { _ in
            YouTubeMusicHome(shelves: [
                YouTubeMusicShelf(id: "a", title: "А", songs: firstShelf, playlists: [self.mix]),
                YouTubeMusicShelf(id: "b", title: "Б", songs: repeatShelf, playlists: []),
            ])
        }
        let store = YouTubeMusicHomeStore(api: api, snapshotURL: nil)
        await store.load()

        let kept = store.songsToKeepOffline.map(\.sourceID)

        XCTAssertEqual(kept, Array(ids.prefix(YouTubeMusicHomeStore.prefetchPerShelf)))
    }

    func testServerChangeForgetsPreviousAccount() async {
        removeSnapshotAfterTest()
        let store = YouTubeMusicHomeStore(api: connectedAPI(), snapshotURL: snapshotURL)
        await store.load()

        store.forgetAccount()

        XCTAssertEqual(store.account, .unknown)
        XCTAssertTrue(store.shelves.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotURL.path))
    }

    func testHomeDecodesServerResponse() async throws {
        let json = """
        {"shelves": [{"id": "shelf-0", "title": "Миксы для вас", "songs": [],
          "playlists": [{"playlist_id": "RDTMAK5uy_x", "title": "Мой микс 1",
                         "subtitle": null, "artwork_url": "https://example.com/a.jpg"}]}]}
        """
        let home = try JSONCoding.makeDecoder().decode(YouTubeMusicHome.self, from: Data(json.utf8))

        XCTAssertEqual(home.shelves.first?.playlists.first?.playlistID, "RDTMAK5uy_x")
        XCTAssertNil(home.shelves.first?.playlists.first?.subtitle)
    }

    private static func song(_ title: String, videoID: String) -> SearchResult {
        SearchResult(
            id: "youtube:\(videoID)",
            title: title,
            artist: "Miyagi",
            durationSeconds: nil,
            artworkURL: nil,
            source: "youtube",
            sourceID: videoID,
            sourceURL: nil,
            trackID: nil,
            availableLocally: false,
            canImport: true
        )
    }
}
