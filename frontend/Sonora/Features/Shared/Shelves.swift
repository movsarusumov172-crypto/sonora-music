import SwiftUI

/// Горизонтальная полка треков на главной. Нажатие запускает полку с выбранного трека.
struct TrackShelf: View {
    let title: String
    let tracks: [Track]

    @Environment(AudioPlaybackManager.self) private var playback

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            SectionHeader(title) {
                SongsListView(title: title, tracks: tracks, allowsSorting: false)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Spacing.small) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        Button {
                            playback.play(tracks, startingAt: index)
                        } label: {
                            TrackCard(track: track)
                        }
                        .buttonStyle(PressableButtonStyle())
                        .trackActions(track)
                    }
                }
                .padding(.horizontal, Spacing.medium)
            }
        }
    }
}

struct TrackCard: View {
    let track: Track

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxSmall) {
            ArtworkView(
                track: track,
                pointSize: ArtworkSize.shelf,
                cornerRadius: CornerRadius.medium
            )
            .frame(width: ArtworkSize.shelf, height: ArtworkSize.shelf)
            Text(track.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(track.artist)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: ArtworkSize.shelf, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Полка плейлистов: каждый открывает свой экран.
struct PlaylistShelf: View {
    let playlists: [Playlist]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            SectionHeader("Мои плейлисты") {
                PlaylistsView()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Spacing.small) {
                    ForEach(playlists) { playlist in
                        NavigationLink {
                            PlaylistDetailView(playlist: playlist)
                        } label: {
                            PlaylistCard(playlist: playlist)
                        }
                        .buttonStyle(PressableButtonStyle())
                    }
                }
                .padding(.horizontal, Spacing.medium)
            }
        }
    }
}

struct PlaylistCard: View {
    let playlist: Playlist

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxSmall) {
            ArtworkView(playlist: playlist, pointSize: ArtworkSize.shelf)
                .frame(width: ArtworkSize.shelf, height: ArtworkSize.shelf)
            Text(playlist.name)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(RussianPlural.tracks(playlist.trackCount))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(width: ArtworkSize.shelf, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
