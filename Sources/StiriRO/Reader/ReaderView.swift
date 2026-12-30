import StiriCore
import SwiftUI

/// Native, ad-free reader with font controls, bookmarking and an optional blocked web mode.
struct ReaderView: View {
    let article: Article
    /// Where this reader sits: pushed / single tab, or one side of „Compară alături".
    var pane: ReaderPane = .single

    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let readerState: State<ReaderModel>
    private var reader: ReaderModel { readerState.wrappedValue }
    /// Find in article (⌘F).
    private let findState = State<ReaderFindModel>(initialValue: ReaderFindModel())
    private var find: ReaderFindModel { findState.wrappedValue }
    /// Non-nil while web mode is on: the page and blocker profile it shows.
    private let webTargetState = State<WebModeTarget?>(initialValue: nil)
    private var webTarget: WebModeTarget? {
        get { webTargetState.wrappedValue }
        nonmutating set { webTargetState.wrappedValue = newValue }
    }
    /// The quotes popover asked for from „•••".
    private let showsQuotesState = State<Bool>(initialValue: false)
    private var isWebMode: Bool {
        get { webTarget != nil }
        nonmutating set { webTarget = newValue ? cleanWebTarget : nil }
    }
    private var isWebModeBinding: Binding<Bool> {
        Binding(get: { webTarget != nil }, set: { isWebMode = $0 })
    }

    /// "Mod web curat": the article page, with the player-safe blocker for players that refuse
    /// to start behind a full ad blocker (Observator).
    private var cleanWebTarget: WebModeTarget {
        WebModeTarget(
            url: VideoFallback.cleanWebURL(articleURL: article.url),
            blocking: VideoFallback.blocking(for: article.source, hasVideo: reader.content?.video != nil)
        )
    }

    /// Esc, one layer at a time: the find bar, web mode, then the split pane, tab or pushed reader.
    private func stepBack() -> Bool {
        if find.isVisible {
            find.dismiss()
        } else if isWebMode {
            isWebMode = false
        } else {
            return model.readerEscape(pane: pane)
        }
        return true
    }

    /// - Parameter reader: the tab's kept reader state (text, scroll position), so switching
    ///   tabs never reloads; a pushed reader makes its own.
    init(article: Article, reader: ReaderModel? = nil, pane: ReaderPane = .single) {
        self.article = article
        self.pane = pane
        readerState = State(initialValue: reader ?? ReaderModel(article: article))
    }

    /// The left / only reader owns the window toolbar; the right split pane has its own header.
    private var ownsToolbar: Bool { pane != .secondary }

