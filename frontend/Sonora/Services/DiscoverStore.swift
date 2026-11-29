import Foundation
import Observation

/// Подборки YouTube для главной и поиска: список категорий и их песни.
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

    init(api: MusicAPI) {
        self.api = api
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
            categories = loadedCategories
            items = results.loaded
            errorMessage = Self.summary(
                failures: results.failures,
                total: loadedCategories.count
            )
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "Не удалось загрузить рекомендации: \(error.localizedDescription)"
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
