import Foundation

enum SearchSource: String, CaseIterable, Identifiable, Sendable {
    case library
    case youtube
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: "Медиатека"
        case .youtube: "YouTube"
        case .all: "Всё"
        }
    }
}

/// Результат поиска (`GET /search`): трек из медиатеки или из внешнего каталога.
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
    }

    /// Ключ, по которому сопоставляются результат поиска и задача импорта.
    var importKey: String {
        ImportKey.make(source: source, sourceID: sourceID)
    }
}

enum ImportKey {
    static func make(source: String, sourceID: String) -> String {
        "\(source):\(sourceID)"
    }
}
