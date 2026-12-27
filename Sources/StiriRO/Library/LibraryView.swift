import StiriCore
import SwiftUI

/// "Articole salvate" and "Istoric": instant text and source filter, one-click removal,
/// "Golește istoricul" (with confirmation) and Markdown export of the saved collection.
struct LibraryView: View {
    enum Kind { case saved, history }
    let kind: Kind

    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let metricsState = State<FeedMetrics>(initialValue: FeedMetrics(width: 1100))
    private var metrics: FeedMetrics {
        get { metricsState.wrappedValue }
        nonmutating set { metricsState.wrappedValue = newValue }
    }
    private let filterTextState = State<String>(initialValue: "")
    private var filterText: String {
        get { filterTextState.wrappedValue }
        nonmutating set { filterTextState.wrappedValue = newValue }
    }
    private let sourceState = State<NewsSource?>(initialValue: nil)
    private var source: NewsSource? {
        get { sourceState.wrappedValue }
        nonmutating set { sourceState.wrappedValue = newValue }
    }
    private let confirmClearState = State<Bool>(initialValue: false)

    private var entries: [LibraryEntry] { kind == .saved ? model.saved : model.history }

    private var filtered: [LibraryEntry] {
        let query = SearchQuery(text: filterText)
        return entries.filter { entry in
            (source == nil || entry.article.source == source)
                && (query.isEmpty || SearchMatcher.matches(entry.article.withAuthor(model.author(for: entry.article)), query: query))
        }
    }

    var body: some View {
        let entries = entries
        let filtered = filtered
        ScrollView {
            LazyVStack(alignment: .leading, spacing: FeedMetrics.spacing) {
                header(count: entries.count)
                if !entries.isEmpty { controls }

                if entries.isEmpty {
                    EmptyState(title: kind == .saved ? "Nu ai salvat niciun articol" : "Nu ai citit nimic în ultimele 7 zile",
                               symbol: kind == .saved ? "bookmark" : "clock",
                               message: kind == .saved ? "Salvează orice articol cu ⌘S și îl găsești aici, cu tot textul, și fără internet."
                                   : "Articolele pe care le deschizi apar aici, cele mai noi primele.",
                               actionTitle: "Vezi știrile de azi") { model.selection = .today }
                } else if filtered.isEmpty {
                    EmptyState(title: "Niciun rezultat", symbol: "magnifyingglass", message: "Niciun articol din listă nu se potrivește cu filtrul.",
                               actionTitle: "Șterge filtrul") {
                        filterText = ""
                        source = nil
                    }
                } else {
                    ForEach(filtered.chunked(into: metrics.gridColumns), id: \.first?.id) { row in
                        HStack(alignment: .top, spacing: FeedMetrics.spacing) {
                            ForEach(row) { entry in
                                card(entry)
                                    .id(entry.article.id)
                            }
                            ForEach(0..<max(0, metrics.gridColumns - row.count), id: \.self) { _ in
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, FeedMetrics.horizontalPadding)
            .padding(.bottom, 40)
            .frame(maxWidth: 1600)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: FeedMetrics.self) { proxy in
            FeedMetrics(width: proxy.size.width - FeedMetrics.horizontalPadding * 2)
        } action: { newMetrics in
            metrics = newMetrics
        }
        .softTopEdge()
        .background(Theme.canvas)
        .modifier(LibrarySelection(enabled: kind == .saved, articles: filtered.map(\.article)))
        .quickLook(filtered.map(\.article))
        .fetchesImagesAhead(filtered.map(\.article))
        .confirmationDialog("Golești istoricul?", isPresented: confirmClearState.projectedValue) {
            Button("Golește istoricul", role: .destructive) { model.clearHistory() }
            Button("Anulează", role: .cancel) {}
        } message: {
            Text("Lista articolelor citite va fi ștearsă. Articolele salvate nu sunt afectate.")
        }
    }

    private func header(count: Int) -> some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(kind == .saved ? "Articole salvate" : "Istoric")
                    .font(.system(size: 34, weight: .heavy))
                    .accessibilityAddTraits(.isHeader)
                Text(kind == .saved ? RomanianCount.format(count, one: "articol", many: "articole") : "Ultimele 7 zile")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if kind == .saved {
                SelectToggleButton()
                    .disabled(count == 0)
                Button("Exportă Markdown (.md)", systemImage: "square.and.arrow.down") { model.exportSaved() }
                    .disabled(count == 0)
                    .help("Exportă colecția: titlu, sursă, autor, dată exactă, rezumat și link")
            } else {
                Button("Golește istoricul", systemImage: "trash", role: .destructive) {
                    confirmClearState.wrappedValue = true
                }
                .disabled(count == 0)
            }
        }
        .padding(.top, 22)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(kind == .saved ? "Filtrează articolele salvate" : "Filtrează istoricul", text: filterTextState.projectedValue)
                    .textFieldStyle(.plain)
                if !filterText.isEmpty {
                    Button { filterText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Șterge filtrul")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .pillSurface()
            .frame(maxWidth: 280)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    FilterChip(title: "Toate", isOn: source == nil) { source = nil }
                    ForEach(model.allSources) { item in
                        FilterChip(title: item.displayName, source: item, isOn: source == item) {
                            source = source == item ? nil : item
                        }
                    }
                }
            }
        }
    }

    private func card(_ entry: LibraryEntry) -> some View {
        HeroCard(story: RankedStory(article: entry.article), headlineSize: 17)
            .overlay(alignment: .topTrailing) {
                Button {
                    if kind == .saved { model.toggleSaved(entry.article) } else { model.removeFromHistory(entry.article) }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 26, height: 26)
                        .glassSurface(in: .circle)
                }
                .buttonStyle(.plain)
                .padding(8)
                .help(kind == .saved ? "Șterge din salvate" : "Elimină din istoric")
                .accessibilityLabel(kind == .saved ? "Șterge din salvate" : "Elimină din istoric")
            }
    }
}

/// „Revista presei" multi-select on Salvate only (the history list keeps its plain behaviour).
private struct LibrarySelection: ViewModifier {
    let enabled: Bool
    let articles: [Article]
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        if enabled {
            content.pressReviewSelection(model.articleSelection, articles: articles)
        } else {
            content
        }
    }
}
