import Foundation

/// One in-window reader tab: the article it shows and, optionally, a second article read
/// side by side with it („Compară alături").
public struct ReaderTab<Item: Identifiable & Hashable & Sendable>: Identifiable, Hashable, Sendable where Item.ID: Sendable {
    /// Stable for the tab's lifetime (navigating inside the tab keeps it).
    public let id: Int
    public var item: Item
    /// The right-hand pane of the split reader, when open.
    public var split: Item?

    public var isSplit: Bool { split != nil }
}

/// Pure state of the reader workspace's tab strip: which articles are open, which tab is in
/// front, and each tab's split pane. Contains no views, so only the app decides what to keep
/// alive: the active tab (and its split pane) is the only one with a live reader, web view or
/// player; inactive tabs are this lightweight value plus the article data.
///
/// - Opening an article that is already open (same `id`, i.e. the same canonical URL) focuses
///   that tab instead of duplicating it.
/// - At most `capacity` tabs (8 by default, which keeps RAM under budget); opening one more
///   closes the least recently used inactive tab.
/// - Closing the active tab focuses its right neighbour, else its left one (Safari's order).
public struct ReaderTabManager<Item: Identifiable & Hashable & Sendable>: Equatable, Sendable where Item.ID: Sendable {
    public typealias Tab = ReaderTab<Item>

    public static var defaultCapacity: Int { 8 }

    public enum OpenOutcome: Equatable, Sendable {
        /// A new tab was created and focused; `evicted` is the tab closed to stay within capacity.
        case opened(Int, evicted: Item?)
        /// The article was already open: that tab was focused.
        case focusedExisting(Int)
    }

    public let capacity: Int
    public private(set) var tabs: [Tab] = []
    public private(set) var activeID: Int?
    /// Tab ids, most recently focused last (eviction order).
    private var recency: [Int] = []
    private var nextID = 1

