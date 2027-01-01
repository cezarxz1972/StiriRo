import StiriCore
import SwiftUI

/// Routes the sidebar selection (or an active search) to the right page.
struct DetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.search.isActive || model.selection == .search {
            SearchResultsView()
        } else {
            switch model.selection ?? .today {
            case .today, .search:
                TodayView()
            case .briefing:
                BriefingView()
            case .dateEdition:
                DateEditionView()
            case .onlineSearch:
                OnlineSearchView()
            case .latest:
                LatestView()
            case .top:
                StoryGridView(
                    title: "Cele mai importante",
                    subtitle: "Ordonate după importanța editorială",
                    stories: model.stories(for: .top)
                )
            case .saved:
                LibraryView(kind: .saved)
            case .history:
                LibraryView(kind: .history)
            case .source(let source):
                StoryGridView(title: source.displayName, subtitle: RomanianDate.masthead(.now), source: source,
                              stories: model.stories(for: .source(source)))
            case .category(let category):
                StoryGridView(title: category.displayName, subtitle: RomanianDate.masthead(.now),
                              stories: model.stories(for: .category(category)))
            case .smartFolder(let id):
                SmartFolderView(folderID: id)
                    .id(id)
            }
        }
    }
}
