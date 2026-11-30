import Foundation
import Observation

/// Главная из личного аккаунта YouTube Music: полки, миксы и подключение аккаунта.
///
/// Главная обновляется при запуске и по свайпу вниз. Последняя загруженная лежит
/// на устройстве и показывается сразу после перезапуска, пока идёт запрос.
@MainActor
@Observable
final class YouTubeMusicHomeStore {
    enum AccountState: Equatable, Sendable {
        /// Ещё не спрашивали сервер.
        case unknown
        case disconnected
        case connected
    }

    /// Сколько первых песен каждой полки сервер готовит заранее — это плитки главной.
    static let prefetchPerShelf = 4
    /// Сервер принимает за раз не больше 50 песен для подготовки.
    static let maxPrefetchIDs = 50

    private(set) var account: AccountState = .unknown
    private(set) var shelves: [YouTubeMusicShelf] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var isConnecting = false
    private(set) var connectError: String?
    /// Микс, песни которого сейчас грузятся: карточка показывает индикатор.
    private(set) var loadingPlaylistID: String?

    @ObservationIgnored private let api: MusicAPI
    @ObservationIgnored private let snapshotURL: URL?

    init(api: MusicAPI, snapshotURL: URL? = nil) {
        self.api = api
        self.snapshotURL = snapshotURL
    }

    /// `refresh` — мимо кеша сервера: пользователь сам потянул главную вниз.
    func load(refresh: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            guard try await api.youtubeMusicAccount().connected else {
                showDisconnected()
                return
            }
            account = .connected
            let home = try await api.youtubeMusicHome(refresh: refresh)
            shelves = home.shelves
            errorMessage = nil
            saveSnapshot()
            prepareVisibleSongs()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "Не удалось загрузить главную YouTube Music: "
                + error.localizedDescription
        }
    }

    /// Возвращает `true`, если сервер принял cookie.
    func connect(cookie: String) async -> Bool {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            connectError = "Вставьте значение cookie."
            return false
        }
        isConnecting = true
        defer { isConnecting = false }
        do {
            let status = try await api.connectYouTubeMusic(cookie: trimmed)
            guard status.connected else {
                connectError = "Сервер не подключил YouTube Music."
                return false
            }
            connectError = nil
            account = .connected
            await load(refresh: true)
            return true
        } catch {
            connectError = "Не удалось подключить YouTube Music: \(error.localizedDescription)"
            return false
        }
    }

    func disconnect() async {
        do {
            try await api.disconnectYouTubeMusic()
            showDisconnected()
        } catch {
            errorMessage = "Не удалось отключить YouTube Music: \(error.localizedDescription)"
        }
    }

    /// Песни микса для проигрывания; nil — не загрузились, причина в `errorMessage`.
    func songs(of card: YouTubeMusicPlaylistCard) async -> [SearchResult]? {
        loadingPlaylistID = card.playlistID
        defer {
            if loadingPlaylistID == card.playlistID {
                loadingPlaylistID = nil
            }
        }
        do {
            let playlist = try await api.youtubeMusicPlaylist(id: card.playlistID)
            let songs = playlist.items.filter(YouTubeListening.isListenable)
            guard !songs.isEmpty else {
                errorMessage = "В «\(card.title)» нет песен, которые можно послушать."
                return nil
            }
            return songs
        } catch is CancellationError {
            return nil
        } catch {
            errorMessage = "Не удалось открыть «\(card.title)»: \(error.localizedDescription)"
            return nil
        }
    }

    func dismissError() {
        errorMessage = nil
    }

    // MARK: - Снимок на устройстве

    /// Показывает главную из прошлого запуска, пока идёт запрос к серверу.
    func loadCachedSnapshot() {
        guard let snapshotURL, shelves.isEmpty else { return }
        guard FileManager.default.fileExists(atPath: snapshotURL.path) else { return }
        do {
            let data = try Data(contentsOf: snapshotURL)
            shelves = try JSONCoding.makeDecoder().decode(YouTubeMusicHome.self, from: data).shelves
            account = .connected
        } catch {
            // Повреждённый снимок не нужен: при загрузке с сервера он перезапишется.
            errorMessage = "Сохранённая главная повреждена и будет загружена заново."
            removeCachedSnapshot()
        }
    }

    func removeCachedSnapshot() {
        guard let snapshotURL, FileManager.default.fileExists(atPath: snapshotURL.path) else {
            return
        }
        do {
            try FileManager.default.removeItem(at: snapshotURL)
        } catch {
            errorMessage = "Не удалось удалить кеш главной: \(error.localizedDescription)"
        }
    }

    private func showDisconnected() {
        account = .disconnected
        shelves = []
        errorMessage = nil
        removeCachedSnapshot()
    }

    private func saveSnapshot() {
        guard let snapshotURL else { return }
        do {
            let data = try JSONCoding.makeEncoder().encode(YouTubeMusicHome(shelves: shelves))
            try data.write(to: snapshotURL, options: .atomic)
        } catch {
            errorMessage = "Не удалось сохранить главную на устройстве: "
                + error.localizedDescription
        }
    }

    /// Просит сервер заранее подготовить звук плиток главной: нажатие — почти сразу звук.
    private func prepareVisibleSongs() {
        let videoIDs = shelves
            .flatMap { $0.songs.prefix(Self.prefetchPerShelf) }
            .filter(YouTubeListening.isListenable)
            .map(\.sourceID)
            .prefix(Self.maxPrefetchIDs)
        guard !videoIDs.isEmpty else { return }
        let api = self.api
        Task {
            // Только ускорение: если не вышло, песня подготовится при нажатии.
            try? await api.prefetchYouTubeAudio(videoIDs: Array(videoIDs))
        }
    }
}
