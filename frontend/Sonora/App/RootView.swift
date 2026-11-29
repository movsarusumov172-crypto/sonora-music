import SwiftUI

enum AppTab: Hashable {
    case home
    case search
    case library
    case settings
}

private struct ExpandPlayerKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    /// Развернуть полноэкранный плеер из вложенного экрана — например, со страницы песни.
    var expandPlayer: () -> Void {
        get { self[ExpandPlayerKey.self] }
        set { self[ExpandPlayerKey.self] = newValue }
    }
}

/// Нижняя панель с четырьмя разделами, мини-плеер над ней и полноэкранный плеер поверх.
struct RootView: View {
    static let bannerLifetime: Duration = .seconds(6)

    @Environment(SettingsStore.self) private var settings
    @Environment(NetworkMonitor.self) private var network
    @Environment(LibraryStore.self) private var library
    @Environment(AudioPlaybackManager.self) private var playback
    @State private var selectedTab: AppTab = .home
    @State private var isPlayerExpanded = false

    var body: some View {
        ZStack {
            tabs
            if isPlayerExpanded {
                FullPlayerView(isPresented: $isPlayerExpanded)
                    .transition(.move(edge: .bottom))
                    .zIndex(1)
            }
        }
        .animation(.sonoraSpring, value: isPlayerExpanded)
        .animation(.sonoraSpring, value: playback.currentTrack == nil)
        .overlay(alignment: .top) {
            banners
        }
        .preferredColorScheme(settings.theme.colorScheme)
        .task(id: library.actionError) {
            await hideActionErrorLater()
        }
    }

    private var tabs: some View {
        TabView(selection: $selectedTab) {
            HomeView(onOpenSettings: { selectedTab = .settings })
                .miniPlayerInset(onExpand: expandPlayer)
                .tabItem { Label("Главная", systemImage: "house.fill") }
                .tag(AppTab.home)
            SearchView()
                .miniPlayerInset(onExpand: expandPlayer)
                .tabItem { Label("Поиск", systemImage: "magnifyingglass") }
                .tag(AppTab.search)
            LibraryView()
                .miniPlayerInset(onExpand: expandPlayer)
                .tabItem { Label("Медиатека", systemImage: "square.stack.fill") }
                .tag(AppTab.library)
            SettingsView()
                .miniPlayerInset(onExpand: expandPlayer)
                .tabItem { Label("Настройки", systemImage: "gearshape.fill") }
                .tag(AppTab.settings)
        }
        .systemMiniPlayer(onExpand: expandPlayer)
        .environment(\.expandPlayer, expandPlayer)
    }

    private var banners: some View {
        VStack(spacing: Spacing.xSmall) {
            if !network.isConnected {
                OfflineBanner()
            }
            if let actionError = library.actionError {
                ErrorBanner(message: actionError, onDismiss: { library.actionError = nil })
            }
            if !isPlayerExpanded, let playbackError = playback.errorMessage {
                ErrorBanner(
                    message: playbackError,
                    onRetry: { playback.resume() },
                    onDismiss: { playback.errorMessage = nil }
                )
            }
        }
        .padding(.top, Spacing.xxSmall)
        .animation(.easeInOut, value: network.isConnected)
    }

    private func expandPlayer() {
        isPlayerExpanded = true
    }

    private func hideActionErrorLater() async {
        guard library.actionError != nil else { return }
        do {
            try await Task.sleep(for: Self.bannerLifetime)
        } catch {
            return
        }
        library.actionError = nil
    }
}
