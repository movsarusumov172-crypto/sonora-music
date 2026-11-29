import Foundation

/// Песня YouTube, которая играет в нашем плеере звуком с сервера, не лёжа в медиатеке.
///
/// Видео не грузится: сервер отдаёт только аудиодорожку. Сервер такой трек в медиатеке
/// не знает, поэтому его не отправляют в историю, очередь и избранное на сервере.
extension Track {
    static let remoteYouTubeSource = "youtube_stream"

    var isRemoteYouTube: Bool {
        source == Self.remoteYouTubeSource
    }

    /// Идентификатор видео YouTube у песни, играющей звуком с сервера.
    var youtubeVideoID: String? {
        isRemoteYouTube ? sourceID : nil
    }

    static func remoteYouTube(_ result: SearchResult) -> Track {
        Track(
            // Один и тот же ролик — один и тот же идентификатор между запусками.
            id: StableUUID.make(from: "youtube:" + result.sourceID),
            title: result.title,
            artist: result.artist,
            album: nil,
            durationSeconds: result.durationSeconds ?? 0,
            artworkURL: result.artworkURL,
            streamURL: nil,
            source: remoteYouTubeSource,
            sourceID: result.sourceID,
            bitrateKbps: nil,
            fileSizeBytes: nil,
            isFavorite: false,
            createdAt: Date()
        )
    }

    /// Обратно в результат поиска YouTube — чтобы песню можно было скачать на телефон.
    var youtubeSearchResult: SearchResult? {
        guard let videoID = youtubeVideoID else { return nil }
        return SearchResult(
            id: "youtube:\(videoID)",
            title: title,
            artist: artist,
            durationSeconds: durationSeconds > 0 ? durationSeconds : nil,
            artworkURL: artworkURL,
            source: "youtube",
            sourceID: videoID,
            sourceURL: "https://www.youtube.com/watch?v=\(videoID)",
            trackID: nil,
            availableLocally: false,
            canImport: true
        )
    }
}

/// Песни YouTube из списка — в треки для нашего плеера.
enum YouTubeListening {
    static func tracks(for results: [SearchResult]) -> [Track] {
        results.filter(isListenable).map(Track.remoteYouTube)
    }

    static func isListenable(_ result: SearchResult) -> Bool {
        result.source == "youtube" && YouTubeVideoID.isValid(result.sourceID)
    }
}

/// Идентификатор видео YouTube: 11 символов из латиницы, цифр, «_» и «-».
enum YouTubeVideoID {
    static let length = 11
    static let allowedCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
    )

    static func isValid(_ value: String) -> Bool {
        value.count == length && value.unicodeScalars.allSatisfy(allowedCharacters.contains)
    }
}

/// Детерминированный UUID из строки (FNV-1a), одинаковый на всех устройствах и запусках.
enum StableUUID {
    private static let offsetBasis: UInt64 = 0xcbf2_9ce4_8422_2325
    private static let prime: UInt64 = 0x0000_0100_0000_01b3

    static func make(from text: String) -> UUID {
        let high = hash(text, seed: offsetBasis)
        let low = hash(text, seed: offsetBasis ^ 0x9e37_79b9_7f4a_7c15)
        var bytes = withUnsafeBytes(of: high.bigEndian, Array.init)
            + withUnsafeBytes(of: low.bigEndian, Array.init)
        // Версия 8 (свой алгоритм) и вариант RFC 4122 — чтобы это был корректный UUID.
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    private static func hash(_ text: String, seed: UInt64) -> UInt64 {
        var value = seed
        for byte in text.utf8 {
            value ^= UInt64(byte)
            value = value &* prime
        }
        return value
    }
}
