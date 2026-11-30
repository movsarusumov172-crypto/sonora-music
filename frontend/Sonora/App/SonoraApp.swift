import SwiftUI

@main
struct SonoraApp: App {
    @State private var dependencies = SonoraApp.makeDependencies()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .injectDependencies(dependencies)
                .task {
                    await dependencies.start()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                dependencies.playback.handleAppDidEnterBackground()
            } else if phase == .active {
                Task { await dependencies.cleanUnusedDownloads() }
            }
        }
    }

    private static func makeDependencies() -> AppDependencies {
        #if DEBUG
        // Для разработки без сервера: схема запуска с аргументом -UseMockAPI.
        if ProcessInfo.processInfo.arguments.contains("-UseMockAPI") {
            return .mock()
        }
        #endif
        return .live()
    }
}

private struct AppDependenciesEnvironmentKey: EnvironmentKey {
    static let defaultValue: AppDependencies? = nil
}

extension EnvironmentValues {
    /// Для действий, которые затрагивают несколько сервисов сразу (смена сервера, очистка кеша).
    var appDependencies: AppDependencies? {
        get { self[AppDependenciesEnvironmentKey.self] }
        set { self[AppDependenciesEnvironmentKey.self] = newValue }
    }
}

extension View {
    /// Передаёт сервисы экранам. Каждый — один на всё приложение.
    func injectDependencies(_ dependencies: AppDependencies) -> some View {
        environment(dependencies.settings)
            .environment(dependencies.library)
            .environment(dependencies.imports)
            .environment(dependencies.history)
            .environment(dependencies.offline)
            .environment(dependencies.playback)
            .environment(dependencies.network)
            .environment(dependencies.home)
            .environment(dependencies.search)
            .environment(dependencies.settingsModel)
            .environment(dependencies.discover)
            .environment(dependencies.phoneDownloads)
            .environment(dependencies.listeningProfile)
            .environment(dependencies.personalRecommendations)
            .environment(dependencies.quickSearch)
            .environment(dependencies.youtubeMusic)
            .environment(dependencies.homeAudio)
            .environment(\.artworkCache, dependencies.artworkCache)
            .environment(\.appDependencies, dependencies)
    }
}
