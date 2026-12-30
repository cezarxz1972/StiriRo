import StiriCore
import SwiftUI

/// Card photo with the "▶ VIDEO 02:45" badge when the story has a video. Only the badge is drawn:
/// no player or page is loaded while browsing.
struct StoryThumbnail: View {
    let article: Article
    var badgeSize: BadgeSize = .regular
    /// Another outlet's picture of the same story, for an article that has none anywhere.
    var coverageImageURL: URL?
    /// The page is read, or was in vain, by the search: the picture does not ask for it once more.
    var isAwaited = false
    var isLoading = false

    enum BadgeSize {
        case regular
        case small
    }

    @Environment(AppModel.self) private var model
    @Environment(\.upcomingImages) private var upcomingImages

    var body: some View {
        photo
            .overlay(alignment: .bottomLeading) {
                if model.hasVideo(article) {
                    VideoBadge(compact: badgeSize == .small, duration: article.videoDuration)
                        .padding(badgeSize == .small ? 5 : 10)
                }
            }
            .onAppear { upcomingImages?.appeared(article.id) }
    }

    @ViewBuilder
    private var photo: some View {
        let picture = model.picture(for: article)
        if isLoading, picture == nil {
            Rectangle().fill(.quaternary.opacity(0.5)).accessibilityHidden(true)
        } else {
            RemoteImage(url: picture, source: article.source, articleURL: isAwaited ? nil : article.url, fallbackURL: coverageImageURL)
        }
    }
}

/// "▶ VIDEO 02:45" over a photo; the length only when the outlet gives it. On small photos the
/// length alone says it is a video.
struct VideoBadge: View {
    var compact = false
    var duration: TimeInterval?

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "play.fill")
            if !compact || duration == nil { Text("VIDEO") }
            if let duration { Text(VideoProbe.clock(duration)).monospacedDigit() }
        }
        .font(.system(size: compact ? 10 : 12, weight: .semibold))
        .lineLimit(1)
        .foregroundStyle(.white)
        .padding(.horizontal, compact ? 6 : 9)
        .padding(.vertical, compact ? 3 : 5)
        .background(.black.opacity(0.6), in: .capsule)
        .videoLabel(duration)
    }
}

/// The same in a line of text, where there is no photo.
struct VideoTag: View {
    var duration: TimeInterval?

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "play.rectangle.fill")
            Text(duration.map { "VIDEO \(VideoProbe.clock($0))" } ?? "VIDEO").monospacedDigit()
        }
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(Theme.accent)
        .videoLabel(duration)
    }
}

extension View {
    fileprivate func videoLabel(_ duration: TimeInterval?) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(duration.map { "Conține video, \(VideoProbe.clock($0))" } ?? "Conține video")
    }
}
