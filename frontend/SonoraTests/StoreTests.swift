import XCTest
@testable import Sonora

@MainActor
final class ImportServiceTests: XCTestCase {
    private let result = SearchResult(
        id: "provider:abc",
        title: "Песня",
        artist: "Исполнитель",
        durationSeconds: 200,
        artworkURL: nil,
        source: "provider",
        sourceID: "abc",
        sourceURL: nil,
        trackID: nil,
        availableLocally: false,
        canImport: true
    )

    func testFollowsJobUntilTrackIsReady() async throws {
        let jobID = UUID()
        let trackID = UUID()
        let api = TestMusicAPI()
        api.onStartImport = { source, sourceID in
            XCTAssertEqual(source, "provider")
            XCTAssertEqual(sourceID, "abc")
            return ImportJob(id: jobID, status: .queued, progress: nil, trackID: nil, error: nil)
        }
        let polls = Counter()
        api.onImportJob = { id in
            XCTAssertEqual(id, jobID)
            let count = polls.increment()
            guard count >= 2 else {
                return ImportJob(
                    id: id, status: .processing, progress: 50, trackID: nil, error: nil
                )
            }
            return ImportJob(
                id: id, status: .completed, progress: 100, trackID: trackID, error: nil
            )
        }

        let service = ImportService(api: api, pollInterval: .milliseconds(1))
        var importedTrackID: UUID?
        service.onTrackImported = { importedTrackID = $0 }
        service.startImport(result)

        try await waitUntil { service.phase(for: self.result)?.isActive == false }
        XCTAssertEqual(service.phase(for: result), .completed(trackID: trackID))
        // Медиатека обновляется следом за статусом «готово» и не задерживает его.
        try await waitUntil { importedTrackID != nil }
        XCTAssertEqual(importedTrackID, trackID)
    }

    func testDirectLinkIsSentToBackend() async throws {
        let api = TestMusicAPI()
        let url = try XCTUnwrap(URL(string: "https://media.example/song.mp3"))
        let trackID = UUID()
        api.onStartImport = { source, sourceID in
            XCTAssertEqual(source, "direct_url")
            XCTAssertEqual(sourceID, url.absoluteString)
            return ImportJob(
                id: UUID(), status: .completed, progress: 100, trackID: trackID, error: nil
            )
        }
        let service = ImportService(api: api, pollInterval: .milliseconds(1))
        service.startDirectImport(url: url)
        try await waitUntil { service.directImportPhase(url: url)?.isActive == false }
        XCTAssertEqual(service.directImportPhase(url: url), .completed(trackID: trackID))
    }

    func testShowsServerErrorForFailedJob() async throws {
        let api = TestMusicAPI()
        api.onStartImport = { _, _ in
            ImportJob(id: UUID(), status: .failed, progress: nil, trackID: nil, error: "Запрещено")
        }
        let service = ImportService(api: api, pollInterval: .milliseconds(1))
        service.startImport(result)

        try await waitUntil { service.phase(for: self.result)?.isActive == false }
        XCTAssertEqual(service.phase(for: result), .failed(message: "Запрещено"))
    }

    func testCompletedJobWithoutTrackIsAnError() async throws {
        let api = TestMusicAPI()
        api.onStartImport = { _, _ in
            ImportJob(id: UUID(), status: .completed, progress: 100, trackID: nil, error: nil)
        }
        let service = ImportService(api: api, pollInterval: .milliseconds(1))
        service.startImport(result)

        try await waitUntil { service.phase(for: self.result)?.isActive == false }
        guard case .failed? = service.phase(for: result) else {
            return XCTFail("Ожидалась ошибка, а не «готово» без трека")
        }
    }
}

@MainActor
final class LibraryStoreTests: XCTestCase {
    /// XCTest создаёт новый экземпляр класса на каждый тест, поэтому файл у каждого свой.
    private let snapshotURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("library-\(UUID().uuidString).json")

    func testRefreshLoadsLibraryAndSavesSnapshot() async {
        let snapshotURL = self.snapshotURL
        addTeardownBlock {
            try? FileManager.default.removeItem(at: snapshotURL)
        }
        let tracks = TestData.tracks(3)
        let api = TestMusicAPI()
        api.onTracks = { _, _ in TestData.page(tracks) }
        api.onFavorites = { _, _ in TestData.page([tracks[1]]) }

        let store = LibraryStore(api: api, snapshotURL: snapshotURL)
        await store.refresh()

        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.tracks, tracks)
        XCTAssertTrue(store.isFavorite(tracks[1].id))
        XCTAssertEqual(store.favoriteTracks, [tracks[1]])
        XCTAssertEqual(store.recentlyAdded.first, tracks[2])

