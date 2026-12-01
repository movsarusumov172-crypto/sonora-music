import SwiftUI

/// Настройки: подключение к VPS, воспроизведение, оформление и хранилище.
struct SettingsView: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(SettingsViewModel.self) private var model
    @Environment(\.appDependencies) private var dependencies
    @State private var addressText = ""
    @State private var tokenText = ""
    @AppStorage("settings.localAddress") private var localAddress = ""
    @AppStorage("settings.vpsAddress") private var vpsAddress =
        "https://saverstt.ru/youtubemusicapp"
    @AppStorage("settings.serverProfile") private var serverProfile = "local"
    @State private var saveError: String?
    @State private var isConfirmingTokenRemoval = false

    var body: some View {
        @Bindable var editableSettings = settings
        NavigationStack {
            Form {
                connectionSection
                if settings.isConfigured {
                    YouTubeMusicSettingsSection()
                    HelperSettingsSection()
                }
                Section {
                    Toggle(
                        "Продолжать с места после запуска",
                        isOn: $editableSettings.restorePlaybackOnLaunch
                    )
                    Toggle(
                        "Сохранять очередь на сервере",
                        isOn: $editableSettings.syncPlaybackWithServer
                    )
                    LabeledContent("Качество", value: "Исходный файл")
                } header: {
                    Text("Воспроизведение")
                } footer: {
                    Text("Сервер отдаёт один вариант качества — тот, в котором хранится файл.")
                }
                Section("Оформление") {
                    Picker("Тема", selection: $editableSettings.theme) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.title).tag(theme)
                        }
                    }
                }
                Section("Хранилище") {
                    NavigationLink("Хранилище и кеш") {
                        StorageSettingsView()
                    }
                }
                Section("О приложении") {
                    LabeledContent("Версия", value: Self.appVersion)
                }
            }
            .navigationTitle("Настройки")
            .dismissesKeyboard()
            .onAppear {
                if serverProfile == "local" && localAddress.isEmpty {
                    localAddress = settings.serverAddress
                }
                addressText = serverProfile == "local" ? localAddress : vpsAddress
            }
        }
    }

    // MARK: - Подключение

    private var connectionSection: some View {
        Section {
            Picker("Сервер", selection: $serverProfile) {
                Text("Домашний").tag("local")
                Text("VPS").tag("vps")
            }
            .pickerStyle(.segmented)
            .onChange(of: serverProfile) { oldProfile, newProfile in
                if oldProfile == "local" {
                    localAddress = addressText
                } else {
                    vpsAddress = addressText
                }
                addressText = newProfile == "local" ? localAddress : vpsAddress
                if !addressText.isEmpty { saveAndCheck() }
            }
            LabeledContent("Текущий адрес", value: settings.serverAddress.isEmpty
                ? "Не подключён" : settings.serverAddress)
            TextField("https://music.example.com", text: $addressText)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField(settings.hasToken ? "Токен сохранён" : "Токен доступа", text: $tokenText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Сохранить и проверить") {
                saveAndCheck()
            }
            .disabled(addressText.trimmingCharacters(in: .whitespaces).isEmpty)
            connectionStatus
            if settings.hasToken {
                Button("Удалить токен", role: .destructive) {
                    isConfirmingTokenRemoval = true
                }
            }
        } header: {
            Text("Сервер")
        } footer: {
            Text("Адрес сервера по HTTPS. Токен хранится в связке ключей iPhone.")
        }
        .confirmationDialog(
            "Удалить токен с устройства?",
            isPresented: $isConfirmingTokenRemoval,
            titleVisibility: .visible
        ) {
            Button("Удалить токен", role: .destructive) {
                removeToken()
            }
        } message: {
            Text("Приложение перестанет получать музыку с сервера, пока вы не введёте токен снова.")
        }
    }

    @ViewBuilder
    private var connectionStatus: some View {
        if let error = saveError ?? settings.keychainError {
            Label(error, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
        }
        switch model.connectionCheck {
        case .idle:
            EmptyView()
        case .checking:
            HStack {
                ProgressView()
                Text("Проверяем подключение…")
                    .foregroundStyle(.secondary)
            }
        case .succeeded(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
        }
    }

    private func saveAndCheck() {
        Keyboard.dismiss()
        let previousConnection = settings.connection
        do {
            try settings.saveConnection(address: addressText, token: tokenText)
            addressText = settings.serverAddress
            if serverProfile == "local" {
                localAddress = addressText
            } else {
                vpsAddress = addressText
            }
            tokenText = ""
            saveError = nil
        } catch {
            saveError = error.localizedDescription
            model.resetConnectionCheck()
            return
        }
        Task {
            await model.checkConnection()
            if settings.connection != previousConnection {
                await dependencies?.serverDidChange()
            }
        }
    }

    private func removeToken() {
        do {
            try settings.removeToken()
            saveError = nil
            model.resetConnectionCheck()
        } catch {
            saveError = "Не удалось удалить токен: \(error.localizedDescription)"
        }
    }

    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }
}
