import Foundation

enum SearchSource: String, CaseIterable, Identifiable, Sendable {
    case library
    case youtube
    case all
    /// Дополнительный музыкальный каталог: только записи каталога, без YouTube.
    case musicbrainz

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: "Медиатека"
        case .youtube: "YouTube"
        case .all: "Всё"
        case .musicbrainz: "Каталог"
        }
    }
}

/// Режим поиска: сервер разбирает запрос и добавляет нужные термины.
///
/// `all` оставляет запрос как есть — намерение сервер определит по словам.
enum SearchMode: String, CaseIterable, Identifiable, Sendable {
    case all
    case tracks
    case remix
    case slowed
    case spedUp = "sped_up"
    case phonk
    case videos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "Всё"
        case .tracks: "Треки"
        case .remix: "Ремиксы"
        case .slowed: "Slowed"
        case .spedUp: "Ускоренные"
        case .phonk: "Phonk"
        case .videos: "Видео"
        }
    }
}

/// Результат поиска (`GET /search`): трек из медиатеки, видео YouTube или запись каталога.
struct SearchResult: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    let artist: String
    let durationSeconds: Double?
    let artworkURL: String?
    let source: String
    let sourceID: String
    let sourceURL: String?
    /// Есть, если трек уже лежит в медиатеке сервера.
    let trackID: UUID?
    let availableLocally: Bool
    let canImport: Bool
    /// Человекочитаемый источник: «YouTube», «Медиатека», «MusicBrainz».
    let sourceLabel: String?
    /// Категория поиска, давшая результат: `library`, `wide`, `music`, `catalog`.
    let searchCategory: String?
    /// Оригинальное название канала YouTube.
    let channel: String?
    /// Дата публикации на YouTube.
    let publishedAt: String?
    /// Название релиза — для записей каталога.
    let album: String?
    /// Год релиза — для записей каталога.
    let releaseYear: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case artist
        case source
        case durationSeconds = "duration_seconds"
        case artworkURL = "artwork_url"
        case sourceID = "source_id"
        case sourceURL = "source_url"
        case trackID = "track_id"
        case availableLocally = "available_locally"
        case canImport = "can_import"
        case sourceLabel = "source_label"
        case searchCategory = "search_category"
        case channel
        case publishedAt = "published_at"
        case album
        case releaseYear = "release_year"
    }

    /// Ключ, по которому сопоставляются результат поиска и задача импорта.
    var importKey: String {
        ImportKey.make(source: source, sourceID: sourceID)
    }

    /// Запись дополнительного каталога: справка, а не источник для импорта.
    var isCatalogEntry: Bool {
        source == "musicbrainz"
    }

    /// Подпись источника для интерфейса.
    var sourceTitle: String {
        sourceLabel ?? source.capitalized
    }
}

enum ImportKey {
    static func make(source: String, sourceID: String) -> String {
        "\(source):\(sourceID)"
    }
}

extension SearchResult {
    /// Результат без дополнительных сведений об источнике: медиатека, превью, тесты.
    init(
        id: String,
        title: String,
        artist: String,
        durationSeconds: Double?,
        artworkURL: String?,
        source: String,
        sourceID: String,
        sourceURL: String?,
        trackID: UUID?,
        availableLocally: Bool,
        canImport: Bool
    ) {
        self.init(
            id: id,
            title: title,
            artist: artist,
            durationSeconds: durationSeconds,
            artworkURL: artworkURL,
            source: source,
            sourceID: sourceID,
            sourceURL: sourceURL,
            trackID: trackID,
            availableLocally: availableLocally,
            canImport: canImport,
            sourceLabel: nil,
            searchCategory: nil,
            channel: nil,
            publishedAt: nil,
            album: nil,
            releaseYear: nil
        )
    }
}
