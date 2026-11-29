import SwiftUI

/// Пункты долгого нажатия на песню из YouTube: послушать или заранее скачать на телефон.
///
/// Скачивание идёт в фоне: можно запустить его и уйти слушать другое.
struct YouTubeResultMenuItems: View {
    let result: SearchResult
    let onListen: () -> Void

    @Environment(PhoneDownloadService.self) private var downloads

    var body: some View {
        Button(action: onListen) {
            Label("Слушать", systemImage: "play.rectangle")
        }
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
