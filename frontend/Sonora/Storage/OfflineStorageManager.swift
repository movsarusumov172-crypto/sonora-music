import Foundation
import Observation
import OSLog
import SwiftData

/// Треки, которые пользователь явно сохранил на устройство.
///
/// По умолчанию музыка только стримится. Сюда попадает лишь то, что пользователь выбрал сам;
/// очистка кеша эти файлы не трогает.
@MainActor
@Observable
final class OfflineStorageManager {
    enum DownloadState: Equatable {
        case downloading(progress: Double)
        case failed(message: String)
    }

    private(set) var savedTracks: [Track] = []
    private(set) var downloads: [UUID: DownloadState] = [:]
    private(set) var totalBytes = 0
    var errorMessage: String?

    @ObservationIgnored private var isCleaningUnused = false
    @ObservationIgnored private var fileNames: [UUID: String] = [:]
    @ObservationIgnored private var downloadTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let api: MusicAPI
    @ObservationIgnored private let directory: URL

    private var stagingDirectory: URL {
        directory.appendingPathComponent(".staging", isDirectory: true)
    }

    init(modelContext: ModelContext, api: MusicAPI, directory: URL) {
        self.context = modelContext
        self.api = api
        self.directory = directory
        reload()
    }

    func isSaved(_ trackID: UUID) -> Bool {
        fileNames[trackID] != nil
    }

