import StiriCore
import SwiftUI

/// Native, ad-free reader with font controls, bookmarking and an optional blocked web mode.
struct ReaderView: View {
    let article: Article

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

    init(article: Article) {
        self.article = article
        readerState = State(initialValue: ReaderModel(article: article))
    }

    var body: some View {
        Group {
            if let webTarget {
                // Created only while web mode is on; leaving it tears down the WKWebView entirely.
                WebModeContainer(url: webTarget.url, blocking: webTarget.blocking)
                    .id(webTarget)
            } else {
                ReaderContent(article: article, reader: reader, story: model.story(containing: article), find: find) {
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
            guard model.currentArticle?.id == article.id, !isWebMode else { return }
            withAnimation(.snappy(duration: 0.18)) { find.show() }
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
                model.notePublished(content.publishedAt, for: article)
            }
            await reader.loadRevision(using: model)
            // One re-check of a stale cached body (recent or saved stories): newsroom edits to the
            // text are archived and shown as ACTUALIZAT with the full diff.
            await reader.refreshIfStale(using: model.contentService, isSaved: model.isSaved(article))
            await reader.loadRevision(using: model)
        }
        .onExitCommand {
            if find.isVisible {
                find.dismiss()
            } else if isWebMode {
                isWebMode = false
            } else if !model.path.isEmpty {
                model.path.removeLast()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                ControlGroup {
                    Button("Micșorează textul", systemImage: "textformat.size.smaller", action: model.decreaseFont)
                        .disabled(model.readerFontScale <= 0.8 || isWebMode)
                    Button("Mărește textul", systemImage: "textformat.size.larger", action: model.increaseFont)
                        .disabled(model.readerFontScale >= 1.6 || isWebMode)
                }
                .help("Dimensiunea textului (⌘− / ⌘+)")

                Button("Caută în articol", systemImage: "magnifyingglass") {
                    withAnimation(.snappy(duration: 0.18)) {
                        if find.isVisible { find.dismiss() } else { find.show() }
                    }
                }
                .disabled(isWebMode)
                .help("Caută în articol (⌘F)")

                ReaderQuotesButton(article: article, reader: reader)
                    .disabled(isWebMode)

                Button(model.isSaved(article) ? "Șterge din salvate" : "Salvează pentru mai târziu",
                       systemImage: model.isSaved(article) ? "bookmark.fill" : "bookmark") {
                    model.toggleSaved(article)
                }
                .help(model.isSaved(article) ? "Șterge din salvate (⌘S)" : "Salvează pentru mai târziu (⌘S)")

                Button(model.isRead(article) ? "Marchează ca necitit" : "Marchează ca citit",
                       systemImage: model.isRead(article) ? "envelope.open" : "envelope.badge") {
                    model.toggleRead(article)
                }
                .help(model.isRead(article) ? "Marchează ca necitit (⇧⌘U)" : "Marchează ca citit (⇧⌘U)")

                Menu {
                    Button("Copiază referință text") { model.copy(.reference, article, content: reader.content) }
                    Button("Copiază link Markdown") { model.copy(.markdownLink, article, content: reader.content) }
                    Button("Copiază textul curat al articolului") { model.copy(.cleanText, article, content: reader.content) }
                } label: {
                    Label("Copiază referința", systemImage: "text.quote")
                } primaryAction: {
                    model.copy(.reference, article, content: reader.content)
                }
                .help("Copiază referința: Titlu — Autor, Sursă (dată) | link (⇧⌘C)")

                Toggle(isOn: isWebModeBinding) {
                    Label("Mod Web (fără reclame)", systemImage: "globe")
                }
                .help("Mod Web (fără reclame): pagina originală, cu reclamele și trackerele blocate")

                Button("Deschide în Safari", systemImage: "safari") {
                    model.openInSafari(article)
                }
                .help("Deschide în Safari (⌘O)")

                Menu("Mai multe", systemImage: "ellipsis.circle") {
                    Button("Evoluția subiectului", systemImage: "calendar.day.timeline.left") { model.showTimeline(for: article) }
                    if article.isUpdated || reader.revision != nil {
                        Button("Vezi modificările (ACTUALIZAT)", systemImage: "pencil.and.list.clipboard") { model.showRevision(article) }
                    }
                    Divider()
                    Button("Copiază link", systemImage: "link") { model.copyLink(article) }
                    if let author = model.author(for: article), !AuthorNormalizer.isDesk(author) {
                        Button("Toate articolele de \(author)", systemImage: "person.text.rectangle") { model.filterByAuthor(author) }
                    }
                    ShareLink(item: article.url) { Label("Partajează…", systemImage: "square.and.arrow.up") }
                }
            }
        }
    }
}

/// Scrollable article: header, lead image, body blocks, gallery and coverage comparison.
struct ReaderContent: View {
    let article: Article
    let reader: ReaderModel
    let story: RankedStory?
    var find: ReaderFindModel?
    var onCleanWebMode: () -> Void = {}

    @Environment(AppModel.self) private var model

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
                ReaderRevisionNote(article: article, revision: reader.revision)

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
                    if !extracted.gallery.isEmpty {
                        ReaderGallery(urls: extracted.gallery, source: article.source)
                    }
                    if extracted.method == .feedSummary {
                        FallbackNotice(article: article)
                    }
                case .failed:
                    ReaderBlocksView(blocks: [.paragraph(article.summary)], scale: scale, find: find)
                    FallbackNotice(article: article)
                }

                if let story, story.sourceCount > 1 {
                    Divider().padding(.vertical, 8)
                    CoverageList(story: story) { other in
                        if other.id != article.id { model.open(other) }
                    }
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
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.bottom, 60)
            .frame(maxWidth: .infinity)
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
        let date = content?.publishedAt ?? model.publishedDate(for: article)?.date
        let author = AuthorNormalizer.best([content?.author, model.author(for: article)])
        HStack(spacing: 6) {
            SourceMark(source: article.source, size: 18)
            if let author {
                AuthorLink(name: author).fontWeight(.semibold).foregroundStyle(.primary)
                if date != nil { Text("·") }
            }
            if let date {
                Text(RomanianDate.full(date))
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
        .background(Theme.card, in: .rect(cornerRadius: 10))
    }
}

/// What web mode shows: a page and its content-blocker profile.
struct WebModeTarget: Hashable {
    var url: URL
    var blocking: VideoFallback.Blocking
}
