import Foundation

/// Описание одного запроса к `/api/v1`: метод, путь, параметры и тело.
struct APIEndpoint: Sendable {
    enum Method: String, Sendable {
        case get = "GET"
        case post = "POST"
        case put = "PUT"
        case patch = "PATCH"
        case delete = "DELETE"
    }

    let method: Method
    let path: String
    var queryItems: [URLQueryItem] = []
    var body: Data?
    var contentType: String?

    static func json(_ method: Method, _ path: String, body: some Encodable) throws -> APIEndpoint {
        let data = try JSONCoding.makeEncoder().encode(body)
        return APIEndpoint(method: method, path: path, body: data, contentType: "application/json")
    }

    static func page(_ path: String, limit: Int, offset: Int) -> APIEndpoint {
        APIEndpoint(
            method: .get,
            path: path,
            queryItems: [
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "offset", value: String(offset)),
            ]
        )
    }
}

/// Пути API. Идентификаторы — строкой в нижнем регистре, как их хранит сервер.
enum APIPath {
    static let health = "health"
    static let search = "search"
    static let tracks = "tracks"
    static let imports = "imports"
    static let uploads = "uploads"
    static let favorites = "favorites"
    static let playlists = "playlists"
    static let history = "history"
    static let recommendations = "recommendations"
    static let discoverCategories = "discover/categories"

    static func discoverItems(_ categoryID: String) -> String {
        "discover/categories/\(categoryID)/items"
    }
    static let queue = "queue"
    static let playbackState = "playback/state"
    static let storage = "storage"

    static func track(_ id: UUID) -> String { "tracks/\(id.apiString)" }
    static func streamLink(_ id: UUID) -> String { "tracks/\(id.apiString)/stream-link" }
    static let youtubeAudioPrefetch = "youtube/audio/prefetch"

    static func youtubeAudioLink(_ videoID: String) -> String {
        "youtube/\(videoID)/audio-link"
    }
    static func youtubePlaylist(_ id: String) -> String { "youtube/playlists/\(id)" }
    static let youtubeMusicAccount = "ytmusic/account"
    static let youtubeMusicHome = "ytmusic/home"

    static func youtubeMusicPlaylist(_ id: String) -> String { "ytmusic/playlists/\(id)" }
    static func importJob(_ id: UUID) -> String { "imports/\(id.apiString)" }
    static func favorite(_ trackID: UUID) -> String { "favorites/\(trackID.apiString)" }
    static func playlist(_ id: UUID) -> String { "playlists/\(id.apiString)" }
    static func playlistTracks(_ id: UUID) -> String { "playlists/\(id.apiString)/tracks" }
    static func playlistOrder(_ id: UUID) -> String { "playlists/\(id.apiString)/tracks/order" }
    static func playlistShare(_ id: UUID) -> String { "playlists/\(id.apiString)/share" }

    static func playlistTrack(_ playlistID: UUID, trackID: UUID) -> String {
        "playlists/\(playlistID.apiString)/tracks/\(trackID.apiString)"
    }
}

// Тела запросов по схемам `backend/shared/openapi.json`.

struct ImportRequestBody: Encodable {
    let source: String
    let sourceID: String

    enum CodingKeys: String, CodingKey {
        case source
        case sourceID = "source_id"
    }
}

struct PlaylistNameBody: Encodable {
    let name: String
}

struct TrackReferenceBody: Encodable {
    let trackID: String

    enum CodingKeys: String, CodingKey {
        case trackID = "track_id"
    }
}

struct PlaylistOrderBody: Encodable {
    let trackIDs: [String]

    enum CodingKeys: String, CodingKey {
        case trackIDs = "track_ids"
    }
}

struct HistoryBody: Encodable {
    let trackID: String
    let positionSeconds: Double
    let completed: Bool

    enum CodingKeys: String, CodingKey {
        case trackID = "track_id"
        case positionSeconds = "position_seconds"
        case completed
    }
}

struct YouTubePrefetchBody: Encodable {
    let videoIDs: [String]

    enum CodingKeys: String, CodingKey {
        case videoIDs = "video_ids"
    }
}