    /// Локальный файл трека, если он сохранён и на месте.
    func localFileURL(for trackID: UUID) -> URL? {
        guard let fileName = fileNames[trackID] else { return nil }
        let url = directory.appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - Загрузка

    func download(_ track: Track) {
        guard !isSaved(track.id), downloadTasks[track.id] == nil else { return }
        downloads[track.id] = .downloading(progress: 0)
        downloadTasks[track.id] = Task { [weak self] in
            await self?.performDownload(track)
        }
    }

    func cancelDownload(_ trackID: UUID) {
        downloadTasks[trackID]?.cancel()
        downloadTasks[trackID] = nil
        downloads[trackID] = nil
    }

    func dismissFailedDownload(_ trackID: UUID) {
        downloads[trackID] = nil
    }

    private func performDownload(_ track: Track) async {
        defer { downloadTasks[track.id] = nil }
        let trackID = track.id
        do {
            let link = try await api.streamLink(trackID: trackID)
            let file = try await FileDownloader.download(
                from: link.streamURL,
                stagingDirectory: stagingDirectory
            ) { fraction in
                Task { @MainActor [weak self] in
                    self?.updateProgress(fraction, for: trackID)
                }
            }
            try saveDownloadedFile(file, for: track)
            downloads[trackID] = nil
        } catch is CancellationError {
            downloads[trackID] = nil
        } catch {
            downloads[trackID] = .failed(
                message: "Не удалось сохранить «\(track.title)» на устройство: "
                    + error.localizedDescription
            )
        }
    }

    private func updateProgress(_ fraction: Double, for trackID: UUID) {
        guard case .downloading? = downloads[trackID] else { return }
        downloads[trackID] = .downloading(progress: fraction)
    }

    private func saveDownloadedFile(
        _ file: FileDownloader.DownloadedFile,
        for track: Track
    ) throws {
        let fileManager = FileManager.default
        guard let fileExtension = AudioMimeType.fileExtension(forMimeType: file.mimeType) else {
            try? fileManager.removeItem(at: file.fileURL)
            throw OfflineStorageError.unsupportedFormat(file.mimeType ?? "без типа")
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileName = "\(track.id.apiString).\(fileExtension)"
        var destination = directory.appendingPathComponent(fileName)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: file.fileURL, to: destination)

        // Музыка есть на сервере: копия в резервной копии iCloud не нужна.
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try destination.setResourceValues(resourceValues)

        let size = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let record = OfflineTrackRecord(
            trackID: track.id,
            fileName: fileName,
            fileSizeBytes: size,
            savedAt: Date(),
            trackJSON: try JSONCoding.makeEncoder().encode(track)
        )
        context.insert(record)
        try context.save()
        recordPlayback(track.id)
        reload()
    }

    /// Сохраняем время на устройстве даже при прослушивании без сети.
    func recordPlayback(_ trackID: UUID) {
        UserDefaults.standard.set(Date(), forKey: retentionKey(trackID))
    }

    private func retentionKey(_ trackID: UUID) -> String {
        "offline-last-used-\(trackID.uuidString)"
    }

    /// При отсутствии сети или серверного файла офлайн-копия остаётся на телефоне.
    func cleanUnused(isCurrent: @MainActor (UUID) -> Bool) async {
        guard !isCleaningUnused else { return }
        isCleaningUnused = true
        defer { isCleaningUnused = false }
        for track in savedTracks {
            let key = retentionKey(track.id)
            guard let lastUsed = UserDefaults.standard.object(forKey: key) as? Date else {
                UserDefaults.standard.set(Date(), forKey: key)
                continue
            }
            guard OfflineRetentionPolicy.canRemove(
                lastUsed: lastUsed, now: Date(), isCurrent: isCurrent(track.id)
            ) else { continue }
            do {
                let link = try await api.streamLink(trackID: track.id)
                var request = URLRequest(url: link.streamURL)
                request.httpMethod = "HEAD"
                request.timeoutInterval = 10
                let (_, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      http.mimeType?.hasPrefix("audio/") == true,
                      let size = http.value(forHTTPHeaderField: "Content-Length"),
                      let bytes = Int64(size), bytes > 0 else { continue }
                let currentLastUsed = UserDefaults.standard.object(forKey: key) as? Date
                guard currentLastUsed == lastUsed, isSaved(track.id),
                      !isCurrent(track.id) else { continue }
                remove(track.id)
            } catch {
                Logger(subsystem: "dev.sonora", category: "offline").warning(
                    "Не удалось проверить серверную копию; файл сохранён на устройстве."
                )
                continue
            }
        }
    }

    // MARK: - Удаление

    func remove(_ trackID: UUID) {
        do {
            let id = trackID
            let descriptor = FetchDescriptor<OfflineTrackRecord>(
                predicate: #Predicate { $0.trackID == id }
            )
            for record in try context.fetch(descriptor) {
                try deleteFile(named: record.fileName)
                context.delete(record)
            }
            try context.save()
        } catch {
            errorMessage = "Не удалось удалить трек с устройства: \(error.localizedDescription)"
        }
        reload()
    }

    func removeAll() {
        downloadTasks.values.forEach { $0.cancel() }
        downloadTasks = [:]
        downloads = [:]
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
            try context.delete(model: OfflineTrackRecord.self)
            try context.save()
        } catch {
            errorMessage = "Не удалось удалить офлайн-файлы: \(error.localizedDescription)"
        }
        reload()
    }

    private func deleteFile(named fileName: String) throws {
        let url = directory.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Чтение

    func reload() {
        let descriptor = FetchDescriptor<OfflineTrackRecord>(
            sortBy: [SortDescriptor(\.savedAt, order: .reverse)]
        )
        do {
            let records = try context.fetch(descriptor)
            var tracks: [Track] = []
            var names: [UUID: String] = [:]
            for record in records {
                tracks.append(try record.decodedTrack())
                names[record.trackID] = record.fileName
            }
            savedTracks = tracks
            fileNames = names
            totalBytes = records.reduce(0) { $0 + $1.fileSizeBytes }
        } catch {
            let reason = error.localizedDescription
            errorMessage = "Не удалось прочитать список офлайн-треков: \(reason)"
        }
    }
}

enum OfflineStorageError: LocalizedError {
    case unsupportedFormat(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let mimeType):
            "Сервер прислал файл неизвестного формата (\(mimeType))."
        }
    }
}
