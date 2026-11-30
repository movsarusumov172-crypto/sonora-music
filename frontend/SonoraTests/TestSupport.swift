import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Sonora

enum TestData {
    static let referenceDate = Date(timeIntervalSince1970: 1_790_000_000)

    static func track(
        _ number: Int,
        artist: String = "Исполнитель",
        album: String? = nil,
        duration: Double = 200
    ) -> Track {
        Track(
            id: UUID(),
            title: "Трек \(number)",
            artist: artist,
            album: album,
            durationSeconds: duration,
            artworkURL: nil,
            streamURL: nil,
            source: "upload",
            sourceID: nil,
            bitrateKbps: 256,
            fileSizeBytes: 1_000,
            isFavorite: false,
            createdAt: referenceDate.addingTimeInterval(Double(number) * 60)
        )
    }

    static func tracks(_ count: Int) -> [Track] {
        (1...count).map { track($0) }
    }

    static func trackJSON(id: UUID, title: String = "Песня") -> String {
        """
        {
          "id": "\(id.apiString)",
          "title": "\(title)",
          "artist": "Исполнитель",
          "album": null,
          "duration_seconds": 215.5,
          "artwork_url": null,
          "stream_url": null,
          "source": "upload",
          "source_id": null,
          "bitrate_kbps": 256,
          "file_size_bytes": 6000000,
          "is_favorite": true,
          "created_at": "2026-11-29T10:15:30.123456+00:00"
        }
        """
    }

    static func page<Item: Codable & Sendable>(_ items: [Item], offset: Int = 0) -> Page<Item> {
        Page(items: items, total: items.count + offset, limit: 100, offset: offset)
    }
}

struct TestFailure: Error, LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

/// Сервер для тестов: нужные методы задаются замыканиями, остальные сообщают об ошибке.
///
/// `@unchecked Sendable`: замыкания задаются до вызова кода и в тестах не меняются
/// одновременно с чтением.
final class TestMusicAPI: MusicAPI, @unchecked Sendable {
    var onTracks: (Int, Int) async throws -> Page<Track> = { _, _ in
        throw TestMusicAPI.unexpected("tracks")
    }
    var onFavorites: (Int, Int) async throws -> Page<Track> = { _, _ in TestData.page([]) }
    var onPlaylists: (Int, Int) async throws -> Page<Playlist> = { _, _ in TestData.page([]) }
    var onAddFavorite: (UUID) async throws -> Void = { _ in }
    var onRemoveFavorite: (UUID) async throws -> Void = { _ in }
    var onAddTrackToPlaylist: (UUID, UUID) async throws -> Void = { _, _ in }
    var onStartImport: (String, String) async throws -> ImportJob = { _, _ in
        throw TestMusicAPI.unexpected("startImport")
    }
    var onImportJob: (UUID) async throws -> ImportJob = { _ in
        throw TestMusicAPI.unexpected("importJob")
    }
    var onTrack: (UUID) async throws -> Track = { _ in throw TestMusicAPI.unexpected("track") }
    var onSearch: (String, SearchSource, SearchMode, Int, Int) async throws -> Page<SearchResult> = {
        _, _, _, _, _ in throw TestMusicAPI.unexpected("search")
    }

    private static func unexpected(_ method: String) -> TestFailure {
        TestFailure(message: "Неожиданный вызов \(method)")
    }

    func checkHealth() async throws -> HealthStatus { HealthStatus(status: "ok") }

    func search(
        query: String, source: SearchSource, searchMode: SearchMode, limit: Int, offset: Int
    ) async throws -> Page<SearchResult> {
        try await onSearch(query, source, searchMode, limit, offset)
    }

    var onSimilarArtists: (String, String) async throws -> [String] = { _, _ in [] }

    func similarArtists(artist: String, title: String) async throws -> [String] {
        try await onSimilarArtists(artist, title)
    }

    func spotifyPlaylist(id: String) async throws -> YouTubePlaylist {
        throw Self.unexpected("spotifyPlaylist")
    }

    func deezerPlaylist(id: String) async throws -> YouTubePlaylist {
        throw Self.unexpected("deezerPlaylist")
    }

    func resolveDeezerLink(_ url: String) async throws -> String {
        throw Self.unexpected("resolveDeezerLink")
    }

    func youtubePlaylist(id: String) async throws -> YouTubePlaylist {
        throw Self.unexpected("youtubePlaylist")
    }

    var onYouTubeMusicAccount: () async throws -> YouTubeMusicAccount = {
        YouTubeMusicAccount(connected: false)
    }
    var onConnectYouTubeMusic: (String) async throws -> YouTubeMusicAccount = { _ in
        throw TestMusicAPI.unexpected("connectYouTubeMusic")
    }
    var onYouTubeMusicHome: (Bool) async throws -> YouTubeMusicHome = { _ in
        throw TestMusicAPI.unexpected("youtubeMusicHome")
    }
    var onYouTubeMusicPlaylist: (String) async throws -> YouTubePlaylist = { _ in
        throw TestMusicAPI.unexpected("youtubeMusicPlaylist")
    }
    private(set) var youtubeMusicDisconnects = 0

    func youtubeMusicAccount() async throws -> YouTubeMusicAccount {
        try await onYouTubeMusicAccount()
    }

    func connectYouTubeMusic(cookie: String) async throws -> YouTubeMusicAccount {
        try await onConnectYouTubeMusic(cookie)
    }

    func disconnectYouTubeMusic() async throws {
        youtubeMusicDisconnects += 1
    }

    func youtubeMusicHome(refresh: Bool) async throws -> YouTubeMusicHome {
        try await onYouTubeMusicHome(refresh)
    }

