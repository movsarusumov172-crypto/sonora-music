import SwiftUI
import UniformTypeIdentifiers

struct PlaylistImportSheet: View {
    var spotifyPlaylistID: String? = nil
    @Environment(SearchViewModel.self) private var search
    @Environment(PhoneDownloadService.self) private var downloads
    @Environment(ImportService.self) private var imports
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var entries: [ImportedPlaylistEntry] = []
    @State private var selected: Set<UUID> = []
    @State private var matches: [UUID: [SearchResult]] = [:]
    @State private var chosen: [UUID: SearchResult] = [:]
    @State private var errors: [UUID: String] = [:]
    @State private var isImportingFile = false
    @State private var isSearching = false
    @State private var message: String?
    @State private var spotifyNotice: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 120)
                    Button("Открыть файл") { isImportingFile = true }
                    Button("Прочитать список") { parse(Data(text.utf8)) }
                } header: {
                    Text("Список песен")
                } footer: {
                    Text("Текст: исполнитель - название, по одной песне на строку. Поддерживаются CSV и JSON Spotify.")
                }
                if let spotifyNotice {
                    Section { Text(spotifyNotice).font(.footnote) }
                }
                if let message {
                    Section { Text(message).foregroundStyle(.red) }
                }
                if !entries.isEmpty {
                    Section {
                        Button(selected.count == entries.count ? "Снять все" : "Выбрать все") {
                            selected = selected.count == entries.count ? [] : Set(entries.map(\.id))
                        }
                        Button(isSearching ? "Ищем совпадения…" : "Найти выбранные песни") {
                            Task { await findMatches() }
                        }
                        .disabled(isSearching || selected.isEmpty)
                    } footer: {
                        Text("Первая найденная версия выбирается автоматически. Проверьте совпадения перед скачиванием.")
                    }
                    Section("Песни: \(selected.count) из \(entries.count)") {
                        ForEach(entries) { entry in
                            VStack(alignment: .leading) {
                                Button { toggle(entry) } label: {
                                    Label("\(entry.artist) — \(entry.title)", systemImage:
                                        selected.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                }
                                if let result = chosen[entry.id] {
                                    Text("Найдено: \(result.artist) — \(result.title)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let options = matches[entry.id], options.count > 1 {
                                        Menu("Выбрать другую версию") {
                                            ForEach(options) { option in
                                                Button("\(option.artist) — \(option.title)") {
                                                    chosen[entry.id] = option
                                                }
                                            }
                                        }
                                    }
                                    status(result)
                                } else if let error = errors[entry.id] {
                                    Text(error).font(.caption).foregroundStyle(.red)
                                }
                            }
                        }
                    }
                    Section {
                        Button("Скачать выбранные на телефон") {
                            downloads.downloadSelected(selectedMatches)
                        }
                        Button("Скачать выбранные на сервер") {
                            imports.enqueueImports(selectedMatches)
                        }
                    } footer: {
                        Text("К загрузке будут добавлены найденные версии: \(selectedMatches.count). Остальные остаются в списке.")
                    }
                    .disabled(selectedMatches.isEmpty || isSearching)
                }
            }
            .task { await loadSpotify() }
            .navigationTitle("Импорт плейлиста")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Закрыть") { dismiss() } }
            .fileImporter(isPresented: $isImportingFile, allowedContentTypes: [.plainText, .commaSeparatedText, .json]) { result in
                do {
                    let url = try result.get()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let values = try url.resourceValues(forKeys: [.fileSizeKey])
                    guard let size = values.fileSize, size <= PlaylistTextParser.maxBytes else {
                        throw PlaylistTextParser.ParseError.tooLarge
                    }
                    parse(try Data(contentsOf: url))
                } catch {
                    message = "Не удалось открыть файл: \(error.localizedDescription)"
                }
            }
        }
    }

    private func loadSpotify() async {
        guard let spotifyPlaylistID else { return }
        do {
            let playlist = try await search.spotifyPlaylist(id: spotifyPlaylistID)
            let parsed = playlist.items.map { ImportedPlaylistEntry(title: $0.title, artist: $0.artist) }
            entries = parsed
            selected = Set(parsed.map(\.id))
            spotifyNotice = "Spotify показал \(parsed.count) песен. Список может быть неполным; песни короче минуты исключены."
        } catch {
            message = "Не удалось открыть плейлист Spotify: \(error.localizedDescription)"
        }
    }

    private var selectedMatches: [SearchResult] {
        entries.filter { selected.contains($0.id) }.compactMap { chosen[$0.id] }
    }

    private func parse(_ data: Data) {
        do {
            let parsed = try PlaylistTextParser.parse(data)
            entries = parsed
            selected = Set(parsed.map(\.id))
            matches = [:]
            chosen = [:]
            errors = [:]
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }

    private func toggle(_ entry: ImportedPlaylistEntry) {
        if selected.contains(entry.id) { selected.remove(entry.id) } else { selected.insert(entry.id) }
    }

    private func findMatches() async {
        isSearching = true
        defer { isSearching = false }
        for entry in entries where selected.contains(entry.id) && chosen[entry.id] == nil {
            let query = SearchResult(
                id: entry.id.uuidString, title: entry.title, artist: entry.artist,
                durationSeconds: nil, artworkURL: nil, source: "playlist", sourceID: "",
                sourceURL: nil, trackID: nil, availableLocally: false, canImport: false
            )
            do {
                let results = try await search.findPlaylistTrack(query).filter { $0.canImport }
                matches[entry.id] = results
                chosen[entry.id] = results.first
                errors[entry.id] = results.isEmpty ? "Подходящие варианты не найдены." : nil
            } catch {
                errors[entry.id] = "Ошибка поиска: \(error.localizedDescription)"
            }
        }
    }

    @ViewBuilder
    private func status(_ result: SearchResult) -> some View {
        if case .failed(let message)? = downloads.phase(for: result) {
            Text(message).font(.caption).foregroundStyle(.red)
        } else if case .saved? = downloads.phase(for: result) {
            Text("Скачано на телефон").font(.caption).foregroundStyle(.green)
        } else if let phase = imports.phase(for: result) {
            switch phase {
            case .requesting, .queued: Text("В очереди").font(.caption)
            case .processing: Text("Скачивается на сервер").font(.caption)
            case .completed: Text("На сервере").font(.caption)
            case .failed(let message): Text(message).font(.caption).foregroundStyle(.red)
            }
        }
    }
}
