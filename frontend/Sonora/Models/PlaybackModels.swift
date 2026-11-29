import Foundation

/// Состояние воспроизведения на сервере (`GET /playback/state`).
struct PlaybackState: Decodable, Equatable, Sendable {
    let trackID: UUID?
    let positionSeconds: Double
    let isPlaying: Bool
    let updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case trackID = "track_id"
        case positionSeconds = "position_seconds"
        case isPlaying = "is_playing"
        case updatedAt = "updated_at"
    }
}

/// Тело `PUT /playback/state`. Без трека позиция должна быть 0, а `is_playing` — false.
struct PlaybackUpdate: Encodable, Equatable, Sendable {
    let trackID: UUID?
    let positionSeconds: Double
    let isPlaying: Bool

    static let empty = PlaybackUpdate(trackID: nil, positionSeconds: 0, isPlaying: false)

    enum CodingKeys: String, CodingKey {
        case trackID = "track_id"
        case positionSeconds = "position_seconds"
        case isPlaying = "is_playing"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Контракт требует поле `track_id` всегда, даже со значением null.
        if let trackID {
            try container.encode(trackID.apiString, forKey: .trackID)
        } else {
            try container.encodeNil(forKey: .trackID)
        }
        try container.encode(positionSeconds, forKey: .positionSeconds)
        try container.encode(isPlaying, forKey: .isPlaying)
    }
}

/// Очередь на сервере (`GET/PUT /queue`). Один и тот же трек может встречаться несколько раз.
struct QueueState: Codable, Equatable, Sendable {
    let trackIDs: [UUID]
    let currentIndex: Int?
    let shuffle: Bool
    let repeatMode: RepeatMode

    static let empty = QueueState(trackIDs: [], currentIndex: nil, shuffle: false, repeatMode: .off)

    enum CodingKeys: String, CodingKey {
        case trackIDs = "track_ids"
        case currentIndex = "current_index"
        case shuffle
        case repeatMode = "repeat_mode"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(trackIDs.map(\.apiString), forKey: .trackIDs)
        if let currentIndex {
            try container.encode(currentIndex, forKey: .currentIndex)
        } else {
            try container.encodeNil(forKey: .currentIndex)
        }
        try container.encode(shuffle, forKey: .shuffle)
        try container.encode(repeatMode, forKey: .repeatMode)
    }
}

/// Запись истории прослушивания (`GET /history`, новые первыми).
struct HistoryEntry: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let track: Track
    let playedAt: Date
    let positionSeconds: Double
    let completed: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case track
        case completed
        case playedAt = "played_at"
        case positionSeconds = "position_seconds"
    }
}

/// Подписанная ссылка на поток (`POST /tracks/{id}/stream-link`).
///
/// Клиент не разбирает ссылку и не считает подпись: это непрозрачный адрес для AVPlayer.
struct StreamLink: Decodable, Equatable, Sendable {
    let streamURL: URL
    let expiresAt: Date

    enum CodingKeys: String, CodingKey {
        case streamURL = "stream_url"
        case expiresAt = "expires_at"
    }
}
