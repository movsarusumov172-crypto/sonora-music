import Foundation

/// Плейлист пользователя (`GET /playlists`).
struct Playlist: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let artworkURL: String?
    let trackCount: Int
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case artworkURL = "artwork_url"
        case trackCount = "track_count"
        case createdAt = "created_at"
    }
}
