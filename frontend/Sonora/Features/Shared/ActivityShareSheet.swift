import SwiftUI
import UIKit

/// Ссылка, которую показывает системное окно «Поделиться».
struct SharedLink: Identifiable {
    let url: URL

    var id: URL { url }
}

/// Системное окно «Поделиться» для ссылки, полученной с сервера по нажатию.
///
/// `ShareLink` здесь не подходит: ему адрес нужен заранее, а ссылка на плейлист появляется
/// только после запроса к серверу.
struct ActivityShareSheet: UIViewControllerRepresentable {
    let link: SharedLink

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [link.url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
