import Foundation
import OSLog
import SwiftData

/// Создаёт и связывает все сервисы приложения. Каждый существует в одном экземпляре.
@MainActor
final class AppDependencies {
    static let keychainService = "dev.sonora.server"

    let settings: SettingsStore
    let api: MusicAPI
    let library: LibraryStore
    let imports: ImportService
    let history: ListeningHistoryStore
    let artworkCache: ArtworkCache
    let offline: OfflineStorageManager
    let playback: AudioPlaybackManager
    let network: NetworkMonitor
    let home: HomeViewModel
    let search: SearchViewModel
    let settingsModel: SettingsViewModel
    let discover: DiscoverStore
    let phoneDownloads: PhoneDownloadService
    let listeningProfile: ListeningProfileStore
    let personalRecommendations: PersonalRecommendations
    /// Поиск песни на YouTube с главной — по кнопке-лупе.
    let quickSearch: YouTubeQuickSearchModel
    /// Главная: полки и миксы из личного аккаунта YouTube Music.
    let youtubeMusic: YouTubeMusicHomeStore
    /// Песни с главной YouTube Music, скачанные заранее.
    let homeAudio: HomeAudioCache
    /// Карты подсветки скачанных песен.
    let glowTimelines: GlowTimelineStore
    /// Звук YouTube: с домашнего ПК, если он рядом, иначе с VPS.
    let youtubeAudio: YouTubeAudioRouter
    /// Не удалось открыть хранилище офлайн-треков на диске — работаем во временном.
    let storageWarning: String?
    /// Контейнер SwiftData живёт столько же, сколько его `mainContext` в офлайн-хранилище.
    private let modelContainer: ModelContainer

    private struct Locations {
        let librarySnapshot: URL
        let playbackState: URL
        let artworkDirectory: URL
        let offlineDirectory: URL
        let homeAudioDirectory: URL
        let glowTimelineDirectory: URL
        let listeningProfile: URL
        let discoverSnapshot: URL
        let youtubeMusicSnapshot: URL
    }

    private init(
        api: MusicAPI,
        helperAPI: MusicAPI,
        settings: SettingsStore,
        storeInMemory: Bool
    ) {
        let locations = Self.makeLocations()
        Self.removeLegacyArtworkCaches()
        let container = Self.makeModelContainer(inMemory: storeInMemory)

        let artworkCache = ArtworkCache(
            directory: locations.artworkDirectory,
            offlineDirectory: locations.offlineDirectory.appendingPathComponent("artwork")
        )
        let offline = OfflineStorageManager(
            modelContext: container.container.mainContext,
            api: api,
            directory: locations.offlineDirectory
        )
        let stateStore = PlaybackStateStore(
            api: api,
            fileURL: locations.playbackState,
            isServerSyncEnabled: { [settings] in settings.syncPlaybackWithServer }
        )
        let youtubeAudio = YouTubeAudioRouter(
            server: api,
            helper: helperAPI,
            isHelperConfigured: { [settings] in settings.helperConnection != nil },
            probe: { [settings] in await HelperProbe.isReachable(settings.helperConnection) }
        )
        self.youtubeAudio = youtubeAudio
        let homeAudio = HomeAudioCache(
            audioLinks: youtubeAudio,
            directory: locations.homeAudioDirectory
        )
        let glowTimelines = GlowTimelineStore(directory: locations.glowTimelineDirectory)
        // Песни с главной разбираются сразу после загрузки — до того, как их включат.
        homeAudio.onFileReady = { videoID, url in
            glowTimelines.prepare(key: GlowTimelineStore.key(videoID: videoID), fileURL: url)
        }
        self.glowTimelines = glowTimelines

        self.settings = settings
        self.api = api
        self.artworkCache = artworkCache
        self.offline = offline
        self.homeAudio = homeAudio
        modelContainer = container.container
        storageWarning = container.warning
        let library = LibraryStore(api: api, snapshotURL: locations.librarySnapshot)
        let imports = ImportService(api: api)
        self.library = library
        self.imports = imports
        history = ListeningHistoryStore(api: api)
        network = NetworkMonitor()
        home = HomeViewModel(api: api)
        search = SearchViewModel(api: api, historyStore: SearchHistoryStore())
        discover = DiscoverStore(
            api: api,
            snapshotURL: storeInMemory ? nil : locations.discoverSnapshot
        )
        quickSearch = YouTubeQuickSearchModel(api: api)
        youtubeMusic = YouTubeMusicHomeStore(
            api: api,
            snapshotURL: storeInMemory ? nil : locations.youtubeMusicSnapshot
        )
        // В режиме разработки профиль не сохраняется, чтобы не смешиваться с настоящим.
        listeningProfile = ListeningProfileStore(
            fileURL: storeInMemory ? nil : locations.listeningProfile
        )
        personalRecommendations = PersonalRecommendations(api: api)
        settingsModel = SettingsViewModel(
            api: api,
            artworkCache: artworkCache,
            metadataFileURL: locations.librarySnapshot
        )
        phoneDownloads = PhoneDownloadService(
            imports: imports,
            offline: offline,
            library: library,
            api: api,
            artworkCache: artworkCache
        )
        playback = AudioPlaybackManager(
            dependencies: PlaybackDependencies(
                api: api,
                youtubeAudio: youtubeAudio,
                offline: offline,
                homeAudio: homeAudio,
                glowTimelines: glowTimelines,
                stateStore: stateStore,
                nowPlaying: NowPlayingManager(),
                audioSession: AudioSessionManager(),
                artworkCache: artworkCache
            )
        )
        connectServices()
    }

