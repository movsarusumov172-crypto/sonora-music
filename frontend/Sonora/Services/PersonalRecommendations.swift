import Foundation
import Observation

/// Ищет новые песни по исполнителям из прослушанных треков.
@MainActor
@Observable
final class PersonalRecommendations {
    static let maximumArtists = 3
    static let resultsPerArtist = 12
    static let refreshInterval: TimeInterval = 30 * 60
    static let changedArtistsInterval: TimeInterval = 5 * 60

    private(set) var items: [SearchResult] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    @ObservationIgnored private let api: MusicAPI
    @ObservationIgnored private var lastRefresh: Date?
    @ObservationIgnored private var lastArtists: [String] = []

    init(api: MusicAPI) {
        self.api = api
    }

    func refresh(listened: [Track], serverHistory: [Track], force: Bool = false) async {
        guard !isLoading else { return }
        let tracks = listened + serverHistory
        let artists = Self.artists(from: tracks)
        guard !artists.isEmpty else { return }
        if !force, let lastRefresh {
            let interval = artists == lastArtists ? Self.refreshInterval : Self.changedArtistsInterval
            if Date().timeIntervalSince(lastRefresh) < interval { return }
        }
        isLoading = true
        defer { isLoading = false }
        let seenIDs = Set(tracks.compactMap { track -> String? in
            guard track.source == "youtube" || track.isRemoteYouTube else { return nil }
            return track.sourceID
        })
        var seen = seenIDs
        var found: [SearchResult] = []
        var failures = 0
        for artist in artists {
            do {
                let page = try await api.search(
                    query: artist, source: .youtube, searchMode: .all,
                    limit: Self.resultsPerArtist, offset: 0
                )
                for item in page.items where YouTubeListening.isListenable(item) {
                    if seen.insert(item.sourceID).inserted { found.append(item) }
                }
            } catch is CancellationError {
                return
            } catch {
                failures += 1
            }
        }
        if failures == artists.count {
            errorMessage = "Не удалось загрузить персональные рекомендации."
            return
        }
        items = found
        errorMessage = failures > 0 ? "Часть рекомендаций не загрузилась." : nil
        lastArtists = artists
        lastRefresh = Date()
    }

    static func artists(from tracks: [Track]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for track in tracks {
            let titleParts = track.title.components(separatedBy: " - ")
            let rawArtist = (track.isRemoteYouTube || track.source == "youtube")
                && titleParts.count > 1
                ? titleParts[0] : track.artist
            let artist = rawArtist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard artist.count >= 2, artist.count <= 100,
                  seen.insert(artist.lowercased()).inserted else { continue }
            result.append(artist)
            if result.count == maximumArtists { break }
        }
        return result
    }
}
