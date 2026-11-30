import Foundation
import Observation

/// Быстрый поиск песни на YouTube с главной: по нажатию лупы в правом верхнем углу.
///
/// Ищет только во внешнем каталоге YouTube: медиатека VPS тут ни при чём.
@MainActor
@Observable
final class YouTubeQuickSearchModel {
    enum State: Equatable {
        case idle
        case loading
        case loaded([SearchResult])
        case failed(message: String)
    }

    static let debounceInterval: Duration = .milliseconds(350)
    static let resultsLimit = 25

    var query = "" {
        didSet {
            guard query != oldValue else { return }
            scheduleSearch()
        }
    }

    private(set) var state: State = .idle

    @ObservationIgnored private let api: MusicAPI
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    init(api: MusicAPI) {
        self.api = api
    }

    var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var results: [SearchResult] {
        if case .loaded(let items) = state {
            return items
        }
        return []
    }

    /// Запрос по кнопке «Найти» — без задержки.
    func submit() {
        searchTask?.cancel()
        startSearch(trimmedQuery, debounce: false)
    }

    /// Чистый лист для следующего открытия поиска.
    func reset() {
        searchTask?.cancel()
        query = ""
        state = .idle
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        let text = trimmedQuery
        guard !text.isEmpty else {
            state = .idle
            return
        }
        guard SearchViewModel.spotifyPlaylistID(from: text) == nil,
              SearchViewModel.youtubePlaylistID(from: text) == nil,
              SearchViewModel.deezerPlaylistID(from: text) == nil,
              !SearchViewModel.isDeezerShortLink(text) else {
            state = .idle
            return
        }
        startSearch(text, debounce: true)
    }

    private func startSearch(_ text: String, debounce: Bool) {
        guard !text.isEmpty else { return }
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            if debounce {
                do {
                    try await Task.sleep(for: Self.debounceInterval)
                } catch {
                    return
                }
            }
            await self?.performSearch(text)
        }
    }

    private func performSearch(_ text: String) async {
        state = .loading
        do {
            let page = try await api.search(
                query: text,
                source: .youtube,
                // Режим не задан: намерение сервер определит по словам запроса.
                searchMode: .all,
                limit: Self.resultsLimit,
                offset: 0
            )
            guard !Task.isCancelled else { return }
            state = .loaded(page.items)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(message: error.localizedDescription)
        }
    }
}
