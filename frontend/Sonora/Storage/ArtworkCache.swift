import CryptoKit
import Foundation
import ImageIO
import OSLog
import UIKit

/// Чья это обложка. Ссылки на обложки подписаны и истекают, поэтому кеш привязан
/// к идентификатору, а не к адресу.
enum ArtworkKey: Hashable, Sendable {
    case track(UUID)
    case playlist(UUID)
    /// Результат внешнего поиска: стабильного идентификатора на сервере ещё нет.
    case searchResult(String)

    var fileName: String {
        switch self {
        case .track(let id):
            "track-\(id.apiString)"
        case .playlist(let id):
            "playlist-\(id.apiString)"
        case .searchResult(let id):
            "search-" + SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }
}

/// Кеш обложек: память + диск с лимитом размера.
///
/// Изображения уменьшаются до нужного размера при декодировании, чтобы большие обложки
/// не занимали память целиком.
actor ArtworkCache {
    static let diskLimitBytes = 150 * 1024 * 1024
    static let memoryCostLimitBytes = 60 * 1024 * 1024
    /// Сервер отвечает 403 на истёкшую подписанную ссылку.
    static let expiredLinkStatus = 403

    private let directory: URL
    private let offlineDirectory: URL?
    private let session: URLSession
    /// Память читается синхронно из интерфейса (cachedImage), без ожидания актора.
    nonisolated let memory = MemoryImageCache(costLimit: ArtworkCache.memoryCostLimitBytes)
    private var inFlight: [String: Task<Data?, Never>] = [:]
    private var urlRefresher: (@Sendable (ArtworkKey) async -> URL?)?
    private let logger = Logger(subsystem: "Sonora", category: "ArtworkCache")

    init(directory: URL, offlineDirectory: URL? = nil, session: URLSession = .shared) {
        self.directory = directory
        self.offlineDirectory = offlineDirectory
        self.session = session
    }

    /// Отдельная копия не удаляется при очистке временного кеша.
    func saveOfflineArtwork(trackID: UUID, url: URL?) async throws {
        guard let offlineDirectory else { return }
        let key = ArtworkKey.track(trackID)
        guard let data = await imageData(for: key, url: url),
              CGImageSourceCreateWithData(data as CFData, nil) != nil
        else { throw ArtworkFetchError.badStatus(0) }
        try FileManager.default.createDirectory(
            at: offlineDirectory, withIntermediateDirectories: true
        )
        try data.write(to: offlineDirectory.appendingPathComponent(key.fileName), options: .atomic)
    }

    /// Обложка, уже лежащая в памяти. Нужна, чтобы при повторном показе экрана
    /// не мигала заглушка, пока асинхронная загрузка достаёт ту же картинку.
    nonisolated func cachedImage(for key: ArtworkKey, maxPixelSize: CGFloat) -> UIImage? {
        memory.image(forKey: Self.memoryKey(for: key, maxPixelSize: maxPixelSize))
    }

    private static func memoryKey(for key: ArtworkKey, maxPixelSize: CGFloat) -> String {
        "\(key.fileName)@\(Int(maxPixelSize))"
    }

    /// Задаёт способ получить свежую ссылку, когда старая истекла (обычно `GET /tracks/{id}`).
    func setURLRefresher(_ refresher: @escaping @Sendable (ArtworkKey) async -> URL?) {
        urlRefresher = refresher
    }

    /// Возвращает обложку из памяти, с диска или из сети.
    ///
    /// - Parameter url: адрес из ответа сервера; если его нет, используется только кеш.
    func image(for key: ArtworkKey, url: URL?, maxPixelSize: CGFloat) async -> UIImage? {
        let memoryKey = Self.memoryKey(for: key, maxPixelSize: maxPixelSize)
        if let cached = memory.image(forKey: memoryKey) {
            return cached
        }
        guard let data = await imageData(for: key, url: url) else { return nil }
        guard let image = Self.downsampledImage(from: data, maxPixelSize: maxPixelSize) else {
            let name = key.fileName
            logger.error("Не удалось декодировать обложку \(name)")
            return nil
        }
        memory.store(image, forKey: memoryKey, cost: Self.memoryCost(of: image))
        return image
    }

    func diskUsageBytes() -> Int {
        cachedFiles().reduce(0) { $0 + $1.sizeBytes }
    }

    func removeAll() throws {
        memory.removeAll()
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path) else { return }
        try fileManager.removeItem(at: directory)
    }

