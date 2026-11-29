import SwiftUI

/// История прослушивания с сервера, новые записи сверху.
struct HistoryView: View {
    @Environment(ListeningHistoryStore.self) private var history
    @Environment(AudioPlaybackManager.self) private var playback

    var body: some View {
        let entries = history.entries
        List {
            if let errorMessage = history.errorMessage {
                ErrorBanner(message: errorMessage, onRetry: { Task { await history.refresh() } })
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
            }
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                Button {
                    playback.play(entries.map(\.track), startingAt: index)
                } label: {
                    TrackRow(track: entry.track, subtitle: subtitle(for: entry))
                }
                .buttonStyle(.plain)
                .trackActions(entry.track)
            }
        }
        .listStyle(.plain)
        .navigationTitle("История")
        .overlay {
            if history.isLoading && entries.isEmpty {
                ProgressView()
            } else if entries.isEmpty && history.errorMessage == nil {
                ContentUnavailableView(
                    "История пуста",
                    systemImage: "clock",
                    description: Text("Здесь появятся песни, которые вы слушали.")
                )
            }
        }
        .task {
            await history.refresh()
        }
        .refreshable {
            await history.refresh()
        }
    }

    private func subtitle(for entry: HistoryEntry) -> String {
        let playedAt = entry.playedAt.formatted(.relative(presentation: .named))
        return "\(entry.track.artist) · \(playedAt)"
    }
}