    /// Рабочая конфигурация: настоящий сервер из настроек.
    static func live() -> AppDependencies {
        let connectionStore = ConnectionStore()
        let helperConnectionStore = ConnectionStore()
        let settings = SettingsStore(
            defaults: .standard,
            keychain: KeychainService(service: keychainService),
            connectionStore: connectionStore,
            helperConnectionStore: helperConnectionStore
        )
        return AppDependencies(
            api: APIClient(connectionStore: connectionStore),
            helperAPI: APIClient(connectionStore: helperConnectionStore),
            settings: settings,
            storeInMemory: false
        )
    }

    #if DEBUG
    /// Только для разработки и SwiftUI Preview: данные из `MockAPIClient`.
    static func mock() -> AppDependencies {
        let defaults = UserDefaults(suiteName: "sonora.preview") ?? .standard
        let settings = SettingsStore(
            defaults: defaults,
            keychain: KeychainService(service: keychainService + ".preview"),
            connectionStore: ConnectionStore()
        )
        // ПК-помощник в Preview не настроен: роутер всегда берёт звук у демо-сервера.
        let api = MockAPIClient()
        return AppDependencies(api: api, helperAPI: api, settings: settings, storeInMemory: true)
    }
    #endif

    // MARK: - Жизненный цикл

    /// Первый запуск экрана: показать сохранённое, затем обновить с сервера.
    func start() async {
        network.start()
        library.loadCachedSnapshot()
        discover.loadCachedSnapshot()
        youtubeMusic.loadCachedSnapshot()
        if settings.restorePlaybackOnLaunch {
            playback.restoreLocalSession()
        }
        await refreshAll()
        await cleanUnusedDownloads()
        if settings.restorePlaybackOnLaunch && settings.syncPlaybackWithServer {
            await playback.restoreServerSession { [library] id in library.track(id: id) }
        }
    }

    func cleanUnusedDownloads() async {
        guard settings.isConfigured else { return }
        await offline.cleanUnused { [playback] id in playback.currentTrack?.id == id }
        homeAudio.removeExpired { [playback] videoID in
            playback.currentTrack?.youtubeVideoID == videoID
        }
    }

    func refreshAll() async {
        guard settings.isConfigured else { return }
        async let libraryRefresh: Void = library.refresh()
        async let historyRefresh: Void = history.refresh()
        async let recommendationsRefresh: Void = home.loadRecommendations()
        async let discoverRefresh: Void = discover.load()
        async let youtubeMusicRefresh: Void = youtubeMusic.load()
        _ = await (
            libraryRefresh, historyRefresh, recommendationsRefresh, discoverRefresh,
            youtubeMusicRefresh
        )
        // То, что видно на главной, качается на телефон заранее: нажатие — сразу звук.
        homeAudio.keep(youtubeMusic.songsToKeepOffline)
        await personalRecommendations.refresh(
            listened: listeningProfile.profile.listenedTracks ?? [],
            serverHistory: history.recentTracks
        )
        // Только по свежей медиатеке: со старым снимком можно ошибочно убрать новые треки.
        if library.loadState == .loaded {
            playback.removeTracks { [library] id in library.track(id: id) != nil }
        }
    }

    /// Адрес или токен поменялись: старые данные чужого сервера больше не нужны.
    func serverDidChange() async {
        library.removeCachedSnapshot()
        // У другого сервера свой аккаунт YouTube Music: старая главная не его.
        youtubeMusic.forgetAccount()
        history.markStale()
        await refreshAll()
    }

    func clearCaches() async throws {
        try await artworkCache.removeAll()
        library.removeCachedSnapshot()
        discover.removeCachedSnapshot()
        youtubeMusic.removeCachedSnapshot()
        glowTimelines.removeAll()
        URLCache.shared.removeAllCachedResponses()
    }

