import SwiftUI

/// Откуда список берёт треки. Списки из медиатеки читают её напрямую, поэтому сразу
/// видят изменения (например, снятое избранное).
enum TrackListSource: Hashable {
    case allSongs
    case favorites
    case artist(name: String)
    case album(id: AlbumGroup.ID)
    /// Готовый список (полки главной): порядок сохраняется.
    case fixed([Track])
}

/// Список треков с сортировкой, фильтром и кнопками «Слушать» и «Перемешать».
struct SongsListView: View {
    let title: String
    let source: TrackListSource
    var allowsSorting = true

    @Environment(LibraryStore.self) private var library
    @Environment(AudioPlaybackManager.self) private var playback
    @State private var sortOrder: TrackSortOrder
    @State private var filterText = ""

    init(
        title: String,
        source: TrackListSource,
        allowsSorting: Bool = true,
        defaultSort: TrackSortOrder = .title
    ) {
        self.title = title
        self.source = source
        self.allowsSorting = allowsSorting
        _sortOrder = State(initialValue: defaultSort)
    }

    init(title: String, tracks: [Track], allowsSorting: Bool) {
        self.init(title: title, source: .fixed(tracks), allowsSorting: allowsSorting)
    }

    var body: some View {
        let tracks = displayedTracks
        List {
            if !tracks.isEmpty {
                PlayShuffleButtons(
                    onPlay: { playback.play(tracks, startingAt: 0) },
                    onShuffle: { playback.shufflePlay(tracks) }
                )
                .listRowSeparator(.hidden)
            }
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                Button {
                    playback.play(tracks, startingAt: index)
                } label: {
                    TrackRow(track: track)
                }
                .buttonStyle(.plain)
                .trackActions(track, showsSwipeActions: true)
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .searchable(text: $filterText, prompt: "Фильтр")
        .dismissesKeyboard()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if allowsSorting {
                    sortMenu
                }
            }
        }
        .overlay {
            if tracks.isEmpty {
                emptyView
            }
        }
    }

    private var sourceTracks: [Track] {
        switch source {
        case .allSongs:
            library.tracks
        case .favorites:
            library.favoriteTracks
        case .artist(let name):
            library.artists.first { $0.name == name }?.tracks ?? []
        case .album(let id):
            library.albums.first { $0.id == id }?.tracks ?? []
        case .fixed(let tracks):
            tracks
        }
    }

    private var displayedTracks: [Track] {
        let sorted = allowsSorting
            ? LibraryGrouping.sorted(sourceTracks, by: sortOrder)
            : sourceTracks
        return LibraryGrouping.filtered(sorted, matching: filterText)
    }

    private var sortMenu: some View {
        Menu {
            Picker("Сортировка", selection: $sortOrder) {
                ForEach(TrackSortOrder.allCases) { order in
                    Text(order.title).tag(order)
                }
            }
        } label: {
            Label("Сортировка", systemImage: "arrow.up.arrow.down")
        }
    }

    @ViewBuilder
    private var emptyView: some View {
        if !filterText.isEmpty {
            ContentUnavailableView.search(text: filterText)
        } else if source == .favorites {
            ContentUnavailableView(
                "Избранного пока нет",
                systemImage: "heart",
                description: Text("Отмечайте песни сердцем в плеере или в меню трека.")
            )
        } else {
            ContentUnavailableView("Здесь пока пусто", systemImage: "music.note")
        }
    }
}
