import Foundation
import StiriCore

/// „Breaking acum" and „Subiectele zilei": results of the local detector, applied once per
/// ranking pass. No timer, no network and no repeating animation depend on them.
extension AppModel {
    func applyTrends(spikes: [BreakingSpike], topics: [TrendingTopic]) {
        if spikes != breakingSpikes { breakingSpikes = spikes }
        if topics != trendingTopics { trendingTopics = topics }
        // A selected pill follows its topic into the new pass (fresh article list), or stays as it
        // was when the topic dropped out, until the user clears it.
        if let selected = selectedTopic, let updated = topics.first(where: { $0.key == selected.key }), updated != selected {
            selectedTopic = updated
        }
    }

    /// Spikes not closed this session.
    var visibleSpikes: [BreakingSpike] {
        breakingSpikes.filter { $0.articleIDs.isDisjoint(with: dismissedSpikeArticleIDs) }
    }

    func dismissSpike(_ spike: BreakingSpike) {
        dismissedSpikeArticleIDs.formUnion(spike.articleIDs)
    }

    func toggleTopic(_ topic: TrendingTopic) {
        selectedTopic = selectedTopic?.key == topic.key ? nil : topic
    }

    func clearTopic() {
        selectedTopic = nil
    }

    /// The stories of a topic: ranked clusters that contain its articles, then any remaining
    /// article on its own, newest first.
    func stories(for topic: TrendingTopic) -> [RankedStory] {
        let ids = Set(topic.articleIDs)
        let clustered = visibleStories.filter { story in story.allArticles.contains { ids.contains($0.id) } }
        let covered = Set(clustered.flatMap { $0.allArticles.map(\.id) })
        let standalone = stories.flatMap(\.allArticles)
            .filter { ids.contains($0.id) && !covered.contains($0.id) && enabledSources.contains($0.source) }
        var seen = Set<String>()
        let rest = standalone.filter { seen.insert($0.id).inserted }
            .sorted { $0.publishedAt > $1.publishedAt }
            .map(RankedStory.init(article:))
        return clustered.sorted { $0.newestDate > $1.newestDate } + rest
    }

    /// Another outlet's article on the spike's story, for „Compară".
    func comparisonArticle(for spike: BreakingSpike) -> Article? {
        spike.story.related.first { $0.source != spike.story.lead.source }
    }
}
