import StiriCore
import SwiftUI

/// Menu-bar commands with keyboard shortcuts.
struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Reîmprospătează") {
                // True force-refresh: no URLCache, no ETags, Cache-Control: no-cache.
                Task { await model.forceRefresh() }
            }
            .keyboardShortcut("r")

            Divider()

            Button("Mărește textul", action: model.increaseFont)
                .keyboardShortcut("+")
            Button("Micșorează textul", action: model.decreaseFont)
                .keyboardShortcut("-")
            Button("Dimensiune normală", action: model.resetFont)
                .keyboardShortcut("0")
            Divider()
            Button("Statistici redacții…", action: model.showPressroomStats)
                .keyboardShortcut("i", modifiers: [.command, .option])
            Divider()
        }

        CommandMenu("Articol") {
            Button("Caută în articol…") { model.requestFind() }
                .keyboardShortcut("f")
                .disabled(model.currentArticle == nil)

            Divider()

            Button("Deschide în Safari") {
                if let article = model.currentArticle { model.openInSafari(article) }
            }
            .keyboardShortcut("o")
            .disabled(model.currentArticle == nil)

            Button("Copiază referința") {
                if let article = model.currentArticle { model.copy(.reference, article) }
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(model.currentArticle == nil)

            Button("Copiază link Markdown") {
                if let article = model.currentArticle { model.copy(.markdownLink, article) }
            }
            .disabled(model.currentArticle == nil)

            Button("Copiază textul curat al articolului") {
                if let article = model.currentArticle { model.copy(.cleanText, article) }
            }
            .disabled(model.currentArticle == nil)

            Button("Copiază link") {
                if let article = model.currentArticle { model.copyLink(article) }
            }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(model.currentArticle == nil)

            Divider()

            Button("Evoluția subiectului…") {
                if let article = model.currentArticle { model.showTimeline(for: article) }
            }
            .disabled(model.currentArticle == nil)

            Button("Vezi modificările (ACTUALIZAT)…") {
                if let article = model.currentArticle { model.showRevision(article) }
            }
            .disabled(model.currentArticle?.isUpdated != true)

            Divider()

            Button(model.currentArticle.map(model.isSaved) == true ? "Șterge din salvate" : "Salvează pentru mai târziu") {
                if let article = model.currentArticle { model.toggleSaved(article) }
            }
            .keyboardShortcut("s")
            .disabled(model.currentArticle == nil)

            Button(model.currentArticle.map(model.isRead) == true ? "Marchează ca necitit" : "Marchează ca citit") {
                if let article = model.currentArticle { model.toggleRead(article) }
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .disabled(model.currentArticle == nil)

            Divider()

            Button("Înapoi") {
                if !model.path.isEmpty { model.path.removeLast() }
            }
            .keyboardShortcut("[")
            .disabled(model.path.isEmpty)
        }
    }
}
