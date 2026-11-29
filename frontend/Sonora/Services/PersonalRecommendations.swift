import Foundation
import Observation

/// Ищет новые песни по исполнителям из прослушанных треков.
@MainActor
@Observable
final class PersonalRecommendations {
    static let maximumArtists = 3
    static let resultsPerArtist = 12
    static let refreshInterval: TimeInterval = 2 * 60 * 60
    static let changedArtistsInterval: TimeInterval = 30 * 60

    private(set) var items: [SearchResult] = []
    private(set) var discoveryItems: [SearchResult] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var discoveryError: String?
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
        discoveryItems = await findNewArtists(in: tracks, excluding: seen)
        errorMessage = failures > 0 ? "Часть рекомендаций не загрузилась." : nil
        lastArtists = artists
        lastRefresh = Date()
    }

    private func findNewArtists(in tracks: [Track], excluding existingIDs: Set<String>) async
        -> [SearchResult] {
        discoveryError = nil
        var suggestions: [String] = []
        for track in tracks.prefix(3) {
            guard let seed = Self.seed(from: track) else { continue }
            do {
                suggestions = try await api.similarArtists(artist: seed.artist, title: seed.title)
                if !suggestions.isEmpty { break }
            } catch is CancellationError {
                return []
            } catch {
                discoveryError = "Не удалось найти похожих исполнителей: \(error.localizedDescription)"
                return []
            }
        }
        let knownArtists = Set(Self.artists(from: tracks).map { $0.lowercased() })
        let newArtists = suggestions.filter { !knownArtists.contains($0.lowercased()) }.prefix(2)
        var seen = existingIDs
        var results: [SearchResult] = []
        for artist in newArtists {
            do {
                let page = try await api.search(
                    query: artist, source: .youtube, searchMode: .all,
                    limit: Self.resultsPerArtist, offset: 0
                )
                var addedForArtist = 0
                for item in page.items where YouTubeListening.isListenable(item) {
                    let matches = item.title.localizedCaseInsensitiveContains(artist)
                        || item.artist.localizedCaseInsensitiveContains(artist)
                    guard matches, seen.insert(item.sourceID).inserted else { continue }
                    results.append(item)
                    addedForArtist += 1
                    if addedForArtist == 6 { break }
                }
            } catch is CancellationError {
                return []
            } catch {
                discoveryError = "Не удалось получить часть новых исполнителей."
            }
        }
        return results
    }

    static func seed(from track: Track) -> (artist: String, title: String)? {
        let parts = track.title.components(separatedBy: " - ")
        let isYouTube = track.isRemoteYouTube || track.source == "youtube"
        let artist = isYouTube && parts.count > 1 ? parts[0] : track.artist
        let rawTitle = isYouTube && parts.count > 1
            ? parts.dropFirst().joined(separator: " - ") : track.title
        let title = rawTitle.replacingOccurrences(
            of: #"\s*[\(\[][^(\[\])]*[\)\]].*$"#,
            with: "", options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...100).contains(cleanArtist.count), (1...150).contains(title.count) else {
            return nil
        }
        return (cleanArtist, title)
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
