import Foundation
import Observation

/// Данные главной страницы, которых нет в медиатеке: рекомендации сервера.
///
/// Избранное, недавно добавленное и плейлисты берутся из `LibraryStore`, история — из
/// `ListeningHistoryStore`, «Продолжить» — из плеера.
@MainActor
@Observable
final class HomeViewModel {
    static let recommendationsLimit = 20

    private(set) var recommendations: [Track] = []
    private(set) var recommendationsError: String?

    @ObservationIgnored private let api: MusicAPI

    init(api: MusicAPI) {
        self.api = api
    }

    func loadRecommendations() async {
        do {
            let page = try await api.recommendations(limit: Self.recommendationsLimit, offset: 0)
            recommendations = page.items
            recommendationsError = nil
        } catch is CancellationError {
            return
        } catch {
            let reason = error.localizedDescription
            recommendationsError = "Не удалось загрузить рекомендации: \(reason)"
        }
    }
}
