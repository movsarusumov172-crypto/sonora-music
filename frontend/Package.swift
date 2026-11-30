// swift-tools-version: 6.0
import PackageDescription

// Пакет нужен только для проверки в CI на Linux: он собирает и тестирует
// платформенно-независимое ядро приложения (модели, API-клиент, очередь, импорт, медиатека).
// Само приложение собирается из Sonora.xcodeproj.
let package = Package(
    name: "SonoraCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    targets: [
        .target(
            name: "Sonora",
            path: "Sonora",
            exclude: ["Assets.xcassets"],
            sources: [
                "Models",
                "Networking",
                "Core/Formatting.swift",
                "Core/DownloadProgressCurve.swift",
                "Core/OfflineRetentionPolicy.swift",
                "Core/MusicEnergyAnalyzer.swift",
                "Core/GlowTimeline.swift",
                "Playback/QueueManager.swift",
                "Playback/PlaybackSync.swift",
                "Storage/DiskCachePolicy.swift",
                "Services/ImportService.swift",
                "Services/LibraryStore.swift",
                "Services/ListeningHistoryStore.swift",
                "Services/SearchHistoryStore.swift",
                "Services/DiscoverStore.swift",
                "Services/YouTubeMusicHomeStore.swift",
                "Services/ListeningProfileStore.swift",
                "Services/PersonalRecommendations.swift",
                "Features/Home/YouTubeQuickSearch.swift",
                "Features/Search/SearchViewModel.swift",
                "Features/Search/PlaylistTextParser.swift",
            ]
        ),
        .testTarget(
            name: "SonoraTests",
            dependencies: ["Sonora"],
            path: "SonoraTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
