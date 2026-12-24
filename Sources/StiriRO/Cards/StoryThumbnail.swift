import StiriCore
import SwiftUI

/// Card photo with the "▶ Video" badge when the story has a video. Only the badge is drawn:
/// no player or page is loaded while browsing.
struct StoryThumbnail: View {
    let article: Article
    var badgeSize: BadgeSize = .regular

    enum BadgeSize {
        case regular
        case small
    }

    @Environment(AppModel.self) private var model
    @Environment(\.upcomingImages) private var upcomingImages

    var body: some View {
        RemoteImage(url: article.imageURL, source: article.source, articleURL: article.url)
            .overlay(alignment: .bottomLeading) {
                if model.hasVideo(article) {
                    VideoBadge(compact: badgeSize == .small)
                        .padding(badgeSize == .small ? 5 : 10)
                }
            }
            .onAppear { upcomingImages?.appeared(article.id) }
    }
}

struct VideoBadge: View {
    var compact = false

    var body: some View {
        Label(compact ? "" : "Video", systemImage: "play.fill")
            .labelStyle(compact ? AnyLabelStyle(.iconOnly) : AnyLabelStyle(.titleAndIcon))
            .font(.system(size: compact ? 10 : 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 6 : 9)
            .padding(.vertical, compact ? 4 : 5)
            .background(.black.opacity(0.55), in: .capsule)
            .accessibilityLabel("Conține video")
    }
}

/// Type-erased label style so the badge can switch styles without changing view identity.
struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView

    init(_ style: some LabelStyle) {
        make = { AnyView(style.makeBody(configuration: $0)) }
    }

    func makeBody(configuration: Configuration) -> some View {
        make(configuration)
    }
}
