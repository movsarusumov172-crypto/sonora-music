import Foundation
import Observation
import OSLog

/// Скачивание песни из YouTube на телефон: сервер импортирует её в медиатеку,
/// затем файл сохраняется на устройство.
///
/// Скачивание идёт само по себе: его можно запустить из меню песни и уйти слушать
/// другое. Музыку сервис не включает — это решает экран, с которого его запустили.
@MainActor
@Observable
final class PhoneDownloadService {
    enum Phase: Equatable {
        case preparing
        case processing(progress: Int?)
        case savingToPhone(progress: Double)
        case saved(trackID: UUID)
        case failed(message: String)

        var isActive: Bool {
            switch self {
            case .preparing, .processing, .savingToPhone: true
            case .saved, .failed: false
            }
        }
    }

    /// Как часто проверяется ход импорта и сохранения: это локальное состояние,
    /// сеть здесь не опрашивается.
    static let checkInterval: Duration = .milliseconds(400)
    static let notFoundStatus = 404
    /// Сколько песен из пачки качается одновременно. Когда на связи домашний ПК, сервер
    /// и правда делает их параллельно; без ПК лишние просто ждут в очереди сервера,
    /// который берёт по одной.
    static let maxConcurrentDownloads = 10

    private(set) var phases: [String: Phase] = [:]
    private(set) var queuedKeys: Set<String> = []

    @ObservationIgnored private let imports: ImportService
    @ObservationIgnored private let offline: OfflineStorageManager
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let api: MusicAPI
    @ObservationIgnored private let artworkCache: ArtworkCache
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var batchQueue: [SearchResult] = []
    @ObservationIgnored private var batchInProgress: [SearchResult] = []
    @ObservationIgnored private var batchTask: Task<Void, Never>?

    init(
        imports: ImportService,
        offline: OfflineStorageManager,
        library: LibraryStore,
        api: MusicAPI,
        artworkCache: ArtworkCache
    ) {
        self.imports = imports
        self.offline = offline
        self.library = library
        self.api = api
        self.artworkCache = artworkCache
    }

    func phase(for result: SearchResult) -> Phase? {
        if queuedKeys.contains(result.importKey) { return .preparing }
        if let track = library.tracks.first(where: {
            $0.source == result.source && $0.sourceID == result.sourceID && offline.isSaved($0.id)
        }) {
            return .saved(trackID: track.id)
        }
        if case .saved(let trackID)? = phases[result.importKey], !offline.isSaved(trackID) {
            // Файл удалили в «На устройстве» — песню снова можно скачать.
            return nil
        }
        if let phase = phases[result.importKey] {
            return phase
        }
        // Песня уже на сервере и на телефоне — скачивать нечего.
        if result.availableLocally, let trackID = result.trackID, offline.isSaved(trackID) {
            return .saved(trackID: trackID)
        }
        return nil
    }

    func download(_ result: SearchResult) {
        downloadSelected([result])
    }

    private func startDownload(_ result: SearchResult) {
        let key = result.importKey
        guard phase(for: result)?.isActive != true else { return }
        if case .saved? = phase(for: result) { return }
        phases[key] = .preparing
        tasks[key] = Task { [weak self] in
            await self?.run(result, key: key)
        }
    }

    /// Добавляет выбранные песни в очередь: одновременно идёт не больше
    /// `maxConcurrentDownloads`, чтобы не запускать десятки загрузок на сервер и телефон.
    func downloadSelected(_ results: [SearchResult]) {
        for result in results {
            let key = result.importKey
            guard !queuedKeys.contains(key), phase(for: result)?.isActive != true else {
                continue
            }
            if case .saved? = phase(for: result) { continue }
            queuedKeys.insert(key)
            batchQueue.append(result)
        }
        guard batchTask == nil, !batchQueue.isEmpty else { return }
        batchTask = Task { await runBatch() }
    }

