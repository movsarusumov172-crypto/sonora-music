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
    private static let playlistIDCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
    )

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

    func youtubePlaylist(id playlistID: String) async throws -> YouTubePlaylist {
        try Task.checkCancellation()
        return try await api.youtubePlaylist(id: playlistID)
    }

    func spotifyPlaylist(id: String) async throws -> YouTubePlaylist {
        try await api.spotifyPlaylist(id: id)
    }

    static func spotifyPlaylistID(from value: String) -> String? {
        guard let url = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host?.lowercased() == "open.spotify.com",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2, parts[0] == "playlist" else { return nil }
        let id = String(parts[1])
        guard id.count == 22, id.unicodeScalars.allSatisfy({
            (48...57).contains($0.value) || (65...90).contains($0.value) || (97...122).contains($0.value)
        }) else { return nil }
        return id
    }

    func deezerPlaylist(id: String) async throws -> YouTubePlaylist {
        try await api.deezerPlaylist(id: id)
    }

    func resolveDeezerLink(_ url: String) async throws -> String {
        try await api.resolveDeezerLink(url)
    }

    static func isDeezerShortLink(_ value: String) -> Bool {
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 443 else { return false }
        return ["deezer.page.link", "link.deezer.com"].contains(host)
    }

    func findPlaylistTrack(_ item: SearchResult) async throws -> [SearchResult] {
        let page = try await api.search(
            query: "\(item.artist) \(item.title)", source: .youtube,
            searchMode: .all, limit: 10, offset: 0
        )
        return page.items
    }

    static func deezerPlaylistID(from value: String) -> String? {
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              ["deezer.com", "www.deezer.com"].contains(host),
              components.user == nil, components.password == nil else { return nil }
        let parts = components.path.split(separator: "/")
        guard let index = parts.firstIndex(of: "playlist"), index + 1 < parts.count else {
            return nil
        }
        let id = String(parts[index + 1])
        guard !id.isEmpty, id.count <= 20,
              id.unicodeScalars.allSatisfy({ (48...57).contains($0.value) }) else { return nil }
        return id
    }

    static func youtubePlaylistID(from value: String) -> String? {
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"]
                .contains(host),
              components.user == nil,
              components.password == nil,
              let playlistID = components.queryItems?.first(where: { $0.name == "list" })?.value,
              (10...80).contains(playlistID.count),
              playlistID.unicodeScalars.allSatisfy(Self.isPlaylistIDCharacter)
        else {
            return nil
        }
        return playlistID
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        let text = trimmedQuery
        guard !text.isEmpty else {
            state = .idle
            return
        }
        guard Self.spotifyPlaylistID(from: text) == nil,
              Self.youtubePlaylistID(from: text) == nil,
              Self.deezerPlaylistID(from: text) == nil,
              !Self.isDeezerShortLink(text) else {
            state = .idle
            return
        }
        startSearch(text, debounce: true)
    }

    private static func isPlaylistIDCharacter(_ scalar: Unicode.Scalar) -> Bool {
        playlistIDCharacters.contains(scalar)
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
            prepareYouTubeAudio(for: catalog)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(message: "Поиск не удался: \(error.localizedDescription)")
        }
    }

    /// Сколько первых песен YouTube в выдаче сервер готовит заранее: их нажимают чаще всего.
    static let prefetchResultsCount = 5

    private func prepareYouTubeAudio(for results: [SearchResult]) {
        let videoIDs = results.filter(YouTubeListening.isListenable)
            .prefix(Self.prefetchResultsCount)
            .map(\.sourceID)
        guard !videoIDs.isEmpty else { return }
        let api = self.api
        Task {
            // Только ускорение: если не вышло, песня подготовится при нажатии.
            try? await api.prefetchYouTubeAudio(videoIDs: Array(videoIDs))
        }
    }

    private func recordInHistory(_ text: String) {
        history = SearchHistoryStore.recording(text, in: history)
        historyStore.save(history)
    }
}
