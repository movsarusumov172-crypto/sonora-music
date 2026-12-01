import SwiftUI

/// Строка трека в списках: обложка, название, исполнитель, длительность и отметки
/// «играет сейчас» и «сохранён на устройстве».
struct TrackRow: View {
    let track: Track
    /// Замена строки исполнителя, например время прослушивания в истории.
    var subtitle: String?

    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(OfflineStorageManager.self) private var offline

    var body: some View {
        HStack(spacing: Spacing.small) {
            ArtworkView(track: track, pointSize: ArtworkSize.row)
                .frame(width: ArtworkSize.row, height: ArtworkSize.row)
                .overlay {
                    RowArtworkPlaybackStatus(
                        isCurrent: isCurrent,
                        isLoading: isCurrent && playback.isBuffering
                    )
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.body)
                    .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                Text(subtitle ?? track.artist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Spacing.xSmall)
            statusIcons
            Text(PlaybackTimeFormatter.string(from: track.durationSeconds))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var isCurrent: Bool {
        playback.currentTrack?.id == track.id
    }

    @ViewBuilder
    private var statusIcons: some View {
        if isCurrent {
            Image(systemName: "waveform")
                .symbolEffect(.variableColor.iterative, isActive: playback.isPlaying)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("Сейчас играет")
        }
        if offline.isSaved(track.id) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Сохранён на устройстве")
        }
    }
}

/// Строка плейлиста: обложка, название и число треков.
struct PlaylistRow: View {
    let playlist: Playlist

    var body: some View {
        HStack(spacing: Spacing.small) {
            ArtworkView(playlist: playlist, pointSize: ArtworkSize.row)
                .frame(width: ArtworkSize.row, height: ArtworkSize.row)
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name)
                    .lineLimit(1)
                Text(RussianPlural.tracks(playlist.trackCount))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
