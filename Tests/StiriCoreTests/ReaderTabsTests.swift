import Foundation
import Testing
@testable import StiriCore

/// Lightweight article stand-in for the generic tab manager.
private struct Page: Identifiable, Hashable, Sendable {
    let id: String
    var title = ""
}

@Suite("Reader tabs and split reader")
struct ReaderTabsTests {
    private typealias Tabs = ReaderTabManager<Page>

    private func page(_ n: Int) -> Page { Page(id: "https://site.ro/\(n)", title: "Articol \(n)") }

    @Test("Opening inserts after the active tab and focuses it; the tab bar appears from two tabs")
    func openAndActivate() {
        var tabs = Tabs()
        #expect(tabs.isEmpty && !tabs.showsTabBar && tabs.active == nil)
        guard case .opened(let first, nil) = tabs.open(page(1)) else { Issue.record("expected a new tab"); return }
        #expect(tabs.activeID == first)
        #expect(!tabs.showsTabBar)
        tabs.open(page(2))
        #expect(tabs.showsTabBar)
        tabs.activate(first)
        tabs.open(page(3))
        // Safari order: a new tab goes right after the one it was opened from.
        #expect(tabs.tabs.map(\.item.id) == [page(1).id, page(3).id, page(2).id])
        #expect(tabs.active?.item == page(3))
    }

    @Test("Opening an article already open focuses that tab instead of duplicating it")
    func duplicateFocus() {
        var tabs = Tabs()
        tabs.open(page(1))
        let second = tabs.open(page(2))
        guard case .opened(let secondID, _) = second else { Issue.record("expected a new tab"); return }
        tabs.open(page(3))
        let again = tabs.open(Page(id: page(2).id, title: "Titlu actualizat"))
        #expect(again == .focusedExisting(secondID))
        #expect(tabs.count == 3)
        #expect(tabs.activeID == secondID)
        // The fresher data of the same URL replaces the old copy.
        #expect(tabs.active?.item.title == "Titlu actualizat")
    }

    @Test("At most 8 tabs: the least recently used inactive tab is closed for a 9th")
    func capacity() {
        var tabs = Tabs()
        #expect(Tabs.defaultCapacity == 8)
        for n in 1...8 { tabs.open(page(n)) }
        #expect(tabs.count == 8)
        // Tab 1 is used again, so tab 2 is now the least recently used.
        if let one = tabs.tab(showing: page(1).id) { tabs.activate(one.id) }
        let outcome = tabs.open(page(9))
        guard case .opened(_, let evicted) = outcome else { Issue.record("expected a new tab"); return }
        #expect(evicted == page(2))
        #expect(tabs.count == 8)
        #expect(tabs.tab(showing: page(2).id) == nil)
        #expect(tabs.active?.item == page(9))
        // Never more than the cap, however many are opened.
        for n in 10...30 { tabs.open(page(n)) }
        #expect(tabs.count == 8)
    }

    @Test("A cap of one replaces the only tab")
    func capacityOne() {
        var tabs = Tabs(capacity: 1)
        tabs.open(page(1))
        let outcome = tabs.open(page(2))
        #expect(outcome == .opened(tabs.activeID ?? -1, evicted: page(1)))
        #expect(tabs.tabs.map(\.item) == [page(2)])
    }

    @Test("Closing the active tab focuses its right neighbour, else the left one; the last close empties")
    func closeFallback() {
        var tabs = Tabs()
        for n in 1...4 { tabs.open(page(n)) }
        // Order: 1 2 3 4 (each opened after the previous active).
        #expect(tabs.tabs.map(\.item) == [page(1), page(2), page(3), page(4)])
        tabs.activate(index: 1)
        tabs.closeActive()
        #expect(tabs.active?.item == page(3))
        tabs.activate(index: 2) // page 4, the last one
        tabs.closeActive()
        #expect(tabs.active?.item == page(3))
        // Closing an inactive tab keeps the active one.
        if let one = tabs.tab(showing: page(1).id) { tabs.close(one.id) }
        #expect(tabs.active?.item == page(3))
        #expect(tabs.count == 1)
        let last = tabs.closeActive()
        #expect(last?.item == page(3))
        #expect(tabs.isEmpty && tabs.activeID == nil)
        let none = tabs.closeActive()
        #expect(none == nil)
    }

