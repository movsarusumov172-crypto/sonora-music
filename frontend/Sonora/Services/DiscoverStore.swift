import Foundation
import Observation

/// Подборки YouTube для главной и поиска: список категорий и их песни.
///
/// С сервера подборки обновляются только при запуске приложения и по свайпу вниз.
/// Последние загруженные лежат на устройстве и показываются сразу после перезапуска.
@MainActor
@Observable
final class DiscoverStore {
    /// Сервер держит до 50 песен на подборку — берём все одной страницей.
    static let itemsPerCategory = 50

    private(set) var categories: [DiscoverCategory] = []
    private(set) var items: [String: [SearchResult]] = [:]
    private(set) var isLoading = false
    /// Ошибка загрузки: список категорий или все подборки не загрузились.
    private(set) var errorMessage: String?

    @ObservationIgnored private let api: MusicAPI
    @ObservationIgnored private let snapshotURL: URL?

    init(api: MusicAPI, snapshotURL: URL? = nil) {
        self.api = api
        self.snapshotURL = snapshotURL
    }

    /// Подборки с песнями, самые интересные пользователю первыми.
    func rankedCategories(using profile: ListeningProfile) -> [DiscoverCategory] {
        profile.ranked(categories).filter { !(items[$0.id]?.isEmpty ?? true) }
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let loadedCategories = try await api.discoverCategories().items
            let results = await loadItems(for: loadedCategories)
            // Подборка, которая сейчас не загрузилась, остаётся в прежнем виде.
            let loadedIDs = Set(loadedCategories.map(\.id))
            var mergedItems = items.filter { loadedIDs.contains($0.key) }
            mergedItems.merge(results.loaded) { _, fresh in fresh }
            categories = loadedCategories
            items = mergedItems
            errorMessage = Self.summary(
                failures: results.failures,
                total: loadedCategories.count
            )
            saveSnapshot()
            prepareVisibleSongs()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "Не удалось загрузить рекомендации: \(error.localizedDescription)"
        }
    }

    // MARK: - Снимок на устройстве

    /// Показывает подборки из прошлого запуска, пока идёт запрос к серверу.
    func loadCachedSnapshot() {
        guard let snapshotURL, categories.isEmpty else { return }
        guard FileManager.default.fileExists(atPath: snapshotURL.path) else { return }
        do {
            let data = try Data(contentsOf: snapshotURL)
            let snapshot = try JSONCoding.makeDecoder().decode(DiscoverSnapshot.self, from: data)
            categories = snapshot.categories
            items = snapshot.items
        } catch {
            // Повреждённый снимок не нужен: при загрузке с сервера он перезапишется.
            errorMessage = "Сохранённые рекомендации повреждены и будут загружены заново."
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
            errorMessage = "Не удалось удалить кеш рекомендаций: \(error.localizedDescription)"
        }
    }

    private func saveSnapshot() {
        guard let snapshotURL else { return }
        do {
            let snapshot = DiscoverSnapshot(categories: categories, items: items)
            let data = try JSONCoding.makeEncoder().encode(snapshot)
            try data.write(to: snapshotURL, options: .atomic)
        } catch {
            errorMessage = "Не удалось сохранить рекомендации на устройстве: "
                + error.localizedDescription
        }
    }

    /// Сколько первых песен каждой подборки сервер готовит заранее — это плитки главной.
    static let prefetchPerCategory = 4

    /// Просит сервер заранее подготовить звук плиток главной: нажатие — почти сразу звук.
    private func prepareVisibleSongs() {
        let videoIDs = categories
            .flatMap { (items[$0.id] ?? []).prefix(Self.prefetchPerCategory) }
            .filter(YouTubeListening.isListenable)
            .map(\.sourceID)
        guard !videoIDs.isEmpty else { return }
        let api = self.api
        Task {
            // Только ускорение: если не вышло, песня подготовится при нажатии.
            try? await api.prefetchYouTubeAudio(videoIDs: videoIDs)
        }
    }

    private struct ItemsResult {
        var loaded: [String: [SearchResult]] = [:]
        var failures: [String] = []
    }

    /// Подборки грузятся параллельно; ошибка одной не мешает остальным.
    private func loadItems(for categories: [DiscoverCategory]) async -> ItemsResult {
        let api = self.api
        let limit = Self.itemsPerCategory
        return await withTaskGroup(of: (String, Result<[SearchResult], Error>).self) { group in
            for category in categories {
                group.addTask {
                    do {
                        let page = try await api.discoverItems(
                            categoryID: category.id,
                            limit: limit,
                            offset: 0
                        )
                        return (category.id, .success(page.items))
                    } catch {
                        return (category.id, .failure(error))
                    }
                }
            }
            var result = ItemsResult()
            for await (categoryID, outcome) in group {
                switch outcome {
                case .success(let categoryItems):
                    result.loaded[categoryID] = categoryItems
                case .failure(let error):
                    result.failures.append(error.localizedDescription)
                }
            }
            return result
        }
    }

    private static func summary(failures: [String], total: Int) -> String? {
        guard let firstFailure = failures.first else { return nil }
        if failures.count == total {
            return "Рекомендации недоступны: \(firstFailure)"
        }
        return "Часть рекомендаций не загрузилась: \(firstFailure)"
    }
}

/// Подборки на диске: категории и их песни.
struct DiscoverSnapshot: Codable, Sendable {
    let categories: [DiscoverCategory]
    let items: [String: [SearchResult]]
}
