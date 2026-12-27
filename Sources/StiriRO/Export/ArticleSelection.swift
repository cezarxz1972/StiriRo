import Observation
import StiriCore
import SwiftUI

/// Multi-select state for the „Revista presei" export. Cards and rows read it from the
/// environment: only the pages that inject it (Search, Ediție pe dată, Salvate) can select, and
/// while selecting a click toggles the checkbox instead of opening the article.
@Observable
@MainActor
final class ArticleSelection {
    private(set) var isActive = false
    /// Selected articles in the order they were picked.
    private(set) var articles: [Article] = []
    private(set) var ids: Set<String> = []

    var count: Int { articles.count }

    func begin() {
        isActive = true
    }

    /// "Gata", navigation or a new search: selection mode ends and nothing stays selected.
    func end() {
        guard isActive || !articles.isEmpty else { return }
        isActive = false
        articles = []
        ids = []
    }

    func toggleMode() {
        if isActive { end() } else { begin() }
    }

    func isSelected(_ article: Article) -> Bool { ids.contains(article.id) }

    func toggle(_ article: Article) {
        if ids.remove(article.id) != nil {
            articles.removeAll { $0.id == article.id }
        } else {
            ids.insert(article.id)
            articles.append(article)
        }
    }

    /// "Selectează tot": every article on the page (already selected ones keep their place).
    func selectAll(_ all: [Article]) {
        for article in all where ids.insert(article.id).inserted { articles.append(article) }
    }

    func deselectAll() {
        articles = []
        ids = []
    }

    func allSelected(_ all: [Article]) -> Bool {
        !all.isEmpty && all.allSatisfy { ids.contains($0.id) }
    }
}

/// Header button: „Selectează" / „Gata".
struct SelectToggleButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let selection = model.articleSelection
        Button(selection.isActive ? "Gata" : "Selectează",
               systemImage: selection.isActive ? "checkmark.circle.fill" : "checkmark.circle") {
            withAnimation(.snappy(duration: 0.2)) { selection.toggleMode() }
        }
        .help(selection.isActive ? "Încheie selecția" : "Selectează articole pentru Revista presei (CSV, HTML / PDF, Markdown)")
    }
}

/// "Exportă": everything the page shows, in one step (a selection has its own bar).
struct ExportMenu: View {
    let isEmpty: Bool
    let help: String
    let export: (PressReviewExporter.Format) -> Void

    var body: some View {
        Menu("Exportă", systemImage: "square.and.arrow.up") {
            ForEach(PressReviewExporter.Format.allCases) { format in
                Button(format.label, systemImage: format.symbol) { export(format) }
            }
        }
        .menuStyle(.button)
        .fixedSize()
        .disabled(isEmpty)
        .help(help)
    }
}

extension PressReviewExporter.Format {
    var symbol: String {
        switch self {
        case .csv: "tablecells"
        case .html: "doc.richtext"
        case .markdown: "doc.plaintext"
        }
    }
}

/// Crisp round checkbox drawn over a selectable card or row.
struct SelectionCheckmark: View {
    let isSelected: Bool

    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 20, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(isSelected ? Color.white : Color.secondary, isSelected ? Theme.accent : Color.clear)
            .background(Circle().fill(Theme.card).padding(2))
            .accessibilityLabel(isSelected ? "Selectat" : "Neselectat")
    }
}

/// Floating bar at the bottom of a selectable page:
/// `N selectate · Selectează tot · CSV (Excel) · HTML / PDF · Markdown · Gata`.
struct SelectionBar: View {
    /// Everything the page shows, for "Selectează tot".
    let articles: [Article]
    @Environment(AppModel.self) private var model

    var body: some View {
        let selection = model.articleSelection
        HStack(spacing: 10) {
            Text(selection.count == 1 ? "1 selectat" : "\(selection.count) selectate")
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .frame(minWidth: 84, alignment: .leading)
            if selection.allSelected(articles) {
                Button("Deselectează tot") { selection.deselectAll() }
            } else {
                Button("Selectează tot") { selection.selectAll(articles) }
                    .disabled(articles.isEmpty)
            }
            Divider().frame(height: 18)
            ForEach(PressReviewExporter.Format.allCases) { format in
                Button(format.label, systemImage: format.symbol) {
                    model.exportPressReview(format, articles: selection.articles)
                }
                .disabled(selection.count == 0)
                .help("Exportă \(selection.count == 1 ? "articolul selectat" : "cele \(selection.count) articole selectate") ca \(format.label)")
            }
            Divider().frame(height: 18)
            Button("Gata") {
                withAnimation(.snappy(duration: 0.2)) { selection.end() }
            }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
        }
        .controlSize(.regular)
        .buttonStyle(.bordered)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassSurface(in: .capsule)
        .padding(.bottom, 18)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

extension View {
    /// Makes cards and rows below selectable and floats the export bar while selecting.
    @MainActor
    func pressReviewSelection(_ selection: ArticleSelection, articles: [Article]) -> some View {
        environment(selection)
            .overlay(alignment: .bottom) {
                if selection.isActive { SelectionBar(articles: articles) }
            }
            .animation(.snappy(duration: 0.2), value: selection.isActive)
    }
}
