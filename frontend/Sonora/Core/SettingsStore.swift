import Foundation
import Observation
import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "Как в системе"
        case .light: "Светлая"
        case .dark: "Тёмная"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Настройки приложения. Адрес сервера и предпочтения — в UserDefaults, токен — в Keychain.
@MainActor
@Observable
final class SettingsStore {
    private enum Key {
        static let serverAddress = "settings.serverAddress"
        static let theme = "settings.theme"
        static let syncPlayback = "settings.syncPlaybackWithServer"
        static let restorePlayback = "settings.restorePlaybackOnLaunch"
    }

    static let tokenAccount = "server-token"

    /// Адрес в нормализованном виде, как он сохранён.
    private(set) var serverAddress: String
    private(set) var hasToken: Bool
    private(set) var connection: ServerConnection?
    /// Ошибка чтения Keychain при запуске: показывается на экране настроек.
    private(set) var keychainError: String?

    var theme: AppTheme {
        didSet { defaults.set(theme.rawValue, forKey: Key.theme) }
    }

    /// Сохранять очередь и позицию на сервере, чтобы продолжить с другого устройства.
    var syncPlaybackWithServer: Bool {
        didSet { defaults.set(syncPlaybackWithServer, forKey: Key.syncPlayback) }
    }

    /// После запуска показывать последний трек на паузе с сохранённой позиции.
    var restorePlaybackOnLaunch: Bool {
        didSet { defaults.set(restorePlaybackOnLaunch, forKey: Key.restorePlayback) }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keychain: KeychainService
    @ObservationIgnored private let connectionStore: ConnectionStore

    init(defaults: UserDefaults, keychain: KeychainService, connectionStore: ConnectionStore) {
        self.defaults = defaults
        self.keychain = keychain
        self.connectionStore = connectionStore

        // Пока адрес не сохраняли, его нет: экран настроек покажет пустое поле.
        let savedAddress = defaults.string(forKey: Key.serverAddress) ?? ""
        serverAddress = savedAddress
        theme = defaults.string(forKey: Key.theme).flatMap(AppTheme.init(rawValue:)) ?? .system
        syncPlaybackWithServer = defaults.object(forKey: Key.syncPlayback) as? Bool ?? true
        restorePlaybackOnLaunch = defaults.object(forKey: Key.restorePlayback) as? Bool ?? true

        let token: String?
        var tokenReadError: String?
        do {
            token = try keychain.readString(account: Self.tokenAccount)
        } catch {
            token = nil
            tokenReadError = "Не удалось прочитать токен: \(error.localizedDescription)"
        }
        hasToken = !(token ?? "").isEmpty
        let initialConnection = Self.makeConnection(address: savedAddress, token: token)
        connection = initialConnection
        keychainError = tokenReadError
        connectionStore.update(initialConnection)
    }

    var isConfigured: Bool { connection != nil }

    /// Сохраняет адрес и, если передан, новый токен.
    ///
    /// - Parameter token: `nil` — оставить сохранённый токен без изменений.
    func saveConnection(address: String, token: String?) throws {
        let baseURL = try ServerAddress.normalize(address)
        let trimmedToken = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedToken, !trimmedToken.isEmpty {
            try keychain.save(trimmedToken, account: Self.tokenAccount)
        }
        let storedToken = try keychain.readString(account: Self.tokenAccount)

        serverAddress = baseURL.absoluteString
        defaults.set(serverAddress, forKey: Key.serverAddress)
        hasToken = !(storedToken ?? "").isEmpty
        keychainError = nil
        connection = Self.makeConnection(address: serverAddress, token: storedToken)
        connectionStore.update(connection)
    }

    func removeToken() throws {
        try keychain.delete(account: Self.tokenAccount)
        hasToken = false
        connection = nil
        connectionStore.update(nil)
    }

    private static func makeConnection(address: String, token: String?) -> ServerConnection? {
        guard let token, !token.isEmpty, let url = try? ServerAddress.normalize(address) else {
            return nil
        }
        return ServerConnection(baseURL: url, token: token)
    }
}
