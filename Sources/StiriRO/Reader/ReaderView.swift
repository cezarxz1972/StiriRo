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
                ReaderContent(article: article, reader: reader, story: model.story(containing: article)) {
                    isWebMode = true
                }
            }
        }
        .background(Theme.canvas)
        .navigationTitle(article.source.displayName)
        .task(id: article.id) {
            await reader.load(using: model.contentService)
            if reader.content?.video != nil { model.noteVideo(in: article) }
            // Always refresh and persist the byline when an article is opened.
            model.noteAuthor(reader.content?.author, for: article)
        }
        .onExitCommand {
            if isWebMode {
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
    var onCleanWebMode: () -> Void = {}

    @Environment(AppModel.self) private var model

    var body: some View {
        let scale = model.readerFontScale
        let content = reader.content
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SourceWordmark(source: article.source, size: 14)
                    .padding(.top, 28)

                Text(content?.title ?? article.title)
                    .displayFont(size: 34 * scale, weight: .bold)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)

                ReaderByline(article: article, content: content)
                ReaderRevisionNote(article: article)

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
                        Text(article.summary)
                            .font(.system(size: 19 * scale, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Se încarcă articolul complet…").foregroundStyle(.secondary)
                    }
                case .loaded(let extracted):
                    ReaderBlocksView(blocks: extracted.blocks, scale: scale)
                    if !extracted.gallery.isEmpty {
                        ReaderGallery(urls: extracted.gallery, source: article.source)
                    }
                    if extracted.method == .feedSummary {
                        FallbackNotice(article: article)
                    }
                case .failed:
                    ReaderBlocksView(blocks: [.paragraph(article.summary)], scale: scale)
                    FallbackNotice(article: article)
                }

                if let story, story.sourceCount > 1 {
                    Divider().padding(.vertical, 8)
                    CoverageList(story: story) { other in
                        if other.id != article.id { model.open(other) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.bottom, 60)
            .frame(maxWidth: .infinity)
        }
    }
}

struct ReaderByline: View {
    let article: Article
    let content: ExtractedArticle?

    @Environment(AppModel.self) private var model

    var body: some View {
        let date = content?.publishedAt ?? article.publishedAt
        let author = AuthorNormalizer.best([content?.author, model.author(for: article)])
        HStack(spacing: 6) {
            SourceMark(source: article.source, size: 18)
            if let author {
                AuthorLink(name: author).fontWeight(.semibold).foregroundStyle(.primary)
                Text("·")
            }
            Text(RomanianDate.full(date))
            if let minutes = content?.readingMinutes {
                Text("·")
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
