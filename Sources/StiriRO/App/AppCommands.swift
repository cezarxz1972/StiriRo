import StiriCore
import SwiftUI

/// Menu-bar commands with keyboard shortcuts.
struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        // Fișier: new reader tab and any link in the Reader.
        CommandGroup(after: .newItem) {
            Button("Tab nou") { model.newTab() }
                .keyboardShortcut("t")
            Button("Deschide link în Reader…") { model.showOpenLink() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
        }

        // ⌘W closes the active reader tab (or returns to the list), never the window while a
        // reader is open; with nothing open it closes the window as usual.
        CommandGroup(replacing: .saveItem) {
            Button(closeTitle) { model.performCloseCommand() }
                .keyboardShortcut("w")
        }

        CommandGroup(before: .windowList) {
            Button("Tabul următor") { model.selectNextTab() }
                .keyboardShortcut(.tab, modifiers: .control)
                .disabled(!model.isWorkspaceVisible || model.tabs.count < 2)
            Button("Tabul anterior") { model.selectPreviousTab() }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(!model.isWorkspaceVisible || model.tabs.count < 2)
            ForEach(0..<ReaderTabManager<Article>.defaultCapacity, id: \.self) { position in
                Button("Tabul \(position + 1)") { model.activateTab(at: position) }
                    .keyboardShortcut(KeyEquivalent(Character("\(position + 1)")), modifiers: .command)
                    .disabled(!model.isWorkspaceVisible || position >= model.tabs.count)
            }
            Divider()
        }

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

        CommandGroup(after: .pasteboard) {
            Button("Caută știri…", action: model.requestSearch)
                .keyboardShortcut("k")
            Button("Căutare online…", action: model.showOnlineSearch)
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Button(model.currentArticle == nil ? "Caută…" : "Caută în articol…", action: model.requestFind)
                .keyboardShortcut("f")
        }

        CommandMenu("Articol") {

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

            Button("Deschide în tab nou") {
                if let article = model.currentArticle { model.openInNewTab(article) }
            }
            .disabled(model.currentArticle == nil || model.isWorkspaceVisible)

            Button(model.tabs.active?.isSplit == true && model.isWorkspaceVisible ? "Închide comparația alăturată" : "Compară alături") {
                if let article = model.currentArticle { model.toggleSplit(for: article) }
            }
            .keyboardShortcut("\\", modifiers: [.command, .option])
            .disabled(model.currentArticle == nil)

            Divider()

            Button("Înapoi") {
                if model.isWorkspaceVisible {
                    model.showFeed()
                } else if !model.path.isEmpty {
                    model.path.removeLast()
                }
            }
            .keyboardShortcut("[")
            .disabled(model.path.isEmpty && !model.isWorkspaceVisible)
        }
    }

    private var closeTitle: String {
        if model.isWorkspaceVisible { return model.tabs.count > 1 ? "Închide tabul" : "Închide articolul" }
        return model.path.isEmpty ? "Închide fereastra" : "Închide articolul"
    }
}
