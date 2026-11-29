import Foundation

enum PlaybackTimeFormatter {
    /// `185` → `3:05`, `3723` → `1:02:03`. Отрицательное и нечисловое время показывается как 0:00.
    static func string(from seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let totalSeconds = Int(seconds.rounded(.down))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let remainder = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainder)
        }
        return String(format: "%d:%02d", minutes, remainder)
    }

    /// Оставшееся время со знаком минус: `-1:20`.
    static func remainingString(elapsed: Double, duration: Double) -> String {
        "-" + string(from: max(duration - elapsed, 0))
    }
}

/// Русские формы слова после числа: 1 трек, 2 трека, 5 треков.
enum RussianPlural {
    static func form(for count: Int, one: String, few: String, many: String) -> String {
        let lastTwoDigits = abs(count) % 100
        let lastDigit = abs(count) % 10
        if (11...14).contains(lastTwoDigits) {
            return many
        }
        switch lastDigit {
        case 1: return one
        case 2...4: return few
        default: return many
        }
    }

    static func tracks(_ count: Int) -> String {
        "\(count) " + form(for: count, one: "трек", few: "трека", many: "треков")
    }
}

enum ByteSizeFormatter {
    static func string(fromBytes bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
