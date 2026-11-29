import SwiftUI
import WebKit

struct YouTubePlayerSheet: View {
    let videoID: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            if let url = playerURL {
                YouTubeWebPlayer(url: url)
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle("YouTube")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Готово") { dismiss() }
                        }
                    }
            } else {
                ContentUnavailableView("Видео недоступно", systemImage: "exclamationmark.triangle")
            }
        }
    }

    /// Идентификатор видео YouTube: 11 символов из латиницы, цифр, «_» и «-».
    private static let videoIDLength = 11
    private static let videoIDCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
    )

    private var playerURL: URL? {
        let allowed = Self.videoIDCharacters
        guard videoID.count == Self.videoIDLength,
              videoID.unicodeScalars.allSatisfy(allowed.contains)
        else {
            return nil
        }
        return URL(string: "https://www.youtube.com/embed/\(videoID)")
    }
}

private struct YouTubeWebPlayer: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}
}
