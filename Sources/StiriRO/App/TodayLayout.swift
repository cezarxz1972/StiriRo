import StiriCore

/// The precomputed sections of the "Astăzi" editorial page.
struct TodayLayout {
    var hero: [RankedStory] = []
    var split: [RankedStory] = []
    var multiSource: [RankedStory] = []
    var latest: [RankedStory] = []
    var categories: [CategorySection] = []

    struct CategorySection: Identifiable {
        let category: NewsCategory
        let stories: [RankedStory]
        var id: NewsCategory { category }
    }

    var isEmpty: Bool {
        hero.isEmpty && split.isEmpty && multiSource.isEmpty && latest.isEmpty && categories.isEmpty
    }

    init() {}

    /// Builds the page from score-ordered stories without repeating any story.
    init(stories: [RankedStory]) {
        var used = Set<String>()
        func take(_ candidates: some Sequence<RankedStory>, _ count: Int) -> [RankedStory] {
            var picked: [RankedStory] = []
            for story in candidates where !used.contains(story.id) {
                picked.append(story)
                used.insert(story.id)
                if picked.count == count { break }
            }
            return picked
        }
        let withImages = stories.filter { $0.lead.imageURL != nil }
        hero = take(withImages, 3)
        split = take(withImages, 2)
        multiSource = take(stories.filter { $0.sourceCount > 1 }, 6)
        latest = take(stories.sorted { $0.newestDate > $1.newestDate }, 8)
        categories = NewsCategory.sidebarCategories.compactMap { category in
            let picked = take(stories.filter { $0.lead.category == category }, 4)
            return picked.isEmpty ? nil : CategorySection(category: category, stories: picked)
        }
    }
}
