import Foundation
import Observation

/// История прослушивания с сервера. Общая для главной страницы и экрана «История».
@MainActor
@Observable
final class ListeningHistoryStore {
    static let pageSize = 100
    static let shelfLimit = 20

    private(set) var entries: [HistoryEntry] = []
    private(set) var recentTracks: [Track] = []
    private(set) var frequentTracks: [Track] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    /// Новая запись появилась на сервере — при следующем показе список обновится.
    private(set) var isStale = true

    @ObservationIgnored private let api: MusicAPI

    init(api: MusicAPI) {
        self.api = api
    }

    func markStale() {
        isStale = true
    }

    func refreshIfStale() async {
        guard isStale else { return }
        await refresh()
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await api.history(limit: Self.pageSize, offset: 0)
            apply(page.items)
            errorMessage = nil
            isStale = false
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "Не удалось загрузить историю: \(error.localizedDescription)"
        }
    }

    private func apply(_ newEntries: [HistoryEntry]) {
        entries = newEntries
        recentTracks = Self.uniqueTracks(in: newEntries, limit: Self.shelfLimit)
        frequentTracks = Self.mostPlayedTracks(in: newEntries, limit: Self.shelfLimit)
    }

    /// Треки в порядке последнего прослушивания, без повторов.
    nonisolated static func uniqueTracks(in entries: [HistoryEntry], limit: Int) -> [Track] {
        var seen = Set<UUID>()
        var tracks: [Track] = []
        for entry in entries where seen.insert(entry.track.id).inserted {
            tracks.append(entry.track)
            if tracks.count == limit { break }
        }
        return tracks
    }

    /// Треки, которые слушали больше одного раза, — самые частые первыми.
    nonisolated static func mostPlayedTracks(in entries: [HistoryEntry], limit: Int) -> [Track] {
        var counts: [UUID: Int] = [:]
        var tracksByID: [UUID: Track] = [:]
        for entry in entries {
            counts[entry.track.id, default: 0] += 1
            // Записи идут от новых к старым: первая — самые свежие метаданные трека.
            if tracksByID[entry.track.id] == nil {
                tracksByID[entry.track.id] = entry.track
            }
        }
        let ordered = counts.filter { $0.value > 1 }.sorted { lhs, rhs in
            if lhs.value != rhs.value {
                return lhs.value > rhs.value
            }
            return lhs.key.uuidString < rhs.key.uuidString
        }
        return ordered.prefix(limit).compactMap { tracksByID[$0.key] }
    }
}
