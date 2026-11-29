import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Адрес сервера и токен — всё, что нужно для запросов к VPS.
struct ServerConnection: Equatable, Sendable {
    /// Корень сервера без `/api/v1`, например `https://music.example.com`.
    let baseURL: URL
    let token: String

    static let apiPath = "api/v1"

    var apiBaseURL: URL {
        baseURL.appendingPathComponent("api").appendingPathComponent("v1")
    }

    func endpointURL(path: String, queryItems: [URLQueryItem] = []) -> URL? {
        let url = apiBaseURL.appendingPathComponent(path)
        guard !queryItems.isEmpty else { return url }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.queryItems = queryItems
        // URLComponents оставляет «+» как есть, а сервер читает его как пробел: «C++» → «C  ».
        if let encodedQuery = components?.percentEncodedQuery {
            components?.percentEncodedQuery = encodedQuery
                .replacingOccurrences(of: "+", with: "%2B")
        }
        return components?.url
    }

    /// Запрос к API с токеном. Поток и обложки идут по подписанным ссылкам без токена.
    func authorizedRequest(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }
}

enum ServerAddressError: LocalizedError, Equatable {
    case empty
    case invalidFormat
    case unsupportedScheme
    case missingHost

    var errorDescription: String? {
        switch self {
        case .empty: "Укажите адрес сервера."
        case .invalidFormat: "Адрес сервера записан с ошибкой."
        case .unsupportedScheme: "Адрес должен начинаться с https:// или http://."
        case .missingHost: "В адресе нет имени сервера."
        }
    }
}

enum ServerAddress {
    /// Приводит ввод пользователя к корню сервера.
    ///
    /// Без схемы подставляется `https://`. Хвостовые `/` и `/api/v1` убираются, чтобы адрес
    /// можно было вставить в любом виде.
    static func normalize(_ input: String) throws -> URL {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ServerAddressError.empty }

        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard var components = URLComponents(string: withScheme) else {
            throw ServerAddressError.invalidFormat
        }
        guard let scheme = components.scheme?.lowercased(), ["https", "http"].contains(scheme)
        else {
            throw ServerAddressError.unsupportedScheme
        }
        guard let host = components.host, !host.isEmpty else {
            throw ServerAddressError.missingHost
        }

        components.scheme = scheme
        components.host = host.lowercased()
        components.query = nil
        components.fragment = nil
        components.path = normalizedPath(components.path)
        guard let url = components.url else { throw ServerAddressError.invalidFormat }
        return url
    }

    private static func normalizedPath(_ path: String) -> String {
        var result = path.trimmingSuffix("/")
        let apiSuffix = "/" + ServerConnection.apiPath
        if result.hasSuffix(apiSuffix) {
            result = String(result.dropLast(apiSuffix.count)).trimmingSuffix("/")
        }
        return result
    }
}

extension String {
    func trimmingSuffix(_ suffix: String) -> String {
        var result = self
        while !suffix.isEmpty, result.hasSuffix(suffix) {
            result.removeLast(suffix.count)
        }
        return result
    }
}

/// Текущее подключение, общее для API-клиента и экрана настроек.
///
/// Один источник правды: после смены адреса или токена все потребители сразу видят новое
/// значение. Доступ из разных потоков защищён замком.
final class ConnectionStore: @unchecked Sendable {
    private let lock = NSLock()
    private var storedConnection: ServerConnection?

    init(connection: ServerConnection? = nil) {
        storedConnection = connection
    }

    var current: ServerConnection? {
        lock.lock()
        defer { lock.unlock() }
        return storedConnection
    }

    func update(_ connection: ServerConnection?) {
        lock.lock()
        defer { lock.unlock() }
        storedConnection = connection
    }
}