    var body: some View {
        Group {
            if let webTarget {
                // Created only while web mode is on; leaving it tears down the WKWebView entirely.
                WebModeContainer(url: webTarget.url, blocking: webTarget.blocking)
                    .id(webTarget)
            } else {
                ReaderContent(article: article, reader: reader, story: model.story(containing: article), find: find, pane: pane) {
                    isWebMode = true
                }
                .overlay(alignment: .top) {
                    if find.isVisible {
                        ReaderFindBar(find: find)
                            .padding(.top, 10)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
            }
        }
        .onChange(of: model.findRequest) {
            // ⌘F from the menu: only the reader on top of the stack answers.
            guard ownsToolbar, model.currentArticle?.id == article.id, !isWebMode else { return }
            withAnimation(.snappy(duration: 0.18)) { find.show() }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if pane == .secondary {
                SplitPaneHeader(article: article)
            }
        }
        .background(Theme.canvas)
        .navigationTitle(article.source.displayName)
        .task(id: article.id) {
            await reader.load(using: model.contentService)
            if reader.content?.video != nil { model.noteVideo(in: article) }
            // Write-back: the byline the Reader shows reaches every card, the feed cache and the
            // search index at once ("none" only counts when the page itself was read).
            if let content = reader.content, content.author != nil || content.method != .feedSummary {
                model.noteAuthor(content.author, for: article)
            }
            // The page's own publication date verifies an unknown one on every card and row.
            if let content = reader.content, content.method != .feedSummary {
                model.notePublished(content.verifiedDate, for: article)
                model.notePicture(content.leadImageURL, for: article)
            }
            await reader.loadRevision(using: model)
            // One re-check of a stale cached body (recent or saved stories): newsroom edits to the
            // text are archived and shown as ACTUALIZAT with the full diff.
            await reader.refreshIfStale(using: model.contentService, isSaved: model.isSaved(article))
            if let content = reader.content, content.method != .feedSummary { model.notePicture(content.leadImageURL, for: article) }
            await reader.loadRevision(using: model)
        }
        // Without focus the key belongs to the reader in front; the right pane answers when focused.
        .onEscapeKey { ownsToolbar && model.currentArticle?.id == article.id && stepBack() }
        .onExitCommand { _ = stepBack() }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                // Reader tabs cover the list: the way back to it (the tabs stay).
                if ownsToolbar, model.isWorkspaceVisible {
                    Button("Înapoi la listă", systemImage: "chevron.backward") { model.showFeed() }
                        .help("Înapoi la listă; taburile rămân deschise (⌘[)")
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if ownsToolbar {
                    toolbarItems
                }
            }
        }
    }

    /// Four controls everyone uses; everything else is one click away in „•••".
    @ViewBuilder
    private var toolbarItems: some View {
        if isWebMode {
            // The only extra control, and only while there is something to come back from.
            Button("Înapoi la Reader", systemImage: "doc.plaintext") { isWebMode = false }
                .labelStyle(.titleAndIcon)
                .help("Închide modul web (Esc)")
        }

        Menu {
            Button("Mărește textul", systemImage: "textformat.size.larger", action: model.increaseFont)
                .disabled(model.readerFontScale >= 1.6)
            Button("Micșorează textul", systemImage: "textformat.size.smaller", action: model.decreaseFont)
                .disabled(model.readerFontScale <= 0.8)
            Button("Dimensiune implicită (\(Int((model.readerFontScale * 100).rounded()))%)", action: model.resetFont)
                .disabled(model.readerFontScale == 1)
        } label: {
            Label("Dimensiunea textului", systemImage: "textformat.size")
        }
        .disabled(isWebMode)
        .help("AA: dimensiunea textului (⌘− / ⌘+)")

        Button("Caută în articol", systemImage: "magnifyingglass") {
            withAnimation(.snappy(duration: 0.18)) {
                if find.isVisible { find.dismiss() } else { find.show() }
            }
        }
        .disabled(isWebMode)
        .help("Caută în articol (⌘F)")

        Button(model.isSaved(article) ? "Șterge din salvate" : "Salvează pentru mai târziu",
               systemImage: model.isSaved(article) ? "bookmark.fill" : "bookmark") {
            model.toggleSaved(article)
        }
        .help(model.isSaved(article) ? "Șterge din salvate (⌘S)" : "Salvează pentru mai târziu (⌘S)")

        ReaderShareButton(article: article, title: reader.content?.title ?? article.title)

        moreMenu
    }

    private var moreMenu: some View {
        let quotes = reader.quotes.count
        return Menu {
            Section {
                Button(quotes == 0 ? "Citate" : "Citate (\(quotes))", systemImage: "quote.opening") { showsQuotesState.wrappedValue = true }
                    .disabled(isWebMode || quotes == 0)
                Button(model.isWorkspaceVisible && model.tabs.active?.isSplit == true ? "Închide comparația" : "Compară alături",
                       systemImage: "rectangle.split.2x1") { model.toggleSplit(for: article) }
                Button("Evoluția subiectului", systemImage: "calendar.day.timeline.left") { model.showTimeline(for: article) }
                if article.isUpdated || reader.revision != nil {
                    Button("Vezi modificările (ACTUALIZAT)", systemImage: "pencil.and.list.clipboard") { model.showRevision(article) }
                }
                if let author = model.author(for: article), !AuthorNormalizer.isDesk(author) {
                    Button("Toate articolele de \(author)", systemImage: "person.text.rectangle") { model.filterByAuthor(author) }
                }
            }
            Section {
                Button("Arhivă Wayback", systemImage: "clock.arrow.circlepath") {
                    isWebMode = false
                    Task { await reader.checkWayback(using: model.wayback) }
                }
                Toggle("Mod web curat", systemImage: "globe", isOn: isWebModeBinding)
                Button("Deschide în Safari", systemImage: "safari") { model.openInSafari(article) }
            }
            Section {
                Menu("Copiază citare / MD", systemImage: "text.quote") {
                    Button("Copiază referință text") { model.copy(.reference, article, content: reader.content) }
                    Button("Copiază link Markdown") { model.copy(.markdownLink, article, content: reader.content) }
                    Button("Copiază textul curat al articolului") { model.copy(.cleanText, article, content: reader.content) }
                }
                Button("Copiază link", systemImage: "link") { model.copyLink(article) }
            }
            Section {
                Button(model.isRead(article) ? "Marchează ca necitit" : "Marchează ca citit",
                       systemImage: model.isRead(article) ? "envelope.badge" : "envelope.open") { model.toggleRead(article) }
                Button("Deschide link în Reader…", systemImage: "link.badge.plus") { model.showOpenLink() }
            }
        } label: {
            Label("Mai multe", systemImage: "ellipsis.circle")
        }
        .menuIndicator(.hidden)
        .help("Citate, comparație, arhivă, mod web, copiere…")
        .popover(isPresented: showsQuotesState.projectedValue, arrowEdge: .bottom) {
            ReaderQuotesPopover(article: article, reader: reader)
                .environment(model)
        }
    }
}

/// What this article has beyond its text, right under the byline and only when it has it.
struct ReaderContextPills: View {
    let article: Article
    let reader: ReaderModel
    let story: RankedStory?
    let pane: ReaderPane

