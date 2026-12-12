import StiriCore
import SwiftUI

/// The "…" menu on every card: save, open in Safari, copy link.
struct StoryMenu: View {
    let article: Article
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            StoryMenuItems(article: article)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 20)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Mai multe opțiuni")
    }
}

/// Shared between the "…" menu and the card's context menu.
struct StoryMenuItems: View {
    let article: Article
    @Environment(AppModel.self) private var model

    var body: some View {
        Button(model.isSaved(article) ? "Elimină din salvate" : "Salvează",
               systemImage: model.isSaved(article) ? "bookmark.slash" : "bookmark") {
            model.toggleSaved(article)
        }
        Button("Deschide în Safari", systemImage: "safari") {
            model.openInSafari(article)
        }
        Button("Copiază link", systemImage: "link") {
            model.copyLink(article)
        }
    }
}
