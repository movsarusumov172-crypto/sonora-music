import SwiftUI
import WebKit

/// Результат из YouTube во встроенном официальном плеере YouTube.
///
/// Видео и звук отдаёт сам YouTube через `youtube.com/embed`: приложение ничего не скачивает.
/// Плеер играет, пока открыт этот экран; в фоне его останавливает iOS.
struct YouTubePlayerSheet: View {
    let results: [SearchResult]

    /// Идентификатор видео YouTube: 11 символов из латиницы, цифр, «_» и «-».
    private static let videoIDLength = 11
    private static let videoIDCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
    )
    private static let playerAspectRatio: CGFloat = 16 / 9

    @Environment(\.dismiss) private var dismiss
    @Environment(ImportService.self) private var imports
    @Environment(LibraryStore.self) private var library
    @Environment(SearchViewModel.self) private var search
    @Environment(OfflineStorageManager.self) private var offline
    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(\.expandPlayer) private var expandPlayer
    @State private var youtube = YouTubeController()
    @State private var savedTrack: Track?
    @State private var downloadRequested = false
    @State private var downloadError: String?
    @State private var isAddingToPlaylist = false

    init(result: SearchResult) {
        results = [result]
    }

    init(results: [SearchResult]) {
        self.results = results
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("YouTube")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Готово") { dismiss() }
                    }
                }
        }
        .presentationDragIndicator(.visible)
        .onAppear { playback.pause() }
        .task(id: importedTrackID) { await saveImportedTrack() }
        .onChange(of: savedTrack.map { track in
            offline.savedTracks.contains { $0.id == track.id }
        } ?? false) { _, isSaved in
            if isSaved { openFullPlayer() }
        }
        .sheet(isPresented: $isAddingToPlaylist) {
            if let savedTrack { AddToPlaylistSheet(track: savedTrack) }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !validVideoIDs.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.medium) {
                    YouTubeEmbedPlayer(videoIDs: validVideoIDs, controller: youtube)
                        .aspectRatio(Self.playerAspectRatio, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .aspectRatio(1, contentMode: .fit)
                        .background(.black)
                        .clipShape(
                            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                        )
                    playbackControls
                    details
                }
                .padding(Spacing.medium)
            }
        } else {
            ContentUnavailableView(
                "Видео недоступно",
                systemImage: "exclamationmark.triangle",
                description: Text("У результата нет корректного идентификатора видео YouTube.")
            )
        }
    }

    private var playbackControls: some View {
        VStack(spacing: Spacing.small) {
            Slider(
                value: Binding(
                    get: { min(youtube.position, max(youtube.duration, 1)) },
                    set: { youtube.seek(to: $0) }
                ),
                in: 0...max(youtube.duration, 1)
            )
            .disabled(youtube.duration <= 0)
            HStack {
                Text(PlaybackTimeFormatter.string(from: youtube.position))
                Spacer()
                Text(PlaybackTimeFormatter.string(from: youtube.duration))
            }
            .font(.caption.monospacedDigit())
            HStack {
                Spacer()
                Button { youtube.seek(to: max(0, youtube.position - 10)) } label: {
                    Image(systemName: "gobackward.10")
                }
                .accessibilityLabel("Назад на 10 секунд")
                Button { youtube.togglePlayback() } label: {
                    Image(systemName: youtube.isPlaying ? "pause.fill" : "play.fill")
                }
                .accessibilityLabel(youtube.isPlaying ? "Пауза" : "Воспроизвести")
                Button { youtube.seek(to: min(youtube.duration, youtube.position + 10)) } label: {
                    Image(systemName: "goforward.10")
                }
                .accessibilityLabel("Вперёд на 10 секунд")
                Spacer()
            }
            .font(.title2)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Spacing.xSmall) {
            Text(results.first?.title ?? "Видео YouTube")
                .font(.title3.bold())
            Text(results.first?.artist ?? "")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if results.count > 1 {
                Text("Выбрано видео: \(validVideoIDs.count)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let result = results.first, results.count == 1 {
                Button {
                    downloadRequested = true
                    if let savedTrack {
                        if offline.isSaved(savedTrack.id) {
                            openFullPlayer()
                        } else {
                            offline.download(savedTrack)
                        }
                    } else {
                        imports.startImport(result)
                    }
                } label: {
                    Label("Скачать на телефон", systemImage: "arrow.down.circle")
                }
                if let phase = imports.phase(for: result) {
                    switch phase {
                    case .requesting, .queued: Text("В очереди")
                    case .processing(let progress):
                        Text(progress.map { "Обработка: \($0)%" } ?? "Обработка")
                    case .failed(let message): Text(message).foregroundStyle(.red)
                    case .completed: EmptyView()
                    }
                }
                if let savedTrack, let state = offline.downloads[savedTrack.id] {
                    switch state {
                    case .downloading(let progress):
                        ProgressView("Сохранение на телефон", value: progress)
                    case .failed(let message):
                        Text(message).foregroundStyle(.red)
                    }
                }
                if savedTrack != nil {
                    Button("Добавить в плейлист") { isAddingToPlaylist = true }
                }
                if let downloadError { Text(downloadError).foregroundStyle(.red) }
            }
            if let sourceURL = results.first?.sourceURL.flatMap(URL.init(string:)) {
                Link(destination: sourceURL) {
                    Label("Открыть в YouTube", systemImage: "arrow.up.forward.app")
                }
                .glassButtonStyle()
                .padding(.top, Spacing.xSmall)
            }
        }
    }

    private var importedTrackID: UUID? {
        guard let result = results.first else { return nil }
        if result.availableLocally { return result.trackID }
        if case .completed(let trackID)? = imports.phase(for: result) { return trackID }
        return nil
    }

    private func saveImportedTrack() async {
        guard let trackID = importedTrackID else { return }
        do {
            let track = try await search.playableTrack(id: trackID, library: library)
            savedTrack = track
            if downloadRequested {
                if offline.isSaved(track.id) {
                    openFullPlayer()
                } else {
                    offline.download(track)
                }
            }
        } catch {
            downloadError = error.localizedDescription
        }
    }

    private func openFullPlayer() {
        guard downloadRequested, let savedTrack, offline.isSaved(savedTrack.id) else { return }
        downloadRequested = false
        youtube.stop()
        playback.play([savedTrack], startingAt: 0)
        dismiss()
        Task { @MainActor in
            await Task.yield()
            expandPlayer()
        }
    }

    private var validVideoIDs: [String] {
        results.compactMap { result in
            let videoID = result.sourceID
            guard videoID.count == Self.videoIDLength,
                  videoID.unicodeScalars.allSatisfy(Self.videoIDCharacters.contains)
            else {
                return nil
            }
            return videoID
        }
    }
}

