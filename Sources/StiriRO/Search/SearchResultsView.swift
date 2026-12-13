import StiriCore
import SwiftUI

/// All-time search results: source chips, match mode, sort, then local + archive results with
/// full publication dates and "Încarcă mai multe rezultate" paging. A query naming one day shows
/// the "Arhiva" pill with previous/next-day buttons and per-outlet archive notes.
struct SearchResultsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let search = model.search
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                header(search)
                controls(search)

                if search.results.isEmpty {
                    if search.isSearchingRemote {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(search.dateQuery == nil ? "Se caută în arhivele tuturor surselor…"
                                 : "Se încarcă arhiva zilei de la toate sursele…")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 200)
                    } else {
                        ContentUnavailableView("Niciun rezultat", systemImage: search.dateQuery == nil ? "magnifyingglass" : "calendar",
                                               description: Text(search.dateQuery == nil ? "Încearcă alți termeni sau altă sursă."
                                                                 : "Nicio știre găsită pentru această zi. Încearcă ziua anterioară sau altă sursă."))
                            .frame(maxWidth: .infinity, minHeight: 260)
                    }
                } else {
                    ForEach(search.results) { article in
                        ArticleRow(article: article) {
                            Text(search.dateQuery == nil ? RomanianDate.smart(article.publishedAt) : RomanianDate.dayAndTime(article.publishedAt))
                                .help(RomanianDate.full(article.publishedAt))
                        }
                    }
                    footer(search)
                }
            }
            .padding(.horizontal, FeedMetrics.horizontalPadding)
            .padding(.bottom, 40)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Theme.canvas)
        .onExitCommand { model.searchText = "" }
    }

    @ViewBuilder
    private func header(_ search: SearchModel) -> some View {
        if let date = search.dateQuery {
            dateHeader(search, date: date)
        } else {
            keywordHeader(search)
        }
    }

    /// "📅 Arhiva: 5 Decembrie 2023" with day-by-day stepping.
    private func dateHeader(_ search: SearchModel, date: DateQuery) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Rezultate")
                .font(.system(size: 34, weight: .heavy))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                Button {
                    if let text = search.shiftedDayText(by: -1) { model.searchText = text }
                } label: {
                    Label("Ziua anterioară", systemImage: "chevron.left")
                }
                .buttonStyle(.bordered)
                .help("Ziua anterioară")

                Text("📅 Arhiva: \(date.day.title)")
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Theme.card, in: .capsule)
                    .overlay { Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1) }
                    .accessibilityLabel("Arhiva zilei de \(date.day.title)")

                Button {
                    if let text = search.shiftedDayText(by: 1) { model.searchText = text }
                } label: {
                    HStack(spacing: 4) {
                        Text("Ziua următoare")
                        Image(systemName: "chevron.right")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(search.shiftedDayText(by: 1) == nil)
                .help("Ziua următoare")
            }
            HStack(spacing: 8) {
                if date.hasKeywords {
                    Text("„\(date.keywords)”")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                if search.isSearchingRemote {
                    ProgressView().controlSize(.mini)
                    Text("arhivele surselor…").font(.caption).foregroundStyle(.secondary)
                } else if search.totalCount > 0 {
                    Text(search.totalCount == 1 ? "1 știre" : "\(search.totalCount) știri")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.top, 22)
    }

    private func keywordHeader(_ search: SearchModel) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Rezultate")
                .font(.system(size: 34, weight: .heavy))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                if search.query.mode == .author {
                    AuthorChip(name: search.query.trimmed) { model.clearAuthorFilter() }
                } else {
                    Text("„\(search.query.trimmed)”")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                if search.isSearchingRemote {
                    ProgressView().controlSize(.mini)
                    Text("arhive…").font(.caption).foregroundStyle(.secondary)
                } else if !search.results.isEmpty {
                    Text("\(search.results.count) rezultate · toate datele")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.top, 22)
    }

    private func controls(_ search: SearchModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    FilterChip(title: "Toate sursele", isOn: search.query.sources.isEmpty) {
                        search.selectSource(nil)
                    }
                    ForEach(NewsSource.allCases) { source in
                        FilterChip(title: source.displayName, source: source, isOn: search.query.sources == [source]) {
                            search.selectSource(source)
                        }
                    }
                }
            }
            HStack(spacing: 14) {
                Picker("Potrivire", selection: Binding(get: { search.query.mode }, set: { search.setMode($0) })) {
                    ForEach(SearchQuery.MatchMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Picker("Sortare", selection: Binding(get: { search.query.sort }, set: { search.setSort($0) })) {
                    ForEach(sortOptions(search)) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Spacer()
            }
            .labelsHidden()
            if search.dateQuery != nil {
                archiveNotes(search)
            } else if !search.failedSources.isEmpty {
                Text("Arhive indisponibile acum: \(search.failedSources.map(\.displayName).sorted().formatted())")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.bottom, 6)
    }

    /// A day has no relevance order unless keywords were typed.
    private func sortOptions(_ search: SearchModel) -> [SearchQuery.Sort] {
        guard let date = search.dateQuery, !date.hasKeywords else { return SearchQuery.Sort.allCases }
        return search.query.sort == .relevance ? SearchQuery.Sort.allCases : [.newest, .oldest]
    }

    /// One quiet line per outlet that could not deliver this day (never an alert).
    @ViewBuilder
    private func archiveNotes(_ search: SearchModel) -> some View {
        let notes: [String] = search.query.activeSources.compactMap { source in
            switch search.sourceStatuses[source] {
            case .failed: "\(source.displayName): arhiva nu a răspuns acum"
            case .unavailable(let reason): "\(source.displayName): \(reason)"
            case .empty: "\(source.displayName): nicio știre în arhiva publică pentru această zi"
            case .found, nil: nil
            }
        }
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func footer(_ search: SearchModel) -> some View {
        HStack {
            Spacer()
            if search.isLoadingMore {
                ProgressView().controlSize(.small)
            } else if search.canLoadMore {
                Button("Încarcă mai multe rezultate", systemImage: "arrow.down.circle") { search.loadMore() }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
            } else if search.remoteFinished {
                Text("Sfârșitul rezultatelor").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 14)
    }
}

/// Capsule filter pill with an optional provider mark.
struct FilterChip: View {
    let title: String
    var source: NewsSource?
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let source { SourceMark(source: source, size: 14) }
                Text(title)
            }
            .font(.callout.weight(isOn ? .semibold : .regular))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .background(isOn ? Theme.accent : Theme.card, in: .capsule)
            .overlay { Capsule().strokeBorder(Theme.cardBorder, lineWidth: isOn ? 0 : 1) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// "Autor: <Nume> ×": the active author filter; × clears it and returns to the feed.
struct AuthorChip: View {
    let name: String
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "person.fill")
                .font(.caption)
            Text("Autor: \(name)")
                .font(.callout.weight(.semibold))
            Button(action: onClear) {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.hierarchical)
            }
            .buttonStyle(.plain)
            .help("Elimină filtrul de autor")
            .accessibilityLabel("Elimină filtrul de autor")
        }
        .foregroundStyle(.white)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background(Theme.accent, in: .capsule)
    }
}
