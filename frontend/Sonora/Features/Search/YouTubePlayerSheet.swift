import SwiftUI
import WebKit

/// Плеер для песен из YouTube: ограниченная версия нашего полноэкранного плеера.
///
/// Видео и звук отдаёт официальный встроенный плеер YouTube, а управляют им наши кнопки
/// и наша шкала перемотки. Песни можно листать — по списку, из которого плеер открыт.
/// Когда песня скачана на телефон, на этом же экране вместо плеера YouTube открывается
/// наш плеер — откуда бы экран ни был открыт.
///
/// Показывается через `.fullScreenCover`, поверх любых листов.
struct YouTubePlayerSheet: View {
    /// Список фиксируется при открытии: если родитель обновит подборку, пока экран открыт,
    /// играющая песня и кнопка «Скачать» не разъедутся.
    @State private var results: [SearchResult]
    /// С какой песни списка начать.
    @State private var startIndex: Int

    @Environment(\.dismiss) private var dismiss
    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(LibraryStore.self) private var library
    @Environment(SearchViewModel.self) private var search
    /// Скачанная песня, которая играет в нашем плеере на этом экране.
    @State private var nativeTrack: Track?
    @State private var switchError: String?
    @State private var switchTask: Task<Void, Never>?

    init(results: [SearchResult], startIndex: Int = 0) {
        _results = State(initialValue: results)
        _startIndex = State(initialValue: startIndex)
    }

    /// Песня из списка (подборки или выдачи): остальные песни списка можно листать.
    /// Песню с некорректным идентификатором не подменяем соседней — экран скажет,
    /// что видео недоступно.
    init(result: SearchResult, in queue: [SearchResult]) {
        let isListed = queue.contains { $0.id == result.id }
        let list = isListed && YouTubeVideoID.isValid(result.sourceID) ? queue : [result]
        self.init(results: list, startIndex: list.firstIndex { $0.id == result.id } ?? 0)
    }

