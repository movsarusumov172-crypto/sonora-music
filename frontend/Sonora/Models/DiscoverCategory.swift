import Foundation

/// Подборка YouTube для главной (`GET /discover/categories`).
struct DiscoverCategory: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    let language: MusicLanguage
    /// Настроение: `hits`, `sad`, `love`. Строкой, чтобы новые подборки сервера
    /// (фонк, рэп) не ломали разбор ответа.
    let mood: String
}

/// Язык музыки для рекомендаций: русская или зарубежная.
enum MusicLanguage: String, Codable, CaseIterable, Sendable {
    case ru
    case foreign

    /// Определяет язык по названию и исполнителю: есть кириллица — русская.
    ///
    /// Это приближение по метаданным: точного языка песни YouTube не сообщает.
    static func detect(title: String, artist: String) -> MusicLanguage {
        let text = title + " " + artist
        let hasCyrillic = text.unicodeScalars.contains { scalar in
            (0x0400...0x04FF).contains(scalar.value)
        }
        return hasCyrillic ? .ru : .foreign
    }
}