    private func connectServices() {
        imports.onTrackImported = { [library, history] _ in
            await library.refresh()
            history.markStale()
        }
        playback.onHistoryRecorded = { [history] in
            history.markStale()
        }
        playback.onTrackStarted = { [listeningProfile, offline] track in
            offline.recordPlayback(track.id)
            listeningProfile.recordLibraryPlay(track)
        }
        playback.onMeaningfulPlay = { [weak self] track in
            guard let self else { return }
            self.listeningProfile.recordListened(track)
            Task {
                await self.personalRecommendations.refresh(
                    listened: self.listeningProfile.profile.listenedTracks ?? [],
                    serverHistory: self.history.recentTracks
                )
            }
        }
        network.onReconnect = { [weak self] in
            guard let self else { return }
            self.playback.retryAfterReconnect()
            if case .failed = self.library.loadState {
                Task { await self.refreshAll() }
            }
        }
        let api = self.api
        Task {
            await artworkCache.setURLRefresher { key in
                guard case .track(let trackID) = key else { return nil }
                // Подписанная ссылка истекла: свежую выдаёт GET /tracks/{id}. Если сервер
                // недоступен, обложки просто не будет — кеш останется с заглушкой.
                let track = try? await api.track(id: trackID)
                return track?.artworkURL.flatMap(URL.init(string:))
            }
        }
    }

    // MARK: - Файлы

    private static func makeLocations() -> Locations {
        let fileManager = FileManager.default
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        createDirectory(support)
        return Locations(
            librarySnapshot: caches.appendingPathComponent("library-snapshot.json"),
            playbackState: support.appendingPathComponent("playback-state.json"),
            artworkDirectory: caches.appendingPathComponent(
                Self.artworkDirectoryName,
                isDirectory: true
            ),
            // Офлайн-треки — в Application Support: система не удаляет их при нехватке места.
            offlineDirectory: support.appendingPathComponent("Offline", isDirectory: true),
            // Тоже в Application Support: запас на случай без сети система не должна стирать.
            homeAudioDirectory: support.appendingPathComponent("HomeAudio", isDirectory: true),
            // Карты подсветки — в кеше: если система их сотрёт, они построятся заново.
            glowTimelineDirectory: caches.appendingPathComponent(
                "GlowTimelines",
                isDirectory: true
            ),
            listeningProfile: support.appendingPathComponent("listening-profile.json"),
            discoverSnapshot: caches.appendingPathComponent("discover-snapshot.json"),
            youtubeMusicSnapshot: caches.appendingPathComponent("youtube-music-home.json")
        )
    }

    /// Кеш обложек привязан к песне, а не к адресу. Когда сервер начал отдавать обложки
    /// крупнее (544–720 px вместо 120 px), старые копии остались бы навсегда, поэтому
    /// у кеша новая папка, а прежние удаляются при запуске.
    private static let artworkDirectoryName = "Artwork-v2"
    private static let legacyArtworkDirectoryNames = ["Artwork"]

    private static func removeLegacyArtworkCaches() {
        let fileManager = FileManager.default
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        for name in legacyArtworkDirectoryNames {
            let legacy = caches.appendingPathComponent(name, isDirectory: true)
            guard fileManager.fileExists(atPath: legacy.path) else { continue }
            do {
                try fileManager.removeItem(at: legacy)
            } catch {
                let reason = error.localizedDescription
                Logger(subsystem: "Sonora", category: "Storage")
                    .error("Не удалось удалить старый кеш обложек: \(reason, privacy: .public)")
            }
        }
    }

    private static func createDirectory(_ url: URL) {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            let reason = error.localizedDescription
            Logger(subsystem: "Sonora", category: "Storage")
                .error("Не удалось создать папку данных: \(reason, privacy: .public)")
        }
    }

    private static func makeModelContainer(
        inMemory: Bool
    ) -> (container: ModelContainer, warning: String?) {
        let schema = Schema([OfflineTrackRecord.self])
        do {
            let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
            return (try ModelContainer(for: schema, configurations: configuration), nil)
        } catch {
            // Без хранилища на диске офлайн-треки не переживут перезапуск — сообщаем об этом.
            let reason = error.localizedDescription
            let memoryConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            do {
                let container = try ModelContainer(for: schema, configurations: memoryConfiguration)
                return (container, "Хранилище офлайн-треков недоступно: \(reason)")
            } catch {
                fatalError("Не удалось создать даже временное хранилище SwiftData: \(error)")
            }
        }
    }
}
