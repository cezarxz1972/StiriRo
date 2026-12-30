import StiriCore
import SwiftUI

/// „Breaking acum": up to two stories that ≥4 newsrooms published within 45 minutes. A static
/// card (no pulsing or repeating animation), closed for this session with ✕.
struct BreakingBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let spikes = model.visibleSpikes
        if !spikes.isEmpty {
            VStack(spacing: 8) {
                ForEach(spikes) { spike in
                    BreakingSpikeRow(spike: spike)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Breaking acum")
        }
    }
}

struct BreakingSpikeRow: View {
    let spike: BreakingSpike
    @Environment(AppModel.self) private var model

    var body: some View {
        let lead = model.current(spike.story.lead)
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Label("Breaking acum", systemImage: "bolt.fill")
                        .font(.caption.weight(.heavy))
                        .textCase(.uppercase)
                        .foregroundStyle(Theme.accent)
                    Text("· \(spike.outletCount) redacții în \(minutes) min · ultima la \(RomanianDate.hourMinute(spike.latestUpdate))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Text(lead.readableTitle)
                    .displayFont(size: 17, weight: .bold)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    ForEach(spike.sources, id: \.self) { source in
                        SourceMark(source: source, size: 16)
                            .help(source.displayName)
                    }
                    Text("prima la \(RomanianDate.hourMinute(spike.windowStart))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .padding(.leading, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button("Citește") { model.open(lead) }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .help("Deschide în Reader")
            if let other = model.comparisonArticle(for: spike) {
                Button("Compară", systemImage: "rectangle.split.2x1") { model.compareSideBySide(lead, with: other) }
                    .buttonStyle(.bordered)
                    .help("Compară alături: \(lead.source.displayName) și \(other.source.displayName)")
            }
            Button("Închide", systemImage: "xmark") { model.dismissSpike(spike) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Ascunde pentru această sesiune")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.card, in: .rect(cornerRadius: Theme.cornerRadius))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: Theme.cornerRadius, bottomLeadingRadius: Theme.cornerRadius)
                .fill(Theme.accent)
                .frame(width: 4)
        }
        .overlay { RoundedRectangle(cornerRadius: Theme.cornerRadius).strokeBorder(Theme.cardBorder, lineWidth: 1) }
        .clipShape(.rect(cornerRadius: Theme.cornerRadius))
    }

    private var minutes: Int {
        max(1, Int((spike.windowEnd.timeIntervalSince(spike.windowStart) / 60).rounded()))
    }
}

/// „Subiectele zilei: …" pills under the masthead. Clicking one filters Astăzi to its articles;
/// clicking it again (or ✕) clears the filter.
struct TopicsBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let topics = model.trendingTopics
        if !topics.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("Subiectele zilei:")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(topics) { topic in
                        let isOn = model.selectedTopic?.key == topic.key
                        FilterChip(title: topic.display, isOn: isOn) { model.toggleTopic(topic) }
                            .help("\(topic.display): \(RomanianCount.format(topic.articleCount, one: "articol", many: "articole")) de la \(RomanianCount.format(topic.outletCount, one: "redacție", many: "redacții")), în ultimele 24 de ore")
                    }
                    if let selected = model.selectedTopic, !topics.contains(where: { $0.key == selected.key }) {
                        FilterChip(title: selected.display, isOn: true) { model.clearTopic() }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Subiectele zilei")
        }
    }
}

/// Astăzi filtered to one topic, with a 1-click clear.
struct TopicResults: View {
    let topic: TrendingTopic
    let metrics: FeedMetrics
    @Environment(AppModel.self) private var model

    var body: some View {
        let stories = model.stories(for: topic)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            SectionHeader(title: topic.display,
                          subtitle: "\(RomanianCount.format(topic.articleCount, one: "articol", many: "articole")) · \(RomanianCount.format(topic.outletCount, one: "redacție", many: "redacții")) · ultimele 24 de ore")
            Spacer()
            DossierButton(text: topic.display)
            Button("Toate știrile", systemImage: "xmark.circle.fill") { model.clearTopic() }
                .buttonStyle(.bordered)
                .help("Renunță la filtrul de subiect")
        }
        if stories.isEmpty {
            ContentUnavailableView("Niciun articol vizibil", systemImage: "number",
                                   description: Text("Articolele acestui subiect sunt ascunse de filtrele sau sursele dezactivate."))
                .frame(maxWidth: .infinity, minHeight: 220)
        } else {
            ForEach(stories.chunked(into: metrics.gridColumns), id: \.first?.id) { row in
                CardRow(stories: row, columns: metrics.gridColumns, spacing: FeedMetrics.spacing) { story in
                    HeroCard(story: story, headlineSize: 16)
                }
            }
        }
    }
}
