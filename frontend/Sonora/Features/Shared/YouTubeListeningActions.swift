import SwiftUI

private struct PresentsPlayerModallyKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Экран открыт листом: корневой плеер под ним не виден, поэтому наш плеер нужно
    /// показывать поверх листа.
    var presentsPlayerModally: Bool {
        get { self[PresentsPlayerModallyKey.self] }
        set { self[PresentsPlayerModallyKey.self] = newValue }
    }
}

/// Запуск песен YouTube в нашем плеере: звук идёт с сервера, видео не грузится.
@MainActor
enum YouTubeListeningAction {
    /// Ставит в очередь песни YouTube из списка и включает выбранную.
    ///
    /// - Returns: `false`, если песню нельзя слушать звуком (нет корректного ID видео).
    @discardableResult
    static func play(
        _ result: SearchResult,
        in queue: [SearchResult],
        playback: AudioPlaybackManager
    ) -> Bool {
        let list = queue.contains { $0.id == result.id } ? queue : [result]
        let tracks = YouTubeListening.tracks(for: list)
        guard let index = tracks.firstIndex(where: { $0.youtubeVideoID == result.sourceID }) else {
            return false
        }
        playback.play(tracks, startingAt: index)
        return true
    }
}

/// Наш полноэкранный плеер поверх листа. При закрытии музыка встаёт на паузу:
/// мини-плеера под листом не видно, и остановить её было бы нечем.
private struct ModalNowPlayingModifier: ViewModifier {
    @Binding var isPresented: Bool

    @Environment(AudioPlaybackManager.self) private var playback

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $isPresented) {
            FullPlayerView(isPresented: closeBinding)
        }
    }

    private var closeBinding: Binding<Bool> {
        Binding(
            get: { isPresented },
            set: { isShown in
                guard !isShown else { return }
                playback.pause()
                isPresented = false
            }
        )
    }
}

extension View {
    func modalNowPlaying(isPresented: Binding<Bool>) -> some View {
        modifier(ModalNowPlayingModifier(isPresented: isPresented))
    }
}
