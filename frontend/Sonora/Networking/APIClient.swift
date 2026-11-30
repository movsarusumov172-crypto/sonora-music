import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private struct SimilarArtistsResponse: Decodable {
    let artists: [String]
}

private struct DeezerLinkRequest: Encodable {
    let url: String
}

private struct DeezerLinkResponse: Decodable {
    let playlistID: String

    enum CodingKeys: String, CodingKey {
        case playlistID = "playlist_id"
    }
}

/// Клиент REST API сервера (`/api/v1`).
///
/// Адрес и токен берутся из `ConnectionStore` при каждом запросе, поэтому смена настроек
/// применяется сразу. GET-запросы повторяются при временных сетевых сбоях.
final class APIClient: MusicAPI {
    /// Максимальный `limit` по контракту.
    static let defaultPageSize = 100
    static let maxRetryAttempts = 3
    static let retryBaseDelayMilliseconds: UInt64 = 400
    static let requestTimeoutSeconds: TimeInterval = 20

    /// Имя поля файла в `POST /uploads` (multipart/form-data).
    static let uploadFieldName = "file"

    private let connectionStore: ConnectionStore
    private let session: URLSession

    init(connectionStore: ConnectionStore, session: URLSession = APIClient.makeSession()) {
        self.connectionStore = connectionStore
        self.session = session
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = requestTimeoutSeconds
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }

    // MARK: - Сервер

    func checkHealth() async throws -> HealthStatus {
        try await fetch(APIEndpoint(method: .get, path: APIPath.health))
    }

    func storage() async throws -> StorageInfo {
        try await fetch(APIEndpoint(method: .get, path: APIPath.storage))
    }

