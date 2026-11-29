import SwiftUI

/// Поиск по медиатеке VPS и внешнему каталогу.
struct SearchView: View {
    @Environment(SearchViewModel.self) private var search
    @Environment(SettingsStore.self) private var settings
    @State private var isImportPresented = false

    var body: some View {
        @Bindable var searchModel = search
        NavigationStack {
            content
                .navigationTitle("Поиск")
                .toolbar {
                    if settings.isConfigured {
                        Menu {
                            Picker("Режим поиска", selection: $searchModel.searchMode) {
                                ForEach(SearchMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                        } label: {
                            Label(searchModel.searchMode.title, systemImage: "slider.horizontal.3")
                        }
                        .accessibilityLabel(
                            "Режим поиска: \(searchModel.searchMode.title)"
                        )
                        Button {
                            isImportPresented = true
                        } label: {
                            Image(systemName: "link")
                        }
                        .accessibilityLabel("Импорт по ссылке")
                    }
                }
                .sheet(isPresented: $isImportPresented) {
                    DirectImportSheet()
                }
                .searchable(
                    text: $searchModel.query,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Песни и исполнители"
                )
                .onSubmit(of: .search) {
                    search.submit()
                    Keyboard.dismiss()
                }
                .dismissesKeyboard()
        }
    }

    @ViewBuilder
    private var content: some View {
        if !settings.isConfigured {
            ContentUnavailableView(
                "Сервер не подключён",
                systemImage: "server.rack",
                description: Text("Поиск работает через ваш VPS. Подключите его в настройках.")
            )
        } else {
            @Bindable var searchModel = search
            VStack(spacing: 0) {
                Picker("Источник поиска", selection: $searchModel.source) {
                    ForEach(SearchSource.allCases) { source in
                        Text(source.title).tag(source)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                stateView
            }
        }
    }

    @ViewBuilder
    private var stateView: some View {
        switch search.state {
        case .idle:
            if search.trimmedQuery.isEmpty {
                SearchHistoryList()
            } else {
                // Ждём паузы в наборе текста: место под результаты, которое убирает клавиатуру.
                Color.clear
                    .dismissesKeyboardOnTap()
            }
        case .loading:
            ProgressView("Ищем")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .dismissesKeyboardOnTap()
        case .failed(let message):
            ContentUnavailableView {
                Label("Поиск не удался", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Повторить") { search.retry() }
            }
            .dismissesKeyboardOnTap()
        case .loaded(let library, let catalog):
            if library.isEmpty && catalog.isEmpty {
                ContentUnavailableView.search(text: search.trimmedQuery)
                    .dismissesKeyboardOnTap()
            } else {
                resultsList(library: library, catalog: catalog)
            }
        }
    }

    private func resultsList(library: [SearchResult], catalog: [SearchResult]) -> some View {
        let youtube = catalog.filter { !$0.isCatalogEntry }
        let musicBrainz = catalog.filter(\.isCatalogEntry)
        return List {
            if !library.isEmpty {
                Section("В медиатеке") {
                    ForEach(library) { result in
                        SearchResultRow(result: result)
                    }
                }
            }
            if !youtube.isEmpty {
                Section {
                    ForEach(youtube) { result in
                        SearchResultRow(result: result)
                    }
                } header: {
                    Text("YouTube")
                } footer: {
                    Text("Импорт выполняет сервер, если источник это разрешает.")
                }
            }
            if !musicBrainz.isEmpty {
                Section {
                    ForEach(musicBrainz) { result in
                        SearchResultRow(result: result)
                    }
                } header: {
                    Text("Каталог MusicBrainz")
                } footer: {
                    Text("Справочные записи каталога: YouTube они не заменяют, импортировать их нельзя.")
                }
            }
        }
        .listStyle(.plain)
    }
}

/// Пустое состояние поиска: прошлые запросы и подборки, которые можно открыть сразу.
private struct SearchHistoryList: View {
    /// Сколько подборок показываем в ленте «Поиска».
    static let categoryLimit = 3

    @Environment(SearchViewModel.self) private var search
    @Environment(DiscoverStore.self) private var discover
    @Environment(ListeningProfileStore.self) private var profile

    var body: some View {
        List {
            if search.history.isEmpty {
                ContentUnavailableView(
                    "Найдите музыку",
                    systemImage: "magnifyingglass",
                    description: Text("Ищите в своей медиатеке на VPS и во внешнем каталоге.")
                )
                .listRowBackground(Color.clear)
                .dismissesKeyboardOnTap()
            } else {
                Section {
                    ForEach(search.history, id: \.self) { item in
                        Button {
                            search.applyHistoryItem(item)
                        } label: {
                            Label(item, systemImage: "clock.arrow.circlepath")
                                .foregroundStyle(.primary)
                        }
                    }
                    .onDelete { offsets in
                        search.removeHistoryItems(at: offsets)
                    }
                } header: {
                    HStack {
                        Text("Недавние запросы")
                        Spacer()
                        Button("Очистить") { search.clearHistory() }
                            .font(.subheadline)
                    }
                }
            }
            if !recommendationCategories.isEmpty {
                Section("Подборки") {
                    recommendations
                }
            }
        }
        .listStyle(.plain)
    }

    /// Подборки, которые стоит показать: по порядку интереса пользователя.
    private var recommendationCategories: [DiscoverCategory] {
        Array(discover.rankedCategories(using: profile.profile).prefix(Self.categoryLimit))
    }

    private var recommendations: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Spacing.small) {
                ForEach(recommendationCategories) { category in
                    NavigationLink {
                        DiscoverCategoryView(category: category, items: items(of: category))
                    } label: {
                        DiscoverMiniCard(category: category, items: items(of: category))
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            .padding(.vertical, Spacing.xxSmall)
        }
    }

    private func items(of category: DiscoverCategory) -> [SearchResult] {
        discover.items[category.id] ?? []
    }
}

private struct DirectImportSheet: View {
    @Environment(ImportService.self) private var imports
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var submittedURL: URL?

    private var validURL: URL? {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              components.host != nil,
              components.user == nil,
              components.password == nil
        else { return nil }
        return components.url
    }

    private var isImportActive: Bool {
        guard let submittedURL else { return false }
        return imports.directImportPhase(url: submittedURL)?.isActive == true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/audio.mp3", text: $address)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .disabled(isImportActive)
                } footer: {
                    Text("Укажите прямую ссылку на аудиофайл с разрешённого сервером источника.")
                }
                if let submittedURL, let phase = imports.directImportPhase(url: submittedURL) {
                    Section("Состояние") {
                        status(phase)
                    }
                }
                Button("Добавить на сервер") {
                    guard let url = validURL else { return }
                    submittedURL = url
                    imports.startDirectImport(url: url)
                }
                .disabled(validURL == nil || isImportActive)
            }
            .navigationTitle("Импорт по ссылке")
            .navigationBarTitleDisplayMode(.inline)
            .dismissesKeyboard()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func status(_ phase: ImportPhase) -> some View {
        switch phase {
        case .requesting, .queued:
            Label("В очереди", systemImage: "clock")
        case .processing(let progress):
            Label(progress.map { "Обработка: \($0)%" } ?? "Обработка", systemImage: "gearshape")
        case .completed:
            Label("Добавлено в медиатеку", systemImage: "checkmark.circle")
        case .failed(let message):
            Text(message).foregroundStyle(.red)
        }
    }
}
