import Foundation
import Observation
import OSLog

/// Песни с главной, скачанные на телефон заранее: нажал — играет сразу, даже без сети.
///
/// Качается только то, что видно на главной (первые плитки полок YouTube Music), не поиск.
/// Песня, которую не слушали 7 дней, удаляется. Отдельно от «Офлайн-песен»: те человек
/// сохранил сам, а здесь — временный запас.
@MainActor
@Observable
final class HomeAudioCache {
    static let maxTotalBytes = 500 * 1024 * 1024
    /// Обычная песня — 3–5 МБ; больше — это часовой микс, а не песня.
    static let maxFileBytes = 50 * 1024 * 1024
    static let maxConcurrentDownloads = 2
    static let fileExtension = "m4a"

    private(set) var totalBytes = 0
    private(set) var fileCount = 0
    /// Песня скачалась: по ней заранее строится карта подсветки с «комбо».
    @ObservationIgnored var onFileReady: ((String, URL) -> Void)?

    /// Ссылки на звук: дома — с ПК, иначе с VPS.
    @ObservationIgnored private let audioLinks: YouTubeAudioRouter
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var pending: [String] = []
    @ObservationIgnored private var activeDownloads = 0
    @ObservationIgnored private let logger = Logger(subsystem: "Sonora", category: "HomeAudio")

    init(audioLinks: YouTubeAudioRouter, directory: URL) {
        self.audioLinks = audioLinks
        self.directory = directory
        let configuration = URLSessionConfiguration.default
        // В режиме экономии трафика заранее ничего не качаем.
        configuration.allowsConstrainedNetworkAccess = false
        session = URLSession(configuration: configuration)
        refreshUsage()
    }

    private var stagingDirectory: URL {
        directory.appendingPathComponent(".staging", isDirectory: true)
    }

    /// Скачанная песня, если она есть.
    func file(for videoID: String) -> URL? {
        guard YouTubeVideoID.isValid(videoID) else { return nil }
        let url = fileURL(for: videoID)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Песню послушали: отсчёт 7 дней начинается заново. Время хранится в дате файла.
    func markUsed(_ videoID: String) {
        guard let url = file(for: videoID) else { return }
        do {
            try FileManager.default.setAttributes(
                [.modificationDate: Date()], ofItemAtPath: url.path
            )
        } catch {
            logger.info("Не удалось отметить прослушивание: \(error.localizedDescription)")
        }
    }

    /// Ставит в очередь песни, которых ещё нет на телефоне.
    func keep(_ songs: [SearchResult]) {
        for song in songs where YouTubeListening.isListenable(song) {
            let videoID = song.sourceID
            guard file(for: videoID) == nil, !pending.contains(videoID) else { continue }
            pending.append(videoID)
        }
        startDownloads()
    }

    /// Удаляет песни, которые не слушали 7 дней; играющую сейчас не трогает.
    func removeExpired(isCurrent: (String) -> Bool) {
        let now = Date()
        for (url, lastUsed) in storedFiles() {
            let videoID = url.deletingPathExtension().lastPathComponent
            guard OfflineRetentionPolicy.canRemove(
                lastUsed: lastUsed, now: now, isCurrent: isCurrent(videoID)
            ) else { continue }
            remove(url)
        }
        refreshUsage()
    }

    func removeAll() {
        pending = []
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        } catch {
            logger.error("Не удалось удалить песни с главной: \(error.localizedDescription)")
        }
        refreshUsage()
    }

    // MARK: - Загрузка

    private func startDownloads() {
        while activeDownloads < Self.maxConcurrentDownloads, !pending.isEmpty {
            let videoID = pending.removeFirst()
            activeDownloads += 1
            Task {
                await download(videoID)
                activeDownloads -= 1
                startDownloads()
            }
        }
    }

    private func download(_ videoID: String) async {
        guard file(for: videoID) == nil else { return }
        guard totalBytes < Self.maxTotalBytes else {
            // Место кончилось: остальное подождёт, пока старые песни не удалятся.
            pending = []
            return
        }
        do {
            let link = try await audioLinks.audioLink(videoID: videoID)
            try FileManager.default.createDirectory(
                at: stagingDirectory, withIntermediateDirectories: true
            )
            let downloaded = try await FileDownloader.download(
                from: link.streamURL,
                stagingDirectory: stagingDirectory,
                session: session,
                onProgress: { _ in }
            )
            try store(downloaded.fileURL, as: videoID)
        } catch is CancellationError {
            return
        } catch {
            // Заранее — это только ускорение: при нажатии песня всё равно сыграет потоком.
            logger.info("Песня \(videoID) не скачалась заранее: \(error.localizedDescription)")
            // Если звук отдавал домашний ПК, следующие песни пойдут через VPS.
            audioLinks.streamFailed(videoID: videoID)
        }
    }

    private func store(_ downloadedURL: URL, as videoID: String) throws {
        let fileManager = FileManager.default
        let size = try downloadedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= Self.maxFileBytes, totalBytes + size <= Self.maxTotalBytes else {
            try fileManager.removeItem(at: downloadedURL)
            return
        }
        var destination = fileURL(for: videoID)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: downloadedURL, to: destination)
        // Песни есть в YouTube: в резервную копию iCloud их класть незачем.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try destination.setResourceValues(values)
        refreshUsage()
        onFileReady?(videoID, destination)
    }

    // MARK: - Файлы

    private func fileURL(for videoID: String) -> URL {
        directory.appendingPathComponent(videoID).appendingPathExtension(Self.fileExtension)
    }

    private func remove(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            logger.error("Не удалось удалить песню с главной: \(error.localizedDescription)")
        }
    }

    /// Скачанные песни и когда их последний раз слушали (или скачали).
    private func storedFiles() -> [(url: URL, lastUsed: Date)] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let urls: [URL]
        do {
            guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
            urls = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: keys
            )
        } catch {
            logger.error("Не удалось прочитать песни с главной: \(error.localizedDescription)")
            return []
        }
        return urls
            .filter { $0.pathExtension == Self.fileExtension }
            .map { url in
                let date = try? url.resourceValues(forKeys: Set(keys)).contentModificationDate
                // Без даты файл считаем свежим: удалим его в следующий раз, а не сейчас.
                return (url, date ?? Date())
            }
    }

    private func refreshUsage() {
        let files = storedFiles()
        fileCount = files.count
        totalBytes = files.reduce(0) { total, entry in
            let size = try? entry.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            return total + (size ?? 0)
        }
    }
}
