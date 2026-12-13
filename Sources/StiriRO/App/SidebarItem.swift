import StiriCore

/// Sidebar destinations.
enum SidebarItem: Hashable, Identifiable {
    case today
    case briefing
    /// "Ediție pe dată": any past day in the Astăzi layout.
    case dateEdition
    case latest
    case top
    case saved
    case history
    case source(NewsSource)
    case category(NewsCategory)

    var id: String {
        switch self {
        case .today: "today"
        case .briefing: "briefing"
        case .dateEdition: "dateEdition"
        case .latest: "latest"
        case .top: "top"
        case .saved: "saved"
        case .history: "history"
        case .source(let source): "source-\(source.rawValue)"
        case .category(let category): "category-\(category.rawValue)"
        }
    }

    var title: String {
        switch self {
        case .today: "Astăzi"
        case .briefing: "Briefing"
        case .dateEdition: "Ediție pe dată"
        case .latest: "Latest"
        case .top: "Cele mai importante"
        case .saved: "Articole salvate"
        case .history: "Istoric"
        case .source(let source): source.displayName
        case .category(let category): category.displayName
        }
    }
}
