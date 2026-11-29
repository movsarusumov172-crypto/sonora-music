import Foundation
import SwiftData

/// Трек, который пользователь явно сохранил на устройство.
///
/// Метаданные хранятся рядом с файлом, чтобы сохранённые треки были видны и играли без сети.
@Model
final class OfflineTrackRecord {
    @Attribute(.unique) var trackID: UUID
    var fileName: String
    var fileSizeBytes: Int
    var savedAt: Date
    /// Трек в JSON (`JSONCoding`), как его вернул сервер.
    var trackJSON: Data

    init(trackID: UUID, fileName: String, fileSizeBytes: Int, savedAt: Date, trackJSON: Data) {
        self.trackID = trackID
        self.fileName = fileName
        self.fileSizeBytes = fileSizeBytes
        self.savedAt = savedAt
        self.trackJSON = trackJSON
    }

    func decodedTrack() throws -> Track {
        try JSONCoding.makeDecoder().decode(Track.self, from: trackJSON)
    }
}
