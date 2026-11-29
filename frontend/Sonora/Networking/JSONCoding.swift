import Foundation

enum JSONCoding {
    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = ISO8601DateParser.date(from: text) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Дата не в формате ISO 8601: \(text)"
                )
            }
            return date
        }
        return decoder
    }

    /// Кодировщик для тел запросов и локальных снимков: даты в ISO 8601, как на сервере.
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

/// Разбирает даты ISO 8601 в том виде, в каком их отдаёт Python-бэкенд.
///
/// Поддерживает 0–6 знаков долей секунды, суффиксы `Z`, `±HH:MM`, `±HHMM` и даты без смещения.
/// Даты без смещения считаются UTC: SQLite возвращает время без часового пояса.
enum ISO8601DateParser {
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        // Смещение 0 всегда допустимо, поэтому принудительное разворачивание безопасно.
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    static func date(from text: String) -> Date? {
        guard let separator = text.firstIndex(where: { $0 == "T" || $0 == " " }) else {
            return nil
        }
        let dayPart = text[..<separator]
        let timePart = text[text.index(after: separator)...]
        guard let day = parseDay(dayPart), let time = parseTime(timePart) else {
            return nil
        }

        var components = DateComponents()
        components.year = day.year
        components.month = day.month
        components.day = day.day
        components.hour = time.hour
        components.minute = time.minute
        components.second = time.second
        guard let wholeSeconds = utcCalendar.date(from: components) else {
            return nil
        }
        let offset = TimeInterval(time.offsetSeconds)
        return wholeSeconds.addingTimeInterval(time.fraction - offset)
    }

    private struct Day {
        let year: Int
        let month: Int
        let day: Int
    }

    private struct ClockTime {
        let hour: Int
        let minute: Int
        let second: Int
        let fraction: TimeInterval
        let offsetSeconds: Int
    }

    private static func parseDay(_ text: Substring) -> Day? {
        let fields = text.split(separator: "-")
        guard fields.count == 3,
              fields[0].count == 4,
              let year = Int(fields[0]),
              let month = Int(fields[1]),
              let day = Int(fields[2]),
              (1...12).contains(month),
              (1...31).contains(day)
        else {
            return nil
        }
        return Day(year: year, month: month, day: day)
    }

    private static func parseTime(_ text: Substring) -> ClockTime? {
        var clock = text
        var offsetSeconds = 0
        if clock.hasSuffix("Z") || clock.hasSuffix("z") {
            clock = clock.dropLast()
        } else if let signIndex = clock.lastIndex(where: { $0 == "+" || $0 == "-" }) {
            guard let offset = parseOffset(clock[signIndex...]) else { return nil }
            offsetSeconds = offset
            clock = clock[..<signIndex]
        }

        let fields = clock.split(separator: ":")
        guard fields.count == 2 || fields.count == 3,
              let hour = Int(fields[0]),
              let minute = Int(fields[1]),
              (0...23).contains(hour),
              (0...59).contains(minute)
        else {
            return nil
        }
        guard fields.count == 3 else {
            return ClockTime(
                hour: hour,
                minute: minute,
                second: 0,
                fraction: 0,
                offsetSeconds: offsetSeconds
            )
        }
        guard let seconds = parseSeconds(fields[2]) else { return nil }
        return ClockTime(
            hour: hour,
            minute: minute,
            second: seconds.whole,
            fraction: seconds.fraction,
            offsetSeconds: offsetSeconds
        )
    }

    private static func parseSeconds(_ text: Substring) -> (whole: Int, fraction: TimeInterval)? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2,
              let whole = Int(parts[0]),
              (0...60).contains(whole)
        else {
            return nil
        }
        guard parts.count == 2 else { return (whole, 0) }
        let digits = parts[1]
        guard !digits.isEmpty,
              digits.allSatisfy(\.isNumber),
              let fraction = TimeInterval("0." + digits)
        else {
            return nil
        }
        return (whole, fraction)
    }

    private static func parseOffset(_ text: Substring) -> Int? {
        guard let sign = text.first else { return nil }
        let digits = text.dropFirst().filter { $0 != ":" }
        guard digits.count == 2 || digits.count == 4,
              digits.allSatisfy(\.isNumber)
        else {
            return nil
        }
        let hours = Int(digits.prefix(2)) ?? 0
        let minutes = digits.count == 4 ? Int(digits.suffix(2)) ?? 0 : 0
        let magnitude = hours * 3600 + minutes * 60
        return sign == "-" ? -magnitude : magnitude
    }
}
