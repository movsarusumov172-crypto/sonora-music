import SwiftUI

/// Заголовок секции на главной: крупный текст и необязательная ссылка «Все».
struct SectionHeader<Destination: View>: View {
    let title: String
    /// Подпись ссылки справа: «Все» для полок, «Ещё» — для подборок с обрезкой.
    let actionTitle: String
    let destination: Destination?

    init(
        _ title: String,
        actionTitle: String = "Все",
        @ViewBuilder destination: () -> Destination
    ) {
        self.title = title
        self.actionTitle = actionTitle
        self.destination = destination()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if let destination {
                NavigationLink(actionTitle) {
                    destination
                }
                .font(.subheadline.weight(.semibold))
            }
        }
        .padding(.horizontal, Spacing.medium)
    }
}

extension SectionHeader where Destination == EmptyView {
    init(_ title: String) {
        self.title = title
        self.actionTitle = "Все"
        self.destination = nil
    }
}

/// Сообщение об ошибке с кнопками «Повторить» и «Скрыть».
struct ErrorBanner: View {
    let message: String
    var onRetry: (() -> Void)?
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.small) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(message)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onRetry {
                Button("Повторить", action: onRetry)
                    .font(.subheadline.weight(.semibold))
            }
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Скрыть сообщение")
            }
        }
        .padding(Spacing.small)
        .floatingGlassBackground(cornerRadius: CornerRadius.medium)
        .padding(.horizontal, Spacing.medium)
    }
}

/// Плашка «Нет связи» над содержимым.
struct OfflineBanner: View {
    var body: some View {
        Label("Нет связи с интернетом", systemImage: "wifi.slash")
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, Spacing.small)
            .padding(.vertical, Spacing.xxSmall)
            .floatingGlassBackground(cornerRadius: CornerRadius.pill)
    }
}

/// Кнопка, которая слегка сжимается при нажатии.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Пара крупных кнопок «Слушать» и «Перемешать» над списком треков.
struct PlayShuffleButtons: View {
    let onPlay: () -> Void
    let onShuffle: () -> Void

    var body: some View {
        HStack(spacing: Spacing.small) {
            Button(action: onPlay) {
                Label("Слушать", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            Button(action: onShuffle) {
                Label("Перемешать", systemImage: "shuffle")
                    .frame(maxWidth: .infinity)
            }
        }
        .glassButtonStyle()
        .controlSize(.large)
        .font(.body.weight(.semibold))
    }
}
