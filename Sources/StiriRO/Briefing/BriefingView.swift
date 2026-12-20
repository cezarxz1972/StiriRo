import StiriCore
import SwiftUI

/// "Briefing": the day's key stories by domain, built locally from the ranked feed (no API,
/// no extra network). Scannable in a minute; one click opens the reader.
struct BriefingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let briefing = model.briefing
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                header(briefing, period: $model.briefingPeriod)

                if briefing.isEmpty {
                    if model.isRefreshing && model.stories.isEmpty {
                        HStack(spacing: 8) {
                            Spinner(.small)
                            Text("Se pregătește briefingul…").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 240)
                    } else {
                        let canWiden = model.briefingPeriod != .allDay
                        EmptyState(title: "Nicio știre în acest interval", symbol: "list.bullet.rectangle.portrait",
                                   message: canWiden ? "Briefingul se face din știrile încărcate azi." : "Briefingul apare după ce se încarcă știrile de azi.",
                                   actionTitle: canWiden ? "Arată toată ziua" : "Reîncearcă") {
                            if canWiden { model.briefingPeriod = .allDay } else { Task { await model.forceRefresh() } }
                        }
                    }
                } else {
                    ForEach(briefing.sections) { section in
                        BriefingSectionView(section: section)
                    }
                    Text("Generat local din știrile încărcate, fără servicii externe · \(briefing.storyCount) știri")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, FeedMetrics.horizontalPadding)
            .padding(.bottom, 40)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Theme.canvas)
    }

    private func header(_ briefing: DailyBriefing, period: Binding<BriefingPeriod>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Briefing")
                    .font(.system(size: 34, weight: .heavy))
                    .accessibilityAddTraits(.isHeader)
                Text(briefing.dateTitle)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Picker("Interval", selection: period) {
                    ForEach(BriefingPeriod.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                Spacer()

                Button("Copiază briefing (Markdown)", systemImage: "doc.on.doc") {
                    model.writeToPasteboard(model.briefingMarkdown())
                }
                .disabled(briefing.isEmpty)
                .help("Copiază briefingul ca Markdown, pentru notițe sau mesaje")

                Button("Exportă Markdown (.md)", systemImage: "square.and.arrow.down") {
                    model.exportBriefing()
                }
                .disabled(briefing.isEmpty)
                .help("Salvează briefingul ca fișier .md")
            }
            .controlSize(.regular)
        }
        .padding(.top, 22)
    }
}

/// One domain: symbol + title, then the ranked lines in a single card.
struct BriefingSectionView: View {
    let section: BriefingSection

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(section.domain.title, systemImage: section.domain.symbolName)
                .font(.title2.weight(.bold))
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider().padding(.leading, 16) }
                    BriefingRow(item: item)
                }
            }
            .background(Theme.card, in: .rect(cornerRadius: Theme.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.cornerRadius).strokeBorder(Theme.cardBorder, lineWidth: 1)
            }
        }
    }
}

/// Headline, one-to-two-sentence summary, outlet logos, coverage count and exact time.
struct BriefingRow: View {
    let item: BriefingItem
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
            model.open(item.article)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(item.headline)
                    .displayFont(size: 16, weight: .semibold)
                    .readHeadline(model.isRead(item.article))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if !item.summary.isEmpty {
                    Text(item.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                HStack(spacing: 6) {
                    HStack(spacing: -3) {
                        ForEach(item.sources) { source in
                            SourceMark(source: source, size: 16)
                                .overlay { RoundedRectangle(cornerRadius: 4).stroke(Theme.card, lineWidth: 1.5) }
                        }
                    }
                    .accessibilityLabel(item.sources.map(\.displayName).formatted())
                    if item.sourceCount > 1 {
                        Text("\(item.sourceCount) surse")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.accent.opacity(0.12), in: .capsule)
                    }
                    Text(EditorialDate.clock(item.publishedAt))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .help(RomanianDate.full(item.publishedAt))
                    if model.hasVideo(item.article) {
                        Image(systemName: "play.rectangle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Video")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHovered ? Color.primary.opacity(0.04) : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu { StoryMenuItems(article: item.article) }
        .accessibilityHint("Deschide articolul în cititor")
    }
}