    @Environment(AppModel.self) private var model
    private let showsQuotesState = State<Bool>(initialValue: false)

    var body: some View {
        let quotes = reader.quotes.count
        let sources = pane == .single ? story?.sourceCount ?? 1 : 1
        if quotes > 0 || sources > 1 {
            HStack(spacing: Theme.Spacing.small) {
                if quotes > 0 {
                    pill(RomanianCount.format(quotes, one: "citat", many: "citate"), symbol: "quote.opening") { showsQuotesState.wrappedValue = true }
                        .help("Citatele din articol")
                        .popover(isPresented: showsQuotesState.projectedValue, arrowEdge: .bottom) {
                            ReaderQuotesPopover(article: article, reader: reader)
                                .environment(model)
                        }
                }
                if sources > 1 {
                    pill("Compară \(sources) surse", symbol: "rectangle.split.2x1") { model.toggleSplit(for: article) }
                        .help("Altă sursă despre același subiect, în paralel")
                }
            }
        }
    }

    private func pill(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Theme.accent.opacity(0.12), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}

/// Scrollable article: header, lead image, body blocks, gallery and coverage comparison.
struct ReaderContent: View {
    let article: Article
    let reader: ReaderModel
    let story: RankedStory?
    var find: ReaderFindModel?
    var pane: ReaderPane = .single
    var onCleanWebMode: () -> Void = {}

    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    /// Restores a tab's scroll offset when it comes back to the front.
    private let positionState = State<ScrollPosition>(initialValue: ScrollPosition(edge: .top))

    /// What the find bar searches: exactly the text on screen in this phase.
    private var findSegments: [ArticleTextFinder.Segment] {
        let title = reader.content?.title ?? article.title
        switch reader.phase {
        case .loading:
            return ArticleTextFinder.segments(title: title, lead: article.summary, blocks: [])
        case .loaded(let extracted):
            return ArticleTextFinder.segments(title: title, blocks: extracted.blocks)
        case .failed:
            return ArticleTextFinder.segments(title: title, blocks: [.paragraph(article.summary)])
        }
    }

    private func styled(_ text: String, _ segment: ArticleTextFinder.SegmentID) -> Text {
        guard let find, find.bySegment[segment] != nil else { return Text(text) }
        return Text(find.attributed(text, segment: segment))
    }

    var body: some View {
        let scale = model.readerFontScale
        let content = reader.content
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SourceWordmark(source: article.source, size: 14)
                    .padding(.top, 28)
                    // Room for the floating find bar.
                    .padding(.top, find?.isVisible == true ? 36 : 0)

                styled(content?.title ?? article.title, .title)
                    .id(ReaderFindModel.scrollID(.title))
                    .displayFont(size: 34 * scale, weight: .bold)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)

