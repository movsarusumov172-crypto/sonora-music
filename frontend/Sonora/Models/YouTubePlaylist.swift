import Foundation

struct YouTubePlaylistSelection: Identifiable, Equatable {
    let id: String
}

/// Публичный плейлист YouTube: метаданные и видео для встроенного плеера.
struct YouTubePlaylist: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let title: String
    let channel: String
    let artworkURL: String?
    let totalCount: Int
    let truncated: Bool
    let items: [SearchResult]

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case channel
        case artworkURL = "artwork_url"
        case totalCount = "total_count"
        case truncated
        case items
    }
}
