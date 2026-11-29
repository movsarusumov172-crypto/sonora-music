import SwiftUI

/// Поиск песни на YouTube, который открывается лупой в правом верхнем углу главной.
///
/// Отдельный экран, а не вкладка «Поиск»: здесь нужен только YouTube и одно поле.
struct YouTubeQuickSearchSheet: View {
    @Environment(YouTubeQuickSearchModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                stateView
            }
            .navigationTitle("Поиск на YouTube")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            isFieldFocused = true
        }
    }

    @ViewBuilder
    private var searchField: some View {
        @Bindable var model = model
        HStack(spacing: Spacing.small) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Песня или исполнитель", text: $model.query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($isFieldFocused)
                .onSubmit { model.submit() }
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Очистить запрос")
            }
        }
        .padding(Spacing.small)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: CornerRadius.medium))
        .padding(Spacing.medium)
    }

    @ViewBuilder
    private var stateView: some View {
        switch model.state {
        case .idle:
            ContentUnavailableView(
                "Что послушать?",
                systemImage: "music.note.list",
                description: Text("Напишите название песни или исполнителя — найдём на YouTube.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loading:
            ProgressView("Ищем на YouTube")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Поиск не удался", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Повторить") { model.submit() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded:
            resultsList
        }
    }

    private var resultsList: some View {
        List {
            ForEach(model.results) { result in
                SearchResultRow(result: result)
            }
        }
        .listStyle(.plain)
        .overlay {
            if model.results.isEmpty {
                ContentUnavailableView.search(text: model.trimmedQuery)
            }
        }
    }
}
