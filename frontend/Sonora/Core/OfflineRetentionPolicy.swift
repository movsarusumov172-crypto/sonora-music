import Foundation

enum OfflineRetentionPolicy {
    static let unusedInterval: TimeInterval = 7 * 24 * 60 * 60

    static func canRemove(lastUsed: Date, now: Date, isCurrent: Bool) -> Bool {
        !isCurrent && now.timeIntervalSince(lastUsed) >= unusedInterval
    }
}
