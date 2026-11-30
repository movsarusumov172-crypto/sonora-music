import Foundation

/// Всё, что приложение запрашивает у сервера (контракт `backend/API_CONTRACT.md`).
///
/// Протокол нужен, чтобы подменять сервер в SwiftUI Preview и тестах: в приложении работает
/// только `APIClient`.
protocol MusicAPI: Sendable {
    func checkHealth() async throws -> HealthStatus
    func search(
        query: String,
        source: SearchSource,
        searchMode: SearchMode,
        limit: Int,
        offset: Int
    ) async throws -> Page<SearchResult>
    func youtubePlaylist(id: String) async throws -> YouTubePlaylist
    func spotifyPlaylist(id: String) async throws -> YouTubePlaylist
    func deezerPlaylist(id: String) async throws -> YouTubePlaylist
    func resolveDeezerLink(_ url: String) async throws -> String
    func similarArtists(artist: String, title: String) async throws -> [String]

    func tracks(limit: Int, offset: Int) async throws -> Page<Track>
    func track(id: UUID) async throws -> Track
    func deleteTrack(id: UUID) async throws
    /// Свежая подписанная ссылка на поток. Запрашивается перед каждым запуском трека.
    func streamLink(trackID: UUID) async throws -> StreamLink
    /// Подписанная ссылка на звук видео YouTube: сервер отдаёт только аудиодорожку.
    func youtubeAudioLink(videoID: String) async throws -> StreamLink
    /// Просит сервер заранее подготовить звук песен, которые вот-вот откроют.
    func prefetchYouTubeAudio(videoIDs: [String]) async throws

    func startImport(source: String, sourceID: String) async throws -> ImportJob
    func importJob(id: UUID) async throws -> ImportJob
    func uploadAudio(fileURL: URL) async throws -> ImportJob

    func favorites(limit: Int, offset: Int) async throws -> Page<Track>
    func addFavorite(trackID: UUID) async throws
    func removeFavorite(trackID: UUID) async throws

    func playlists(limit: Int, offset: Int) async throws -> Page<Playlist>
    func createPlaylist(name: String) async throws -> Playlist
    func renamePlaylist(id: UUID, name: String) async throws -> Playlist
    func deletePlaylist(id: UUID) async throws
    func playlistTracks(id: UUID, limit: Int, offset: Int) async throws -> Page<Track>
    func addTrack(_ trackID: UUID, toPlaylist playlistID: UUID) async throws
    func removeTrack(_ trackID: UUID, fromPlaylist playlistID: UUID) async throws
    /// `trackIDs` — ровно все треки плейлиста, по одному разу, в новом порядке.
    func reorderPlaylist(id: UUID, trackIDs: [UUID]) async throws
    /// Включает публичную ссылку на плейлист; повторный вызов возвращает ту же ссылку.
    func sharePlaylist(id: UUID) async throws -> PlaylistShareLink
    /// Отключает ссылку: открыть плейлист по старому адресу больше нельзя.
    func stopSharingPlaylist(id: UUID) async throws

    func history(limit: Int, offset: Int) async throws -> Page<HistoryEntry>
    func recordHistory(trackID: UUID, positionSeconds: Double, completed: Bool) async throws
    func recommendations(limit: Int, offset: Int) async throws -> Page<Track>

    /// Личный аккаунт YouTube Music, подключённый к серверу.
    func youtubeMusicAccount() async throws -> YouTubeMusicAccount
    /// Подключает аккаунт по cookie music.youtube.com; сервер сначала проверяет его.
    func connectYouTubeMusic(cookie: String) async throws -> YouTubeMusicAccount
    func disconnectYouTubeMusic() async throws
    /// Главная YouTube Music; `refresh` — мимо кеша сервера (30 минут).
    func youtubeMusicHome(refresh: Bool) async throws -> YouTubeMusicHome
    /// Песни микса или плейлиста YouTube Music.
    func youtubeMusicPlaylist(id: String) async throws -> YouTubePlaylist

    /// Подборки YouTube для главной (`GET /discover/categories`).
    func discoverCategories() async throws -> Page<DiscoverCategory>
    func discoverItems(
        categoryID: String,
        limit: Int,
        offset: Int
    ) async throws -> Page<SearchResult>

    func queue() async throws -> QueueState
    func updateQueue(_ queue: QueueState) async throws
    func playbackState() async throws -> PlaybackState
    func updatePlaybackState(_ update: PlaybackUpdate) async throws

    func storage() async throws -> StorageInfo
}

extension MusicAPI {
    /// Загружает все страницы списка. Сдвиг считается по фактически полученным элементам,
    /// поэтому работает и если сервер урежет `limit`.
    func fetchAllPages<Item: Codable & Sendable>(
        pageSize: Int = APIClient.defaultPageSize,
        _ loadPage: (Int, Int) async throws -> Page<Item>
    ) async throws -> [Item] {
        var items: [Item] = []
        var offset = 0
        while true {
            try Task.checkCancellation()
            let page = try await loadPage(pageSize, offset)
            items.append(contentsOf: page.items)
            offset += page.items.count
            if page.items.isEmpty || offset >= page.total {
                return items
            }
        }
    }
}
