import SwiftUI

/// Треки, сохранённые на устройство, и идущие загрузки.
struct DownloadsView: View {
    @Environment(OfflineStorageManager.self) private var offline
    @Environment(LibraryStore.self) private var library
    @Environment(AudioPlaybackManager.self) private var playback
    @State private var isConfirmingRemoveAll = false

    var body: some View {
        let saved = offline.savedTracks
        List {
            if let errorMessage = offline.errorMessage {
                ErrorBanner(message: errorMessage, onDismiss: { offline.errorMessage = nil })
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
            }
            activeDownloadsSection
            if !saved.isEmpty {
                Section {
                    ForEach(Array(saved.enumerated()), id: \.element.id) { index, track in
                        Button {
                            playback.play(saved, startingAt: index)
                        } label: {
                            TrackRow(track: track)
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button("Удалить", role: .destructive) {
                                offline.remove(track.id)
                            }
                        }
                    }
                } header: {
                    Text("Сохранено: \(ByteSizeFormatter.string(fromBytes: offline.totalBytes))")
                } footer: {
                    Text("Эти песни играют без интернета. Очистка кеша их не удаляет.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("На устройстве")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Удалить все", role: .destructive) {
                    isConfirmingRemoveAll = true
                }
                .disabled(saved.isEmpty)
            }
        }
        .overlay {
            if saved.isEmpty && offline.downloads.isEmpty {
                ContentUnavailableView(
                    "На устройстве ничего нет",
                    systemImage: "arrow.down.circle",
                    description: Text(
                        "Музыка играет с сервера. Чтобы слушать без сети, выберите "
                            + "«Сохранить на устройство» в меню трека."
                    )
                )
            }
        }
        .confirmationDialog(
            "Удалить все сохранённые песни с устройства?",
            isPresented: $isConfirmingRemoveAll,
            titleVisibility: .visible
        ) {
            Button("Удалить все", role: .destructive) {
                offline.removeAll()
            }
        } message: {
            Text("На сервере песни останутся.")
        }
    }

    @ViewBuilder
    private var activeDownloadsSection: some View {
        let trackIDs = offline.downloads.keys.sorted { $0.uuidString < $1.uuidString }
        if !trackIDs.isEmpty {
            Section("Сохраняются") {
                ForEach(trackIDs, id: \.self) { trackID in
                    DownloadProgressRow(
                        title: library.track(id: trackID)?.title ?? "Трек",
                        state: offline.downloads[trackID],
                        onCancel: { offline.cancelDownload(trackID) },
                        onDismiss: { offline.dismissFailedDownload(trackID) }
                    )
                }
            }
        }
    }
}

private struct DownloadProgressRow: View {
    let title: String
    let state: OfflineStorageManager.DownloadState?
    let onCancel: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxSmall) {
            HStack {
                Text(title)
                    .lineLimit(1)
                Spacer()
                actionButton
            }
            switch state {
            case .downloading(let progress)?:
                ProgressView(value: progress)
                    .accessibilityLabel("Сохранение «\(title)»")
            case .failed(let message)?:
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            case nil:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch state {
        case .downloading?:
            Button("Отменить", action: onCancel)
                .font(.subheadline)
        case .failed?:
            Button("Скрыть", action: onDismiss)
                .font(.subheadline)
        case nil:
            EmptyView()
        }
    }
}
