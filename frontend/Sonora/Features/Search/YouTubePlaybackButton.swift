import SwiftUI

/// Кнопка, которая открывает результат YouTube во встроенном официальном плеере.
///
/// Нажатие считается прослушиванием: профиль запоминает подборку, из которой открыли
/// песню, и язык песни. Из поиска подборки нет — остаётся только язык.
struct YouTubePlaybackButton<Content: View>: View {
    let result: SearchResult
    let categoryID: String?

    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(ListeningProfileStore.self) private var profile
    @State private var isPlayerPresented = false

    private let content: Content

    init(
        result: SearchResult,
        categoryID: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.result = result
        self.categoryID = categoryID
        self.content = content()
    }

    var body: some View {
        Button {
            openPlayer()
        } label: {
            content
        }
        .sheet(isPresented: $isPlayerPresented) {
            YouTubePlayerSheet(result: result)
        }
    }

    private func openPlayer() {
        // Два источника звука одновременно мешают: своя музыка встаёт на паузу.
        if playback.isPlaying {
            playback.pause()
        }
        profile.recordYouTubePlay(result, categoryID: categoryID)
        isPlayerPresented = true
    }
}
