import Foundation
import Observation

/// Что происходит с импортом одного трека.
enum ImportPhase: Equatable, Sendable {
    case requesting
    case queued
    case processing(progress: Int?)
    case completed(trackID: UUID)
    case failed(message: String)

    var isActive: Bool {
        switch self {
        case .requesting, .queued, .processing: true
        case .completed, .failed: false
        }
    }
}

/// Файл, который пользователь загружает с устройства на сервер.
struct UploadItem: Identifiable, Equatable, Sendable {
    let id: String
    let fileName: String
}

/// Запускает импорт на сервере и следит за ним до готовности трека.
///
/// Скачивание выполняет только backend; приложение отправляет `source` и `source_id`
/// и опрашивает `GET /imports/{id}`.
@MainActor
@Observable
final class ImportService {
    /// Контракт советует опрашивать ход импорта раз в 1–2 секунды; чаще — быстрее
    /// видно, что песня готова.
    static let defaultPollInterval: Duration = .seconds(1)
    static let maxConsecutivePollFailures = 5

    /// Состояние импорта по ключу `source:source_id` или ключу загрузки файла.
    private(set) var phases: [String: ImportPhase] = [:]
    private(set) var uploads: [UploadItem] = []

    /// Вызывается сразу после того, как импорт стал «готов». Здесь обновляется медиатека;
    /// трек при этом уже можно включить — экраны берут его с сервера, если в медиатеке
    /// его ещё нет.
    @ObservationIgnored var onTrackImported: (@MainActor (UUID) async -> Void)?

    @ObservationIgnored private let api: MusicAPI
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private var pollingTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var importQueue: [SearchResult] = []
    @ObservationIgnored private var queueTask: Task<Void, Never>?

    init(api: MusicAPI, pollInterval: Duration = ImportService.defaultPollInterval) {
        self.api = api
        self.pollInterval = pollInterval
    }

    func phase(for result: SearchResult) -> ImportPhase? {
        phases[result.importKey]
    }

    func startImport(_ result: SearchResult) {
        startImport(source: result.source, sourceID: result.sourceID)
    }

    /// Последовательная очередь не создаёт множество одновременных задач на сервере.
    func enqueueImports(_ results: [SearchResult]) {
        for result in results where result.canImport {
            guard !importQueue.contains(where: { $0.importKey == result.importKey }),
                  phase(for: result)?.isActive != true else { continue }
            if case .completed? = phase(for: result) { continue }
            importQueue.append(result)
        }
        guard queueTask == nil, !importQueue.isEmpty else { return }
        queueTask = Task { await runImportQueue() }
    }

    private func runImportQueue() async {
        defer { queueTask = nil }
        while !importQueue.isEmpty && !Task.isCancelled {
            let result = importQueue.removeFirst()
            startImport(result)
            while phase(for: result)?.isActive == true && !Task.isCancelled {
                do {
                    try await Task.sleep(for: Self.defaultPollInterval)
                } catch {
                    return
                }
            }
        }
    }

    func startDirectImport(url: URL) {
        startImport(source: "direct_url", sourceID: url.absoluteString)
    }

    func directImportPhase(url: URL) -> ImportPhase? {
        phases[ImportKey.make(source: "direct_url", sourceID: url.absoluteString)]
    }

    private func startImport(source: String, sourceID: String) {
        let key = ImportKey.make(source: source, sourceID: sourceID)
        guard phases[key]?.isActive != true else { return }
        phases[key] = .requesting
        pollingTasks[key] = Task { [weak self] in
            await self?.runImport(key: key, source: source, sourceID: sourceID)
        }
    }

    /// Отправляет файл на сервер и дальше следит за его обработкой.
    ///
    /// Возвращается, когда файл отправлен: к этому моменту доступ к нему больше не нужен.
    func upload(fileURL: URL) async {
        let key = "upload:\(UUID().uuidString)"
        let fileName = fileURL.lastPathComponent
        uploads.append(UploadItem(id: key, fileName: fileName))
        phases[key] = .requesting
        do {
            let job = try await api.uploadAudio(fileURL: fileURL)
            // Пользователь скрыл строку, пока файл отправлялся, — следить больше не нужно.
            guard isUploadListed(key) else { return }
            pollingTasks[key] = Task { [weak self] in
                await self?.follow(job, key: key)
            }
        } catch {
            guard isUploadListed(key) else { return }
            phases[key] = .failed(
                message: "Не удалось загрузить «\(fileName)»: \(error.localizedDescription)"
            )
        }
    }

    func dismissUpload(_ upload: UploadItem) {
        pollingTasks[upload.id]?.cancel()
        pollingTasks[upload.id] = nil
        phases[upload.id] = nil
        uploads.removeAll { $0.id == upload.id }
    }

    private func isUploadListed(_ key: String) -> Bool {
        uploads.contains { $0.id == key }
    }

    /// Забывает завершённый импорт: например, песню потом удалили с сервера, и её нужно
    /// импортировать заново. Идущий импорт не трогает.
    func forgetImport(of result: SearchResult) {
        let key = result.importKey
        guard phases[key]?.isActive != true else { return }
        phases[key] = nil
    }

    func cancelAll() {
        pollingTasks.values.forEach { $0.cancel() }
        pollingTasks = [:]
    }

    // MARK: - Ход импорта

    private func runImport(key: String, source: String, sourceID: String) async {
        do {
            let job = try await api.startImport(source: source, sourceID: sourceID)
            await follow(job, key: key)
        } catch is CancellationError {
            phases[key] = nil
        } catch {
            phases[key] = .failed(
                message: "Не удалось начать импорт: \(error.localizedDescription)"
            )
        }
    }

    private func follow(_ initialJob: ImportJob, key: String) async {
        defer { pollingTasks[key] = nil }
        var job = initialJob
        var consecutiveFailures = 0
        while !(await apply(job, key: key)) {
            do {
                try await Task.sleep(for: pollInterval)
                job = try await api.importJob(id: job.id)
                consecutiveFailures = 0
            } catch is CancellationError {
                return
            } catch {
                consecutiveFailures += 1
                guard consecutiveFailures < Self.maxConsecutivePollFailures else {
                    phases[key] = .failed(
                        message: "Нет ответа о ходе импорта: \(error.localizedDescription)"
                    )
                    return
                }
            }
        }
    }

    /// Показывает состояние задачи. Возвращает `true`, когда импорт закончен.
    private func apply(_ job: ImportJob, key: String) async -> Bool {
        switch job.status {
        case .queued:
            phases[key] = .queued
            return false
        case .processing:
            phases[key] = .processing(progress: job.progress)
            return false
        case .failed:
            phases[key] = .failed(message: job.error ?? "Сервер не смог импортировать трек.")
            return true
        case .completed:
            guard let trackID = job.trackID else {
                phases[key] = .failed(message: "Сервер завершил импорт, но не указал трек.")
                return true
            }
            // Сначала «готово»: песню уже можно слушать и скачивать. Медиатека
            // обновляется следом и не задерживает пользователя.
            phases[key] = .completed(trackID: trackID)
            if let onTrackImported {
                Task { await onTrackImported(trackID) }
            }
            return true
        }
    }
}
