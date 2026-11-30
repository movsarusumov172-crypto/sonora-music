import Foundation

/// Подключён ли к серверу аккаунт YouTube Music (`GET /ytmusic/account`).
struct YouTubeMusicAccount: Codable, Hashable, Sendable {
    let connected: Bool
}

/// Главная личного аккаунта YouTube Music (`GET /ytmusic/home`).
struct YouTubeMusicHome: Codable, Hashable, Sendable {
    let shelves: [YouTubeMusicShelf]
}

/// Полка главной: песни отдельно, миксы и плейлисты отдельно.
struct YouTubeMusicShelf: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    let songs: [SearchResult]
    let playlists: [YouTubeMusicPlaylistCard]
}

/// Микс или плейлист на главной. Песни приходят отдельным запросом по `playlistID`.
struct YouTubeMusicPlaylistCard: Codable, Hashable, Identifiable, Sendable {
    let playlistID: String
    let title: String
    let subtitle: String?
    let artworkURL: String?

    var id: String { playlistID }

    enum CodingKeys: String, CodingKey {
        case playlistID = "playlist_id"
        case title
        case subtitle
        case artworkURL = "artwork_url"
    }
}

/// Тело `PUT /ytmusic/account`.
struct YouTubeMusicCookieBody: Encodable {
    let cookie: String
}
