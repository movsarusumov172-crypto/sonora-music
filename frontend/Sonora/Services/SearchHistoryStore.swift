import Foundation

/// История поисковых запросов. Хранится в UserDefaults: это короткий список без секретов.
struct SearchHistoryStore {
    static let maxEntries = 15
    static let storageKey = "search.history"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> [String] {
        // Ключа нет, пока пользователь ничего не искал.
        defaults.stringArray(forKey: Self.storageKey) ?? []
    }

    func save(_ history: [String]) {
        defaults.set(history, forKey: Self.storageKey)
    }

    /// Новый запрос встаёт первым; повтор (без учёта регистра) поднимается наверх.
    static func recording(_ query: String, in history: [String]) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return history }
        let withoutDuplicate = history.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        return Array(([trimmed] + withoutDuplicate).prefix(maxEntries))
    }
}
