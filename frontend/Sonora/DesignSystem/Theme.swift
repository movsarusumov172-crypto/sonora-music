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

/// Скругления в духе iOS 26: крупнее, чем в прежних версиях системы.
enum CornerRadius {
    static let small: CGFloat = 8
    static let medium: CGFloat = 14
    static let large: CGFloat = 22
    static let xLarge: CGFloat = 28
    /// Радиус больше половины высоты любой плашки — получается капсула.
    static let pill: CGFloat = 999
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

extension View {
    /// Плавающий элемент поверх содержимого: системное стекло Liquid Glass на iOS 26+,
    /// материал на более старых версиях.
    @ViewBuilder
    func floatingGlassBackground(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.thinMaterial, in: shape)
        }
    }

    /// Вторичные кнопки: системный стиль `.glass` на iOS 26+, `.bordered` раньше.
    @ViewBuilder
    func glassButtonStyle() -> some View {
        if #available(iOS 26.0, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }
}

extension Animation {
    /// Основная пружина интерфейса: раскрытие плеера, смена состояний.
    static let sonoraSpring = Animation.spring(response: 0.42, dampingFraction: 0.86)
}
