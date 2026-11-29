import SwiftUI

/// Исполнители медиатеки по алфавиту.
struct ArtistsView: View {
    @Environment(LibraryStore.self) private var library

    var body: some View {
        List(library.artists) { artist in
            NavigationLink {
                SongsListView(title: artist.name, source: .artist(name: artist.name))
            } label: {
                HStack(spacing: Spacing.small) {
                    ArtworkView(
                        key: artist.tracks.first.map { ArtworkKey.track($0.id) },
                        urlString: artist.tracks.first?.artworkURL,
                        pointSize: ArtworkSize.row,
                        cornerRadius: ArtworkSize.row / 2
                    )
                    .frame(width: ArtworkSize.row, height: ArtworkSize.row)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(artist.name)
                            .lineLimit(1)
                        Text(RussianPlural.tracks(artist.tracks.count))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Исполнители")
        .overlay {
            if library.artists.isEmpty {
                ContentUnavailableView("Исполнителей пока нет", systemImage: "music.mic")
            }
        }
    }
}

/// Альбомы медиатеки сеткой.
struct AlbumsView: View {
    @Environment(LibraryStore.self) private var library

    private let columns = [
        GridItem(.adaptive(minimum: ArtworkSize.albumGrid - 20), spacing: Spacing.medium),
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: Spacing.large) {
                ForEach(library.albums) { album in
                    NavigationLink {
                        SongsListView(
                            title: album.title,
                            source: .album(id: album.id),
                            allowsSorting: false
                        )
                    } label: {
                        AlbumCard(album: album)
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            .padding(Spacing.medium)
        }
        .navigationTitle("Альбомы")
        .overlay {
            if library.albums.isEmpty {
                ContentUnavailableView(
                    "Альбомов пока нет",
                    systemImage: "square.stack",
                    description: Text("Альбомы собираются из тегов загруженных песен.")
                )
            }
        }
    }
}

private struct AlbumCard: View {
    let album: AlbumGroup

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxSmall) {
            ArtworkView(
                key: album.tracks.first.map { ArtworkKey.track($0.id) },
                urlString: album.artworkURL,
                pointSize: ArtworkSize.albumGrid,
                cornerRadius: CornerRadius.medium
            )
            Text(album.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(album.artist)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}