    @Test("⌃Tab / ⌃⇧Tab wrap around; ⌘1…⌘8 pick by position and ignore missing ones")
    func switching() {
        var tabs = Tabs()
        for n in 1...3 { tabs.open(page(n)) }
        tabs.selectNext()
        #expect(tabs.active?.item == page(1))
        tabs.selectPrevious()
        #expect(tabs.active?.item == page(3))
        tabs.selectPrevious()
        #expect(tabs.active?.item == page(2))
        tabs.activate(index: 0)
        #expect(tabs.active?.item == page(1))
        tabs.activate(index: 7)
        #expect(tabs.active?.item == page(1))
        var empty = Tabs()
        empty.selectNext()
        #expect(empty.active == nil)
    }

    @Test("Split pane: attach, refuse self-compare, swap, detach; inactive tabs keep their own split")
    func splitPane() {
        var tabs = Tabs()
        tabs.open(page(1))
        let selfCompare = tabs.attachSplit(page(1))
        #expect(!selfCompare)
        let attached = tabs.attachSplit(page(2))
        #expect(attached)
        #expect(tabs.active?.split == page(2))
        #expect(tabs.active?.isSplit == true)
        tabs.swapSplit()
        #expect(tabs.active?.item == page(2))
        #expect(tabs.active?.split == page(1))
        let firstTab = tabs.activeID
        tabs.open(page(3))
        #expect(tabs.active?.split == nil)
        #expect(tabs.retainedItemIDs == [page(1).id, page(2).id, page(3).id])
        if let firstTab { tabs.activate(firstTab) }
        #expect(tabs.active?.split == page(1))
        let detached = tabs.detachSplit()
        #expect(detached == page(1))
        #expect(tabs.active?.split == nil)
        let nothing = tabs.detachSplit()
        #expect(nothing == nil)
        #expect(tabs.retainedItemIDs == [page(2).id, page(3).id])
    }

    @Test("Following a link inside a tab replaces its article, or focuses the tab that already shows it")
    func navigateActive() {
        var tabs = Tabs()
        tabs.navigateActive(to: page(1))
        #expect(tabs.count == 1)
        tabs.attachSplit(page(2))
        tabs.navigateActive(to: page(2))
        // The split pane showed that article: it is now the main one and the split closes.
        #expect(tabs.active?.item == page(2))
        #expect(tabs.active?.split == nil)
        tabs.open(page(3))
        let outcome = tabs.navigateActive(to: page(2))
        #expect(tabs.count == 2)
        #expect(tabs.active?.item == page(2))
        #expect(outcome == .focusedExisting(tabs.tab(showing: page(2).id)?.id ?? -1))
    }

    @Test("Updating an article refreshes it in every tab and split pane; closeOthers keeps one")
    func updateAndCloseOthers() {
        var tabs = Tabs()
        tabs.open(page(1))
        tabs.attachSplit(page(2))
        tabs.open(page(2))
        tabs.update(Page(id: page(2).id, title: "Nou"))
        #expect(tabs.tabs.allSatisfy { $0.item.id != page(2).id || $0.item.title == "Nou" })
        #expect(tabs.tabs.first?.split?.title == "Nou")
        let keep = tabs.tabs[0].id
        tabs.closeOthers(keeping: keep)
        #expect(tabs.tabs.map(\.id) == [keep])
        #expect(tabs.activeID == keep)
    }

