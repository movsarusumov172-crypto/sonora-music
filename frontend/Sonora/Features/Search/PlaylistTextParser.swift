import Foundation

struct ImportedPlaylistEntry: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let artist: String
}

enum PlaylistTextParser {
    static let maxBytes = 2_000_000
    static let maxTracks = 1000

    enum ParseError: LocalizedError {
        case tooLarge, invalidFormat, tooMany
        var errorDescription: String? {
            switch self {
            case .tooLarge: "Файл слишком большой: максимум 2 МБ."
            case .invalidFormat: "Не удалось прочитать песни. Используйте текст, CSV или Spotify JSON."
            case .tooMany: "В списке больше 1000 песен. Разделите его на части."
            }
        }
    }

    static func parse(_ data: Data) throws -> [ImportedPlaylistEntry] {
        guard data.count <= maxBytes else { throw ParseError.tooLarge }
        guard let text = String(data: data, encoding: .utf8) else { throw ParseError.invalidFormat }
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries: [ImportedPlaylistEntry]
        if cleanText.hasPrefix("{") {
            entries = try parseSpotify(data)
        } else {
            entries = try parseRows(cleanText)
        }
        guard !entries.isEmpty else { throw ParseError.invalidFormat }
        guard entries.count <= maxTracks else { throw ParseError.tooMany }
        return entries
    }

    private static func parseSpotify(_ data: Data) throws -> [ImportedPlaylistEntry] {
        struct Export: Decodable {
            struct Playlist: Decodable {
                struct Item: Decodable {
                    struct Track: Decodable {
                        let trackName: String?
                        let artistName: String?
                    }
                    let track: Track?
                }
                let items: [Item]
            }
            let playlists: [Playlist]
        }
        let export = try JSONDecoder().decode(Export.self, from: data)
        return export.playlists.flatMap(\.items).compactMap { item in
            guard let track = item.track, let title = track.trackName,
                  let artist = track.artistName, !title.isEmpty, !artist.isEmpty else { return nil }
            return ImportedPlaylistEntry(title: title, artist: artist)
        }
    }

    private static func parseRows(_ text: String) throws -> [ImportedPlaylistEntry] {
        let rows = try csvRows(text)
        guard let first = rows.first else { return [] }
        let names = first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let titleIndex = names.firstIndex { ["track name", "track_name", "title", "название"].contains($0) }
        let artistIndex = names.firstIndex { ["artist name", "artist_name", "artist", "исполнитель"].contains($0) }
        if let titleIndex, let artistIndex {
            return rows.dropFirst().compactMap { row in
                guard row.indices.contains(titleIndex), row.indices.contains(artistIndex) else { return nil }
                return entry(title: row[titleIndex], artist: row[artistIndex])
            }
        }
        return rows.compactMap { row in
            guard row.count == 1 else { return nil }
            let parts = row[0].components(separatedBy: " - ")
            guard parts.count >= 2 else { return nil }
            return entry(title: parts.dropFirst().joined(separator: " - "), artist: parts[0])
        }
    }

    private static func entry(title: String, artist: String) -> ImportedPlaylistEntry? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        return ImportedPlaylistEntry(title: title, artist: artist)
    }

    private static func csvRows(_ text: String) throws -> [[String]] {
        let delimiter: Character = text.prefix(while: { $0 != "\n" }).contains("\t") ? "\t" : ","
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if character == "\"" {
                if quoted && next < text.endIndex && text[next] == "\"" {
                    field.append("\"")
                    index = text.index(after: next)
                    continue
                }
                quoted.toggle()
            } else if !quoted && character == delimiter {
                row.append(field)
                field = ""
            } else if !quoted && character.isNewline {
                row.append(field)
                rows.append(row)
                row = []
                field = ""
            } else {
                field.append(character)
            }
            index = next
        }
        guard !quoted else { throw ParseError.invalidFormat }
        row.append(field)
        rows.append(row)
        return rows
    }
}
