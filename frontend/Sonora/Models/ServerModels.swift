import Foundation

/// Ответ `GET /health` — публичная проверка без токена.
struct HealthStatus: Decodable, Equatable, Sendable {
    let status: String
}

/// Ответ `GET /storage`: сколько места занимает медиатека на сервере.
struct StorageInfo: Decodable, Equatable, Sendable {
    let usedBytes: Int
    let limitBytes: Int
    /// Сколько ещё можно занять с учётом квоты и свободного места на диске.
    let freeBytes: Int
    let trackCount: Int

    enum CodingKeys: String, CodingKey {
        case usedBytes = "used_bytes"
        case limitBytes = "limit_bytes"
        case freeBytes = "free_bytes"
        case trackCount = "track_count"
    }
}

/// Тело ошибки сервера: `code`, `message`, `details`.
struct APIErrorBody: Decodable, Equatable, Sendable {
    let code: String
    let message: String
}
