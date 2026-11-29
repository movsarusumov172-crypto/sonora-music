import SwiftUI
import WebKit

/// Плеер для песен из YouTube: ограниченная версия нашего полноэкранного плеера.
///
/// Видео и звук отдаёт официальный встроенный плеер YouTube, а управляют им наши кнопки
/// и наша шкала перемотки. Когда песня скачана на телефон, на этом же экране вместо
/// плеера YouTube открывается наш плеер — откуда бы экран ни был открыт.
///
/// Показывается через `.fullScreenCover`, поверх любых листов.
struct YouTubePlayerSheet: View {
    let results: [SearchResult]

    @Environment(\.dismiss) private var dismiss
    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(PhoneDownloadService.self) private var downloads
    @Environment(LibraryStore.self) private var library
    @Environment(SearchViewModel.self) private var search
    /// Скачанная песня, которая играет в нашем плеере на этом экране.
    @State private var nativeTrack: Track?
    @State private var switchError: String?

    init(result: SearchResult) {
        results = [result]
    }

    init(results: [SearchResult]) {
        self.results = results
    }

    var body: some View {
        ZStack {
            if nativeTrack != nil {
                FullPlayerView(isPresented: closeBinding)
                    .transition(.opacity)
            } else {
                YouTubePlayerScreen(
                    results: results,
                    onClose: { dismiss() },
                    onOpenNativePlayer: { trackID in switchToNativePlayer(trackID) },
                    switchError: switchError
                )
                .transition(.opacity)
            }
        }
        .animation(.sonoraSpring, value: nativeTrack?.id)
        .onAppear {
            // Два источника звука одновременно мешают: своя музыка встаёт на паузу.
            playback.pause()
        }
    }

    /// Наш плеер закрывается свайпом вниз или кнопкой — вместе с этим экраном.
    private var closeBinding: Binding<Bool> {
        Binding(
            get: { true },
            set: { isPresented in
                if !isPresented {
                    dismiss()
                }
            }
        )
    }

    private func switchToNativePlayer(_ trackID: UUID) {
        Task {
            do {
                let track = try await search.playableTrack(id: trackID, library: library)
                playback.play([track], startingAt: 0)
                nativeTrack = track
            } catch {
                switchError = "Не удалось открыть скачанную песню: \(error.localizedDescription)"
            }
        }
    }
}

/// Экран встроенного плеера YouTube в стиле нашего полноэкранного плеера.
private struct YouTubePlayerScreen: View {
    let results: [SearchResult]
    let onClose: () -> Void
    let onOpenNativePlayer: (UUID) -> Void
    let switchError: String?

    static let dismissDistance: CGFloat = 140
    static let dismissPredictedDistance: CGFloat = 320
    static let seekStepSeconds: Double = 10
    static let videoAspectRatio: CGFloat = 16 / 9
    static let backgroundArtworkPixels: CGFloat = 600
    static let defaultBackground = Color(white: 0.16)

