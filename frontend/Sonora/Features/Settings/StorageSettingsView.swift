import SwiftUI

/// Место на устройстве и на сервере, очистка кеша и офлайн-файлы.
struct StorageSettingsView: View {
    @Environment(SettingsViewModel.self) private var model
    @Environment(OfflineStorageManager.self) private var offline
    @Environment(HomeAudioCache.self) private var homeAudio
    @Environment(\.appDependencies) private var dependencies
    @State private var isConfirmingCacheClear = false
    @State private var isConfirmingOfflineRemoval = false
    @State private var cacheError: String?

    var body: some View {
        Form {
            deviceSection
            serverSection
            if let storageWarning = dependencies?.storageWarning {
                Section {
                    Label(storageWarning, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
        }
        .navigationTitle("Хранилище")
        .task {
            await model.loadLocalUsage()
            await model.loadServerStorage()
        }
        .refreshable {
            await model.loadLocalUsage()
            await model.loadServerStorage()
        }
        .confirmationDialog(
            "Очистить кеш обложек и медиатеки?",
            isPresented: $isConfirmingCacheClear,
            titleVisibility: .visible
        ) {
            Button("Очистить кеш", role: .destructive) {
                clearCache()
            }
        } message: {
            Text("Сохранённые на устройство песни останутся. Обложки загрузятся заново.")
        }
        .confirmationDialog(
            "Удалить все офлайн-песни?",
            isPresented: $isConfirmingOfflineRemoval,
            titleVisibility: .visible
        ) {
            Button("Удалить офлайн-песни", role: .destructive) {
                offline.removeAll()
            }
        } message: {
            Text("Песни останутся на сервере, но без сети играть не будут.")
        }
    }

    private var deviceSection: some View {
        Section {
            LabeledContent("Офлайн-песни", value: bytes(offline.totalBytes))
            LabeledContent(
                "Песни с главной заранее",
                value: "\(homeAudio.fileCount), \(bytes(homeAudio.totalBytes))"
            )
            LabeledContent("Кеш обложек", value: bytes(model.artworkCacheBytes))
            LabeledContent("Кеш медиатеки", value: bytes(model.metadataCacheBytes))
            LabeledContent("Всего", value: bytes(localTotal))
            NavigationLink("Офлайн-песни") {
                DownloadsView()
            }
            Button("Очистить кеш") {
                isConfirmingCacheClear = true
            }
            Button("Удалить все офлайн-песни", role: .destructive) {
                isConfirmingOfflineRemoval = true
            }
            .disabled(offline.savedTracks.isEmpty)
            Button("Удалить песни с главной", role: .destructive) {
                homeAudio.removeAll()
            }
            .disabled(homeAudio.fileCount == 0)
            if let cacheError {
                Text(cacheError)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("На этом iPhone")
        } footer: {
            Text(
                "Песни, видные на главной YouTube Music, качаются на телефон заранее "
                    + "(до \(bytes(HomeAudioCache.maxTotalBytes)), не в режиме экономии трафика) "
                    + "и удаляются, если их не слушали 7 дней. Остальное играет потоком. "
                    + "Кеш обложек ограничен \(bytes(ArtworkCache.diskLimitBytes))."
            )
        }
    }

    @ViewBuilder
    private var serverSection: some View {
        Section("На сервере") {
            if let storage = model.serverStorage {
                LabeledContent("Треков", value: "\(storage.trackCount)")
                LabeledContent("Занято", value: bytes(storage.usedBytes))
                LabeledContent("Квота", value: bytes(storage.limitBytes))
                LabeledContent("Свободно", value: bytes(storage.freeBytes))
                ProgressView(value: usedFraction(storage))
                    .accessibilityLabel("Заполнено хранилище сервера")
            } else if let error = model.serverStorageError {
                Text(error)
                    .foregroundStyle(.red)
            } else {
                ProgressView()
            }
        }
    }

    private var localTotal: Int {
        offline.totalBytes + homeAudio.totalBytes + model.artworkCacheBytes
            + model.metadataCacheBytes
    }

    private func usedFraction(_ storage: StorageInfo) -> Double {
        guard storage.limitBytes > 0 else { return 0 }
        return min(Double(storage.usedBytes) / Double(storage.limitBytes), 1)
    }

    private func bytes(_ value: Int) -> String {
        ByteSizeFormatter.string(fromBytes: value)
    }

    private func clearCache() {
        Task {
            do {
                try await dependencies?.clearCaches()
                cacheError = nil
            } catch {
                cacheError = "Не удалось очистить кеш: \(error.localizedDescription)"
            }
            await model.loadLocalUsage()
        }
    }
}
