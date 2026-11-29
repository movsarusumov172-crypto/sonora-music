import Foundation

/// Страница списка в формате сервера: `items`, `total`, `limit`, `offset`.
struct Page<Item: Codable & Sendable>: Codable, Sendable {
    let items: [Item]
    let total: Int
    let limit: Int
    let offset: Int
}