    @Test("Works with real articles: identity is the canonical URL")
    func articles() {
        var tabs = ReaderTabManager<Article>()
        let url = URL(string: "https://www.digi24.ro/stiri/actualitate/test-1")!
        let article = Article(id: URLCanonicalizer.canonical(url), source: .digi24, title: "T", summary: "", url: url, imageURL: nil,
                              publishedAt: .now, category: .actualitate, rawCategory: nil, isNoise: false)
        tabs.open(article)
        let reopened = tabs.open(article.withAuthor("Ana Pop"))
        #expect(reopened == .focusedExisting(tabs.activeID ?? -1))
        #expect(tabs.active?.item.author == "Ana Pop")
    }
}

@Suite("Quick Look keys")
struct QuickLookKeysTests {
    private func action(_ key: QuickLookKeys.Key, open: Bool = false, typing: Bool = false, modifiers: Bool = false) -> QuickLookKeys.Action? {
        QuickLookKeys.action(for: key, previewOpen: open, textInputFocused: typing, hasCommandModifiers: modifiers)
    }

    @Test("Never intercepts typing in a text field or menu shortcuts")
    func guards() {
        for key in [QuickLookKeys.Key.space, .up, .down, .enter, .escape, .character("j"), .character("k"), .character("s")] {
            #expect(action(key, typing: true) == nil)
            #expect(action(key, open: true, typing: true) == nil)
            #expect(action(key, modifiers: true) == nil)
        }
    }

    @Test("Arrows and J / K move, Space toggles, Enter opens; S and Esc only with the preview open")
    func mapping() {
        #expect(action(.up) == .moveUp)
        #expect(action(.character("K")) == .moveUp)
        #expect(action(.down) == .moveDown)
        #expect(action(.character("j")) == .moveDown)
        #expect(action(.space) == .togglePreview)
        #expect(action(.space, open: true) == .togglePreview)
        #expect(action(.enter) == .open)
        #expect(action(.character("s")) == nil)
        #expect(action(.character("s"), open: true) == .save)
        #expect(action(.escape) == nil)
        #expect(action(.escape, open: true) == .close)
        #expect(action(.character("x")) == nil)
    }

    @Test("Selection moves clamp at both ends")
    func moves() {
        let ids = ["a", "b", "c"]
        #expect(QuickLookKeys.move(from: nil, in: ids, by: 1) == "a")
        #expect(QuickLookKeys.move(from: nil, in: ids, by: -1) == "c")
        #expect(QuickLookKeys.move(from: "a", in: ids, by: 1) == "b")
        #expect(QuickLookKeys.move(from: "c", in: ids, by: 1) == "c")
        #expect(QuickLookKeys.move(from: "a", in: ids, by: -1) == "a")
        #expect(QuickLookKeys.move(from: "gone", in: ids, by: 1) == "a")
        #expect(QuickLookKeys.move(from: "a", in: [String](), by: 1) == nil)
    }

    @Test("Excerpt: first two body paragraphs, without the repeated lead or short fragments")
    func excerpt() {
        let lead = "Guvernul a aprobat bugetul pe anul viitor în ședința de miercuri."
        let blocks: [ArticleBlock] = [
            .paragraph(lead),
            .paragraph("Foto: arhivă"),
            .paragraph("Ministrul Finanțelor a prezentat principalele cifre ale proiectului."),
            .paragraph("Deficitul bugetar ar urma să scadă la 6% din PIB, potrivit documentului."),
            .paragraph("Al treilea paragraf nu mai apare în previzualizare."),
        ]
        #expect(QuickLookExcerpt.paragraphs(blocks, lead: lead) == [
            "Ministrul Finanțelor a prezentat principalele cifre ale proiectului.",
            "Deficitul bugetar ar urma să scadă la 6% din PIB, potrivit documentului.",
        ])
        #expect(QuickLookExcerpt.paragraphs(blocks, lead: nil, count: 1) == [lead])
    }
}
