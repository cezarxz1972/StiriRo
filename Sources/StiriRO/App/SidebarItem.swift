import StiriCore

/// Sidebar destinations.
enum SidebarItem: Hashable, Identifiable {
    /// "Caută" (⌘K): the search field, then its results.
    case search
    case today
    case briefing
    /// "Ediție pe dată": any past day in the Astăzi layout.
    case dateEdition
    /// "Căutare online": the local archive and Google News, on request only.
    case onlineSearch
    case latest
    case top
    case saved
    case history
    case source(NewsSource)
    case category(NewsCategory)
    /// „Dosare inteligente": a saved local query (`SmartFolder.id`).
    case smartFolder(String)

    var id: String {
        switch self {
        case .search: "search"
        case .today: "today"
        case .briefing: "briefing"
        case .dateEdition: "dateEdition"
        case .onlineSearch: "onlineSearch"
        case .latest: "latest"
        case .top: "top"
        case .saved: "saved"
        case .history: "history"
        case .source(let source): "source-\(source.rawValue)"
        case .category(let category): "category-\(category.rawValue)"
        case .smartFolder(let id): "smart-\(id)"
        }
    }

    var title: String {
        switch self {
        case .search: "Caută"
        case .today: "Astăzi"
        case .briefing: "Briefing"
        case .dateEdition: "Ediție pe dată"
        case .onlineSearch: "Căutare online"
        case .latest: "Latest"
        case .top: "Cele mai importante"
        case .saved: "Articole salvate"
        case .history: "Istoric"
        case .source(let source): source.displayName
        case .category(let category): category.displayName
        case .smartFolder: "Dosar inteligent"
        }
    }
}
