import Foundation
import Observation

/// Медиатека сервера: треки, избранное и плейлисты.
///
/// Единственный источник этих данных для всех экранов. Последний удачный снимок лежит
/// в кеше на диске, поэтому медиатека видна сразу после запуска и без сети.
@MainActor
@Observable
final class LibraryStore {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(message: String)
    }

    static let recentlyAddedLimit = 30
    /// Сервер отвечает 409, если трек уже есть в плейлисте.
    static let conflictStatus = 409

    private(set) var tracks: [Track] = []
    private(set) var favoriteTracks: [Track] = []
    private(set) var favoriteIDs: Set<UUID> = []
    private(set) var playlists: [Playlist] = []
    private(set) var artists: [ArtistGroup] = []
    private(set) var albums: [AlbumGroup] = []
    private(set) var recentlyAdded: [Track] = []
    private(set) var loadState: LoadState = .idle
    private(set) var lastUpdated: Date?
    /// Ошибка последнего действия пользователя — показывается баннером.
    var actionError: String?

    @ObservationIgnored private var tracksByID: [UUID: Track] = [:]
    @ObservationIgnored private var hasPendingRefresh = false
    @ObservationIgnored private let api: MusicAPI
    @ObservationIgnored private let snapshotURL: URL?

    init(api: MusicAPI, snapshotURL: URL?) {
        self.api = api
        self.snapshotURL = snapshotURL
    }

    func track(id: UUID) -> Track? {
        tracksByID[id]
    }

    func isFavorite(_ trackID: UUID) -> Bool {
        favoriteIDs.contains(trackID)
    }

    // MARK: - Загрузка

    func refresh() async {
        guard loadState != .loading else {
            // Запрос пришёл во время загрузки (например, второй импорт закончился сразу
            // за первым) — повторим после неё, иначе новая песня не появится.
            hasPendingRefresh = true
            return
        }
        loadState = .loading
        await loadFromServer()
        // Если загрузку отменили (ушли с экрана), отложенный запрос не теряем:
        // он выполнится при следующем обновлении.
        if hasPendingRefresh && !Task.isCancelled {
            hasPendingRefresh = false
            await refresh()
        }
    }

    private func loadFromServer() async {
        let api = self.api
        do {
            async let loadedTracks = api.fetchAllPages { limit, offset in
                try await api.tracks(limit: limit, offset: offset)
            }
            async let loadedFavorites = api.fetchAllPages { limit, offset in
                try await api.favorites(limit: limit, offset: offset)
            }
            async let loadedPlaylists = api.fetchAllPages { limit, offset in
                try await api.playlists(limit: limit, offset: offset)
            }
            let snapshot = LibrarySnapshot(
                tracks: try await loadedTracks,
                favoriteIDs: try await loadedFavorites.map(\.id),
                playlists: try await loadedPlaylists,
                savedAt: Date()
            )
            apply(snapshot)
            loadState = .loaded
            saveSnapshot(snapshot)
        } catch is CancellationError {
            loadState = tracks.isEmpty ? .idle : .loaded
        } catch {
            loadState = .failed(
                message: "Не удалось загрузить медиатеку: \(error.localizedDescription)"
            )
        }
    }

    func refreshPlaylists() async {
        do {
            playlists = try await api.fetchAllPages { limit, offset in
                try await api.playlists(limit: limit, offset: offset)
            }
        } catch is CancellationError {
            return
        } catch {
            actionError = "Не удалось обновить плейлисты: \(error.localizedDescription)"
        }
    }

    /// Показывает медиатеку из прошлого запуска, пока идёт запрос к серверу.
    func loadCachedSnapshot() {
        guard let snapshotURL, tracks.isEmpty else { return }
        guard FileManager.default.fileExists(atPath: snapshotURL.path) else { return }
        do {
            let data = try Data(contentsOf: snapshotURL)
            let snapshot = try JSONCoding.makeDecoder().decode(LibrarySnapshot.self, from: data)
            apply(snapshot)
        } catch {
            // Испорченный снимок не нужен: при следующей загрузке он перезапишется.
            actionError = "Сохранённая медиатека повреждена и будет загружена заново."
            removeCachedSnapshot()
        }
    }

    func removeCachedSnapshot() {
        guard let snapshotURL else { return }
        do {
            if FileManager.default.fileExists(atPath: snapshotURL.path) {
                try FileManager.default.removeItem(at: snapshotURL)
            }
        } catch {
            actionError = "Не удалось удалить кеш медиатеки: \(error.localizedDescription)"
        }
    }

    // MARK: - Избранное

    func toggleFavorite(_ track: Track) async {
        let wasFavorite = isFavorite(track.id)
        setFavorite(track, isFavorite: !wasFavorite)
        do {
            if wasFavorite {
                try await api.removeFavorite(trackID: track.id)
            } else {
                try await api.addFavorite(trackID: track.id)
            }
        } catch {
            setFavorite(track, isFavorite: wasFavorite)
            let action = wasFavorite ? "убрать из избранного" : "добавить в избранное"
            actionError = "Не удалось \(action) «\(track.title)»: \(error.localizedDescription)"
        }
    }

    // MARK: - Плейлисты

    func createPlaylist(named name: String) async -> Playlist? {
        do {
            let playlist = try await api.createPlaylist(name: name)
            playlists.insert(playlist, at: 0)
            return playlist
        } catch {
            actionError = "Не удалось создать плейлист «\(name)»: \(error.localizedDescription)"
            return nil
        }
    }

    func renamePlaylist(_ playlist: Playlist, to name: String) async {
        do {
            let renamed = try await api.renamePlaylist(id: playlist.id, name: name)
            if let index = playlists.firstIndex(where: { $0.id == renamed.id }) {
                playlists[index] = renamed
            }
        } catch {
            actionError = "Не удалось переименовать плейлист «\(playlist.name)»: "
                + error.localizedDescription
        }
    }

    func deletePlaylist(_ playlist: Playlist) async {
        do {
            try await api.deletePlaylist(id: playlist.id)
            playlists.removeAll { $0.id == playlist.id }
        } catch {
            actionError = "Не удалось удалить плейлист «\(playlist.name)»: "
                + error.localizedDescription
        }
    }

    func add(_ track: Track, to playlist: Playlist) async {
        do {
            try await api.addTrack(track.id, toPlaylist: playlist.id)
            await refreshPlaylists()
        } catch APIError.server(LibraryStore.conflictStatus, _, _) {
            actionError = "«\(track.title)» уже есть в плейлисте «\(playlist.name)»."
        } catch {
            actionError = "Не удалось добавить «\(track.title)» в «\(playlist.name)»: "
                + error.localizedDescription
        }
    }

    func tracks(in playlist: Playlist) async throws -> [Track] {
        try await api.fetchAllPages { limit, offset in
            try await api.playlistTracks(id: playlist.id, limit: limit, offset: offset)
        }
    }

    func remove(_ track: Track, from playlist: Playlist) async throws {
        try await api.removeTrack(track.id, fromPlaylist: playlist.id)
        await refreshPlaylists()
    }

    func reorder(_ playlist: Playlist, trackIDs: [UUID]) async throws {
        try await api.reorderPlaylist(id: playlist.id, trackIDs: trackIDs)
    }

    /// Включает ссылку для друзей и возвращает её; nil — не получилось, причина в `actionError`.
    func shareLink(for playlist: Playlist) async -> URL? {
        do {
            let link = try await api.sharePlaylist(id: playlist.id)
            guard let url = URL(string: link.url) else {
                throw APIError.invalidResponse
            }
            setShareURL(link.url, of: playlist.id)
            return url
        } catch {
            actionError = "Не удалось получить ссылку на «\(playlist.name)»: "
                + error.localizedDescription
            return nil
        }
    }

    func stopSharing(_ playlist: Playlist) async {
        do {
            try await api.stopSharingPlaylist(id: playlist.id)
            setShareURL(nil, of: playlist.id)
        } catch {
            actionError = "Не удалось закрыть доступ к «\(playlist.name)»: "
                + error.localizedDescription
        }
    }

    private func setShareURL(_ url: String?, of playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[index].shareURL = url
    }

    // MARK: - Треки

    /// Удаляет трек с сервера. Возвращает `true`, если удаление прошло.
    func deleteTrack(_ track: Track) async -> Bool {
        do {
            try await api.deleteTrack(id: track.id)
        } catch {
            actionError = "Не удалось удалить «\(track.title)» с сервера: "
                + error.localizedDescription
            return false
        }
        let remainingTracks = tracks.filter { $0.id != track.id }
        let snapshot = LibrarySnapshot(
            tracks: remainingTracks,
            favoriteIDs: favoriteTracks.map(\.id).filter { $0 != track.id },
            playlists: playlists,
            savedAt: Date()
        )
        apply(snapshot)
        saveSnapshot(snapshot)
        return true
    }

    // MARK: - Внутреннее

    private func apply(_ snapshot: LibrarySnapshot) {
        tracks = snapshot.tracks
        tracksByID = Dictionary(snapshot.tracks.map { ($0.id, $0) }) { first, _ in first }
        favoriteIDs = Set(snapshot.favoriteIDs)
        favoriteTracks = snapshot.favoriteIDs.compactMap { tracksByID[$0] }
        playlists = snapshot.playlists
        artists = LibraryGrouping.artists(from: snapshot.tracks)
        albums = LibraryGrouping.albums(from: snapshot.tracks)
        recentlyAdded = Array(
            LibraryGrouping.sorted(snapshot.tracks, by: .recentlyAdded)
                .prefix(Self.recentlyAddedLimit)
        )
        lastUpdated = snapshot.savedAt
    }

    private func setFavorite(_ track: Track, isFavorite: Bool) {
        if isFavorite {
            favoriteIDs.insert(track.id)
            favoriteTracks.removeAll { $0.id == track.id }
            favoriteTracks.insert(track, at: 0)
        } else {
            favoriteIDs.remove(track.id)
            favoriteTracks.removeAll { $0.id == track.id }
        }
    }

    private func saveSnapshot(_ snapshot: LibrarySnapshot) {
        guard let snapshotURL else { return }
        do {
            let data = try JSONCoding.makeEncoder().encode(snapshot)
            try data.write(to: snapshotURL, options: .atomic)
        } catch {
            actionError = "Не удалось сохранить медиатеку на устройстве: "
                + error.localizedDescription
        }
    }
}

/// Снимок медиатеки на диске. Пишется `JSONCoding.makeEncoder()`, читается тем же декодером,
/// что и ответы сервера.
struct LibrarySnapshot: Codable, Sendable {
    let tracks: [Track]
    let favoriteIDs: [UUID]
    let playlists: [Playlist]
    let savedAt: Date
}
