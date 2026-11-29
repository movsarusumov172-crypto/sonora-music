import SwiftUI

/// Отступы приложения. Все размеры — от одной сетки 4 pt.
enum Spacing {
    static let xxSmall: CGFloat = 4
    static let xSmall: CGFloat = 8
    static let small: CGFloat = 12
    static let medium: CGFloat = 16
    static let large: CGFloat = 24
    static let xLarge: CGFloat = 32
}

enum CornerRadius {
    static let small: CGFloat = 6
    static let medium: CGFloat = 10
    static let large: CGFloat = 16
    static let xLarge: CGFloat = 22
}

/// Размеры обложек в точках.
enum ArtworkSize {
    static let row: CGFloat = 48
    static let miniPlayer: CGFloat = 42
    static let shelf: CGFloat = 148
    static let albumGrid: CGFloat = 170
    static let header: CGFloat = 220
    /// Большая обложка плеера ограничена, чтобы на iPad и в ландшафте не занимать весь экран.
    static let playerMaximum: CGFloat = 420
}

extension Animation {
    /// Основная пружина интерфейса: раскрытие плеера, смена состояний.
    static let sonoraSpring = Animation.spring(response: 0.42, dampingFraction: 0.86)
}
