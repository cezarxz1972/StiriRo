import StiriCore
import SwiftUI

/// Routes the sidebar selection (or an active search) to the right page.
struct DetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            StoryGridView(
                title: "Rezultate",
                subtitle: "„\(model.searchText)”",
                stories: model.searchResults,
                emptyMessage: "Niciun rezultat"
            )
        } else {
            switch model.selection ?? .today {
            case .today:
                TodayView()
            case .top:
                StoryGridView(
                    title: "Cele mai importante",
                    subtitle: "Ordonate după importanța editorială",
                    stories: model.stories(for: .top)
                )
            case .saved:
                StoryGridView(title: "Articole salvate", stories: model.stories(for: .saved),
                              emptyMessage: "Nu ai salvat niciun articol")
            case .history:
                StoryGridView(title: "Istoric", subtitle: "Ultimele 7 zile", stories: model.stories(for: .history),
                              emptyMessage: "Nu ai citit niciun articol încă")
            case .source(let source):
                StoryGridView(title: source.displayName, subtitle: RomanianDate.masthead(.now),
                              stories: model.stories(for: .source(source)))
            case .category(let category):
                StoryGridView(title: category.displayName, subtitle: RomanianDate.masthead(.now),
                              stories: model.stories(for: .category(category)))
            }
        }
    }
}
