import SwiftUI

/// Домашний ПК-помощник: когда телефон в домашней сети, звук YouTube идёт с ПК
/// напрямую, а не через VPS. Не ответил ПК — всё работает через VPS, как раньше.
struct HelperSettingsSection: View {
    /// Адрес, под который выпущен сертификат локального сервера на ПК.
    static let suggestedAddress = "https://192.168.0.57:58001"

    @Environment(SettingsStore.self) private var settings
    @Environment(\.appDependencies) private var dependencies
    @State private var addressText = ""
    @State private var tokenText = ""
    @State private var status: HelperStatus = .unknown
    @State private var saveError: String?

    private enum HelperStatus: Equatable {
        case unknown
        case checking
        case reachable
        case unreachable
    }

    var body: some View {
        Section {
            TextField(Self.suggestedAddress, text: $addressText)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField(
                settings.helperConnection == nil ? "Токен ПК" : "Токен сохранён",
                text: $tokenText
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            Button("Сохранить и проверить") {
                save()
            }
            .disabled(addressText.trimmingCharacters(in: .whitespaces).isEmpty)
            statusView
            if settings.helperConnection != nil {
                Button("Отключить ПК", role: .destructive) {
                    remove()
                }
            }
        } header: {
            Text("Домашний ПК")
        } footer: {
            Text(
                """
                Дома звук песен YouTube идёт с ПК напрямую, без VPS. Перед песней приложение \
                за полсекунды проверяет, отвечает ли ПК; нет — звук идёт с VPS. Токен ПК — \
                API_TOKEN из backend/.local/ios-local.env на компьютере.
                """
            )
        }
        .onAppear {
            addressText = settings.helperAddress
        }
    }

    @ViewBuilder
    private var statusView: some View {
        if let saveError {
            Label(saveError, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
        }
        switch status {
        case .unknown:
            EmptyView()
        case .checking:
            HStack {
                ProgressView()
                Text("Проверяем ПК…")
                    .foregroundStyle(.secondary)
            }
        case .reachable:
            Label("ПК отвечает — звук дома идёт с него", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .unreachable:
            Label(
                "ПК не отвечает: звук пойдёт с VPS. Проверьте Wi-Fi, сервер на ПК и токен.",
                systemImage: "xmark.octagon.fill"
            )
            .foregroundStyle(.orange)
        }
    }

    private func save() {
        Keyboard.dismiss()
        do {
            try settings.saveHelper(address: addressText, token: tokenText)
            addressText = settings.helperAddress
            tokenText = ""
            saveError = nil
        } catch {
            saveError = "Не удалось сохранить ПК: \(error.localizedDescription)"
            status = .unknown
            return
        }
        check()
    }

    private func remove() {
        do {
            try settings.removeHelper()
            addressText = ""
            saveError = nil
            status = .unknown
            dependencies?.youtubeAudio.helperDidChange()
        } catch {
            saveError = "Не удалось удалить токен ПК: \(error.localizedDescription)"
        }
    }

    private func check() {
        guard let router = dependencies?.youtubeAudio else { return }
        router.helperDidChange()
        status = .checking
        Task {
            status = await router.shouldUseHelper() ? .reachable : .unreachable
        }
    }
}
