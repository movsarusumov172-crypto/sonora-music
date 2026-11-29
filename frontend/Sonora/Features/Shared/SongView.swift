import SwiftUI

/// Страница песни из внешнего каталога YouTube.
///
/// Своим плеером (с фоновым воспроизведением) песня играет только после того, как сервер
/// её скачает. Пока файла на сервере нет, доступен прослушиватель YouTube.
struct SongView: View {
    let result: SearchResult
    /// Подборка, из которой открыли песню: попадает в профиль прослушиваний.
    var categoryID: String?

    @Environment(ImportService.self) private var imports
    @Environment(LibraryStore.self) private var library
    @Environment(SearchViewModel.self) private var search
    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(OfflineStorageManager.self) private var offline
    @Environment(ListeningProfileStore.self) private var profile
    @Environment(\.expandPlayer) private var expandPlayer

    @State private var serverTrack: Track?
    @State private var isAddingToPlaylist = false
    @State private var isShowingYouTubePlayer = false
    @State private var playError: String?
    /// Пользователь нажал «Слушать» до того, как сервер скачал песню.
    @State private var shouldPlayWhenReady = false
    /// После серверного импорта сохранить копию песни на этом iPhone.
    @State private var shouldSaveToDeviceWhenReady = false

    var body: some View {
        ScrollView {
            VStack(spacing: Spacing.large) {
                artwork
                titleBlock
                primaryAction
                secondaryActions
                statusBlock
            }
            .padding(.horizontal, Spacing.medium)
            .padding(.vertical, Spacing.medium)
        }
        .navigationTitle("Песня")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isAddingToPlaylist) {
            if let serverTrack {
                AddToPlaylistSheet(track: serverTrack)
            }
        }
        .sheet(isPresented: $isShowingYouTubePlayer) {
            YouTubePlayerSheet(result: result)
        }
        .task(id: serverTrackID) {
            await loadServerTrack()
        }
    }

    // MARK: - Данные

    /// Трек на сервере: из результата поиска или из завершённого импорта.
    private var serverTrackID: UUID? {
        if result.availableLocally, let trackID = result.trackID {
            return trackID
        }
        if case .completed(let trackID)? = importPhase {
            return trackID
        }
        return nil
    }

    private var importPhase: ImportPhase? {
        imports.phase(for: result)
    }

    private func loadServerTrack() async {
        guard let trackID = serverTrackID else {
            serverTrack = nil
            return
        }
        do {
            let track = try await search.playableTrack(id: trackID, library: library)
            serverTrack = track
            if shouldSaveToDeviceWhenReady {
                shouldSaveToDeviceWhenReady = false
                offline.download(track)
            }
            if shouldPlayWhenReady {
                shouldPlayWhenReady = false
                play(track)
            }
        } catch is CancellationError {
            return
        } catch {
            playError = "Не удалось получить трек с сервера: \(error.localizedDescription)"
        }
    }

    // MARK: - Оформление

    private var artwork: some View {
        ArtworkView(
            searchResult: result,
            pointSize: ArtworkSize.playerMaximum,
            cornerRadius: CornerRadius.xLarge
        )
        .frame(maxWidth: ArtworkSize.playerMaximum)
        .shadow(color: .black.opacity(0.2), radius: 16, y: 8)
    }

    private var titleBlock: some View {
        VStack(spacing: Spacing.xxSmall) {
            Text(result.title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .lineLimit(3)
            Text(result.artist)
                .font(.title3)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let duration = result.durationSeconds {
                Text(PlaybackTimeFormatter.string(from: duration))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var primaryAction: some View {
        if let track = serverTrack {
            Button {
                play(track)
            } label: {
                Label("Слушать", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .font(.body.weight(.semibold))
            .glassButtonStyle()
        } else if let phase = importPhase, phase.isActive {
            importStatus(phase)
        } else if let phase = importPhase, case .failed = phase {
            importStatus(phase)
        } else {
            Button {
                startImport()
            } label: {
                Label("Скачать и сохранить на iPhone", systemImage: "arrow.down.circle")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .font(.body.weight(.semibold))
            .glassButtonStyle()
        }
    }

    private var secondaryActions: some View {
        VStack(spacing: Spacing.small) {
            if let track = serverTrack {
                offlineButton(track)
                Button {
                    isAddingToPlaylist = true
                } label: {
                    Label("Добавить в плейлист", systemImage: "text.badge.plus")
                }
                .accessibilityLabel("Добавить «\(track.title)» в плейлист")
            }
            Button {
                profile.recordYouTubePlay(result, categoryID: categoryID)
                isShowingYouTubePlayer = true
            } label: {
                Label("Слушать на YouTube", systemImage: "play.rectangle")
            }
            .accessibilityHint("Без скачивания на сервер")
        }
        .font(.body.weight(.semibold))
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func offlineButton(_ track: Track) -> some View {
        if offline.isSaved(track.id) {
            Button {
                offline.remove(track.id)
            } label: {
                Label("Удалить с устройства", systemImage: "xmark.circle")
            }
        } else if case .downloading? = offline.downloads[track.id] {
            HStack(spacing: Spacing.xxSmall) {
                ProgressView()
                    .controlSize(.small)
                Text("Сохраняем на устройство")
            }
        } else if case .failed(let message)? = offline.downloads[track.id] {
            VStack(spacing: Spacing.xxSmall) {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                Button("Повторить сохранение") {
                    offline.download(track)
                }
                .buttonStyle(.bordered)
            }
        } else {
            Button {
                offline.download(track)
            } label: {
                Label("Сохранить на устройство", systemImage: "arrow.down.circle")
            }
        }
    }

    @ViewBuilder
    private func importStatus(_ phase: ImportPhase) -> some View {
        switch phase {
        case .requesting, .queued:
            VStack(spacing: Spacing.xxSmall) {
                ProgressView()
                Text("Получаем песню и сохраняем на iPhone")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        case .processing(let progress):
            VStack(spacing: Spacing.xxSmall) {
                ProgressView(value: Double(progress ?? 0) / 100)
                Text(
                    progress.map { "Готовим песню: \($0)%" }
                        ?? "Готовим песню для iPhone"
                )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        case .failed(let message):
            VStack(spacing: Spacing.xSmall) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.red)
                Button("Повторить") { startImport() }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
        case .completed:
            EmptyView()
        }
    }

    @ViewBuilder
    private var statusBlock: some View {
        if let playError {
            Text(playError)
                .font(.footnote)
                .foregroundStyle(.red)
        }
    }

    // MARK: - Действия

    private func play(_ track: Track) {
        profile.recordYouTubePlay(result, categoryID: categoryID)
        playback.play([track], startingAt: 0)
        expandPlayer()
    }

    private func startImport() {
        guard result.canImport else {
            playError = "Сервер не разрешает импорт этой песни."
            return
        }
        shouldPlayWhenReady = true
        shouldSaveToDeviceWhenReady = true
        imports.startImport(result)
    }
}
