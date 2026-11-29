import Foundation
import Observation

/// Проверка подключения и сведения о хранилищах для экрана настроек.
@MainActor
@Observable
final class SettingsViewModel {
    enum ConnectionCheck: Equatable {
        case idle
        case checking
        case succeeded(message: String)
        case failed(message: String)
    }

    private(set) var connectionCheck: ConnectionCheck = .idle
    private(set) var serverStorage: StorageInfo?
    private(set) var serverStorageError: String?
    private(set) var artworkCacheBytes = 0
    private(set) var metadataCacheBytes = 0

    @ObservationIgnored private let api: MusicAPI
    @ObservationIgnored private let artworkCache: ArtworkCache
    @ObservationIgnored private let metadataFileURL: URL

    init(api: MusicAPI, artworkCache: ArtworkCache, metadataFileURL: URL) {
        self.api = api
        self.artworkCache = artworkCache
        self.metadataFileURL = metadataFileURL
    }

    /// Проверяет, что сервер отвечает и принимает токен.
    ///
    /// `/health` публичный, поэтому токен проверяется отдельным запросом `/storage`.
    func checkConnection() async {
        connectionCheck = .checking
        do {
            let health = try await api.checkHealth()
            let storage = try await api.storage()
            serverStorage = storage
            serverStorageError = nil
            connectionCheck = .succeeded(
                message: "Сервер отвечает (\(health.status)), токен принят. "
                    + "Треков: \(storage.trackCount)."
            )
        } catch is CancellationError {
            connectionCheck = .idle
        } catch {
            connectionCheck = .failed(message: error.localizedDescription)
        }
    }

    func loadServerStorage() async {
        do {
            serverStorage = try await api.storage()
            serverStorageError = nil
        } catch is CancellationError {
            return
        } catch {
            serverStorageError = "Не удалось узнать размер медиатеки: \(error.localizedDescription)"
        }
    }

    func loadLocalUsage() async {
        artworkCacheBytes = await artworkCache.diskUsageBytes()
        let size = try? metadataFileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
        // Файла нет, пока медиатека ни разу не загружалась.
        metadataCacheBytes = size ?? 0
    }

    func resetConnectionCheck() {
        connectionCheck = .idle
    }
}