    var body: some View {
        ZStack {
            if nativeTrack != nil {
                FullPlayerView(isPresented: closeBinding)
                    .transition(.opacity)
            } else {
                YouTubePlayerScreen(
                    results: results,
                    startIndex: startIndex,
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
        .onDisappear {
            switchTask?.cancel()
            // Экран мог закрыть и родитель — музыка из него не должна играть без экрана.
            if nativeTrack != nil {
                playback.pause()
            }
        }
    }

    /// Наш плеер на этом экране закрывается вместе с экраном, и музыка останавливается:
    /// экран могли открыть из листа, под которым мини-плеера не видно.
    private var closeBinding: Binding<Bool> {
        Binding(
            get: { true },
            set: { isPresented in
                guard !isPresented else { return }
                playback.pause()
                dismiss()
            }
        )
    }

    private func switchToNativePlayer(_ trackID: UUID) {
        // Повторное нажатие, пока песня открывается, второй раз её не запускает.
        guard switchTask == nil else { return }
        switchError = nil
        switchTask = Task {
            defer { switchTask = nil }
            do {
                let track = try await search.playableTrack(id: trackID, library: library)
                // Экран закрыли, пока шёл запрос, — музыку не включаем.
                guard !Task.isCancelled else { return }
                playback.play([track], startingAt: 0)
                nativeTrack = track
            } catch is CancellationError {
                return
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
    /// Насколько провести пальцем по видео вбок, чтобы переключить песню.
    static let trackSwipeDistance: CGFloat = 60
    static let seekStepSeconds: Double = 10
    static let videoAspectRatio: CGFloat = 16 / 9
    static let backgroundArtworkPixels: CGFloat = 600
    static let defaultBackground = Color(white: 0.16)
    /// Доля индикатора на работу сервера; остальное — сохранение на телефон.
    static let serverShareOfProgress = 0.7
    static let progressTick: Duration = .milliseconds(150)
    /// Сколько индикатор идёт от текущего значения до 100 %, когда песня готова.
    static let finishAnimationSeconds = 0.7

    @Environment(PhoneDownloadService.self) private var downloads
    @Environment(\.artworkCache) private var artworkCache
    @State private var youtube: YouTubeController
    @State private var backgroundColor = YouTubePlayerScreen.defaultBackground
    @State private var dragOffset: CGFloat = 0
    /// Песни, скачивание которых запущено на этом экране: только они превращают экран
    /// в наш плеер, когда готовы.
    @State private var requestedKeys: Set<String> = []
    @State private var displayedProgress = 0.0
    /// Песня, которая докачалась: индикатор доходит до 100 %, затем открывается наш плеер.
    @State private var finishingTrackID: UUID?

    init(
        results: [SearchResult],
        startIndex: Int,
        onClose: @escaping () -> Void,
        onOpenNativePlayer: @escaping (UUID) -> Void,
        switchError: String?
    ) {
        self.results = results
        self.onClose = onClose
        self.onOpenNativePlayer = onOpenNativePlayer
        self.switchError = switchError
        let playable = results.filter { YouTubeVideoID.isValid($0.sourceID) }
        let requested = results.indices.contains(startIndex) ? results[startIndex] : nil
        let playableIndex = requested.flatMap { item in
            playable.firstIndex { $0.id == item.id }
        } ?? 0
        _youtube = State(initialValue: YouTubeController(startIndex: playableIndex))
    }

    var body: some View {
        ZStack {
            background
            if playableResults.isEmpty {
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
        .task(id: activeDownloadKey) {
            await advanceProgress()
        }
        .task(id: finishingTrackID) {
            await finishDownload()
        }
        .onChange(of: currentResult?.id) {
            // Другая песня — свой индикатор. Скачивание прежней песни продолжается в фоне,
            // но экран уже не превращается из-за неё в наш плеер: пользователь слушает другое.
            displayedProgress = 0
            finishingTrackID = nil
            requestedKeys = []
        }
        .onChange(of: savedTrackID) { oldValue, newValue in
            guard oldValue == nil, let newValue, let key = currentResult?.importKey,
                  requestedKeys.contains(key)
            else {
                return
            }
            finishingTrackID = newValue
        }
        .onDisappear {
            youtube.stop()
        }
    }

    // MARK: - Содержимое

    private var content: some View {
        GeometryReader { geometry in
            let videoWidth = min(
                geometry.size.width - Spacing.large * 2,
                ArtworkSize.playerMaximum
            )
            VStack(spacing: Spacing.large) {
                header
                Spacer(minLength: 0)
                video(width: videoWidth)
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

    private func video(width: CGFloat) -> some View {
        YouTubeEmbedPlayer(
            videoIDs: playableResults.map(\.sourceID),
            startIndex: youtube.startIndex,
            controller: youtube
        )
        .frame(width: width, height: width / Self.videoAspectRatio)
        .overlay {
            // Своих кнопок у плеера YouTube нет: касание — пауза, свайп вбок — другая песня.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { youtube.togglePlayback() }
                .gesture(videoSwipeGesture)
                .accessibilityHidden(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: CornerRadius.xLarge, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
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
            Image(systemName: "play.rectangle.fill")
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
            if hasPlaylist {
                Text("\(currentIndex + 1) из \(playableResults.count)")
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
                label: hasPlaylist ? "Предыдущая песня" : "Назад на 10 секунд",
                action: goBack
            )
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
                label: hasPlaylist ? "Следующая песня" : "Вперёд на 10 секунд",
                action: goForward
            )
        }
        .buttonStyle(PressableButtonStyle())
        .sensoryFeedback(.selection, trigger: currentIndex)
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

    private func goBack() {
        if hasPlaylist {
            youtube.previousVideo()
        } else {
            youtube.seek(to: max(0, youtube.progress.elapsedSeconds - Self.seekStepSeconds))
        }
    }

    private func goForward() {
        if hasPlaylist {
            youtube.nextVideo()
        } else {
            youtube.seek(to: youtube.progress.elapsedSeconds + Self.seekStepSeconds)
        }
    }

    // MARK: - Скачивание

    @ViewBuilder
    private var downloadControl: some View {
        VStack(spacing: Spacing.xSmall) {
            if let result = currentResult {
                downloadButton(for: result)
            }
            if let message = errorMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
        }
    }

    @ViewBuilder
    private func downloadButton(for result: SearchResult) -> some View {
        let phase = downloads.phase(for: result)
        if isFinishing {
            progressCapsule("Готово")
        } else if case .saved(let trackID)? = phase {
            Button {
                onOpenNativePlayer(trackID)
            } label: {
                Label("Слушать в Sonora", systemImage: "play.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .glassButtonStyle()
            .controlSize(.large)
        } else if phase?.isActive == true {
            progressCapsule("Скачивание \(Int(displayedProgress * 100))%")
        } else {
            Button {
                requestedKeys.insert(result.importKey)
                displayedProgress = 0
                downloads.download(result)
            } label: {
                Label("Скачать на телефон", systemImage: "arrow.down.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .glassButtonStyle()
            .controlSize(.large)
        }
    }

    private func progressCapsule(_ title: String) -> some View {
        VStack(spacing: Spacing.xxSmall) {
            ProgressView(value: displayedProgress)
                .tint(.white)
            Text(title)
                .font(.subheadline.weight(.semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.small)
        .padding(.horizontal, Spacing.medium)
        .floatingGlassBackground(cornerRadius: CornerRadius.pill)
        .accessibilityElement(children: .combine)
    }

    /// Плавно ведёт индикатор к 95 %, пока песня скачивается.
    private func advanceProgress() async {
        guard activeDownloadKey != nil else { return }
        let start = Date()
        while !Task.isCancelled {
            let shown = DownloadProgressCurve.displayed(
                elapsedSeconds: Date().timeIntervalSince(start),
                realFraction: realFraction
            )
            withAnimation(.linear(duration: 0.15)) {
                displayedProgress = max(displayedProgress, shown)
            }
            do {
                try await Task.sleep(for: Self.progressTick)
            } catch {
                return
            }
        }
    }

    /// Песня готова: индикатор доходит до 100 %, и экран становится нашим плеером.
    ///
    /// Задача привязана к `finishingTrackID`: смена песни или закрытие экрана её отменяют.
    private func finishDownload() async {
        guard let trackID = finishingTrackID else { return }
        withAnimation(.easeOut(duration: Self.finishAnimationSeconds)) {
            displayedProgress = 1
        }
        do {
            try await Task.sleep(for: .seconds(Self.finishAnimationSeconds))
        } catch {
            return
        }
        guard finishingTrackID == trackID else { return }
        // YouTube замолкает сам, когда экран сменяется нашим плеером.
        onOpenNativePlayer(trackID)
    }

    /// «Готово» показывается, пока открывается наш плеер; если не открылся — снова кнопка.
    private var isFinishing: Bool {
        finishingTrackID != nil && switchError == nil
    }

    /// Настоящий прогресс, если он известен: обработка на сервере и сохранение на телефон.
    private var realFraction: Double? {
        guard let result = currentResult else { return nil }
        switch downloads.phase(for: result) {
        case .processing(let progress?)?:
            return Double(progress) / 100 * Self.serverShareOfProgress
        case .savingToPhone(let progress)?:
            let phoneShare = 1 - Self.serverShareOfProgress
            return Self.serverShareOfProgress + progress * phoneShare
        default:
            return nil
        }
    }

    private var activeDownloadKey: String? {
        guard let result = currentResult, downloads.phase(for: result)?.isActive == true else {
            return nil
        }
        return result.importKey
    }

    private var errorMessage: String? {
        if let switchError {
            return switchError
        }
        guard let result = currentResult else { return nil }
        if case .failed(let message)? = downloads.phase(for: result) {
            return message
        }
        return nil
    }

    private var savedTrackID: UUID? {
        guard let result = currentResult else { return nil }
        if case .saved(let trackID)? = downloads.phase(for: result) {
            return trackID
        }
        return nil
    }

    // MARK: - Состояние

    private var playableResults: [SearchResult] {
        results.filter { YouTubeVideoID.isValid($0.sourceID) }
    }

    private var hasPlaylist: Bool {
        playableResults.count > 1
    }

    private var currentIndex: Int {
        min(max(youtube.playlistIndex, 0), max(playableResults.count - 1, 0))
    }

    /// Песня, которая сейчас играет (в списке — по номеру видео в плеере YouTube).
    private var currentResult: SearchResult? {
        playableResults.isEmpty ? nil : playableResults[currentIndex]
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

    private var videoSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 20).onEnded { value in
            let horizontal = value.translation.width
            let vertical = value.translation.height
            let isSideSwipe = abs(horizontal) > abs(vertical)
                && abs(horizontal) > Self.trackSwipeDistance
            if isSideSwipe && hasPlaylist {
                if horizontal < 0 {
                    youtube.nextVideo()
                } else {
                    youtube.previousVideo()
                }
            } else if !isSideSwipe && vertical > Self.dismissDistance {
                onClose()
            }
        }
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
    /// С какого видео списка плеер начинает.
    let startIndex: Int
    var isPlaying = false
    var playlistIndex: Int

    init(startIndex: Int) {
        self.startIndex = startIndex
        playlistIndex = startIndex
    }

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
    let startIndex: Int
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
        let html = Self.html(videoIDs: videoIDs, startIndex: startIndex)
        webView.loadHTMLString(html, baseURL: Self.pageOrigin)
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
                index: values["index"] ?? Double(controller.startIndex)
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

    private static func html(videoIDs: [String], startIndex: Int) -> String {
        let origin = pageOrigin?.absoluteString ?? ""
        let player = playlistPlayer(videoIDs: videoIDs, startIndex: startIndex, origin: origin)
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
    /// Список песен загружается целиком, чтобы их можно было листать.
    private static func playlistPlayer(
        videoIDs: [String],
        startIndex: Int,
        origin: String
    ) -> String {
        let ids = videoIDs.map { "'\($0)'" }.joined(separator: ",")
        let start = min(max(startIndex, 0), videoIDs.count - 1)
        return """
        <div id="player"></div>
        <script>
          function onYouTubeIframeAPIReady() {
            window.player = new YT.Player('player', {
              width: '100%',
              height: '100%',
              videoId: '\(videoIDs[start])',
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
                    event.target.loadPlaylist([\(ids)], \(start));
                  }
                  setInterval(function () {
                    if (!window.player || !player.getCurrentTime) return;
                    const index = player.getPlaylistIndex ? player.getPlaylistIndex() : -1;
                    window.webkit.messageHandlers.playback.postMessage({
                      position: player.getCurrentTime() || 0,
                      duration: player.getDuration() || 0,
                      state: player.getPlayerState(),
                      index: index >= 0 ? index : \(start)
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
