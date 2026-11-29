import Foundation

/// Исполнитель и его треки, собранные из медиатеки.
struct ArtistGroup: Identifiable, Hashable, Sendable {
    let name: String
    let tracks: [Track]

    var id: String { name }
}

/// Альбом и его треки, собранные из медиатеки.
struct AlbumGroup: Identifiable, Hashable, Sendable {
    let title: String
    let artist: String
    let tracks: [Track]

    var id: String { "\(artist)\u{1F}\(title)" }
    var artworkURL: String? { tracks.first { $0.artworkURL != nil }?.artworkURL }
}

enum TrackSortOrder: String, CaseIterable, Identifiable, Sendable {
    case recentlyAdded
    case title
    case artist
    case duration

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recentlyAdded: "Недавно добавленные"
        case .title: "Название"
        case .artist: "Исполнитель"
        case .duration: "Длительность"
        }
    }
}

enum LibraryGrouping {
    static func artists(from tracks: [Track]) -> [ArtistGroup] {
        Dictionary(grouping: tracks, by: \.artist)
            .map { ArtistGroup(name: $0.key, tracks: sortedByTitle($0.value)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func albums(from tracks: [Track]) -> [AlbumGroup] {
        let tracksWithAlbum = tracks.filter { !($0.album ?? "").isEmpty }
        let grouped = Dictionary(grouping: tracksWithAlbum) { track in
            AlbumKey(title: track.album ?? "", artist: track.artist)
        }
        return grouped
            .map { AlbumGroup(title: $0.key.title, artist: $0.key.artist, tracks: $0.value) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    static func sorted(_ tracks: [Track], by order: TrackSortOrder) -> [Track] {
        switch order {
        case .recentlyAdded:
            tracks.sorted { $0.createdAt > $1.createdAt }
        case .title:
            sortedByTitle(tracks)
        case .artist:
            tracks.sorted { lhs, rhs in
                let comparison = lhs.artist.localizedStandardCompare(rhs.artist)
                if comparison == .orderedSame {
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }
                return comparison == .orderedAscending
            }
        case .duration:
            tracks.sorted { $0.durationSeconds < $1.durationSeconds }
        }
    }

    static func filtered(_ tracks: [Track], matching query: String) -> [Track] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return tracks }
        return tracks.filter { track in
            track.title.localizedCaseInsensitiveContains(trimmedQuery)
                || track.artist.localizedCaseInsensitiveContains(trimmedQuery)
                || (track.album ?? "").localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private static func sortedByTitle(_ tracks: [Track]) -> [Track] {
        tracks.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private struct AlbumKey: Hashable {
        let title: String
        let artist: String
    }
}
