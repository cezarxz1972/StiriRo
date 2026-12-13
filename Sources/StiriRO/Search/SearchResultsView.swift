import StiriCore
import SwiftUI

/// All-time search results: source chips, match mode, sort, then local + archive results with
/// full publication dates and "Încarcă mai multe rezultate" paging.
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
                            Text("Se caută în arhivele tuturor surselor…").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 200)
                    } else {
                        ContentUnavailableView("Niciun rezultat", systemImage: "magnifyingglass",
                                               description: Text("Încearcă alți termeni sau altă sursă."))
                            .frame(maxWidth: .infinity, minHeight: 260)
                    }
                } else {
                    ForEach(search.results) { article in
                        ArticleRow(article: article) {
                            Text(RomanianDate.smart(article.publishedAt))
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

    private func header(_ search: SearchModel) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Rezultate")
                .font(.system(size: 34, weight: .heavy))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                Text("„\(search.query.trimmed)”")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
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
                    ForEach(SearchQuery.Sort.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Spacer()
            }
            .labelsHidden()
            if !search.failedSources.isEmpty {
                Text("Arhive indisponibile acum: \(search.failedSources.map(\.displayName).sorted().formatted())")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.bottom, 6)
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
