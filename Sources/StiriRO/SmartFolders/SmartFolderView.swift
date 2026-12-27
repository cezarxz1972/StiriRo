import StiriCore
import SwiftUI

/// One „Dosar inteligent": its matches from the whole local index, newest first, paged in SQLite
/// (60 rows a page). Rows reload when the folder changes or after a refresh / read change bumps
/// `smartFolderRevision`; nothing here polls or fetches.
struct SmartFolderView: View {
    let folderID: String

    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let articlesState = State<[Article]>(initialValue: [])
    private var articles: [Article] {
        get { articlesState.wrappedValue }
        nonmutating set { articlesState.wrappedValue = newValue }
    }
    private let totalState = State<Int>(initialValue: 0)
    private let limitState = State<Int>(initialValue: SmartFolderView.pageSize)
    private var limit: Int {
        get { limitState.wrappedValue }
        nonmutating set { limitState.wrappedValue = newValue }
    }
    private let loadedState = State<Bool>(initialValue: false)

    static let pageSize = 60

    var body: some View {
        if let folder = model.smartFolder(id: folderID) {
            content(folder)
                .task(id: ReloadKey(folder: folder, revision: model.smartFolderRevision, limit: limit)) {
                    await reload(folder)
                }
        } else {
            ContentUnavailableView("Dosarul nu mai există", systemImage: "folder.badge.questionmark")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.canvas)
        }
    }

    private struct ReloadKey: Equatable {
        let folder: SmartFolder
        let revision: Int
        let limit: Int
    }

    private func reload(_ folder: SmartFolder) async {
        guard let store = model.store else { return }
        let rows = await store.smartFolderArticles(folder, limit: limit)
        let total = await store.smartFolderCount(folder)
        guard !Task.isCancelled else { return }
        articles = rows
        totalState.wrappedValue = total
        loadedState.wrappedValue = true
    }

    private func content(_ folder: SmartFolder) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                header(folder)
                if articles.isEmpty {
                    if loadedState.wrappedValue {
                        ContentUnavailableView("Niciun articol încă", systemImage: folder.icon,
                                               description: Text("Dosarul se actualizează singur după fiecare reîmprospătare a știrilor."))
                            .frame(maxWidth: .infinity, minHeight: 260)
                    }
                } else {
                    ForEach(articles) { article in
                        let exact = RomanianDate.exact(model.publishedDate(for: article))
                        ArticleRow(article: article, showsDate: exact != nil) {
                            Text(exact ?? "").monospacedDigit()
                        }
                        .id(article.id)
                    }
                    if articles.count < totalState.wrappedValue {
                        Button("Încarcă mai multe") { limit += Self.pageSize }
                            .buttonStyle(.bordered)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                }
            }
            .padding(.horizontal, FeedMetrics.horizontalPadding)
            .padding(.bottom, 40)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .softTopEdge()
        .background(Theme.canvas)
        .quickLook(articles)
        .fetchesImagesAhead(articles)
    }

    private func header(_ folder: SmartFolder) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: folder.icon)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(folder.name)
                    .displayFont(size: 34, weight: .heavy)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Marchează toate ca citite", systemImage: "envelope.open") { model.markSmartFolderRead(folder) }
                    .disabled((model.smartFolderUnread[folder.id] ?? 0) == 0)
                Button("Editează", systemImage: "slider.horizontal.3") { model.editSmartFolder(folder) }
            }
            .buttonStyle(.bordered)
            SmartFolderSummary(folder: folder, total: totalState.wrappedValue, unread: model.smartFolderUnread[folder.id] ?? 0)
        }
        .padding(.top, 22)
        .padding(.bottom, 6)
    }
}

/// "„Iohannis” OR „Bolojan” · Digi24, HotNews · Politică · 42 articole · 5 necitite".
struct SmartFolderSummary: View {
    let folder: SmartFolder
    let total: Int
    let unread: Int

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(2)
    }

    private var text: String {
        var parts: [String] = []
        let query = folder.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty { parts.append(query) }
        if let author = folder.author { parts.append("Autor: \(author)") }
        if !folder.sources.isEmpty { parts.append(folder.sources.map(\.displayName).joined(separator: ", ")) }
        if !folder.newsCategories.isEmpty { parts.append(folder.newsCategories.map(\.displayName).joined(separator: ", ")) }
        parts.append(RomanianCount.format(total, one: "articol", many: "articole"))
        if unread > 0 { parts.append(RomanianCount.format(unread, one: "necitit", many: "necitite") + " (7 zile)") }
        return parts.joined(separator: " · ")
    }
}
