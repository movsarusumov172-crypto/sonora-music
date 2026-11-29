import Foundation
import Observation

/// Что и откуда слушает пользователь — основа порядка подборок на главной.
struct ListeningProfile: Codable, Equatable, Sendable {
    /// Прослушивания по подборкам (`DiscoverCategory.id`).
    private(set) var categoryPlays: [String: Int] = [:]
    /// Прослушивания по языку (`MusicLanguage.rawValue`) — из любых источников.
    private(set) var languagePlays: [String: Int] = [:]
    /// Необязательное поле позволяет читать профиль, сохранённый старой версией.
    private(set) var listenedTracks: [Track]?

    mutating func recordListened(_ track: Track) {
        var recent = listenedTracks ?? []
        recent.removeAll { $0.id == track.id }
        recent.insert(track, at: 0)
        listenedTracks = Array(recent.prefix(100))
    }

    /// Прослушивание из подборки весит больше, чем просто совпадение языка:
    /// подборка знает и язык, и настроение.
    static let categoryWeight = 3

    mutating func recordPlay(categoryID: String?, language: MusicLanguage) {
        languagePlays[language.rawValue, default: 0] += 1
        if let categoryID {
            categoryPlays[categoryID, default: 0] += 1
        }
    }

    func score(of category: DiscoverCategory) -> Int {
        let categoryScore = (categoryPlays[category.id] ?? 0) * Self.categoryWeight
        return categoryScore + (languagePlays[category.language.rawValue] ?? 0)
    }

    /// Подборки по убыванию интереса. При равенстве сохраняется порядок сервера.
    func ranked(_ categories: [DiscoverCategory]) -> [DiscoverCategory] {
        categories.enumerated()
            .sorted { lhs, rhs in
                let lhsScore = score(of: lhs.element)
                let rhsScore = score(of: rhs.element)
                if lhsScore != rhsScore {
                    return lhsScore > rhsScore
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

/// Хранит профиль прослушиваний на устройстве (JSON в Application Support).
@MainActor
@Observable
final class ListeningProfileStore {
    private(set) var profile = ListeningProfile()
    /// Последняя ошибка чтения или записи профиля.
    private(set) var storageError: String?

    @ObservationIgnored private let fileURL: URL?

    init(fileURL: URL?) {
        self.fileURL = fileURL
        load()
    }

    func recordYouTubePlay(_ result: SearchResult, categoryID: String?) {
        let language = MusicLanguage.detect(title: result.title, artist: result.artist)
        profile.recordPlay(categoryID: categoryID, language: language)
        save()
    }

    func recordLibraryPlay(_ track: Track) {
        let language = MusicLanguage.detect(title: track.title, artist: track.artist)
        profile.recordPlay(categoryID: nil, language: language)
        save()
    }

    func recordListened(_ track: Track) {
        profile.recordListened(track)
        save()
    }

    private func load() {
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            profile = try JSONDecoder().decode(ListeningProfile.self, from: data)
        } catch {
            storageError = "Профиль прослушиваний повреждён и начат заново: "
                + error.localizedDescription
        }
    }

    private func save() {
        guard let fileURL else { return }
        do {
            let data = try JSONEncoder().encode(profile)
            try data.write(to: fileURL, options: .atomic)
            storageError = nil
        } catch {
            storageError = "Не удалось сохранить профиль прослушиваний: "
                + error.localizedDescription
        }
    }
}
