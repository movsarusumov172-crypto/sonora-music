import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum APIError: LocalizedError, Equatable {
    case notConfigured
    case invalidURL(path: String)
    case transport(URLError.Code)
    case unauthorized
    case server(status: Int, code: String?, message: String?)
    case decoding(details: String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            "Сервер не настроен: укажите адрес и токен в настройках."
        case .invalidURL(let path):
            "Не удалось составить адрес запроса: \(path)."
        case .transport(let code):
            Self.transportMessage(for: code)
        case .unauthorized:
            "Сервер отклонил токен доступа. Проверьте его в настройках."
        case .server(let status, _, let message):
            message ?? "Сервер вернул ошибку \(status)."
        case .decoding:
            "Сервер прислал ответ в неожиданном формате."
        case .invalidResponse:
            "Сервер прислал некорректный ответ."
        }
    }

    /// Сервер попросил притормозить (nginx: слишком много запросов с одного адреса).
    var isRateLimited: Bool {
        if case .server(status: Self.tooManyRequestsStatus, _, _) = self {
            return true
        }
        return false
    }

    static let tooManyRequestsStatus = 429

    /// Ошибки, после которых имеет смысл повторить запрос на слабой связи.
    var isRetryable: Bool {
        switch self {
        case .transport(let code):
            Self.retryableTransportCodes.contains(code)
        case .server(let status, _, _):
            status == 502 || status == 503 || status == 504
        default:
            false
        }
    }

    private static let retryableTransportCodes: Set<URLError.Code> = [
        .timedOut,
        .networkConnectionLost,
        .cannotConnectToHost,
        .dnsLookupFailed,
    ]

    /// `NSURLErrorAppTransportSecurityRequiresSecureConnection`. Числом, потому что в Foundation
    /// для Linux у этого кода может не быть именованной константы, а ядро собирается и там.
    private static let appTransportSecurityBlocked = URLError.Code(rawValue: -1022)

    private static func transportMessage(for code: URLError.Code) -> String {
        switch code {
        case .notConnectedToInternet:
            "Нет подключения к интернету."
        case .timedOut:
            "Сервер не ответил вовремя."
        case .cannotFindHost, .dnsLookupFailed:
            "Сервер не найден. Проверьте адрес."
        case .cannotConnectToHost:
            "Не удалось подключиться к серверу."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
            "Не удалось установить защищённое соединение с сервером."
        case Self.appTransportSecurityBlocked:
            "Сервер доступен только по http. Нужен https."
        default:
            "Сетевая ошибка (код \(code.rawValue))."
        }
    }
}
