import SwiftUI

/// Строка результата поиска: доступность, импорт и воспроизведение.
struct SearchResultRow: View {
    let result: SearchResult
    /// Подборка, из которой открыли песню: попадает в профиль прослушиваний.
    var categoryID: String?
    /// Соседние песни YouTube: в плеере их можно листать.
    var queue: [SearchResult] = []

    @Environment(PhoneDownloadService.self) private var downloads
    @Environment(ImportService.self) private var imports
    @Environment(LibraryStore.self) private var library
    @Environment(SearchViewModel.self) private var search
    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(ListeningProfileStore.self) private var profile
    @State private var isOpening = false
    @State private var isYouTubePlayerPresented = false
    @State private var playError: String?

    var body: some View {
        // Плеер YouTube висит на общем контейнере: когда сервер закончит импорт, строка
        // сменит вид, но открытый плеер при этом не закроется.
        rowBody
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if result.availableLocally || result.canImport {
                    Button {
                        downloads.download(result)
                    } label: {
                        Label("На телефон", systemImage: "arrow.down.circle")
                    }
                    .tint(.blue)
                }
            }
            .fullScreenCover(isPresented: $isYouTubePlayerPresented) {
                YouTubePlayerSheet(result: result, in: queue)
            }
    }

    @ViewBuilder
    private var rowBody: some View {
        if let trackID = playableTrackID {
            Button {
                play(trackID)
            } label: {
                rowContent(trailing: playIndicator)
            }
            .buttonStyle(.plain)
            .accessibilityHint(
                isCurrentTrack && playback.isPlaying ? "Приостановить" : "Воспроизвести"
            )
        } else if isYouTubeResult {
            Button(action: listen) {
                rowContent(trailing: youTubeIndicator)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isCurrentTrack && playback.isPlaying ? "Приостановить" : "Слушать")
            .contextMenu {
                YouTubeResultMenuItems(
                    result: result,
                    onListen: listen,
                    onWatchVideo: watchVideo
                )
            }
        } else {
            rowContent(trailing: importControl)
        }
    }

    /// Песня YouTube играет в нашем плеере звуком с сервера — видео не грузится.
    private func listen() {
        if isCurrentTrack {
            playback.togglePlayPause()
            return
        }
        profile.recordYouTubePlay(result, categoryID: categoryID)
        guard YouTubeListeningAction.play(result, in: queue, playback: playback) else {
            // Звуком не получится (нет корректного ID) — остаётся видео.
            isYouTubePlayerPresented = true
            return
        }
    }

    private func watchVideo() {
        profile.recordYouTubePlay(result, categoryID: categoryID)
        isYouTubePlayerPresented = true
    }

    private var isYouTubeResult: Bool {
        result.source == "youtube"
    }

    private var youTubeIndicator: some View {
        playbackIndicator
    }

    private var isCurrentTrack: Bool {
        guard let current = playback.currentTrack else { return false }
        if let trackID = playableTrackID, current.id == trackID {
            return true
        }
        return current.isRemoteYouTube && result.source == "youtube"
            && current.sourceID == result.sourceID
    }

    private var playbackIndicator: some View {
        RowPlaybackIndicator(
            isCurrent: isCurrentTrack,
            isPlaying: playback.isPlaying
        )
    }

    /// Трек уже на сервере или только что импортирован.
    private var playableTrackID: UUID? {
        if result.availableLocally, let trackID = result.trackID {
            return trackID
        }
        if case .completed(let trackID)? = imports.phase(for: result) {
            return trackID
        }
        return nil
    }

    private func rowContent(trailing: some View) -> some View {
        HStack(spacing: Spacing.small) {
            ArtworkView(searchResult: result, pointSize: ArtworkSize.row)
                .frame(width: ArtworkSize.row, height: ArtworkSize.row)
                .overlay {
                    RowArtworkPlaybackStatus(
                        isCurrent: isCurrentTrack,
                        isLoading: isOpening || (isCurrentTrack && playback.isBuffering),
                        progress: playback.progress
                    )
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(result.title)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let message = statusMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: Spacing.xSmall)
            trailing
        }
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        var parts = [result.artist]
        if let duration = result.durationSeconds {
            parts.append(PlaybackTimeFormatter.string(from: duration))
        }
        if !result.availableLocally {
            parts.append(result.sourceTitle)
        }
        if result.isCatalogEntry {
            if let album = result.album {
                parts.append(album)
            }
            if let year = result.releaseYear {
                parts.append(String(year))
            }
        }
        return parts.joined(separator: " · ")
    }

    private var statusMessage: String? {
        if let playError {
            return playError
        }
        if case .failed(let message)? = imports.phase(for: result) {
            return message
        }
        return nil
    }

    private var playIndicator: some View {
        playbackIndicator
    }

    @ViewBuilder
    private var importControl: some View {
        if result.isCatalogEntry {
            // Запись каталога — справочная строка: импортировать её не откуда.
            EmptyView()
        } else {
            switch imports.phase(for: result) {
            case .requesting?, .queued?:
                progressLabel("В очереди")
            case .processing(let progress)?:
                progressLabel(progress.map { "\($0)%" } ?? "Обработка")
            case .failed?:
                Button {
                    imports.startImport(result)
                } label: {
                    Label("Повторить", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            case .completed?:
                // Готовый импорт показывается кнопкой воспроизведения (см. playableTrackID).
                EmptyView()
            case nil:
                availabilityControl
            }
        }
    }

    @ViewBuilder
    private var availabilityControl: some View {
        if result.canImport {
            Button {
                imports.startImport(result)
            } label: {
                Label("Импорт", systemImage: "plus.circle")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel("Импортировать «\(result.title)» на сервер")
        } else {
            Text("Недоступно")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Источник не разрешает импорт")
        }
    }

    private func progressLabel(_ text: String) -> some View {
        HStack(spacing: Spacing.xxSmall) {
            ProgressView()
                .controlSize(.small)
            Text(text)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func play(_ trackID: UUID) {
        if isCurrentTrack {
            playback.togglePlayPause()
            return
        }
        guard !isOpening else { return }
        isOpening = true
        playError = nil
        Task {
            do {
                let track = try await search.playableTrack(id: trackID, library: library)
                playback.play([track], startingAt: 0)
            } catch is CancellationError {
                // Строка ушла с экрана: запускать нечего, и ошибки для показа нет.
                playError = nil
            } catch {
                playError = "Не удалось открыть трек: \(error.localizedDescription)"
            }
            isOpening = false
        }
    }
}