    public init(capacity: Int = ReaderTabManager.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    // MARK: Reading

    public var isEmpty: Bool { tabs.isEmpty }
    public var count: Int { tabs.count }
    /// The compact tab strip is shown only with two or more tabs (no chrome for one article).
    public var showsTabBar: Bool { tabs.count >= 2 }
    public var active: Tab? { activeID.flatMap(tab) }
    public var activeIndex: Int? { activeID.flatMap(index) }

    public func tab(_ id: Int) -> Tab? { tabs.first { $0.id == id } }
    public func index(of id: Int) -> Int? { tabs.firstIndex { $0.id == id } }

    /// The tab showing `itemID`, as its main article (not as a split pane).
    public func tab(showing itemID: Item.ID) -> Tab? { tabs.first { $0.item.id == itemID } }

    /// Every article that must keep its lightweight data (main articles and split panes).
    public var retainedItemIDs: Set<Item.ID> {
        var ids = Set<Item.ID>()
        for tab in tabs {
            ids.insert(tab.item.id)
            if let split = tab.split { ids.insert(split.id) }
        }
        return ids
    }

    // MARK: Opening & focus

    /// Opens `item` in a new tab inserted right after the active one, or focuses the tab that
    /// already shows it.
    @discardableResult
    public mutating func open(_ item: Item) -> OpenOutcome {
        if let existing = tab(showing: item.id) {
            if existing.item != item { replace(existing.id) { $0.item = item } }
            activate(existing.id)
            return .focusedExisting(existing.id)
        }
        var evicted: Item?
        if tabs.count >= capacity, let victim = recency.first(where: { $0 != activeID }) ?? recency.first {
            evicted = tab(victim)?.item
            remove(victim)
        }
        let new = Tab(id: nextID, item: item, split: nil)
        nextID += 1
        let insertAt = activeIndex.map { $0 + 1 } ?? tabs.endIndex
        tabs.insert(new, at: min(insertAt, tabs.endIndex))
        activate(new.id)
        return .opened(new.id, evicted: evicted)
    }

    /// Shows `item` in the active tab (following a link inside it). If another tab already
    /// shows it, that tab is focused instead. With no tab open, opens one.
    @discardableResult
    public mutating func navigateActive(to item: Item) -> OpenOutcome {
        guard let activeID else { return open(item) }
        if let existing = tab(showing: item.id), existing.id != activeID {
            activate(existing.id)
            return .focusedExisting(existing.id)
        }
        replace(activeID) { tab in
            tab.item = item
            if tab.split?.id == item.id { tab.split = nil }
        }
        return .focusedExisting(activeID)
    }

    public mutating func activate(_ id: Int) {
        guard index(of: id) != nil else { return }
        activeID = id
        recency.removeAll { $0 == id }
        recency.append(id)
    }

    /// ⌘1…⌘8: the tab at a zero-based position.
    public mutating func activate(index position: Int) {
        guard tabs.indices.contains(position) else { return }
        activate(tabs[position].id)
    }

    /// ⌃Tab (wraps around).
    public mutating func selectNext() { step(1) }
    /// ⌃⇧Tab (wraps around).
    public mutating func selectPrevious() { step(-1) }

    private mutating func step(_ delta: Int) {
        guard !tabs.isEmpty else { return }
        let current = activeIndex ?? 0
        let next = ((current + delta) % tabs.count + tabs.count) % tabs.count
        activate(tabs[next].id)
    }

    // MARK: Closing

    /// Closes a tab; when it was the active one, its right neighbour (else left) comes forward.
    /// Returns the closed tab.
    @discardableResult
    public mutating func close(_ id: Int) -> Tab? {
        guard let position = index(of: id) else { return nil }
        let closed = tabs[position]
        remove(id)
        if activeID == id {
            activeID = nil
            if !tabs.isEmpty { activate(tabs[min(position, tabs.count - 1)].id) }
        }
        return closed
    }

    @discardableResult
    public mutating func closeActive() -> Tab? {
        guard let activeID else { return nil }
        return close(activeID)
    }

    public mutating func closeOthers(keeping id: Int) {
        guard index(of: id) != nil else { return }
        for tab in tabs where tab.id != id { remove(tab.id) }
        activate(id)
    }

    public mutating func removeAll() {
        tabs.removeAll()
        recency.removeAll()
        activeID = nil
    }

    private mutating func remove(_ id: Int) {
        tabs.removeAll { $0.id == id }
        recency.removeAll { $0 == id }
    }

    // MARK: Split pane („Compară alături")

    /// Attaches `item` as the right pane of a tab (the active one by default). Comparing an
    /// article with itself is refused.
    @discardableResult
    public mutating func attachSplit(_ item: Item, to id: Int? = nil) -> Bool {
        guard let target = id ?? activeID, let tab = tab(target), tab.item.id != item.id else { return false }
        replace(target) { $0.split = item }
        return true
    }

    /// Swaps the left and right panes.
    public mutating func swapSplit(in id: Int? = nil) {
        guard let target = id ?? activeID, let split = tab(target)?.split else { return }
        replace(target) { tab in
            tab.split = tab.item
            tab.item = split
        }
    }

    /// Closes the right pane; the tab keeps its main article.
    @discardableResult
    public mutating func detachSplit(from id: Int? = nil) -> Item? {
        guard let target = id ?? activeID, let split = tab(target)?.split else { return nil }
        replace(target) { $0.split = nil }
        return split
    }

    /// Refreshes an article's data (byline, date found later) wherever it is shown.
    public mutating func update(_ item: Item) {
        for position in tabs.indices {
            if tabs[position].item.id == item.id { tabs[position].item = item }
            if tabs[position].split?.id == item.id { tabs[position].split = item }
        }
    }

    private mutating func replace(_ id: Int, _ change: (inout Tab) -> Void) {
        guard let position = index(of: id) else { return }
        change(&tabs[position])
    }
}