        let restored = LibraryStore(api: api, snapshotURL: snapshotURL)
        restored.loadCachedSnapshot()
        XCTAssertEqual(restored.tracks, tracks, "снимок на диске восстанавливает медиатеку")
    }

    func testFavoriteToggleRollsBackOnFailure() async {
        let track = TestData.track(1)
        let api = TestMusicAPI()
        api.onTracks = { _, _ in TestData.page([track]) }
        api.onAddFavorite = { _ in throw APIError.transport(.notConnectedToInternet) }

        let store = LibraryStore(api: api, snapshotURL: nil)
        await store.refresh()
        await store.toggleFavorite(track)

        XCTAssertFalse(store.isFavorite(track.id))
        XCTAssertNotNil(store.actionError)
    }

    func testDuplicatePlaylistTrackShowsFriendlyMessage() async {
        let track = TestData.track(1)
        let playlist = Playlist(
            id: UUID(),
            name: "Вечер",
            artworkURL: nil,
            trackCount: 1,
            createdAt: TestData.referenceDate
        )
        let api = TestMusicAPI()
        api.onAddTrackToPlaylist = { _, _ in
            throw APIError.server(status: 409, code: "conflict", message: "Conflict")
        }
        let store = LibraryStore(api: api, snapshotURL: nil)
        await store.add(track, to: playlist)

        XCTAssertEqual(store.actionError, "«Трек 1» уже есть в плейлисте «Вечер».")
    }

    func testSharingPlaylistStoresAndClearsLink() async throws {
        let playlist = Playlist(
            id: UUID(),
            name: "Вечер",
            artworkURL: nil,
            trackCount: 0,
            createdAt: TestData.referenceDate
        )
        let link = "https://music.example.com/share/abcdefghijklmnopqrstuv"
        let api = TestMusicAPI()
        api.onTracks = { _, _ in TestData.page([]) }
        api.onPlaylists = { _, _ in TestData.page([playlist]) }
        api.onSharePlaylist = { _ in PlaylistShareLink(url: link) }
        let store = LibraryStore(api: api, snapshotURL: nil)
        await store.refresh()

        let url = await store.shareLink(for: playlist)

        XCTAssertEqual(url?.absoluteString, link)
        XCTAssertEqual(store.playlists.first?.shareURL, link)

        await store.stopSharing(playlist)

        XCTAssertEqual(api.stoppedSharingPlaylistIDs, [playlist.id])
        XCTAssertNil(store.playlists.first?.shareURL)
        XCTAssertNil(store.actionError)
    }

    func testPlaylistDecodesWithAndWithoutShareLink() throws {
        let shared = """
        {"id": "6f2c1e2a-1111-4c7a-9c55-2b8f9d0e1a01", "name": "A", "artwork_url": null,
         "track_count": 0, "created_at": "2026-11-30T10:00:00Z",
         "share_url": "https://music.example.com/share/abcdefghijklmnopqrstuv"}
        """
        let older = """
        {"id": "6f2c1e2a-1111-4c7a-9c55-2b8f9d0e1a01", "name": "A", "artwork_url": null,
         "track_count": 0, "created_at": "2026-11-30T10:00:00Z"}
        """
        let decoder = JSONCoding.makeDecoder()

        let sharedPlaylist = try decoder.decode(Playlist.self, from: Data(shared.utf8))
        let olderPlaylist = try decoder.decode(Playlist.self, from: Data(older.utf8))

        XCTAssertEqual(
            sharedPlaylist.shareURL,
            "https://music.example.com/share/abcdefghijklmnopqrstuv"
        )
        XCTAssertNil(olderPlaylist.shareURL, "сервер без функции «Поделиться» поле не присылает")
    }

    func testRefreshRequestedDuringLoadingRunsAgain() async throws {
        let tracks = TestData.tracks(2)
        let calls = Counter()
        let api = TestMusicAPI()
        api.onTracks = { _, _ in
            _ = calls.increment()
            try await Task.sleep(nanoseconds: 50_000_000)
            return TestData.page(tracks)
        }
        let store = LibraryStore(api: api, snapshotURL: nil)

        async let firstRefresh: Void = store.refresh()
        try await Task.sleep(nanoseconds: 10_000_000)
        // Второй импорт закончился, пока медиатека ещё грузится.
        await store.refresh()
        await firstRefresh

        XCTAssertEqual(calls.current, 2, "отложенное обновление должно выполниться")
        XCTAssertEqual(store.loadState, .loaded)
    }

    func testRefreshFailureIsReported() async {
        let api = TestMusicAPI()
        api.onTracks = { _, _ in throw APIError.unauthorized }
        let store = LibraryStore(api: api, snapshotURL: nil)
        await store.refresh()

        guard case .failed(let message) = store.loadState else {
            return XCTFail("Ожидалось состояние ошибки")
        }
        XCTAssertTrue(message.contains("токен"))
    }
}

/// Потокобезопасный счётчик вызовов для замыканий тестового сервера.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    var current: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

extension XCTestCase {
    /// Ждёт условия на главном акторе, не дольше `timeout`.
    ///
    /// Условие — `@escaping`: вызов `async` пересекает точку приостановки, и компилятор
    /// требует, чтобы замыкание жило дольше вызова.
    @MainActor
    func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Условие не выполнилось за \(timeout) с")
                return
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}