/// `WKWebView` со страницей, в которую встроен iframe плеера YouTube.
///
/// Встроенный плеер YouTube требует, чтобы страница сообщала, откуда она открыта
/// (Referer). Если загрузить адрес плеера напрямую, Referer нет и YouTube отвечает ошибкой
/// конфигурации плеера. Поэтому iframe кладётся в свою HTML-страницу с адресом
/// `https://<bundle id>`.
@MainActor
@Observable
private final class YouTubeController {
    weak var webView: WKWebView?
    var position: Double = 0
    var duration: Double = 0
    var isPlaying = false

    func togglePlayback() {
        execute(isPlaying ? "pauseVideo()" : "playVideo()")
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        execute("seekTo(\(max(0, seconds)), true)")
    }

    func stop() { execute("stopVideo()") }

    private func execute(_ command: String) {
        webView?.evaluateJavaScript("if (window.player) { player.\(command); }")
    }
}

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
        init(controller: YouTubeController) { self.controller = controller }
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard let values = message.body as? [String: Double] else { return }
            controller.position = values["position"] ?? 0
            controller.duration = values["duration"] ?? 0
            controller.isPlaying = values["state"] == 1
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
                rel: 0,
                origin: '\(origin)'
              },
              events: {
                onReady: function (event) {
                  event.target.loadPlaylist([\(ids)], 0);
                  setInterval(function () {
                    if (!window.player || !player.getCurrentTime) return;
                    window.webkit.messageHandlers.playback.postMessage({
                      position: player.getCurrentTime() || 0,
                      duration: player.getDuration() || 0,
                      state: player.getPlayerState()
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
