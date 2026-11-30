import Foundation
import OSLog

/// Очередь и позиция, которые переживают перезапуск приложения.
struct PersistedPlayback: Codable {
    let queue: QueueManager
    let positionSeconds: Double
    let playbackRate: Float
}

/// Сохраняет состояние воспроизведения на устройстве и на сервере.
///
/// На устройстве — при каждом важном событии, чтобы восстановиться без сети. На сервер —
/// при смене трека, паузе, уходе в фон и не чаще раза в 15 секунд во время игры.
@MainActor
final class PlaybackStateStore {
    static let serverSyncIntervalSeconds: TimeInterval = 15
    /// Сервер принимает очередь не длиннее 1000 треков.
    static let serverQueueLimit = 1000

    private(set) var lastSyncError: String?

    private let api: MusicAPI
    private let fileURL: URL
    private let isServerSyncEnabled: @MainActor () -> Bool
    private var lastServerSync = Date.distantPast
    private var lastSyncedQueue: QueueState?
    private var syncTask: Task<Void, Never>?
    private var pendingSync: PendingSync?
    private let logger = Logger(subsystem: "Sonora", category: "PlaybackState")

    init(api: MusicAPI, fileURL: URL, isServerSyncEnabled: @escaping @MainActor () -> Bool) {
        self.api = api
        self.fileURL = fileURL
        self.isServerSyncEnabled = isServerSyncEnabled
    }

    // MARK: - Устройство

    func loadLocal() -> PersistedPlayback? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        do {
            let data = try Data(contentsOf: fileURL)
            return try JSONCoding.makeDecoder().decode(PersistedPlayback.self, from: data)
        } catch {
            let reason = error.localizedDescription
            logger.error("Сохранённая очередь повреждена и удалена: \(reason, privacy: .public)")
            clearLocal()
            return nil
        }
    }

    func saveLocal(_ playback: PersistedPlayback) {
        do {
            let data = try JSONCoding.makeEncoder().encode(playback)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            let reason = error.localizedDescription
            logger.error("Не удалось сохранить очередь на устройстве: \(reason, privacy: .public)")
        }
    }

    func clearLocal() {
        do {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try FileManager.default.removeItem(at: fileURL)
            }
        } catch {
            let reason = error.localizedDescription
            logger.error("Не удалось удалить сохранённую очередь: \(reason, privacy: .public)")
        }
    }

    // MARK: - Сервер

    /// Отправляет состояние на сервер.
    ///
    /// - Parameter force: `true` для смены трека, паузы и ухода в фон; иначе не чаще
    ///   `serverSyncIntervalSeconds`.
    func syncToServer(
        queue: QueueManager,
        positionSeconds: Double,
        isPlaying: Bool,
        force: Bool
    ) {
        guard isServerSyncEnabled() else { return }
        let now = Date()
        let isDue = now.timeIntervalSince(lastServerSync) >= Self.serverSyncIntervalSeconds
        guard force || isDue else { return }
        lastServerSync = now

        let queueState = QueueState.serverWindow(of: queue, limit: Self.serverQueueLimit)
        // Песню YouTube, играющую звуком с сервера, сервер в медиатеке не знает.
        let serverTrackID = queue.currentTrack.flatMap { $0.isRemoteYouTube ? nil : $0.id }
        let update = PlaybackUpdate.current(
            trackID: serverTrackID,
            positionSeconds: positionSeconds,
            isPlaying: isPlaying
        )
        // Отправляется только самое свежее состояние: при быстром листании промежуточные
        // песни серверу не нужны, а цепочка из десятков запросов только догоняла бы их.
        pendingSync = PendingSync(queue: queueState, update: update)
        guard syncTask == nil else { return }
        syncTask = Task { [weak self] in
            await self?.sendPendingStates()
        }
    }

    private struct PendingSync {
        let queue: QueueState
        let update: PlaybackUpdate
    }

    /// Запросы идут по одному, чтобы старое состояние не перезаписало новое.
    private func sendPendingStates() async {
        while let next = pendingSync {
            pendingSync = nil
            let includeQueue = next.queue != lastSyncedQueue
            await send(next.queue, update: next.update, includeQueue: includeQueue)
        }
        syncTask = nil
    }

    func fetchServerSession() async throws -> (queue: QueueState, state: PlaybackState) {
        async let queue = api.queue()
        async let state = api.playbackState()
        return try await (queue, state)
    }

    /// Очередь и позиция отправляются независимо: ошибка одной не должна терять другую.
    private func send(_ queueState: QueueState, update: PlaybackUpdate, includeQueue: Bool) async {
        var failures: [String] = []
        if includeQueue {
            do {
                try await api.updateQueue(queueState)
                lastSyncedQueue = queueState
            } catch {
                failures.append("очередь — \(error.localizedDescription)")
            }
        }
        do {
            try await api.updatePlaybackState(update)
        } catch {
            failures.append("позиция — \(error.localizedDescription)")
        }
        guard !failures.isEmpty else {
            lastSyncError = nil
            return
        }
        let reason = failures.joined(separator: "; ")
        lastSyncError = "Не удалось сохранить состояние на сервере: \(reason)"
        logger.error("Синхронизация состояния не удалась: \(reason, privacy: .public)")
    }

}
