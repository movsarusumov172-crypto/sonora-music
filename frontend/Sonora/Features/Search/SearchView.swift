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
        List {
            if !library.isEmpty {
                Section("В медиатеке") {
                    ForEach(library) { result in
                        SearchResultRow(result: result)
                    }
                }
            }
            if !catalog.isEmpty {
                Section {
                    ForEach(catalog) { result in
                        SearchResultRow(result: result)
                    }
                } header: {
                    Text("Каталог")
                } footer: {
                    Text("Импорт выполняет сервер, если источник это разрешает.")
                }
            }
        }
        .listStyle(.plain)
    }
}

/// Прошлые запросы: нажатие повторяет поиск, свайп удаляет.
private struct SearchHistoryList: View {
    @Environment(SearchViewModel.self) private var search

    var body: some View {
        if search.history.isEmpty {
            ContentUnavailableView(
                "Найдите музыку",
                systemImage: "magnifyingglass",
                description: Text("Ищите в своей медиатеке на VPS и во внешнем каталоге.")
            )
            .dismissesKeyboardOnTap()
        } else {
            List {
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
            .listStyle(.plain)
        }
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