    @Environment(PhoneDownloadService.self) private var downloads
    @Environment(\.artworkCache) private var artworkCache
    @State private var youtube = YouTubeController()
    @State private var backgroundColor = YouTubePlayerScreen.defaultBackground
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        ZStack {
            background
            if validVideoIDs.isEmpty {
                ContentUnavailableView(
                    "Видео недоступно",
                    systemImage: "exclamationmark.triangle",
                    description: Text("У результата нет корректного идентификатора видео YouTube.")
                )
            } else {
                content
            }
        }
        .environment(\.colorScheme, .dark)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .offset(y: dragOffset)
        .gesture(dismissGesture)
        .accessibilityAction(.escape, onClose)
        .task(id: currentResult?.id) {
            await updateBackground()
        }
        .onChange(of: savedTrackID) { oldValue, newValue in
            // Песня докачалась, пока экран открыт, — продолжаем в нашем плеере.
            if oldValue == nil, let newValue {
                youtube.stop()
                onOpenNativePlayer(newValue)
            }
        }
    }

    // MARK: - Содержимое

    private var content: some View {
        GeometryReader { geometry in
            let videoWidth = min(geometry.size.width - Spacing.large * 2, ArtworkSize.playerMaximum)
            VStack(spacing: Spacing.large) {
                header
                Spacer(minLength: 0)
                YouTubeEmbedPlayer(videoIDs: validVideoIDs, controller: youtube)
                    .frame(width: videoWidth, height: videoWidth / Self.videoAspectRatio)
                    .clipShape(
                        RoundedRectangle(cornerRadius: CornerRadius.xLarge, style: .continuous)
                    )
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
                Spacer(minLength: 0)
                titleBlock
                SeekBar(progress: youtube.progress) { seconds in
                    youtube.seek(to: seconds)
                }
                transportControls
                downloadControl
            }
            .padding(.horizontal, Spacing.large)
            .padding(.bottom, Spacing.medium)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .foregroundStyle(.white)
    }

    private var header: some View {
        HStack {
            Button(action: onClose) {
                Image(systemName: "chevron.down")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Закрыть плеер")
            Spacer()
            Capsule()
                .fill(.white.opacity(0.35))
                .frame(width: 40, height: 5)
                .accessibilityHidden(true)
            Spacer()
            Label("YouTube", systemImage: "play.rectangle.fill")
                .labelStyle(.iconOnly)
                .font(.title3)
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 44, height: 44)
                .accessibilityLabel("Воспроизведение через YouTube")
        }
        .padding(.top, Spacing.xSmall)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: Spacing.xxSmall) {
            Text(currentResult?.title ?? "Видео YouTube")
                .font(.title2.bold())
                .lineLimit(2)
            Text(currentResult?.artist ?? "")
                .font(.title3)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
            if results.count > 1 {
                Text("\(youtube.playlistIndex + 1) из \(results.count)")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var transportControls: some View {
        HStack(spacing: Spacing.xLarge) {
            transportButton(
                systemImage: hasPlaylist ? "backward.fill" : "gobackward.10",
                label: hasPlaylist ? "Предыдущее видео" : "Назад на 10 секунд"
            ) {
                if hasPlaylist {
                    youtube.previousVideo()
                } else {
                    youtube.seek(to: max(0, youtube.progress.elapsedSeconds - Self.seekStepSeconds))
                }
            }
            Button {
                youtube.togglePlayback()
            } label: {
                Image(systemName: youtube.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 76, height: 76)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(youtube.isPlaying ? "Пауза" : "Воспроизвести")
            .sensoryFeedback(.impact(weight: .light), trigger: youtube.isPlaying)
            transportButton(
                systemImage: hasPlaylist ? "forward.fill" : "goforward.10",
                label: hasPlaylist ? "Следующее видео" : "Вперёд на 10 секунд"
            ) {
                if hasPlaylist {
                    youtube.nextVideo()
                } else {
                    youtube.seek(to: youtube.progress.elapsedSeconds + Self.seekStepSeconds)
                }
            }
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func transportButton(
        systemImage: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title)
                .frame(width: 56, height: 56)
        }
        .accessibilityLabel(label)
    }

    // MARK: - Скачивание

    @ViewBuilder
    private var downloadControl: some View {
        VStack(spacing: Spacing.xSmall) {
            if let result = currentResult {
                downloadButton(for: result)
            }
            if let message = statusMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(isError ? Color.red : Color.white.opacity(0.7))
                    .multilineTextAlignment(.center)
            }
        }
    }

    @ViewBuilder
    private func downloadButton(for result: SearchResult) -> some View {
        switch downloads.phase(for: result) {
        case .saved(let trackID)?:
            Button {
                youtube.stop()
                onOpenNativePlayer(trackID)
            } label: {
                Label("Слушать в Sonora", systemImage: "play.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .glassButtonStyle()
            .controlSize(.large)
        case .preparing?, .processing?:
            progressCapsule("Сервер скачивает песню…", progress: nil)
        case .savingToPhone(let progress)?:
            progressCapsule("Сохранение на телефон", progress: progress)
        case .failed?, nil:
            Button {
                downloads.download(result)
            } label: {
                Label("Скачать на телефон", systemImage: "arrow.down.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .glassButtonStyle()
            .controlSize(.large)
        }
    }

    private func progressCapsule(_ title: String, progress: Double?) -> some View {
        VStack(spacing: Spacing.xxSmall) {
            if let progress {
                ProgressView(value: progress)
                    .tint(.white)
            } else {
                ProgressView()
                    .tint(.white)
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.small)
        .floatingGlassBackground(cornerRadius: CornerRadius.pill)
        .accessibilityElement(children: .combine)
    }

    private var statusMessage: String? {
        if let switchError {
            return switchError
        }
        guard let result = currentResult else { return nil }
        switch downloads.phase(for: result) {
        case .processing(let progress?)?:
            return "Обработка на сервере: \(progress)%"
        case .failed(let message)?:
            return message
        default:
            return nil
        }
    }

    private var isError: Bool {
        if switchError != nil {
            return true
        }
        guard let result = currentResult else { return false }
        if case .failed? = downloads.phase(for: result) {
            return true
        }
        return false
    }

    private var savedTrackID: UUID? {
        guard let result = currentResult else { return nil }
        if case .saved(let trackID)? = downloads.phase(for: result) {
            return trackID
        }
        return nil
    }

    // MARK: - Состояние

    private var hasPlaylist: Bool {
        validVideoIDs.count > 1
    }

    /// Результат, который сейчас играет (в плейлисте — по номеру видео).
    private var currentResult: SearchResult? {
        let playable = results.filter { YouTubeVideoID.isValid($0.sourceID) }
        guard !playable.isEmpty else { return nil }
        let index = min(max(youtube.playlistIndex, 0), playable.count - 1)
        return playable[index]
    }

    private var validVideoIDs: [String] {
        results.map(\.sourceID).filter(YouTubeVideoID.isValid)
    }

    private var background: some View {
        ZStack {
            backgroundColor
            LinearGradient(
                colors: [.clear, .black.opacity(0.45)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: backgroundColor)
    }

    private func updateBackground() async {
        guard let result = currentResult, let artworkCache else { return }
        let image = await artworkCache.image(
            for: .searchResult(result.id),
            url: result.artworkURL.flatMap(URL.init(string:)),
            maxPixelSize: Self.backgroundArtworkPixels
        )
        guard let image else {
            backgroundColor = Self.defaultBackground
            return
        }
        let color = await Task.detached(priority: .utility) {
            ArtworkColorExtractor.backgroundColor(for: image)
        }.value
        guard !Task.isCancelled else { return }
        backgroundColor = color.map(Color.init(uiColor:)) ?? Self.defaultBackground
    }

    private var dismissGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                dragOffset = max(value.translation.height, 0)
            }
            .onEnded { value in
                let shouldClose = value.translation.height > Self.dismissDistance
                    || value.predictedEndTranslation.height > Self.dismissPredictedDistance
                if shouldClose {
                    onClose()
                }
                withAnimation(.sonoraSpring) {
                    dragOffset = 0
                }
            }
    }
}

/// Идентификатор видео YouTube: 11 символов из латиницы, цифр, «_» и «-».
enum YouTubeVideoID {
    static let length = 11
    static let allowedCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
    )

    static func isValid(_ value: String) -> Bool {
        value.count == length && value.unicodeScalars.allSatisfy(allowedCharacters.contains)
    }
}

/// Управление встроенным плеером YouTube через его JavaScript API.
@MainActor
@Observable
private final class YouTubeController {
    weak var webView: WKWebView?
    /// Позиция в том же виде, что у нашего плеера, — для общей шкалы перемотки.
    let progress = PlaybackProgress()
    var isPlaying = false
    var playlistIndex = 0

    func apply(position: Double, duration: Double, state: Double, index: Double) {
        progress.elapsedSeconds = position
        progress.durationSeconds = duration
        // 1 — «играет» в YouTube IFrame API.
        isPlaying = state == 1
        playlistIndex = Int(index)
    }

    func togglePlayback() {
        execute(isPlaying ? "pauseVideo()" : "playVideo()")
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        progress.elapsedSeconds = max(0, seconds)
        execute("seekTo(\(max(0, seconds)), true)")
    }

    func nextVideo() { execute("nextVideo()") }
    func previousVideo() { execute("previousVideo()") }
    func stop() { execute("stopVideo()") }

    private func execute(_ command: String) {
        webView?.evaluateJavaScript("if (window.player) { player.\(command); }")
    }
}

/// `WKWebView` со страницей, в которую встроен плеер YouTube.
///
/// Встроенный плеер YouTube требует, чтобы страница сообщала, откуда она открыта
/// (Referer). Если загрузить адрес плеера напрямую, Referer нет и YouTube отвечает ошибкой
/// конфигурации плеера. Поэтому плеер кладётся в свою HTML-страницу с адресом
/// `https://<bundle id>`.
private struct YouTubeEmbedPlayer: UIViewRepresentable {
    let videoIDs: [String]
    let controller: YouTubeController

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "playback")
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsAirPlayForMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: configuration)
        controller.webView = webView
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.loadHTMLString(Self.html(videoIDs: videoIDs), baseURL: Self.pageOrigin)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        let controller: YouTubeController

        init(controller: YouTubeController) {
            self.controller = controller
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard let values = message.body as? [String: Double] else { return }
            controller.apply(
                position: values["position"] ?? 0,
                duration: values["duration"] ?? 0,
                state: values["state"] ?? 0,
                index: values["index"] ?? 0
            )
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        // Закрытый экран не должен продолжать играть.
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "playback")
        webView.loadHTMLString("", baseURL: nil)
    }

    private static var pageOrigin: URL? {
        let bundleID = Bundle.main.bundleIdentifier ?? "dev.sonora.app"
        return URL(string: "https://\(bundleID.lowercased())")
    }

    private static func html(videoIDs: [String]) -> String {
        let origin = pageOrigin?.absoluteString ?? ""
        let player = playlistPlayer(videoIDs: videoIDs, origin: origin)
        return """
        <!doctype html>
        <html>
        <head>
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
        <style>
          html,
          body {
            margin: 0;
            height: 100%;
            background: #000;
          }

          iframe {
            position: absolute;
            inset: 0;
            width: 100%;
            height: 100%;
            border: 0;
          }
        </style>
        </head>
        <body>
        \(player)
        </body>
        </html>
        """
    }

    /// Плеер YouTube IFrame API без своих кнопок: управление — нашими кнопками.
    private static func playlistPlayer(videoIDs: [String], origin: String) -> String {
        let ids = videoIDs.map { "'\($0)'" }.joined(separator: ",")
        return """
        <div id="player"></div>
        <script>
          function onYouTubeIframeAPIReady() {
            window.player = new YT.Player('player', {
              width: '100%',
              height: '100%',
              videoId: '\(videoIDs[0])',
              playerVars: {
                playsinline: 1,
                autoplay: 1,
                controls: 0,
                rel: 0,
                origin: '\(origin)'
              },
              events: {
                onReady: function (event) {
                  if (\(videoIDs.count) > 1) {
                    event.target.loadPlaylist([\(ids)], 0);
                  }
                  setInterval(function () {
                    if (!window.player || !player.getCurrentTime) return;
                    window.webkit.messageHandlers.playback.postMessage({
                      position: player.getCurrentTime() || 0,
                      duration: player.getDuration() || 0,
                      state: player.getPlayerState(),
                      index: player.getPlaylistIndex ? Math.max(player.getPlaylistIndex(), 0) : 0
                    });
                  }, 500);
                }
              }
            });
          }
          const script = document.createElement('script');
          script.src = 'https://www.youtube.com/iframe_api';
          document.head.appendChild(script);
        </script>
        """
    }
}