                ReaderByline(article: article, content: content)
                ReaderContextPills(article: article, reader: reader, story: story, pane: pane)
                ReaderRevisionNote(article: article, revision: reader.revision)
                if let snapshot = reader.archivedSnapshot {
                    ArchivedCopyBanner(snapshot: snapshot)
                } else if reader.offersWayback || reader.wayback != .idle {
                    WaybackCard(article: article, reader: reader)
                }

                if let video = content?.video {
                    // Poster only until the user presses play; torn down when the reader closes.
                    ReaderVideoSection(video: video, article: article, posterURL: content?.leadImageURL ?? article.imageURL,
                                       onCleanWebMode: onCleanWebMode)
                        .id(article.id)
                } else {
                    RemoteImage(url: content?.leadImageURL ?? article.imageURL, source: article.source, articleURL: article.url)
                        .aspectRatio(16 / 10, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: Theme.cornerRadius))
                }

                switch reader.phase {
                case .loading:
                    if !article.summary.isEmpty {
                        styled(article.summary, .lead)
                            .id(ReaderFindModel.scrollID(.lead))
                            .font(.system(size: 19 * scale, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        Spinner(.small)
                        Text("Se încarcă articolul complet…").foregroundStyle(.secondary)
                    }
                case .loaded(let extracted):
                    ReaderBlocksView(blocks: extracted.blocks, scale: scale, find: find)
                    if !extracted.photosOutsideText.isEmpty {
                        ReaderGallery(urls: extracted.photosOutsideText, source: article.source)
                    }
                    if extracted.method == .feedSummary {
                        FallbackNotice(article: article)
                    }
                case .failed:
                    ReaderBlocksView(blocks: [.paragraph(article.summary)], scale: scale, find: find)
                    FallbackNotice(article: article)
                }

                if reader.phase != .loading { EntityStrip(article: article, content: content) }

                if let story, story.sourceCount > 1 {
                    Divider().padding(.vertical, 8)
                    CoverageList(
                        story: story,
                        onSelect: { other in
                            guard other.id != article.id else { return }
                            if pane == .secondary { model.setSplitArticle(other) } else { model.open(other) }
                        },
                        currentID: article.id,
                        onCompare: pane == .secondary ? nil : { other in model.compareSideBySide(article, with: other) }
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    model.showTimeline(for: article)
                } label: {
                    Label("Evoluția subiectului", systemImage: "calendar.day.timeline.left")
                }
                .buttonStyle(.bordered)
                .help("Toate articolele despre acest subiect, zi cu zi, din arhiva locală")
            }
            // About 70 characters a line at every text size.
            .frame(maxWidth: 720 * min(max(scale, 1), 1.3), alignment: .leading)
            // Narrower editorial margins in each half of the split reader.
            .padding(.horizontal, pane == .single ? 40 : 28)
            .padding(.bottom, 60)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(positionState.projectedValue)
        .onScrollGeometryChange(for: Double.self) { geometry in
            geometry.contentOffset.y
        } action: { _, offset in
            reader.scrollOffset = offset
        }
        .task(id: article.id) {
            // Back to where this tab was left (the text is already loaded: no reload).
            let offset = reader.scrollOffset
            guard offset > 1 else { return }
            // The height of blocks not laid out yet is an estimate, so the first jump can fall short.
            for _ in 0..<4 {
                await Task.yield()
                positionState.wrappedValue.scrollTo(y: offset)
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled, abs(reader.scrollOffset - offset) > 2 else { return }
            }
        }
        .onChange(of: find?.scrollRequest) {
            guard let match = find?.currentMatch else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                proxy.scrollTo(ReaderFindModel.scrollID(match.segment), anchor: .center)
            }
        }
        }
        .onAppear { find?.setSegments(findSegments) }
        .onChange(of: reader.phase) { find?.setSegments(findSegments) }
    }
}

struct ReaderByline: View {
    let article: Article
    let content: ExtractedArticle?

    @Environment(AppModel.self) private var model

