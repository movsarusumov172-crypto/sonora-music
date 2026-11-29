#if DEBUG
import SwiftUI

/// Общие зависимости для Preview на данных `MockAPIClient`.
@MainActor
enum PreviewDependencies {
    static let shared: AppDependencies = {
        let dependencies = AppDependencies.mock()
        Task { await dependencies.library.refresh() }
        return dependencies
    }()
}

extension View {
    func previewEnvironment() -> some View {
        injectDependencies(PreviewDependencies.shared)
    }
}

#Preview("Главная") {
    HomeView(onOpenSettings: {})
        .previewEnvironment()
}

#Preview("Поиск") {
    SearchView()
        .previewEnvironment()
}

#Preview("Медиатека") {
    LibraryView()
        .previewEnvironment()
}

#Preview("Настройки") {
    SettingsView()
        .previewEnvironment()
}

#Preview("Строка трека") {
    List {
        ForEach(PreviewFixtures.tracks.prefix(3)) { track in
            TrackRow(track: track)
        }
    }
    .previewEnvironment()
}
#endif
