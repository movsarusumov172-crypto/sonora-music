import Foundation
import OSLog
import UIKit

/// Временные копии прослушанных песен; следующая сессия начинает с пустого каталога.
@MainActor
final class SessionAudioCache {
    private static let maxFileBytes = 50 * 1024 * 1024
    private static let maxTotalBytes = 200 * 1024 * 1024
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("sonora-session-audio", isDirectory: true)
    private let logger = Logger(subsystem: "dev.sonora", category: "session-audio")
    private var tasks: [String: Task<Void, Never>] = [:]
    /// Песня целиком на телефоне: по ней можно построить карту подсветки.
    var onFileReady: ((String, URL) -> Void)?

    init() {
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        } catch {
            logger.error("Не удалось очистить временную музыку: \(error.localizedDescription)")
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification, object: nil, queue: .main
        ) { [directory] _ in
            do {
                if FileManager.default.fileExists(atPath: directory.path) {
                    try FileManager.default.removeItem(at: directory)
                }
            } catch {
                Logger(subsystem: "dev.sonora", category: "session-audio")
                    .error("Не удалось очистить временную музыку: \(error.localizedDescription)")
            }
        }
    }

    func file(for videoID: String) -> URL? {
        guard YouTubeVideoID.isValid(videoID) else { return nil }
        let url = directory.appendingPathComponent(videoID + ".m4a")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func cache(videoID: String, from url: URL) {
        guard YouTubeVideoID.isValid(videoID), file(for: videoID) == nil,
              tasks[videoID] == nil else { return }
        // Нужна только песня, которая играет сейчас: докачка прежней уже не пригодится,
        // а при быстром листании загрузки иначе копились бы десятками.
        for (otherID, task) in tasks where otherID != videoID {
            task.cancel()
            tasks[otherID] = nil
        }
        tasks[videoID] = Task { [weak self] in
            guard let self else { return }
            defer { self.tasks[videoID] = nil }
            do {
                let file = try await FileDownloader.download(
                    from: url, stagingDirectory: self.directory, onProgress: { _ in }
                )
                let values = try file.fileURL.resourceValues(forKeys: [.fileSizeKey])
                guard let size = values.fileSize, size > 0, size <= Self.maxFileBytes else {
                    try FileManager.default.removeItem(at: file.fileURL)
                    return
                }
                try self.makeRoom(for: size)
                let cachedURL = self.directory.appendingPathComponent(videoID + ".m4a")
                try FileManager.default.moveItem(at: file.fileURL, to: cachedURL)
                self.onFileReady?(videoID, cachedURL)
            } catch {
                self.logger.info("Временный кеш недоступен: \(error.localizedDescription)")
            }
        }
    }

    private func makeRoom(for size: Int) throws {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys)
        ).filter { $0.pathExtension == "m4a" }
        let sorted = files.sorted {
            let first = try? $0.resourceValues(forKeys: keys).contentModificationDate
            let second = try? $1.resourceValues(forKeys: keys).contentModificationDate
            return (first ?? .distantPast) < (second ?? .distantPast)
        }
        var used = sorted.reduce(0) { total, url in
            total + ((try? url.resourceValues(forKeys: keys).fileSize) ?? 0)
        }
        for file in sorted where used + size > Self.maxTotalBytes {
            let fileSize = (try? file.resourceValues(forKeys: keys).fileSize) ?? 0
            try FileManager.default.removeItem(at: file)
            used -= fileSize
        }
    }
}
