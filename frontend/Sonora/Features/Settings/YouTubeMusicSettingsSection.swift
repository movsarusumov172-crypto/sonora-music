import SwiftUI

/// Подключение аккаунта YouTube Music: вставить cookie, проверить, отключить.
///
/// Вход через Google здесь невозможен: Google не пускает вход во встроенные окна
/// приложений, а вход по коду YouTube Music не принимает. Поэтому — cookie из браузера.
struct YouTubeMusicSettingsSection: View {
    @Environment(YouTubeMusicHomeStore.self) private var store
    @State private var cookieText = ""
    @State private var isConfirmingDisconnect = false

    var body: some View {
        Section {
            status
            if store.account == .connected {
                Button("Отключить YouTube Music", role: .destructive) {
                    isConfirmingDisconnect = true
                }
            }
            SecureField(
                store.account == .connected ? "Новый cookie (если вход слетел)" : "Значение cookie",
                text: $cookieText
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            Button(store.account == .connected ? "Заменить cookie" : "Подключить") {
                connect()
            }
            .disabled(cookieText.isEmpty || store.isConnecting)
            if store.isConnecting {
                HStack {
                    ProgressView()
                    Text("Проверяем вход в YouTube Music…")
                        .foregroundStyle(.secondary)
                }
            }
            if let error = store.connectError {
                Label(error, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
            }
        } header: {
            Text("YouTube Music")
        } footer: {
            Text(
                """
                На компьютере откройте music.youtube.com, F12 → Network → запрос browse → \
                Headers → строка cookie → правый клик → Copy value. Перешлите значение \
                себе и вставьте сюда. Cookie хранится только на вашем сервере.
                """
            )
        }
        .confirmationDialog(
            "Отключить YouTube Music?",
            isPresented: $isConfirmingDisconnect,
            titleVisibility: .visible
        ) {
            Button("Отключить", role: .destructive) {
                Task { await store.disconnect() }
            }
        } message: {
            Text("Сервер удалит сохранённый вход. Главная вернётся к подборкам Sonora.")
        }
    }

    @ViewBuilder
    private var status: some View {
        switch store.account {
        case .connected:
            Label("Аккаунт подключён", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .disconnected:
            Label("Не подключён", systemImage: "circle.dashed")
                .foregroundStyle(.secondary)
        case .unknown:
            Label("Проверяем…", systemImage: "hourglass")
                .foregroundStyle(.secondary)
        }
    }

    private func connect() {
        Keyboard.dismiss()
        let cookie = cookieText
        Task {
            if await store.connect(cookie: cookie) {
                cookieText = ""
            }
        }
    }
}
