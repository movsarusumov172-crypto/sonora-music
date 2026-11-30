import SwiftUI

/// Пункты меню трека: очередь, избранное, плейлист, офлайн и удаление.
///
/// Используются и в контекстном меню строк, и в меню полноэкранного плеера.
struct TrackMenuItems: View {
    let track: Track
    let onAddToPlaylist: () -> Void
    let onDelete: () -> Void
    var onRemoveFromPlaylist: (() -> Void)?
    /// В полноэкранном плеере пункты очереди не нужны: трек уже играет.
    var showsQueueActions = true

    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(LibraryStore.self) private var library
    @Environment(OfflineStorageManager.self) private var offline

    var body: some View {
        if showsQueueActions {
            Button {
                playback.playNext(track)
            } label: {
                Label("Играть следующим", systemImage: "text.insert")
            }
            Button {
                playback.addToQueue(track)
            } label: {
                Label("В конец очереди", systemImage: "text.append")
            }
            Divider()
        }

        favoriteButton
        Button(action: onAddToPlaylist) {
            Label("Добавить в плейлист", systemImage: "text.badge.plus")
        }
        if let onRemoveFromPlaylist {
            Button(role: .destructive, action: onRemoveFromPlaylist) {
                Label("Убрать из плейлиста", systemImage: "minus.circle")
            }
        }

        Divider()
        offlineButton
        Button(role: .destructive, action: onDelete) {
            Label("Удалить из медиатеки", systemImage: "trash")
        }
    }

    private var favoriteButton: some View {
        let isFavorite = library.isFavorite(track.id)
        return Button {
            Task { await library.toggleFavorite(track) }
        } label: {
            Label(
                isFavorite ? "Убрать из избранного" : "В избранное",
                systemImage: isFavorite ? "heart.slash" : "heart"
            )
        }
    }

    @ViewBuilder
    private var offlineButton: some View {
        if offline.isSaved(track.id) {
            Button {
                offline.remove(track.id)
            } label: {
                Label("Удалить с устройства", systemImage: "xmark.circle")
            }
        } else if case .downloading? = offline.downloads[track.id] {
            Button {
                offline.cancelDownload(track.id)
            } label: {
                Label("Отменить сохранение", systemImage: "stop.circle")
            }
        } else {
            Button {
                offline.download(track)
            } label: {
                Label("Сохранить на устройство", systemImage: "arrow.down.circle")
            }
        }
    }
}

/// Контекстное меню трека вместе с окнами, которые из него открываются.
private struct TrackActionsModifier: ViewModifier {
    let track: Track
    let onRemoveFromPlaylist: (() -> Void)?
    /// Свайп влево по строке списка: «Удалить» у края и рядом «В плейлист».
    let showsSwipeActions: Bool

    @Environment(OfflineStorageManager.self) private var offline
    @State private var isAddingToPlaylist = false
    @State private var isConfirmingDelete = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                TrackMenuItems(
                    track: track,
                    onAddToPlaylist: { isAddingToPlaylist = true },
                    onDelete: { isConfirmingDelete = true },
                    onRemoveFromPlaylist: onRemoveFromPlaylist
                )
            }
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                if !offline.isSaved(track.id) {
                    Button {
                        offline.download(track)
                    } label: {
                        Label("На телефон", systemImage: "arrow.down.circle")
                    }
                    .tint(.blue)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if showsSwipeActions {
                    // Первая кнопка — у самого края. Роль .destructive не ставим: с ней
                    // строка уезжает сразу, ещё до подтверждения удаления.
                    Button {
                        isConfirmingDelete = true
                    } label: {
                        Label("Удалить", systemImage: "trash")
                    }
                    .tint(.red)
                    Button {
                        isAddingToPlaylist = true
                    } label: {
                        Label("В плейлист", systemImage: "text.badge.plus")
                    }
                    .tint(.indigo)
                }
            }
            .sheet(isPresented: $isAddingToPlaylist) {
                AddToPlaylistSheet(track: track)
            }
            .trackDeletionConfirmation(track, isPresented: $isConfirmingDelete)
    }
}

/// Подтверждение удаления трека с сервера и уборка его из очереди и офлайн-файлов.
private struct TrackDeletionModifier: ViewModifier {
    let track: Track
    @Binding var isPresented: Bool

    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(LibraryStore.self) private var library
    @Environment(OfflineStorageManager.self) private var offline

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Удалить «\(track.title)» с сервера?",
            isPresented: $isPresented,
            titleVisibility: .visible
        ) {
            Button("Удалить из медиатеки", role: .destructive) {
                Task { await deleteTrack() }
            }
        } message: {
            Text("Файл удалится с VPS, из плейлистов и избранного. Это нельзя отменить.")
        }
    }

    private func deleteTrack() async {
        guard await library.deleteTrack(track) else { return }
        playback.removeTrackEverywhere(track.id)
        if offline.isSaved(track.id) {
            offline.remove(track.id)
        }
    }
}

extension View {
    /// - Parameter showsSwipeActions: свайп «Удалить» и «В плейлист» в строках списка.
    ///   Не включать там, где у списка свой свайп (плейлист, «На устройстве»).
    func trackActions(
        _ track: Track,
        onRemoveFromPlaylist: (() -> Void)? = nil,
        showsSwipeActions: Bool = false
    ) -> some View {
        modifier(
            TrackActionsModifier(
                track: track,
                onRemoveFromPlaylist: onRemoveFromPlaylist,
                showsSwipeActions: showsSwipeActions
            )
        )
    }

    func trackDeletionConfirmation(_ track: Track, isPresented: Binding<Bool>) -> some View {
        modifier(TrackDeletionModifier(track: track, isPresented: isPresented))
    }
}
