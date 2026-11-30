#if DEBUG
import Foundation

/// Сервер в памяти для SwiftUI Preview и разработки без VPS (аргумент запуска -UseMockAPI).
///
/// Только для DEBUG-сборки: в релиз не попадает. Потока здесь нет — воспроизведение
/// честно сообщает об ошибке.
actor MockAPIClient: MusicAPI {
    private var tracks: [Track]
    private var favoriteIDs: [UUID]
    private var playlists: [Playlist]
    private var playlistTrackIDs: [UUID: [UUID]]
    private var historyEntries: [HistoryEntry] = []
    private var queueState = QueueState.empty
    private var jobs: [UUID: ImportJob] = [:]
    private var lastPlaybackUpdate: PlaybackUpdate?
    private var prefetchedVideoIDs: [String] = []

    init() {
        let fixtureTracks = PreviewFixtures.tracks
        tracks = fixtureTracks
        favoriteIDs = fixtureTracks.prefix(3).map(\.id)
        let playlist = Playlist(
            id: UUID(),
            name: "Для дороги",
            artworkURL: nil,
            trackCount: 4,
            createdAt: Date()
        )
        playlists = [playlist]
        playlistTrackIDs = [playlist.id: fixtureTracks.prefix(4).map(\.id)]
        historyEntries = fixtureTracks.prefix(5).enumerated().map { index, track in
            HistoryEntry(
                id: UUID(),
                track: track,
                playedAt: Date().addingTimeInterval(-Double(index) * 3600),
                positionSeconds: track.durationSeconds,
                completed: true
            )
        }
    }

    func checkHealth() async throws -> HealthStatus {
        HealthStatus(status: "ok")
    }

    func search(
        query: String,
        source: SearchSource,
        searchMode: SearchMode,
        limit: Int,
        offset: Int
    ) async throws -> Page<SearchResult> {
        let matches = LibraryGrouping.filtered(tracks, matching: query).map { track in
            SearchResult(
                id: track.id.apiString,
                title: track.title,
                artist: track.artist,
                durationSeconds: track.durationSeconds,
                artworkURL: nil,
                source: "library",
                sourceID: track.id.apiString,
                sourceURL: nil,
                trackID: track.id,
                availableLocally: true,
                canImport: false
            )
        }
        let external = SearchResult(
            id: "mock-\(query)",
            title: "\(query) (каталог)",
            artist: "Внешний исполнитель",
            durationSeconds: 201,
            artworkURL: nil,
            source: "youtube",
            sourceID: "mock-\(query)",
            sourceURL: nil,
            trackID: nil,
            availableLocally: false,
            canImport: false,
            sourceLabel: "YouTube",
            searchCategory: "wide",
            channel: "Внешний исполнитель",
            publishedAt: nil,
            album: nil,
            releaseYear: nil
        )
        let catalogEntry = SearchResult(
            id: "mock-musicbrainz-\(query)",
            title: "\(query) (запись каталога)",
            artist: "Исполнитель каталога",
            durationSeconds: 202,
            artworkURL: nil,
            source: "musicbrainz",
            sourceID: "mock-musicbrainz-\(query)",
            sourceURL: nil,
            trackID: nil,
            availableLocally: false,
            canImport: false,
            sourceLabel: "MusicBrainz",
            searchCategory: "catalog",
            channel: "Исполнитель каталога",
            publishedAt: nil,
            album: "Демо-релиз",
            releaseYear: 2024
        )
        let results: [SearchResult]
        switch source {
        case .library: results = matches
        case .youtube: results = [external]
        case .all: results = matches + [external] + [catalogEntry]
        case .musicbrainz: results = [catalogEntry]
        }
        return Self.page(results, limit: limit, offset: offset)
    }

    func similarArtists(artist: String, title: String) async throws -> [String] { [] }

    func spotifyPlaylist(id: String) async throws -> YouTubePlaylist {
        try await youtubePlaylist(id: id)
    }

    func deezerPlaylist(id: String) async throws -> YouTubePlaylist {
        try await youtubePlaylist(id: id)
    }

    func resolveDeezerLink(_ url: String) async throws -> String { "123" }

    // Аккаунт YouTube Music в Preview не подключается: главная показывает приглашение.
    func youtubeMusicAccount() async throws -> YouTubeMusicAccount {
        YouTubeMusicAccount(connected: false)
    }

    func connectYouTubeMusic(cookie: String) async throws -> YouTubeMusicAccount {
        throw APIError.server(
            status: 422,
            code: "invalid_input",
            message: "В режиме разработки YouTube Music не подключается"
        )
    }

    func disconnectYouTubeMusic() async throws {}

    func youtubeMusicHome(refresh: Bool) async throws -> YouTubeMusicHome {
        throw APIError.server(status: 409, code: "conflict", message: "YouTube Music не подключён")
    }

    func youtubeMusicPlaylist(id: String) async throws -> YouTubePlaylist {
        try await youtubePlaylist(id: id)
    }

    func youtubePlaylist(id: String) async throws -> YouTubePlaylist {
        return YouTubePlaylist(
            id: id,
            title: "Демо-плейлист",
            channel: "Демо-канал",
            artworkURL: nil,
            totalCount: 0,
            truncated: false,
            items: []
        )
    }

    func tracks(limit: Int, offset: Int) async throws -> Page<Track> {
        Self.page(tracks, limit: limit, offset: offset)
    }

    func track(id: UUID) async throws -> Track {
        guard let track = tracks.first(where: { $0.id == id }) else {
            throw APIError.server(status: 404, code: "track_not_found", message: "Трек не найден")
        }
        return track
    }

    func deleteTrack(id: UUID) async throws {
        tracks.removeAll { $0.id == id }
        favoriteIDs.removeAll { $0 == id }
    }

    func youtubeAudioLink(videoID: String) async throws -> StreamLink {
        throw APIError.server(
            status: 503,
            code: "mock_without_audio",
            message: "В режиме разработки без сервера звука YouTube нет."
        )
    }

    func prefetchYouTubeAudio(videoIDs: [String]) async throws {
        prefetchedVideoIDs.append(contentsOf: videoIDs)
    }

    func streamLink(trackID: UUID) async throws -> StreamLink {
        throw APIError.server(
            status: 503,
            code: "mock_without_audio",
            message: "В режиме разработки без сервера аудио нет."
        )
    }

    func startImport(source: String, sourceID: String) async throws -> ImportJob {
        let job = ImportJob(id: UUID(), status: .queued, progress: nil, trackID: nil, error: nil)
        jobs[job.id] = job
        return job
    }

    func importJob(id: UUID) async throws -> ImportJob {
        ImportJob(
            id: id,
            status: .failed,
            progress: nil,
            trackID: nil,
            error: "В режиме разработки импорт недоступен."
        )
    }

    func uploadAudio(fileURL: URL) async throws -> ImportJob {
        try await startImport(source: "upload", sourceID: fileURL.lastPathComponent)
    }

    func favorites(limit: Int, offset: Int) async throws -> Page<Track> {
        let favorites = favoriteIDs.compactMap { id in tracks.first { $0.id == id } }
        return Self.page(favorites, limit: limit, offset: offset)
    }

    func addFavorite(trackID: UUID) async throws {
        if !favoriteIDs.contains(trackID) {
            favoriteIDs.insert(trackID, at: 0)
        }
    }

    func removeFavorite(trackID: UUID) async throws {
        favoriteIDs.removeAll { $0 == trackID }
    }

    func playlists(limit: Int, offset: Int) async throws -> Page<Playlist> {
        Self.page(playlists, limit: limit, offset: offset)
    }

    func createPlaylist(name: String) async throws -> Playlist {
        let playlist = Playlist(
            id: UUID(),
            name: name,
            artworkURL: nil,
            trackCount: 0,
            createdAt: Date()
        )
        playlists.insert(playlist, at: 0)
        playlistTrackIDs[playlist.id] = []
        return playlist
    }

    func renamePlaylist(id: UUID, name: String) async throws -> Playlist {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else {
            throw APIError.server(status: 404, code: "playlist_not_found", message: nil)
        }
        let old = playlists[index]
        let renamed = Playlist(
            id: old.id,
            name: name,
            artworkURL: old.artworkURL,
            trackCount: old.trackCount,
            createdAt: old.createdAt,
            shareURL: old.shareURL
        )
        playlists[index] = renamed
        return renamed
    }

    func deletePlaylist(id: UUID) async throws {
        playlists.removeAll { $0.id == id }
        playlistTrackIDs[id] = nil
    }

    func playlistTracks(id: UUID, limit: Int, offset: Int) async throws -> Page<Track> {
        let ids = playlistTrackIDs[id] ?? []
        let items = ids.compactMap { trackID in tracks.first { $0.id == trackID } }
        return Self.page(items, limit: limit, offset: offset)
    }

    func addTrack(_ trackID: UUID, toPlaylist playlistID: UUID) async throws {
        var ids = playlistTrackIDs[playlistID] ?? []
        guard !ids.contains(trackID) else {
            throw APIError.server(status: 409, code: "already_in_playlist", message: nil)
        }
        ids.append(trackID)
        playlistTrackIDs[playlistID] = ids
        updateTrackCount(of: playlistID)
    }

    func removeTrack(_ trackID: UUID, fromPlaylist playlistID: UUID) async throws {
        playlistTrackIDs[playlistID]?.removeAll { $0 == trackID }
        updateTrackCount(of: playlistID)
    }

    func reorderPlaylist(id: UUID, trackIDs: [UUID]) async throws {
        playlistTrackIDs[id] = trackIDs
    }

    func sharePlaylist(id: UUID) async throws -> PlaylistShareLink {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else {
            throw APIError.server(status: 404, code: "playlist_not_found", message: nil)
        }
        let url = playlists[index].shareURL ?? "https://music.example.com/share/\(id.apiString)"
        playlists[index].shareURL = url
        return PlaylistShareLink(url: url)
    }

    func stopSharingPlaylist(id: UUID) async throws {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].shareURL = nil
    }

    func history(limit: Int, offset: Int) async throws -> Page<HistoryEntry> {
        Self.page(historyEntries, limit: limit, offset: offset)
    }

    func recordHistory(trackID: UUID, positionSeconds: Double, completed: Bool) async throws {
        guard let track = tracks.first(where: { $0.id == trackID }) else { return }
        let entry = HistoryEntry(
            id: UUID(),
            track: track,
            playedAt: Date(),
            positionSeconds: positionSeconds,
            completed: completed
        )
        historyEntries.insert(entry, at: 0)
    }

    func recommendations(limit: Int, offset: Int) async throws -> Page<Track> {
        Self.page(Array(tracks.reversed()), limit: limit, offset: offset)
    }

    func discoverCategories() async throws -> Page<DiscoverCategory> {
        let categories = [
            DiscoverCategory(id: "ru_hits", title: "Русские хиты", language: .ru, mood: "hits"),
            DiscoverCategory(
                id: "foreign_hits",
                title: "Зарубежные хиты",
                language: .foreign,
                mood: "hits"
            ),
        ]
        return Self.page(categories, limit: categories.count, offset: 0)
    }

    func discoverItems(
        categoryID: String,
        limit: Int,
        offset: Int
    ) async throws -> Page<SearchResult> {
        let items = (1...8).map { number -> SearchResult in
            SearchResult(
                id: "youtube:\(categoryID)-\(number)",
                title: "Демо-видео \(number)",
                artist: "Демо-канал",
                durationSeconds: 200,
                artworkURL: nil,
                source: "youtube",
                sourceID: "demoVideo\(number)x",
                sourceURL: nil,
                trackID: nil,
                availableLocally: false,
                canImport: false
            )
        }
        return Self.page(items, limit: limit, offset: offset)
    }

    func queue() async throws -> QueueState {
        queueState
    }

    func updateQueue(_ queue: QueueState) async throws {
        queueState = queue
    }

    func playbackState() async throws -> PlaybackState {
        PlaybackState(trackID: nil, positionSeconds: 0, isPlaying: false, updatedAt: Date())
    }

    func updatePlaybackState(_ update: PlaybackUpdate) async throws {
        lastPlaybackUpdate = update
    }

    func storage() async throws -> StorageInfo {
        let used = tracks.compactMap(\.fileSizeBytes).reduce(0, +)
        let limit = 10 * 1024 * 1024 * 1024
        return StorageInfo(
            usedBytes: used,
            limitBytes: limit,
            freeBytes: limit - used,
            trackCount: tracks.count
        )
    }

    private func updateTrackCount(of playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        let old = playlists[index]
        playlists[index] = Playlist(
            id: old.id,
            name: old.name,
            artworkURL: old.artworkURL,
            trackCount: playlistTrackIDs[playlistID]?.count ?? 0,
            createdAt: old.createdAt,
            shareURL: old.shareURL
        )
    }

    private static func page<Item: Codable & Sendable>(
        _ items: [Item],
        limit: Int,
        offset: Int
    ) -> Page<Item> {
        let slice = items.dropFirst(offset).prefix(limit)
        return Page(items: Array(slice), total: items.count, limit: limit, offset: offset)
    }
}

/// Тестовые треки для Preview. Названия явно служебные, чтобы их нельзя было спутать
/// с настоящей медиатекой.
enum PreviewFixtures {
    static let tracks: [Track] = (1...12).map { number in
        makeTrack(number)
    }

    /// Поля считаем по отдельности: длинное выражение в одну строку компилятор
    /// не успевает разобрать в отладочной сборке.
    private static func makeTrack(_ number: Int) -> Track {
        let artist = number.isMultiple(of: 2) ? "Демо-исполнитель А" : "Демо-исполнитель Б"
        let album: String? = number <= 6 ? "Демо-альбом" : nil
        return Track(
            id: UUID(),
            title: "Демо-трек \(number)",
            artist: artist,
            album: album,
            durationSeconds: Double(150 + number * 13),
            artworkURL: nil,
            streamURL: nil,
            source: "upload",
            sourceID: nil,
            bitrateKbps: 256,
            fileSizeBytes: 6_000_000 + number * 100_000,
            isFavorite: number <= 3,
            createdAt: Date().addingTimeInterval(-Double(number) * 86_400)
        )
    }
}
#endif