    func search(
        query: String,
        source: SearchSource,
        searchMode: SearchMode,
        limit: Int,
        offset: Int
    ) async throws -> Page<SearchResult> {
        var endpoint = APIEndpoint.page(APIPath.search, limit: limit, offset: offset)
        endpoint.queryItems += [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "source", value: source.rawValue),
            URLQueryItem(name: "search_mode", value: searchMode.rawValue),
        ]
        return try await fetch(endpoint)
    }

    func youtubePlaylist(id: String) async throws -> YouTubePlaylist {
        try await fetch(APIEndpoint(method: .get, path: APIPath.youtubePlaylist(id)))
    }

    // MARK: - YouTube Music

    func youtubeMusicAccount() async throws -> YouTubeMusicAccount {
        try await fetch(APIEndpoint(method: .get, path: APIPath.youtubeMusicAccount))
    }

    func connectYouTubeMusic(cookie: String) async throws -> YouTubeMusicAccount {
        let body = YouTubeMusicCookieBody(cookie: cookie)
        return try await fetch(.json(.put, APIPath.youtubeMusicAccount, body: body))
    }

    func disconnectYouTubeMusic() async throws {
        _ = try await perform(APIEndpoint(method: .delete, path: APIPath.youtubeMusicAccount))
    }

    func youtubeMusicHome(refresh: Bool) async throws -> YouTubeMusicHome {
        var endpoint = APIEndpoint(method: .get, path: APIPath.youtubeMusicHome)
        if refresh {
            endpoint.queryItems = [URLQueryItem(name: "refresh", value: "true")]
        }
        return try await fetch(endpoint)
    }

    func youtubeMusicPlaylist(id: String) async throws -> YouTubePlaylist {
        try await fetch(APIEndpoint(method: .get, path: APIPath.youtubeMusicPlaylist(id)))
    }

    func spotifyPlaylist(id: String) async throws -> YouTubePlaylist {
        try await fetch(APIEndpoint(method: .get, path: "spotify/playlists/\(id)"))
    }

    func deezerPlaylist(id: String) async throws -> YouTubePlaylist {
        try await fetch(APIEndpoint(method: .get, path: "deezer/playlists/\(id)"))
    }

    func resolveDeezerLink(_ url: String) async throws -> String {
        let response: DeezerLinkResponse = try await fetch(
            .json(.post, "deezer/resolve", body: DeezerLinkRequest(url: url))
        )
        return response.playlistID
    }

    func similarArtists(artist: String, title: String) async throws -> [String] {
        var endpoint = APIEndpoint(method: .get, path: "recommendations/similar-artists")
        endpoint.queryItems = [
            URLQueryItem(name: "artist", value: artist),
            URLQueryItem(name: "title", value: title),
        ]
        let response: SimilarArtistsResponse = try await fetch(endpoint)
        return response.artists
    }

    // MARK: - Треки

    func tracks(limit: Int, offset: Int) async throws -> Page<Track> {
        try await fetch(.page(APIPath.tracks, limit: limit, offset: offset))
    }

    func track(id: UUID) async throws -> Track {
        try await fetch(APIEndpoint(method: .get, path: APIPath.track(id)))
    }

    func deleteTrack(id: UUID) async throws {
        _ = try await perform(APIEndpoint(method: .delete, path: APIPath.track(id)))
    }

    func streamLink(trackID: UUID) async throws -> StreamLink {
        try await fetch(APIEndpoint(method: .post, path: APIPath.streamLink(trackID)))
    }

    func youtubeAudioLink(videoID: String) async throws -> StreamLink {
        try await fetch(APIEndpoint(method: .post, path: APIPath.youtubeAudioLink(videoID)))
    }

    func prefetchYouTubeAudio(videoIDs: [String]) async throws {
        let body = YouTubePrefetchBody(videoIDs: videoIDs)
        _ = try await perform(.json(.post, APIPath.youtubeAudioPrefetch, body: body))
    }

    // MARK: - Импорт и загрузка

    func startImport(source: String, sourceID: String) async throws -> ImportJob {
        let body = ImportRequestBody(source: source, sourceID: sourceID)
        return try await fetch(.json(.post, APIPath.imports, body: body))
    }

    func importJob(id: UUID) async throws -> ImportJob {
        try await fetch(APIEndpoint(method: .get, path: APIPath.importJob(id)))
    }

    func uploadAudio(fileURL: URL) async throws -> ImportJob {
        var request = try makeRequest(for: APIEndpoint(method: .post, path: APIPath.uploads))
        let form = try MultipartFormFile.make(fieldName: Self.uploadFieldName, fileURL: fileURL)
        // Временный файл тела больше не нужен; если удалить не вышло, его уберёт система.
        defer { try? FileManager.default.removeItem(at: form.bodyFileURL) }

        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        let (data, response) = try await transport {
            try await session.upload(for: request, fromFile: form.bodyFileURL)
        }
        return try decode(ImportJob.self, from: validate(data: data, response: response))
    }

    // MARK: - Избранное

    func favorites(limit: Int, offset: Int) async throws -> Page<Track> {
        try await fetch(.page(APIPath.favorites, limit: limit, offset: offset))
    }

    func addFavorite(trackID: UUID) async throws {
        _ = try await perform(APIEndpoint(method: .post, path: APIPath.favorite(trackID)))
    }

    func removeFavorite(trackID: UUID) async throws {
        _ = try await perform(APIEndpoint(method: .delete, path: APIPath.favorite(trackID)))
    }

    // MARK: - Плейлисты

    func playlists(limit: Int, offset: Int) async throws -> Page<Playlist> {
        try await fetch(.page(APIPath.playlists, limit: limit, offset: offset))
    }

    func createPlaylist(name: String) async throws -> Playlist {
        try await fetch(.json(.post, APIPath.playlists, body: PlaylistNameBody(name: name)))
    }

    func renamePlaylist(id: UUID, name: String) async throws -> Playlist {
        try await fetch(.json(.patch, APIPath.playlist(id), body: PlaylistNameBody(name: name)))
    }

    func deletePlaylist(id: UUID) async throws {
        _ = try await perform(APIEndpoint(method: .delete, path: APIPath.playlist(id)))
    }

    func playlistTracks(id: UUID, limit: Int, offset: Int) async throws -> Page<Track> {
        try await fetch(.page(APIPath.playlistTracks(id), limit: limit, offset: offset))
    }

    func addTrack(_ trackID: UUID, toPlaylist playlistID: UUID) async throws {
        let body = TrackReferenceBody(trackID: trackID.apiString)
        _ = try await perform(.json(.post, APIPath.playlistTracks(playlistID), body: body))
    }

    func removeTrack(_ trackID: UUID, fromPlaylist playlistID: UUID) async throws {
        let path = APIPath.playlistTrack(playlistID, trackID: trackID)
        _ = try await perform(APIEndpoint(method: .delete, path: path))
    }

    func reorderPlaylist(id: UUID, trackIDs: [UUID]) async throws {
        let body = PlaylistOrderBody(trackIDs: trackIDs.map(\.apiString))
        _ = try await perform(.json(.put, APIPath.playlistOrder(id), body: body))
    }

    func sharePlaylist(id: UUID) async throws -> PlaylistShareLink {
        try await fetch(APIEndpoint(method: .post, path: APIPath.playlistShare(id)))
    }

    func stopSharingPlaylist(id: UUID) async throws {
        _ = try await perform(APIEndpoint(method: .delete, path: APIPath.playlistShare(id)))
    }

    // MARK: - История и рекомендации

    func history(limit: Int, offset: Int) async throws -> Page<HistoryEntry> {
        try await fetch(.page(APIPath.history, limit: limit, offset: offset))
    }

    func recordHistory(trackID: UUID, positionSeconds: Double, completed: Bool) async throws {
        let body = HistoryBody(
            trackID: trackID.apiString,
            positionSeconds: positionSeconds,
            completed: completed
        )
        _ = try await perform(.json(.post, APIPath.history, body: body))
    }

    func recommendations(limit: Int, offset: Int) async throws -> Page<Track> {
        try await fetch(.page(APIPath.recommendations, limit: limit, offset: offset))
    }

    func discoverCategories() async throws -> Page<DiscoverCategory> {
        try await fetch(APIEndpoint(method: .get, path: APIPath.discoverCategories))
    }

    func discoverItems(
        categoryID: String,
        limit: Int,
        offset: Int
    ) async throws -> Page<SearchResult> {
        let path = APIPath.discoverItems(categoryID)
        return try await fetch(.page(path, limit: limit, offset: offset))
    }

    // MARK: - Очередь и состояние воспроизведения

    func queue() async throws -> QueueState {
        try await fetch(APIEndpoint(method: .get, path: APIPath.queue))
    }

    func updateQueue(_ queue: QueueState) async throws {
        _ = try await perform(.json(.put, APIPath.queue, body: queue))
    }

    func playbackState() async throws -> PlaybackState {
        try await fetch(APIEndpoint(method: .get, path: APIPath.playbackState))
    }

    func updatePlaybackState(_ update: PlaybackUpdate) async throws {
        _ = try await perform(.json(.put, APIPath.playbackState, body: update))
    }

    // MARK: - Выполнение запросов

    private func fetch<Response: Decodable>(_ endpoint: APIEndpoint) async throws -> Response {
        let data = try await perform(endpoint)
        return try decode(Response.self, from: data)
    }

    private func perform(_ endpoint: APIEndpoint) async throws -> Data {
        let request = try makeRequest(for: endpoint)
        // Повторяем только чтение: повтор POST может, например, создать второй плейлист.
        // Исключение — 429 от nginx: такой запрос до сервера не дошёл, повтор безопасен.
        let canRetry = endpoint.method == .get
        var attempt = 1
        while true {
            do {
                return try await send(request)
            } catch let error as APIError
                where (canRetry && error.isRetryable || error.isRateLimited)
                    && attempt < Self.maxRetryAttempts
            {
                let delay = Self.retryBaseDelayMilliseconds * UInt64(attempt) * 1_000_000
                try await Task.sleep(nanoseconds: delay)
                attempt += 1
            }
        }
    }

    private func makeRequest(for endpoint: APIEndpoint) throws -> URLRequest {
        guard let connection = connectionStore.current else {
            throw APIError.notConfigured
        }
        let url = connection.endpointURL(path: endpoint.path, queryItems: endpoint.queryItems)
        guard let url else {
            throw APIError.invalidURL(path: endpoint.path)
        }
        var request = connection.authorizedRequest(for: url)
        request.httpMethod = endpoint.method.rawValue
        request.httpBody = endpoint.body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let contentType = endpoint.contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await transport {
            try await session.data(for: request)
        }
        return try validate(data: data, response: response)
    }

    /// Переводит ошибки URLSession в `APIError`, а отмену — в `CancellationError`.
    private func transport(
        _ operation: () async throws -> (Data, URLResponse)
    ) async throws -> (Data, URLResponse) {
        do {
            return try await operation()
        } catch let error as URLError {
            if error.code == .cancelled {
                throw CancellationError()
            }
            throw APIError.transport(error.code)
        }
    }

    private func validate(data: Data, response: URLResponse) throws -> Data {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        let status = httpResponse.statusCode
        if (200..<300).contains(status) {
            return data
        }
        if status == 401 {
            throw APIError.unauthorized
        }
        // Тело ошибки может быть не в формате сервера (например, от nginx): тогда только код.
        let body = try? JSONCoding.makeDecoder().decode(APIErrorBody.self, from: data)
        throw APIError.server(status: status, code: body?.code, message: body?.message)
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        do {
            return try JSONCoding.makeDecoder().decode(type, from: data)
        } catch {
            throw APIError.decoding(details: String(describing: error))
        }
    }
}
