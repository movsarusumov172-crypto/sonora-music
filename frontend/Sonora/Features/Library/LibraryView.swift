import SwiftUI
import UniformTypeIdentifiers

/// Медиатека: разделы, загрузка своих файлов на сервер и недавно добавленное.
struct LibraryView: View {
    static let recentlyAddedPreviewCount = 8

    @Environment(SettingsStore.self) private var settings
    @Environment(LibraryStore.self) private var library
    @Environment(OfflineStorageManager.self) private var offline
    @Environment(ImportService.self) private var imports
    @Environment(AudioPlaybackManager.self) private var playback
    @State private var isPickingFiles = false
    @State private var filePickerError: String?

    var body: some View {
        NavigationStack {
            Group {
                if settings.isConfigured {
                    content
                } else {
                    ContentUnavailableView(
                        "Сервер не подключён",
                        systemImage: "server.rack",
                        description: Text("Медиатека хранится на вашем VPS.")
                    )
                }
            }
            .navigationTitle("Медиатека")
        }
    }

    private var content: some View {
        List {
            sectionsList
            uploadSection
            recentlyAddedSection
        }
        .refreshable {
            await library.refresh()
        }
        .fileImporter(
            isPresented: $isPickingFiles,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: true
        ) { result in
            handlePickedFiles(result)
        }
    }

    private var sectionsList: some View {
        Section {
            NavigationLink {
                SongsListView(title: "Песни", source: .allSongs)
            } label: {
                sectionLabel("Песни", systemImage: "music.note", count: library.tracks.count)
            }
            NavigationLink {
                SongsListView(title: "Избранное", source: .favorites, defaultSort: .recentlyAdded)
            } label: {
                sectionLabel("Избранное", systemImage: "heart", count: library.favoriteIDs.count)
            }
            NavigationLink {
                PlaylistsView()
            } label: {
                sectionLabel(
                    "Плейлисты",
                    systemImage: "music.note.list",
                    count: library.playlists.count
                )
            }
            NavigationLink {
                ArtistsView()
            } label: {
                sectionLabel("Исполнители", systemImage: "music.mic", count: library.artists.count)
            }
            NavigationLink {
                AlbumsView()
            } label: {
                sectionLabel("Альбомы", systemImage: "square.stack", count: library.albums.count)
            }
            NavigationLink {
                HistoryView()
            } label: {
                sectionLabel("История", systemImage: "clock", count: nil)
            }
            NavigationLink {
                DownloadsView()
            } label: {
                sectionLabel(
                    "На устройстве",
                    systemImage: "arrow.down.circle",
                    count: offline.savedTracks.count
                )
            }
        }
    }

    private func sectionLabel(_ title: String, systemImage: String, count: Int?) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            if let count {
                Text("\(count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private var uploadSection: some View {
        Section {
            Button {
                isPickingFiles = true
            } label: {
                Label("Загрузить файлы на сервер", systemImage: "square.and.arrow.up")
            }
            if let filePickerError {
                Text(filePickerError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            ForEach(imports.uploads) { upload in
                UploadRow(upload: upload, phase: imports.phases[upload.id])
                    .swipeActions {
                        Button("Скрыть") { imports.dismissUpload(upload) }
                    }
            }
        } footer: {
            Text("Свои аудиофайлы из «Файлов». Сервер обработает их и добавит в медиатеку.")
        }
    }

    @ViewBuilder
    private var recentlyAddedSection: some View {
        let recent = Array(library.recentlyAdded.prefix(Self.recentlyAddedPreviewCount))
        if !recent.isEmpty {
            Section("Недавно добавленные") {
                ForEach(Array(recent.enumerated()), id: \.element.id) { index, track in
                    Button {
                        playback.play(recent, startingAt: index)
                    } label: {
                        TrackRow(track: track)
                    }
                    .buttonStyle(.plain)
                    .trackActions(track, showsSwipeActions: true)
                }
            }
        }
    }

    private func handlePickedFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            filePickerError = nil
            // Файлы отправляются по одному, чтобы не занимать канал параллельными загрузками.
            Task {
                for url in urls {
                    await upload(url)
                }
            }
        case .failure(let error):
            filePickerError = "Не удалось открыть файлы: \(error.localizedDescription)"
        }
    }

    private func upload(_ url: URL) async {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        await imports.upload(fileURL: url)
    }
}

private struct UploadRow: View {
    let upload: UploadItem
    let phase: ImportPhase?

    var body: some View {
        HStack(spacing: Spacing.small) {
            Image(systemName: "doc.richtext")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(upload.fileName)
                    .lineLimit(1)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(isFailed ? Color.red : Color.secondary)
                    .lineLimit(2)
            }
            Spacer()
            if phase?.isActive == true {
                ProgressView()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var isFailed: Bool {
        if case .failed? = phase { return true }
        return false
    }

    private var statusText: String {
        switch phase {
        case .requesting?: "Отправка на сервер…"
        case .queued?: "В очереди на обработку"
        case .processing(let progress)?: progress.map { "Обработка: \($0)%" } ?? "Обработка"
        case .completed?: "Готово — трек в медиатеке"
        case .failed(let message)?: message
        case nil: ""
        }
    }
}
