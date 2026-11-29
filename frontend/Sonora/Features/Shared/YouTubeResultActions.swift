import SwiftUI

/// Пункты долгого нажатия на песню из YouTube: послушать или заранее скачать на телефон.
///
/// Скачивание идёт в фоне: можно запустить его и уйти слушать другое.
struct YouTubeResultMenuItems: View {
    let result: SearchResult
    let onListen: () -> Void
    /// Открыть видео во встроенном плеере YouTube (если нужно смотреть, а не слушать).
    var onWatchVideo: (() -> Void)?

    @Environment(PhoneDownloadService.self) private var downloads

    var body: some View {
        Button(action: onListen) {
            Label("Слушать", systemImage: "play.circle")
        }
        if let onWatchVideo {
            Button(action: onWatchVideo) {
                Label("Смотреть видео", systemImage: "play.rectangle")
            }
        }
        YouTubeDownloadMenuItem(result: result)
    }
}

/// Пункт меню «Скачать на телефон» с текущим состоянием скачивания.
struct YouTubeDownloadMenuItem: View {
    let result: SearchResult

    @Environment(PhoneDownloadService.self) private var downloads

    var body: some View {
        switch downloads.phase(for: result) {
        case .saved?:
            Label("Скачано на телефон", systemImage: "checkmark.circle")
        case .preparing?, .processing?, .savingToPhone?:
            Label("Скачивается…", systemImage: "arrow.down.circle.dotted")
        case .failed?, nil:
            Button {
                downloads.download(result)
            } label: {
                Label("Скачать на телефон", systemImage: "arrow.down.circle")
            }
        }
    }
}

/// Кнопка «Скачать на телефон» в нашем плеере для песни YouTube, играющей звуком с сервера.
struct YouTubeDownloadIconButton: View {
    let result: SearchResult

    @Environment(PhoneDownloadService.self) private var downloads

    var body: some View {
        let phase = downloads.phase(for: result)
        Button {
            downloads.download(result)
        } label: {
            icon(for: phase)
                .font(.title2)
                .frame(width: 44, height: 44)
        }
        .disabled(phase?.isActive == true || isSaved(phase))
        .accessibilityLabel(accessibilityLabel(for: phase))
        .sensoryFeedback(.success, trigger: isSaved(phase))
    }

    @ViewBuilder
    private func icon(for phase: PhoneDownloadService.Phase?) -> some View {
        switch phase {
        case .preparing?, .processing?, .savingToPhone?:
            ProgressView()
        case .saved?:
            Image(systemName: "checkmark.circle.fill")
        case .failed?:
            Image(systemName: "exclamationmark.arrow.circlepath")
        case nil:
            Image(systemName: "arrow.down.circle")
        }
    }

    private func isSaved(_ phase: PhoneDownloadService.Phase?) -> Bool {
        if case .saved? = phase { return true }
        return false
    }

    private func accessibilityLabel(for phase: PhoneDownloadService.Phase?) -> String {
        switch phase {
        case .preparing?, .processing?, .savingToPhone?: "Скачивается на телефон"
        case .saved?: "Скачано на телефон"
        case .failed?: "Повторить скачивание"
        case nil: "Скачать на телефон"
        }
    }
}

/// Значок состояния скачивания поверх обложки: идёт, готово или ошибка.
struct YouTubeDownloadBadge: View {
    let result: SearchResult

    @Environment(PhoneDownloadService.self) private var downloads

    var body: some View {
        Group {
            switch downloads.phase(for: result) {
            case .preparing?, .processing?, .savingToPhone?:
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Скачивается на телефон")
            case .saved?:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Скачано на телефон")
            case .failed?:
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Не удалось скачать")
            case nil:
                EmptyView()
            }
        }
        .padding(Spacing.xxSmall)
        .background {
            if downloads.phase(for: result) != nil {
                Circle().fill(.ultraThinMaterial)
            }
        }
    }
}
