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
    /// Сколько песен с главной держать на телефоне: видимые плитки полок, примерно 150 МБ.
    static let maxSongsToKeepOffline = 40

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
    /// Растёт при подключении, отключении и смене сервера: ответ загрузки, начатой раньше,
    /// уже не о том аккаунте и выбрасывается.
    @ObservationIgnored private var accountGeneration = 0
    @ObservationIgnored private var runningLoad: Task<Void, Never>?

    init(api: MusicAPI, snapshotURL: URL? = nil) {
        self.api = api
        self.snapshotURL = snapshotURL
    }

    /// `refresh` — мимо кеша сервера: пользователь сам потянул главную вниз.
    /// Пока идёт загрузка, повторный вызов ничего не делает.
    func load(refresh: Bool = false) async {
        guard runningLoad == nil else { return }
        // Задача сама снимает отметку о себе: тот, кто ждал её, сразу может начать новую.
        // Она выполняется на главном акторе позже, поэтому отметка успевает встать.
        let task = Task {
            await self.performLoad(refresh: refresh)
            self.runningLoad = nil
        }
        runningLoad = task
        await task.value
    }

    private func performLoad(refresh: Bool) async {
        isLoading = true
        defer { isLoading = false }
        let generation = accountGeneration
        do {
            let isConnected = try await api.youtubeMusicAccount().connected
            guard generation == accountGeneration else { return }
            guard isConnected else {
                showDisconnected()
                return
            }
            account = .connected
            let home = try await api.youtubeMusicHome(refresh: refresh)
            guard generation == accountGeneration else { return }
            shelves = home.shelves
            errorMessage = nil
            saveSnapshot()
            prepareVisibleSongs()
        } catch is CancellationError {
            return
        } catch {
            guard generation == accountGeneration else { return }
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
            accountGeneration += 1
            account = .connected
            await waitForRunningLoad()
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
            accountGeneration += 1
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

    /// Песни, которые стоит скачать на телефон заранее: видимые плитки каждой полки,
    /// без повторов, в порядке главной. Миксы не входят — в них сотни песен.
    var songsToKeepOffline: [SearchResult] {
        var seen = Set<String>()
        var songs: [SearchResult] = []
        for song in shelves.flatMap({ $0.songs.prefix(Self.prefetchPerShelf) })
        where YouTubeListening.isListenable(song) && seen.insert(song.sourceID).inserted {
            songs.append(song)
        }
        return Array(songs.prefix(Self.maxSongsToKeepOffline))
    }

    /// Сервер сменился: у нового свой аккаунт, прежняя главная к нему не относится.
    func forgetAccount() {
        accountGeneration += 1
        account = .unknown
        shelves = []
        errorMessage = nil
        removeCachedSnapshot()
    }

    /// Загрузка, начатая до подключения, завершится и выйдет по поколению; ждём её,
    /// иначе новая загрузка не начнётся, пока идёт старая.
    private func waitForRunningLoad() async {
        await runningLoad?.value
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
