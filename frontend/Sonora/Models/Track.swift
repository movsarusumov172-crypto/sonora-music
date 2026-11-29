import Foundation

/// Трек из медиатеки сервера (`GET /tracks`, `GET /tracks/{id}`).
struct Track: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let title: String
    let artist: String
    let album: String?
    let durationSeconds: Double
    /// Абсолютный адрес или путь относительно сервера.
    let artworkURL: String?
    /// Абсолютный адрес или путь относительно сервера; может быть подписанной ссылкой.
    let streamURL: String?
    let source: String
    let sourceID: String?
    let bitrateKbps: Int?
    let fileSizeBytes: Int?
    let isFavorite: Bool
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case artist
        case album
        case source
        case durationSeconds = "duration_seconds"
        case artworkURL = "artwork_url"
        case streamURL = "stream_url"
        case sourceID = "source_id"
        case bitrateKbps = "bitrate_kbps"
        case fileSizeBytes = "file_size_bytes"
        case isFavorite = "is_favorite"
        case createdAt = "created_at"
    }
}

extension UUID {
    /// Сервер хранит идентификаторы строкой в нижнем регистре, а `uuidString` — в верхнем.
    var apiString: String {
        uuidString.lowercased()
    }
}
