import StiriCore
import SwiftUI

/// All-time search results: outlet chips, filters (`SearchFilterBar`), reading progress, then local
/// and archive results with full publication dates and "Încarcă articole mai vechi". A query naming one day shows
/// the "Arhiva" pill with previous/next-day buttons and per-outlet archive notes.
struct SearchResultsView: View {
    /// „Listă" | „Cronologie".
    enum Layout: String, CaseIterable, Identifiable {
        case list, timeline
        var id: String { rawValue }
        var label: String {
            switch self {
            case .list: "Listă"
            case .timeline: "Cronologie"
            }
        }
    }

    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let layoutState = State<Layout>(initialValue: .list)

    /// The timeline applies to keyword searches; a day archive is already one day.
    private func showsTimeline(_ search: SearchModel) -> Bool {
        layoutState.wrappedValue == .timeline && search.dateQuery == nil && !search.query.isEmpty && !search.query.isBrowsing
    }

    var body: some View {
        let search = model.search
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if search.isActive {
                    header(search)
                    controls(search)
                }

                if !search.isActive {
                    EmptyState(title: "Caută în toate știrile", symbol: "magnifyingglass",
                               message: "Un subiect, un jurnalist sau o zi: „cutremur Vrancea”, „15 februarie 2023”. Rezultatele vin de pe acest Mac și din arhivele surselor.")
                } else if showsTimeline(search) {
                    StoryTimelineView(source: .search(search.query), embedded: true)
                } else if search.results.isEmpty {
                    if search.isSearchingRemote {
                        HStack(spacing: 8) {
                            Spinner(.small)
                            Text(search.dateQuery == nil ? "Se caută în arhivele surselor…"
                                 : "Se încarcă arhiva zilei de la toate sursele…")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 200)
                    } else {
                        emptyState(search)
                    }
                } else {
                    ForEach(search.results) { article in
                        VStack(alignment: .leading, spacing: 4) {
                            // Always the exact Romanian date ("13 Dec 2026 · 21:37", or "17 Mai 2026"
                            // when only the day is known); an unknown date is never "chiar acum".
                            let verified = model.publishedDate(for: article)
                            let exact = RomanianDate.exact(verified)
                            let verifying = exact == nil && (search.hydratingIDs.contains(article.id) || model.isVerifyingDate(article))
                            ArticleRow(article: article, showsDate: exact != nil || verifying, showsSummary: true, reading: search.cardState(article)) {
                                Text(exact ?? RomanianDate.verifying)
                                    .monospacedDigit()
                                    .opacity(exact == nil ? 0.7 : 1)
                                    .help(RomanianDate.full(verified) ?? "Data publicării se verifică pe pagina articolului")
                            }
                            .onAppear { search.rowAppeared(article) }
                            .onDisappear { search.rowDisappeared(article) }
                            if let snippet = search.snippets[article.id] {
                                BodySnippetLine(snippet: snippet)
                            }
                        }
                        .id(article.id)
                    }
                    footer(search)
                }
            }
            .padding(.horizontal, FeedMetrics.horizontalPadding)
            .padding(.bottom, 40)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .top, spacing: 0) { SearchField() }
        .softTopEdge()
        .background(Theme.canvas)
        .pressReviewSelection(model.articleSelection, articles: search.results)
        .quickLook(showsTimeline(search) ? [] : search.results)
        .fetchesImagesAhead(showsTimeline(search) ? [] : search.results)
        .onChange(of: layoutState.wrappedValue) { _, layout in
            if layout == .timeline { model.articleSelection.end() }
        }
        .onAppear { search.pageShown(true) }
        .onDisappear { search.pageShown(false) }
        .onExitCommand {
            if model.articleSelection.isActive { model.articleSelection.end() } else { model.leaveSearch() }
        }
    }

    /// An empty list proves nothing about an outlet that could not be read.
    private func unanswered(_ search: SearchModel) -> String {
        let names = model.allSources.filter { search.sourceProgress[$0]?.state.isFailed == true }.map(\.displayName)
        return names.isEmpty ? "" : " Nu au putut fi citite acum: \(names.joined(separator: ", "))."
    }

    /// The most useful next step: widen the search, go a day back, or start over.
    @ViewBuilder
    private func emptyState(_ search: SearchModel) -> some View {
        if search.livePagesPausedUntil != nil {
            EmptyState(title: "Listele live Știrile ProTV sunt în pauză", symbol: "clock.arrow.circlepath",
                       message: "Site-ul a cerut o pauză scurtă. Pe acest Mac, în sitemap-uri și în copiile salvate nu am găsit încă nimic; căutarea continuă singură." + unanswered(search),
                       actionTitle: "Reîncearcă live", action: search.retryLive)
        } else if let gap = search.authorGap {
            EmptyState(title: "Nicio știre semnată", symbol: "person.crop.circle.badge.questionmark",
                       message: "Nu am găsit nicio știre semnată de \(search.query.trimmed) în perioada \(search.query.period.label). \(gap)" + unanswered(search),
                       actionTitle: "Caută oricând") { search.setPeriod(.allTime) }
        } else if search.isBeforeBylines, search.query.sources == [.protv] {
            EmptyState(title: "Știrile nu erau semnate", symbol: "person.crop.circle.badge.questionmark",
                       message: "Știrile ProTV publică numele reporterilor din noiembrie 2020. Pentru anii dinainte, numele se caută în titluri, subiecte și texte.",
                       actionTitle: "Caută peste tot") { search.setMode(.all) }
        } else if let failed = search.query.sources.first(where: { search.sourceProgress[$0]?.state.isFailed == true }) {
            EmptyState(title: "\(failed.displayName) nu a răspuns", symbol: "exclamationmark.triangle", message: "Arhiva acestei surse nu a putut fi citită acum.",
                       actionTitle: "Reîncearcă") { search.retry(failed) }
        } else if let parts = ProTVEcosystemRegistry.title(of: search.query.subsites) {
            EmptyState(title: "Niciun rezultat", symbol: "square.grid.2x2", message: "\(parts) nu are nimic pentru această căutare.",
                       actionTitle: "Caută pe tot site-ul Știrile ProTV") { search.setSubsites([]) }
        } else if !search.query.sources.isEmpty {
            EmptyState(title: "Niciun rezultat", symbol: "magnifyingglass", message: "Sursa aleasă nu are nimic pentru această căutare.",
                       actionTitle: "Caută în toate sursele") { search.selectSource(nil) }
        } else if search.dateQuery != nil {
            EmptyState(title: "Nicio știre găsită pentru această zi", symbol: "calendar", message: "Arhivele surselor nu acoperă această dată.",
                       actionTitle: "Ziua anterioară") {
                if let text = search.shiftedDayText(by: -1) { model.searchText = text }
            }
        } else if search.query.videoOnly {
            EmptyState(title: "Niciun videoclip", symbol: "play.rectangle", message: "Nicio știre găsită nu are un videoclip al ei." + unanswered(search),
                       actionTitle: "Arată toate știrile") { search.setVideoOnly(false) }
        } else if search.query.period != .allTime {
            EmptyState(title: "Niciun rezultat", symbol: "calendar", message: "Nu am găsit nimic în perioada \(search.query.period.label)." + unanswered(search),
                       actionTitle: "Caută oricând") { search.setPeriod(.allTime) }
        } else if search.query.mode != .all {
            EmptyState(title: "Niciun rezultat", symbol: "magnifyingglass", message: "Nicio știre semnată cu acest nume." + unanswered(search),
                       actionTitle: "Caută peste tot") { search.setMode(.all) }
        } else {
            EmptyState(title: "Niciun rezultat", symbol: "magnifyingglass", message: "Încearcă mai puține cuvinte sau altă formă a lor." + unanswered(search),
                       actionTitle: "Șterge căutarea") { model.searchText = "" }
        }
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
                    .pillSurface()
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
                    Spinner(.mini)
                    Text("arhivele surselor…").font(.caption).foregroundStyle(.secondary)
                } else if !search.outcome.articles.isEmpty {
                    Text(RomanianCount.format(search.outcome.articles.count, one: "știre", many: "știri"))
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
                if search.query.mode == .author, !search.query.isBrowsing {
                    AuthorChip(name: search.query.trimmed) { model.clearAuthorFilter() }
                } else {
                    Text(search.query.isBrowsing ? search.title : "„\(search.title)”")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                // A period without words is about nothing in particular.
                if !search.query.isBrowsing {
                    if search.query.mode != .author { DossierButton(text: search.query.trimmed) }
                    // Pins this query (or author filter) and the outlet chip as a live local folder.
                    Button("Salvează ca dosar inteligent", systemImage: "folder.badge.plus") { model.saveSearchAsSmartFolder() }
                        .buttonStyle(.bordered)
                        .help("Salvează căutarea în bara laterală, la „Dosare inteligente”: se actualizează local, fără interogări noi")
                }
            }
        }
        .padding(.top, 22)
    }

    private func controls(_ search: SearchModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    // Keyword searches and date archives both show live per-outlet counts.
                    let counted = !search.query.isEmpty
                    FilterChip(title: counted ? "Toate (\(search.totalAcrossSources))" : "Toate sursele",
                               isOn: search.query.sources.isEmpty) {
                        search.selectSource(nil)
                    }
                    ForEach(model.allSources) { source in
                        FilterChip(title: counted ? "\(source.displayName) (\(search.countsBySource[source] ?? 0))" : source.displayName,
                                   source: source, isOn: search.query.sources == [source],
                                   status: counted ? chipStatus(search, source) : nil) {
                            search.selectSource(source)
                        }
                        if source == .protv, search.query.sources == [.protv] {
                            SubsiteMenu(selection: search.query.subsites) { search.setSubsites($0) }
                        }
                    }
                }
            }
            SearchFilterBar(search: search) {
                if search.dateQuery == nil && !search.query.isEmpty && !search.query.isBrowsing {
                    Picker("Afișare", selection: layoutState.projectedValue) {
                        ForEach(Layout.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("Listă: rezultatele ca rânduri · Cronologie: subiectul zi cu zi, din arhiva locală")
                }
                if !showsTimeline(search) {
                    SelectToggleButton()
                        .disabled(search.results.isEmpty)
                }
            }
            if search.dateQuery != nil {
                archiveNotes(search)
            } else if !search.query.isEmpty {
                SearchProgressBanner(search: search)
            }
        }
        .padding(.bottom, 6)
    }

    /// The chip mark: the archive status of the day, or the keyword search's paging state.
    private func chipStatus(_ search: SearchModel, _ source: NewsSource) -> SourceHarvestState? {
        guard search.dateQuery != nil else { return search.sourceProgress[source]?.state }
        switch search.sourceStatuses[source] {
        case .loading: return .loading
        case .found, .empty, .unavailable: return .complete
        case .partial: return .failed("Timp depășit, rezultate parțiale")
        case .failed: return .failed("Arhiva nu a răspuns")
        case .refused(let reason, _): return .failed(reason)
        case nil: return nil
        }
    }

    /// One quiet line per outlet that is still loading or could not deliver this day (never an
    /// alert), with "Reîncearcă" on a failure or a partial answer.
    @ViewBuilder
    private func archiveNotes(_ search: SearchModel) -> some View {
        let loading = search.query.activeSources.filter { search.sourceStatuses[$0] == .loading }
        let notes: [(NewsSource, String, Bool)] = search.query.activeSources.compactMap { source in
            switch search.sourceStatuses[source] {
            case .failed: (source, "\(source.displayName): arhiva nu a răspuns acum", true)
            case .refused(let reason, _): (source, "\(source.displayName): \(reason)", true)
            case .partial(let count): (source, "\(source.displayName): doar \(count) știri încărcate (timp depășit)", true)
            case .unavailable(let reason): (source, "\(source.displayName): \(reason)", false)
            case .empty: (source, "\(source.displayName): nicio știre în arhiva publică pentru această zi", false)
            case .found, .loading, nil: nil
            }
        }
        if let line = search.dayLine {
            ArchiveProgressStrip(line: line, onStop: search.stopReading)
        }
        if !notes.isEmpty || !loading.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                if loading.count > 1 {
                    HStack(spacing: 6) {
                        Spinner(.mini)
                        Text("Se încarcă: " + loading.map(\.displayName).joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(notes, id: \.0) { source, note, canRetry in
                    HStack(spacing: 6) {
                        Label(note, systemImage: canRetry ? "exclamationmark.triangle.fill" : "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if canRetry {
                            Button("Reîncearcă") { search.retry(source) }
                                .buttonStyle(.borderless)
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private func footer(_ search: SearchModel) -> some View {
        HStack {
            Spacer()
            if search.isLoadingMore {
                Spinner(.small)
            } else if search.canLoadMore, !search.isResearching {
                Button(search.dateQuery == nil ? "Încarcă articole mai vechi" : "Încarcă mai multe rezultate", systemImage: "arrow.down.circle") { search.loadMore() }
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

/// Capsule filter pill with an optional provider mark and archive status
/// (spinner, ✓ complet, + mai multe pagini, ⚠ eșuat).
struct FilterChip: View {
    let title: String
    var source: NewsSource?
    let isOn: Bool
    var status: SourceHarvestState?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let source { SourceMark(source: source, size: 14) }
                Text(title).monospacedDigit()
                statusMark
            }
            .font(.callout.weight(isOn ? .semibold : .regular))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .pillSurface(isOn: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .help(statusHelp)
    }

    @ViewBuilder
    private var statusMark: some View {
        switch status {
        case .loading:
            Spinner(.mini)
        case .limited:
            Image(systemName: "info.circle").font(.caption2.weight(.bold)).foregroundStyle(isOn ? Color.white : Color.secondary)
        case .complete:
            Image(systemName: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(isOn ? Color.white : Color.green)
        case .hasMore:
            Image(systemName: "plus").font(.caption2.weight(.bold)).foregroundStyle(isOn ? Color.white : Color.secondary)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.orange)
        case .idle, nil:
            EmptyView()
        }
    }

    private var statusHelp: String {
        switch status {
        case .loading: "Se caută…"
        case .complete: "✓ complet: toate rezultatele acestei surse"
        case .hasMore: "+ mai multe pagini disponibile"
        case .limited(let reason), .failed(let reason): reason
        case .idle, nil: ""
        }
    }
}

/// "În text: … context **match** context …" under a result found only in the cached body.
struct BodySnippetLine: View {
    let snippet: IndexedSearchHit.BodySnippet

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("În text")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color.secondary, in: .capsule)
            Text(highlighted)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.leading, 2)
        .accessibilityElement(children: .combine)
    }

    private var highlighted: AttributedString {
        let text = snippet.text
        var attributed = AttributedString(text)
        let characters = attributed.characters
        let lowerOffset = text.distance(from: text.startIndex, to: snippet.highlight.lowerBound)
        let length = text.distance(from: snippet.highlight.lowerBound, to: snippet.highlight.upperBound)
        guard lowerOffset + length <= characters.count else { return attributed }
        let lower = characters.index(characters.startIndex, offsetBy: lowerOffset)
        let upper = characters.index(lower, offsetBy: length)
        attributed[lower..<upper].backgroundColor = Color.yellow.opacity(0.38)
        attributed[lower..<upper].foregroundColor = .primary
        return attributed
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

/// The field of the page "Caută", always in sight above the results.
private struct SearchField: View {
    @Environment(AppModel.self) private var model
    private let focus = FocusState<Bool>()

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Caută", text: $model.searchText, prompt: Text("Caută (⌘K)"))
                .textFieldStyle(.plain)
                .font(.title3)
                .focused(focus.projectedValue)
                .onExitCommand { model.leaveSearch() }
            if !model.searchText.isEmpty {
                Button("Golește", systemImage: "xmark.circle.fill") {
                    model.searchText = ""
                    focus.wrappedValue = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Golește căutarea")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassSurface(in: .capsule)
        .padding(.horizontal, FeedMetrics.horizontalPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
        // Results that came from a click on a name keep the keyboard for the list (Space, J, K).
        .onAppear { if model.searchText.isEmpty { focus.wrappedValue = true } }
        .onChange(of: model.searchRequest) { focus.wrappedValue = true }
    }
}