    var body: some View {
        let date = content?.verifiedDate ?? model.publishedDate(for: article)
        let author = AuthorNormalizer.best([content?.author, model.author(for: article)])
        HStack(spacing: 6) {
            SourceMark(source: article.source, size: 18)
            if let author {
                AuthorLink(name: author).fontWeight(.semibold).foregroundStyle(.primary)
                if RomanianDate.full(date) != nil { Text("·") }
            }
            if let date = RomanianDate.full(date) {
                Text(date)
            }
            if date != nil, let edited = model.outletEdit(for: article) {
                Text("· Actualizat \(RomanianDate.stamp(edited))")
                    .foregroundStyle(UpdateTint.foreground)
                    .help("Ultima actualizare făcută de redacție: \(RomanianDate.full(edited))")
            }
            if let minutes = content?.readingMinutes {
                if author != nil || date != nil { Text("·") }
                Text("\(minutes) min de citit")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
}

/// Shown when only the RSS summary is available.
struct FallbackNotice: View {
    let article: Article
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.text.magnifyingglass")
                .foregroundStyle(.secondary)
            Text("Textul complet nu a putut fi extras.")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Deschide în Safari") { model.openInSafari(article) }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
        }
        .padding(12)
        .cardSurface(radius: Theme.innerRadius)
    }
}

/// What web mode shows: a page and its content-blocker profile.
struct WebModeTarget: Hashable {
    var url: URL
    var blocking: VideoFallback.Blocking
}

/// Link rot: the page is gone (404/410), unreachable or empty. One click asks the Wayback
/// Machine for its closest capture; nothing is looked up automatically.
struct WaybackCard: View {
    let article: Article
    let reader: ReaderModel
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 8) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if reader.wayback != .idle && !reader.offersWayback {
                Button("Închide", systemImage: "xmark") { reader.dismissWayback() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .cardSurface(radius: Theme.innerRadius)
    }

    @ViewBuilder
    private var content: some View {
        switch reader.wayback {
        case .idle:
            Text("Pagina nu mai poate fi citită (ștearsă, mutată sau indisponibilă).")
                .font(.callout.weight(.semibold))
            Text("Wayback Machine (archive.org) păstrează copii ale multor articole.")
                .font(.callout)
                .foregroundStyle(.secondary)
            searchButton("Caută în Wayback Machine")
        case .checking:
            HStack(spacing: 8) {
                Spinner(.small)
                Text("Se caută în Wayback Machine…").foregroundStyle(.secondary)
            }
        case .found(let snapshot), .loadingCopy(let snapshot):
            Text("Copie arhivată: \(snapshot.dayText)")
                .font(.callout.weight(.semibold))
                .monospacedDigit()
            HStack(spacing: 8) {
                if case .loadingCopy = reader.wayback {
                    Spinner(.small)
                    Text("Se încarcă copia…").foregroundStyle(.secondary)
                } else {
                    Button("Citește copia în Reader") {
                        Task { await reader.loadArchivedCopy(snapshot, using: model.wayback) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }
                Button("Deschide pe web.archive.org") { model.openURLInSafari(snapshot.snapshotURL) }
                    .buttonStyle(.bordered)
            }
        case .notArchived:
            Text("Wayback Machine nu are nicio copie arhivată a acestei pagini.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
            searchButton("Reîncearcă")
        }
    }

    private func searchButton(_ title: String) -> some View {
        Button(title, systemImage: "magnifyingglass") {
            Task { await reader.checkWayback(using: model.wayback) }
        }
        .buttonStyle(.bordered)
    }
}

/// Amber notice over a body read from the Internet Archive instead of the live page.
struct ArchivedCopyBanner: View {
    let snapshot: WaybackSnapshot
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "archivebox.fill")
                .foregroundStyle(.orange)
            Text("Copie arhivată din Wayback Machine · \(snapshot.dayText)")
                .font(.callout.weight(.semibold))
                .monospacedDigit()
            Spacer()
            Button("Deschide pe web.archive.org") { model.openURLInSafari(snapshot.snapshotURL) }
                .buttonStyle(.link)
                .font(.callout)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.orange.opacity(0.14), in: .rect(cornerRadius: Theme.innerRadius))
        .overlay { RoundedRectangle(cornerRadius: Theme.innerRadius).strokeBorder(Color.orange.opacity(0.45), lineWidth: 1) }
        .accessibilityElement(children: .combine)
    }
}
