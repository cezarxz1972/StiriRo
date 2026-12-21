import Observation
import StiriCore
import SwiftUI

/// State of the Reader's find bar (⌘F): query, Exact toggle, matches and the selected match.
/// Searching is pure text work on the already-extracted article: it never touches images or the
/// video player, and highlights are drawn by the text views alone.
@Observable
@MainActor
final class ReaderFindModel {
    var isVisible = false
    var query = "" {
        didSet { if query != oldValue { recompute(resetSelection: true) } }
    }
    var exact = false {
        didSet { if exact != oldValue { recompute(resetSelection: true) } }
    }
    private(set) var matches: [ArticleTextFinder.Match] = []
    private(set) var current = 0
    /// Bumped whenever the selected match changes, so the reader scrolls to it.
    private(set) var scrollRequest = 0

    @ObservationIgnored private var segments: [ArticleTextFinder.Segment] = []

    /// Matches grouped by segment, for the text views.
    private(set) var bySegment: [ArticleTextFinder.SegmentID: [ArticleTextFinder.Match]] = [:]

    var currentMatch: ArticleTextFinder.Match? { matches.indices.contains(current) ? matches[current] : nil }

    var counterText: String {
        if query.isEmpty { return "" }
        return matches.isEmpty ? "0 rezultate" : "\(current + 1) / \(matches.count)"
    }

    /// Called when the article text shown changes (loading → loaded).
    func setSegments(_ segments: [ArticleTextFinder.Segment]) {
        guard segments != self.segments else { return }
        self.segments = segments
        recompute(resetSelection: false)
    }

    func show() {
        isVisible = true
    }

    /// Esc / ✕: hides the bar and clears every highlight immediately.
    func dismiss() {
        isVisible = false
        query = ""
        matches = []
        bySegment = [:]
        current = 0
    }

    func next() { step(1) }
    func previous() { step(-1) }

    private func step(_ delta: Int) {
        guard !matches.isEmpty else { return }
        current = (current + delta + matches.count) % matches.count
        scrollRequest += 1
    }

    private func recompute(resetSelection: Bool) {
        let previous = currentMatch
        matches = ArticleTextFinder.find(query, in: segments, exact: exact)
        bySegment = Dictionary(grouping: matches, by: \.segment)
        if resetSelection || previous == nil {
            current = 0
        } else if let previous, let same = matches.firstIndex(where: { $0.segment == previous.segment && $0.utf16Offset >= previous.utf16Offset }) {
            current = same
        } else {
            current = min(current, max(0, matches.count - 1))
        }
        if !matches.isEmpty { scrollRequest += 1 }
    }

    /// `text` with soft-yellow highlights on every match in `segment` and an amber highlight on
    /// the selected one. Without matches it is the plain string (no attribute work at all).
    func attributed(_ text: String, segment: ArticleTextFinder.SegmentID) -> AttributedString {
        var attributed = AttributedString(text)
        guard let matches = bySegment[segment], !matches.isEmpty else { return attributed }
        let selected = currentMatch
        let characters = attributed.characters
        for match in matches {
            // Same characters in the same order: map by character offset, never by raw index.
            let lowerOffset = text.distance(from: text.startIndex, to: match.range.lowerBound)
            let length = text.distance(from: match.range.lowerBound, to: match.range.upperBound)
            guard lowerOffset + length <= characters.count else { continue }
            let lower = characters.index(characters.startIndex, offsetBy: lowerOffset)
            let upper = characters.index(lower, offsetBy: length)
            let range = lower..<upper
            if match == selected {
                attributed[range].backgroundColor = Color(red: 1.0, green: 0.62, blue: 0.0)
                attributed[range].foregroundColor = .black
            } else {
                attributed[range].backgroundColor = Color.yellow.opacity(0.38)
            }
        }
        return attributed
    }

    static func scrollID(_ segment: ArticleTextFinder.SegmentID) -> String {
        switch segment {
        case .title: "find-title"
        case .lead: "find-lead"
        case .block(let index): "find-block-\(index)"
        }
    }
}

/// Floating find bar pinned at the top of the Reader: field, live counter, ▲/▼, Exact and ✕.
struct ReaderFindBar: View {
    let find: ReaderFindModel
    private let focus = FocusState<Bool>()

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Caută în articol…", text: Binding(get: { find.query }, set: { find.query = $0 }))
                .textFieldStyle(.plain)
                .frame(minWidth: 180, idealWidth: 240)
                .focused(focus.projectedValue)
                .onSubmit { find.next() }
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) {
                        find.previous()
                        return .handled
                    }
                    return .ignored
                }
                .onKeyPress(.escape) {
                    find.dismiss()
                    return .handled
                }
                .accessibilityLabel("Caută în articol")
            Text(find.counterText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(find.matches.isEmpty && !find.query.isEmpty ? Color.red : .secondary)
                .frame(minWidth: 70, alignment: .trailing)
            ControlGroup {
                Button("Anterior", systemImage: "chevron.up", action: find.previous)
                    .help("Rezultatul anterior (⇧↩)")
                Button("Următor", systemImage: "chevron.down", action: find.next)
                    .help("Rezultatul următor (↩)")
            }
            .labelStyle(.iconOnly)
            .disabled(find.matches.isEmpty)
            .fixedSize()
            Toggle("Exact", isOn: Binding(get: { find.exact }, set: { find.exact = $0 }))
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Exact: ține cont de majuscule și diacritice")
            Button {
                find.dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical)
            }
            .buttonStyle(.plain)
            .help("Închide (Esc)")
            .accessibilityLabel("Închide căutarea în articol")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: .rect(cornerRadius: Theme.innerRadius))
        .overlay { RoundedRectangle(cornerRadius: Theme.innerRadius).strokeBorder(Theme.cardBorder, lineWidth: 1) }
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .fixedSize()
        .onAppear { focus.wrappedValue = true }
        .onChange(of: find.isVisible) { _, visible in if visible { focus.wrappedValue = true } }
    }
}
