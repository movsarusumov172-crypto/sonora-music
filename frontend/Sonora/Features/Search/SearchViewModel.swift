import Foundation
import Observation

/// Поиск по медиатеке VPS и внешнему каталогу через сервер.
///
/// Запрос уходит через 350 мс после последнего изменения текста; устаревший запрос
/// отменяется вместе с его сетевой задачей.
@MainActor
@Observable
final class SearchViewModel {
    enum State: Equatable {
        case idle
        case loading
        case loaded(library: [SearchResult], catalog: [SearchResult])
        case failed(message: String)
    }

    static let debounceInterval: Duration = .milliseconds(350)
    static let resultsLimit = 50

    var query = "" {
        didSet {
            guard query != oldValue else { return }
            scheduleSearch()
        }
    }

    var source: SearchSource = .library {
        didSet {
            guard source != oldValue else { return }
            scheduleSearch()
        }
    }

    /// Режим поиска: сервер добавляет к запросу термины выбранного намерения.
    var searchMode: SearchMode = .all {
        didSet {
            guard searchMode != oldValue else { return }
            scheduleSearch()
        }
    }

    private(set) var state: State = .idle
    private(set) var history: [String]

    @ObservationIgnored private let api: MusicAPI
    @ObservationIgnored private let historyStore: SearchHistoryStore
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    init(api: MusicAPI, historyStore: SearchHistoryStore) {
        self.api = api
        self.historyStore = historyStore
        history = historyStore.load()
    }

    var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Пользователь нажал «Найти» — запрос сохраняется в истории.
    func submit() {
        recordInHistory(trimmedQuery)
        searchTask?.cancel()
        startSearch(trimmedQuery, debounce: false)
    }

    func applyHistoryItem(_ item: String) {
        query = item
        recordInHistory(item)
    }

    func removeHistoryItems(at offsets: IndexSet) {
        history = history.enumerated()
            .filter { !offsets.contains($0.offset) }
            .map(\.element)
        historyStore.save(history)
    }

    func clearHistory() {
        history = []
        historyStore.save(history)
    }

    /// Повторить после ошибки.
    func retry() {
        startSearch(trimmedQuery, debounce: false)
    }

    /// Трек для воспроизведения: из медиатеки или свежий с сервера (например, только что
    /// импортированный, если медиатека ещё не обновилась).
    func playableTrack(id trackID: UUID, library: LibraryStore) async throws -> Track {
        if let track = library.track(id: trackID) {
            return track
        }
        return try await api.track(id: trackID)
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        let text = trimmedQuery
        guard !text.isEmpty else {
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
                source: source,
                searchMode: searchMode,
                limit: Self.resultsLimit,
                offset: 0
            )
            guard !Task.isCancelled else { return }
            let library = page.items.filter(\.availableLocally)
            let catalog = page.items.filter { !$0.availableLocally }
            state = .loaded(library: library, catalog: catalog)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(message: "Поиск не удался: \(error.localizedDescription)")
        }
    }

    private func recordInHistory(_ text: String) {
        history = SearchHistoryStore.recording(text, in: history)
        historyStore.save(history)
    }
}
