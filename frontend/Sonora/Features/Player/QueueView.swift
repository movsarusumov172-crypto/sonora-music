import SwiftUI

/// Очередь: текущий трек и «Далее» с перестановкой и удалением.
struct QueueView: View {
    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let current = playback.queue.currentEntry {
                    Section("Сейчас играет") {
                        TrackRow(track: current.track)
                    }
                }
                upcomingSection
            }
            .navigationTitle("Очередь")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var upcomingSection: some View {
        let entries = Array(playback.queue.upcomingEntries)
        return Section {
            if entries.isEmpty {
                Text("Дальше ничего нет")
                    .foregroundStyle(.secondary)
            }
            ForEach(entries) { entry in
                Button {
                    playback.jump(to: entry)
                } label: {
                    TrackRow(track: entry.track)
                }
                .buttonStyle(.plain)
            }
            .onMove { offsets, destination in
                playback.moveUpcoming(fromOffsets: offsets, toOffset: destination)
            }
            .onDelete { offsets in
                offsets.map { entries[$0] }.forEach(playback.removeFromQueue)
            }
        } header: {
            HStack {
                Text("Далее")
                Spacer()
                ShuffleButton()
                RepeatButton()
            }
        }
    }
}