    private func runBatch() async {
        defer { batchTask = nil }
        while !Task.isCancelled {
            batchInProgress.removeAll { phase(for: $0)?.isActive != true }
            while batchInProgress.count < Self.maxConcurrentDownloads, !batchQueue.isEmpty {
                let result = batchQueue.removeFirst()
                queuedKeys.remove(result.importKey)
                startDownload(result)
                batchInProgress.append(result)
            }
            if batchQueue.isEmpty && batchInProgress.isEmpty { return }
            do {
                try await Task.sleep(for: Self.checkInterval)
            } catch {
                return
            }
        }
    }

    // MARK: - Ход скачивания

    private func run(_ result: SearchResult, key: String) async {
        defer { tasks[key] = nil }
        do {
            let track = try await serverTrack(for: result, key: key)
            try await saveToPhone(track, key: key)
            let artworkURL = (track.artworkURL ?? result.artworkURL).flatMap(URL.init(string:))
            if let artworkURL {
                do {
                    try await artworkCache.saveOfflineArtwork(trackID: track.id, url: artworkURL)
                } catch {
                    Logger(subsystem: "dev.sonora", category: "downloads").error(
                        "Не удалось сохранить обложку: \(error.localizedDescription, privacy: .public)"
                    )
                }
            }
            phases[key] = .saved(trackID: track.id)
        } catch is CancellationError {
            phases[key] = nil
        } catch {
            phases[key] = .failed(
                message: "Не удалось скачать «\(result.title)»: \(error.localizedDescription)"
            )
        }
    }

    /// Песня на сервере. Если после прошлого импорта её удалили (404), импортируем заново.
    private func serverTrack(for result: SearchResult, key: String) async throws -> Track {
        let trackID = try await serverTrackID(for: result, key: key)
        do {
            return try await resolveTrack(trackID)
        } catch APIError.server(Self.notFoundStatus, _, _) where !result.availableLocally {
            imports.forgetImport(of: result)
            return try await resolveTrack(serverTrackID(for: result, key: key))
        }
    }

    /// Песня в медиатеке сервера: уже есть или после импорта.
    private func serverTrackID(for result: SearchResult, key: String) async throws -> UUID {
        if result.availableLocally, let trackID = result.trackID {
            return trackID
        }
        if imports.phase(for: result)?.isActive != true,
           !Self.isCompleted(imports.phase(for: result))
        {
            imports.startImport(result)
        }
        while true {
            switch imports.phase(for: result) {
            case .completed(let trackID)?:
                return trackID
            case .failed(let message)?:
                throw PhoneDownloadError(message: message)
            case .processing(let progress)?:
                phases[key] = .processing(progress: progress)
            case .requesting?, .queued?:
                phases[key] = .preparing
            case nil:
                // Импорт запущен выше, и пропасть его состояние может только при отмене.
                throw PhoneDownloadError(message: "Импорт прерван. Попробуйте ещё раз.")
            }
            try await Task.sleep(for: Self.checkInterval)
        }
    }

    private func resolveTrack(_ trackID: UUID) async throws -> Track {
        if let track = library.track(id: trackID) {
            return track
        }
        return try await api.track(id: trackID)
    }

    private func saveToPhone(_ track: Track, key: String) async throws {
        guard !offline.isSaved(track.id) else { return }
        offline.download(track)
        while !offline.isSaved(track.id) {
            switch offline.downloads[track.id] {
            case .downloading(let progress)?:
                phases[key] = .savingToPhone(progress: progress)
            case .failed(let message)?:
                throw PhoneDownloadError(message: message)
            case nil:
                // Сохранение отменили в «На устройстве».
                throw PhoneDownloadError(message: "Сохранение на телефон отменено.")
            }
            try await Task.sleep(for: Self.checkInterval)
        }
    }

    private static func isCompleted(_ phase: ImportPhase?) -> Bool {
        if case .completed? = phase { return true }
        return false
    }
}

struct PhoneDownloadError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}
