import AppKit
import StiriCore
import SwiftUI

/// The "…" menu on every card: save, open in Safari, copy link.
///
/// The menu is built when it opens. A SwiftUI `Menu` builds its dozen items and their symbols for
/// every card on the page, several times over where the footer tries more than one layout.
struct StoryMenu: View {
    let article: Article
    @Environment(AppModel.self) private var model
    @Environment(QuickLookController.self) private var quickLook: QuickLookController?

    var body: some View {
        Button(action: open) {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 20)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Mai multe opțiuni")
    }

    private func open() {
        let items = StoryMenuItems(article: article).environment(model).environment(quickLook)
        NSHostingMenu(rootView: items).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

/// Shared between the "…" menu, the card's context menu and the reader.
struct StoryMenuItems: View {
    let article: Article
    /// The reader's extracted body, when shown from the reader.
    var content: ExtractedArticle?
    @Environment(AppModel.self) private var model
    @Environment(QuickLookController.self) private var quickLook: QuickLookController?

    var body: some View {
        Button("Deschide în tab nou", systemImage: "plus.square.on.square") {
            model.openInNewTab(article)
        }
        if let quickLook {
            Button("Quick Look (Space)", systemImage: "eye") {
                quickLook.preview(article)
            }
        }
        Divider()
        Button(model.isSaved(article) ? "Șterge din salvate" : "Salvează pentru mai târziu",
               systemImage: model.isSaved(article) ? "bookmark.slash" : "bookmark") {
            model.toggleSaved(article)
        }
        Button(model.isRead(article) ? "Marchează ca necitit" : "Marchează ca citit",
               systemImage: model.isRead(article) ? "circle.fill" : "checkmark.circle") {
            model.toggleRead(article)
        }
        Divider()
        CopyReferenceMenu(article: article, content: content)
        Button("Copiază link", systemImage: "link") {
            model.copyLink(article)
        }
        Button("Deschide în Safari", systemImage: "safari") {
            model.openInSafari(article)
        }
        Divider()
        if article.isUpdated {
            Button("Vezi modificările (ACTUALIZAT)", systemImage: "pencil.and.list.clipboard") {
                model.showRevision(article)
            }
        }
        Button("Evoluția subiectului", systemImage: "calendar.day.timeline.left") {
            model.showTimeline(for: article)
        }
        if let author = model.author(for: article), !AuthorNormalizer.isDesk(author) {
            Divider()
            Button("Toate articolele de \(author)", systemImage: "person.text.rectangle") {
                model.filterByAuthor(author)
            }
        }
    }
}

/// "Copiază referința" submenu: citation, Markdown link, clean text.
struct CopyReferenceMenu: View {
    let article: Article
    var content: ExtractedArticle?
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu("Copiază referința", systemImage: "text.quote") {
            Button("Copiază referință text") { model.copy(.reference, article, content: content) }
            Button("Copiază link Markdown") { model.copy(.markdownLink, article, content: content) }
            Button("Copiază textul curat al articolului") { model.copy(.cleanText, article, content: content) }
        }
    }
}

/// Clickable byline: subtle underline and pointing hand on hover; shows every article by
/// this journalist (local cache and the outlets' archives).
struct AuthorLink: View {
    let name: String
    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let isHoveredState = State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { isHoveredState.wrappedValue }
        nonmutating set { isHoveredState.wrappedValue = newValue }
    }

    var body: some View {
        Button {
            model.filterByAuthor(name)
        } label: {
            Text(name).underline(isHovered)
        }
        .buttonStyle(.plain)
        .onHoverAtRest { isHovered = $0 }
        .pointerStyle(.link)
        .help("Toate articolele de \(name)")
        .accessibilityHint("Arată toate articolele acestui autor")
    }
}

/// Headline color: read articles are subtly dimmed, staying well above WCAG contrast
/// (and dimmed less under Increase Contrast).
struct ReadHeadlineStyle: ViewModifier {
    let isRead: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.foregroundStyle(Color.primary.opacity(isRead ? (contrast == .increased ? 0.8 : 0.62) : 1))
    }
}

extension View {
    func readHeadline(_ isRead: Bool) -> some View { modifier(ReadHeadlineStyle(isRead: isRead)) }
}
