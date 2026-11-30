import Foundation

/// Плейлист пользователя (`GET /playlists`).
struct Playlist: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let artworkURL: String?
    let trackCount: Int
    let createdAt: Date
    /// Страница плейлиста для друзей; nil — плейлист никому не открыт.
    /// Сервер без этой функции поле не присылает — тогда тоже nil.
    var shareURL: String? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case artworkURL = "artwork_url"
        case trackCount = "track_count"
        case createdAt = "created_at"
        case shareURL = "share_url"
    }
}

/// Ответ `POST /playlists/{id}/share`.
struct PlaylistShareLink: Decodable, Sendable {
    let url: String
}
