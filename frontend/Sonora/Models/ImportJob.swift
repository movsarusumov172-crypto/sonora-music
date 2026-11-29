import Foundation

/// Задача импорта или загрузки файла на сервер (`POST /imports`, `POST /uploads`).
struct ImportJob: Codable, Hashable, Identifiable, Sendable {
    enum Status: String, Codable, Sendable {
        case queued
        case processing
        case completed
        case failed
    }

    let id: UUID
    let status: Status
    /// Процент готовности от 0 до 100, если сервер его знает.
    let progress: Int?
    let trackID: UUID?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case id
        case status
        case progress
        case error
        case trackID = "track_id"
    }
}