    func youtubeMusicPlaylist(id: String) async throws -> YouTubePlaylist {
        try await onYouTubeMusicPlaylist(id)
    }

    func tracks(limit: Int, offset: Int) async throws -> Page<Track> {
        try await onTracks(limit, offset)
    }

    func track(id: UUID) async throws -> Track { try await onTrack(id) }
    func deleteTrack(id: UUID) async throws {}

    var onYouTubeAudioLink: (String) async throws -> StreamLink = { _ in
        throw TestMusicAPI.unexpected("youtubeAudioLink")
    }
    private(set) var prefetchedVideoIDs: [String] = []

    func youtubeAudioLink(videoID: String) async throws -> StreamLink {
        try await onYouTubeAudioLink(videoID)
    }

    func prefetchYouTubeAudio(videoIDs: [String]) async throws {
        prefetchedVideoIDs.append(contentsOf: videoIDs)
    }

    func streamLink(trackID: UUID) async throws -> StreamLink {
        throw Self.unexpected("streamLink")
    }

    func startImport(source: String, sourceID: String) async throws -> ImportJob {
        try await onStartImport(source, sourceID)
    }

    func importJob(id: UUID) async throws -> ImportJob { try await onImportJob(id) }

    func uploadAudio(fileURL: URL) async throws -> ImportJob {
        throw Self.unexpected("uploadAudio")
    }

    func favorites(limit: Int, offset: Int) async throws -> Page<Track> {
        try await onFavorites(limit, offset)
    }

    func addFavorite(trackID: UUID) async throws { try await onAddFavorite(trackID) }
    func removeFavorite(trackID: UUID) async throws { try await onRemoveFavorite(trackID) }

    func playlists(limit: Int, offset: Int) async throws -> Page<Playlist> {
        try await onPlaylists(limit, offset)
    }

    func createPlaylist(name: String) async throws -> Playlist {
        throw Self.unexpected("createPlaylist")
    }

    func renamePlaylist(id: UUID, name: String) async throws -> Playlist {
        throw Self.unexpected("renamePlaylist")
    }

    func deletePlaylist(id: UUID) async throws {}

    func playlistTracks(id: UUID, limit: Int, offset: Int) async throws -> Page<Track> {
        TestData.page([])
    }

    func addTrack(_ trackID: UUID, toPlaylist playlistID: UUID) async throws {
        try await onAddTrackToPlaylist(trackID, playlistID)
    }

    func removeTrack(_ trackID: UUID, fromPlaylist playlistID: UUID) async throws {}
    func reorderPlaylist(id: UUID, trackIDs: [UUID]) async throws {}

    var onSharePlaylist: (UUID) async throws -> PlaylistShareLink = { _ in
        throw TestMusicAPI.unexpected("sharePlaylist")
    }
    private(set) var stoppedSharingPlaylistIDs: [UUID] = []

    func sharePlaylist(id: UUID) async throws -> PlaylistShareLink {
        try await onSharePlaylist(id)
    }

    func stopSharingPlaylist(id: UUID) async throws {
        stoppedSharingPlaylistIDs.append(id)
    }

    func history(limit: Int, offset: Int) async throws -> Page<HistoryEntry> {
        TestData.page([])
    }

    func recordHistory(trackID: UUID, positionSeconds: Double, completed: Bool) async throws {}

    func recommendations(limit: Int, offset: Int) async throws -> Page<Track> {
        TestData.page([])
    }

    var onDiscoverCategories: () async throws -> Page<DiscoverCategory> = {
        TestData.page([])
    }
    var onDiscoverItems: (String) async throws -> Page<SearchResult> = { _ in
        TestData.page([])
    }

    func discoverCategories() async throws -> Page<DiscoverCategory> {
        try await onDiscoverCategories()
    }

    func discoverItems(
        categoryID: String,
        limit: Int,
        offset: Int
    ) async throws -> Page<SearchResult> {
        try await onDiscoverItems(categoryID)
    }

    func queue() async throws -> QueueState { .empty }
    func updateQueue(_ queue: QueueState) async throws {}

    func playbackState() async throws -> PlaybackState {
        PlaybackState(trackID: nil, positionSeconds: 0, isPlaying: false, updatedAt: Date())
    }

    func updatePlaybackState(_ update: PlaybackUpdate) async throws {}

    func storage() async throws -> StorageInfo {
        StorageInfo(usedBytes: 0, limitBytes: 0, freeBytes: 0, trackCount: 0)
    }
}

/// Подмена сети для `APIClient`: отвечает заранее заданными ответами и запоминает запросы.
final class StubURLProtocol: URLProtocol {
    struct StubResponse {
        let status: Int
        let body: Data
    }

    private static let lock = NSLock()
    private static var responses: [StubResponse] = []
    private static var recordedRequests: [URLRequest] = []
    private static var recordedBodies: [Data] = []

    static func reset(responses newResponses: [StubResponse]) {
        lock.lock()
        defer { lock.unlock() }
        responses = newResponses
        recordedRequests = []
        recordedBodies = []
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    static var bodies: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return recordedBodies
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = Self.record(request)
        guard let url = request.url,
              let httpResponse = HTTPURLResponse(
                url: url,
                statusCode: response.status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func record(_ request: URLRequest) -> StubResponse {
        lock.lock()
        defer { lock.unlock() }
        recordedRequests.append(request)
        recordedBodies.append(readBody(of: request))
        guard !responses.isEmpty else {
            return StubResponse(status: 500, body: Data())
        }
        return responses.removeFirst()
    }

    /// URLSession передаёт тело протоколу потоком, а не в `httpBody`.
    private static func readBody(of request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