    // MARK: - Данные

    private func imageData(for key: ArtworkKey, url: URL?) async -> Data? {
        if let offlineDirectory,
           let data = readFromDisk(offlineDirectory.appendingPathComponent(key.fileName)) {
            return data
        }
        let fileURL = directory.appendingPathComponent(key.fileName)
        if let data = readFromDisk(fileURL) {
            return data
        }
        guard let url else { return nil }
        if let existing = inFlight[key.fileName] {
            return await existing.value
        }
        let task = Task { await self.download(key: key, url: url, to: fileURL) }
        inFlight[key.fileName] = task
        let data = await task.value
        inFlight[key.fileName] = nil
        return data
    }

    private func download(key: ArtworkKey, url: URL, to fileURL: URL) async -> Data? {
        do {
            let data = try await fetch(url)
            store(data, at: fileURL)
            return data
        } catch ArtworkFetchError.linkExpired {
            return await downloadWithFreshLink(key: key, to: fileURL)
        } catch is CancellationError {
            return nil
        } catch {
            let reason = error.localizedDescription
            let name = key.fileName
            logger.error("Не удалось загрузить обложку \(name): \(reason, privacy: .public)")
            return nil
        }
    }

    /// Одна попытка со свежей ссылкой — без бесконечных повторов.
    private func downloadWithFreshLink(key: ArtworkKey, to fileURL: URL) async -> Data? {
        guard let refresher = urlRefresher, let freshURL = await refresher(key) else {
            return nil
        }
        do {
            let data = try await fetch(freshURL)
            store(data, at: fileURL)
            return data
        } catch {
            let reason = error.localizedDescription
            let name = key.fileName
            logger.error(
                "Обложка \(name) недоступна и по новой ссылке: \(reason, privacy: .public)"
            )
            return nil
        }
    }

    private func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == Self.expiredLinkStatus {
            throw ArtworkFetchError.linkExpired
        }
        guard (200..<300).contains(status), !data.isEmpty else {
            throw ArtworkFetchError.badStatus(status)
        }
        return data
    }

    // MARK: - Диск

    private func readFromDisk(_ fileURL: URL) -> Data? {
        guard let data = try? Data(contentsOf: fileURL) else {
            // Файла нет — обычный промах кеша.
            return nil
        }
        // Дата изменения служит отметкой последнего обращения для вытеснения.
        try? FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: fileURL.path
        )
        return data
    }

    private func store(_ data: Data, at fileURL: URL) {
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
            trimIfNeeded()
        } catch {
            let reason = error.localizedDescription
            logger.error("Не удалось сохранить обложку на диск: \(reason, privacy: .public)")
        }
    }

    private func trimIfNeeded() {
        let evicted = DiskCachePolicy.filesToEvict(cachedFiles(), limitBytes: Self.diskLimitBytes)
        for file in evicted {
            do {
                try FileManager.default.removeItem(at: file.url)
            } catch {
                let reason = error.localizedDescription
                logger.error("Не удалось удалить старую обложку: \(reason, privacy: .public)")
            }
        }
    }

    private func cachedFiles() -> [CachedFile] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys
        )) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return CachedFile(
                url: url,
                sizeBytes: values.fileSize ?? 0,
                lastAccess: values.contentModificationDate ?? .distantPast
            )
        }
    }

    // MARK: - Декодирование

    private static func downsampledImage(from data: Data, maxPixelSize: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return nil
        }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixelSize, 1),
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else {
            return nil
        }
        return UIImage(cgImage: image)
    }

    private static func memoryCost(of image: UIImage) -> Int {
        guard let cgImage = image.cgImage else { return 1 }
        return cgImage.bytesPerRow * cgImage.height
    }
}

private enum ArtworkFetchError: Error {
    case linkExpired
    case badStatus(Int)
}

/// Изображения в памяти. `NSCache` потокобезопасен, поэтому кеш можно читать
/// из любого потока без актора.
final class MemoryImageCache: @unchecked Sendable {
    private let storage = NSCache<NSString, UIImage>()

    init(costLimit: Int) {
        storage.totalCostLimit = costLimit
    }

    func image(forKey key: String) -> UIImage? {
        storage.object(forKey: key as NSString)
    }

    func store(_ image: UIImage, forKey key: String, cost: Int) {
        storage.setObject(image, forKey: key as NSString, cost: cost)
    }

    func removeAll() {
        storage.removeAllObjects()
    }
}
