import SwiftUI
import WebKit

/// Результат из YouTube во встроенном официальном плеере YouTube.
///
/// Видео и звук отдаёт сам YouTube через `youtube.com/embed`: приложение ничего не скачивает.
/// Плеер играет, пока открыт этот экран; в фоне его останавливает iOS.
struct YouTubePlayerSheet: View {
    let result: SearchResult

    /// Идентификатор видео YouTube: 11 символов из латиницы, цифр, «_» и «-».
    private static let videoIDLength = 11
    private static let videoIDCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
    )
    private static let playerAspectRatio: CGFloat = 16 / 9

    @Environment(\.dismiss) private var dismiss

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
    }

    @ViewBuilder
    private var content: some View {
        if let videoID = validVideoID {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.medium) {
                    YouTubeEmbedPlayer(videoID: videoID)
                        .aspectRatio(Self.playerAspectRatio, contentMode: .fit)
                        .clipShape(
                            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                        )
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

    private var details: some View {
        VStack(alignment: .leading, spacing: Spacing.xSmall) {
            Text(result.title)
                .font(.title3.bold())
            Text(result.artist)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let sourceURL = result.sourceURL.flatMap(URL.init(string:)) {
                Link(destination: sourceURL) {
                    Label("Открыть в YouTube", systemImage: "arrow.up.forward.app")
                }
                .glassButtonStyle()
                .padding(.top, Spacing.xSmall)
            }
        }
    }

    private var validVideoID: String? {
        let videoID = result.sourceID
        guard videoID.count == Self.videoIDLength,
              videoID.unicodeScalars.allSatisfy(Self.videoIDCharacters.contains)
        else {
            return nil
        }
        return videoID
    }
}

/// `WKWebView` со страницей, в которую встроен iframe плеера YouTube.
///
/// Встроенный плеер YouTube требует, чтобы страница сообщала, откуда она открыта
/// (Referer). Если загрузить адрес плеера напрямую, Referer нет и YouTube отвечает ошибкой
/// конфигурации плеера. Поэтому iframe кладётся в свою HTML-страницу с адресом
/// `https://<bundle id>`.
private struct YouTubeEmbedPlayer: UIViewRepresentable {
    let videoID: String

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsAirPlayForMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.loadHTMLString(Self.html(videoID: videoID), baseURL: Self.pageOrigin)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: ()) {
        // Закрытый экран не должен продолжать играть.
        webView.loadHTMLString("", baseURL: nil)
    }

    private static var pageOrigin: URL? {
        let bundleID = Bundle.main.bundleIdentifier ?? "dev.sonora.app"
        return URL(string: "https://\(bundleID.lowercased())")
    }

    private static func html(videoID: String) -> String {
        let origin = pageOrigin?.absoluteString ?? ""
        let parameters = "playsinline=1&autoplay=1&rel=0&origin=\(origin)"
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
        <iframe
          src="https://www.youtube.com/embed/\(videoID)?\(parameters)"
          allow="autoplay; encrypted-media; picture-in-picture; fullscreen"
          referrerpolicy="strict-origin-when-cross-origin"
          allowfullscreen>
        </iframe>
        </body>
        </html>
        """
    }
}
