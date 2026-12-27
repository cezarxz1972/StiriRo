import StiriCore
import SwiftUI

/// Subtle diff colors that stay crisp in Light and Dark mode.
enum DiffTint {
    static let removedText = Color(light: 0xB3261E, dark: 0xFF8A80)
    static let removedBackground = Color(light: 0xFF3B30, dark: 0xFF453A).opacity(0.12)
    static let addedText = Color(light: 0x1B6E2A, dark: 0x7EE29A)
    static let addedBackground = Color(light: 0x34C759, dark: 0x30D158).opacity(0.18)
}

/// Renders diff segments as one `AttributedString`: removed words struck through in red, added
/// words highlighted in green, unchanged text as is.
enum DiffText {
    static func attributed(_ segments: [TextDiffEngine.Segment]) -> AttributedString {
        var result = AttributedString()
        var previous: TextDiffEngine.Operation?
        for segment in segments {
            // A struck word directly followed by its replacement gets a thin gap.
            if previous == .removed, segment.operation == .added, segment.text.first?.isWhitespace == false {
                result += AttributedString("\u{2009}")
            }
            var piece = AttributedString(segment.text)
            switch segment.operation {
            case .unchanged:
                break
            case .removed:
                piece.foregroundColor = DiffTint.removedText
                piece.backgroundColor = DiffTint.removedBackground
                piece[AttributeScopes.SwiftUIAttributes.StrikethroughStyleAttribute.self] =
                    Text.LineStyle(pattern: .solid, color: DiffTint.removedText)
            case .added:
                piece.foregroundColor = DiffTint.addedText
                piece.backgroundColor = DiffTint.addedBackground
            }
            result += piece
            previous = segment.operation
        }
        return result
    }
}

/// "ACTUALIZAT": what the newsroom changed after publishing. Headline diff (with the time),
/// lead diff, then the paragraph / word diff of the body, or a clear note when only the headline
/// or lead changed. Everything is read from local SQLite when the sheet opens.
struct RevisionDiffSheet: View {
    let article: Article

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private let snapshotState = State<RevisionSnapshot?>(initialValue: nil)
    private var snapshot: RevisionSnapshot? {
        get { snapshotState.wrappedValue }
        nonmutating set { snapshotState.wrappedValue = newValue }
    }
    private let loadedState = State(initialValue: false)
    private let diffState = State<TextDiffEngine.Result?>(initialValue: nil)
    private let showUnchangedState = State(initialValue: false)

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let snapshot {
                        content(snapshot)
                    } else if loadedState.wrappedValue {
                        ContentUnavailableView("Nicio modificare înregistrată", systemImage: "doc.text.magnifyingglass",
                                               description: Text("NewsRo nu a păstrat o versiune anterioară a acestui articol."))
                            .frame(maxWidth: .infinity, minHeight: 220)
                    } else {
                        HStack(spacing: 8) {
                            Spinner(.small)
                            Text("Se compară versiunile…").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 220)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 560, idealWidth: 680, maxWidth: 900, minHeight: 420, idealHeight: 640)
        .background(Theme.canvas)
        .task(id: article.id) {
            let loaded = await model.revisionSnapshot(for: article)
            // Two long versions compared word by word take a moment: not on the main thread.
            let diff = await Task.detached(priority: .userInitiated) { loaded?.bodyDiff() }.value
            guard !Task.isCancelled else { return }
            snapshot = loaded
            diffState.wrappedValue = diff
            loadedState.wrappedValue = true
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("ACTUALIZAT")
                        .font(.caption.weight(.bold))
                        .tracking(0.4)
                        .foregroundStyle(UpdateTint.foreground)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(UpdateTint.background, in: .capsule)
                    if let date = snapshot?.updatedAt ?? article.contentUpdatedAt {
                        Text("Actualizat la \(RomanianDate.hourMinute(date))")
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                    }
                }
                Text("\(article.source.displayName) · modificările făcute de redacție după publicare")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Gata") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    @ViewBuilder
    private func content(_ snapshot: RevisionSnapshot) -> some View {
        if let headline = snapshot.headlineDiff() {
            section("Titlu", time: snapshot.headlineUpdatedAt) {
                Text(DiffText.attributed(headline))
                    .displayFont(size: 22, weight: .bold)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        if let summary = snapshot.summaryDiff() {
            section("Rezumat", time: snapshot.headlineUpdatedAt) {
                Text(DiffText.attributed(summary))
                    .font(.system(size: 16, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        if let diff = diffState.wrappedValue {
            bodySection(diff, time: snapshot.bodyUpdatedAt)
        } else if snapshot.hasBodyChange, let previous = snapshot.previousBody {
            section("Text anterior", time: snapshot.bodyUpdatedAt) {
                Text("Versiunea curentă a textului nu mai este în cache; iată textul de dinainte de modificare.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(previous)
                    .font(.system(size: 15))
                    .lineSpacing(4)
                    .textSelection(.enabled)
            }
        } else {
            note("Doar titlul sau rezumatul au fost modificate. Textul articolului nu are o versiune anterioară salvată.")
        }
        legend
    }

    private func bodySection(_ diff: TextDiffEngine.Result, time: Date?) -> some View {
        section("Text", time: time) {
            HStack(spacing: 8) {
                Image(systemName: "text.badge.plus").foregroundStyle(.secondary)
                Text(diff.summary)
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                Spacer()
                Toggle("Arată paragrafele nemodificate", isOn: showUnchangedState.projectedValue)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption)
            }
            if !diff.stats.hasChanges {
                note("Diferențele dintre versiuni sunt doar de spațiere sau punctuație.")
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(diff.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                    if paragraph.kind != .unchanged || showUnchangedState.wrappedValue {
                        paragraphView(paragraph)
                    }
                }
            }
        }
    }

    private func paragraphView(_ paragraph: TextDiffEngine.Paragraph) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(barColor(paragraph.kind))
                .frame(width: 3)
            Text(DiffText.attributed(paragraph.segments))
                .font(.system(size: 15))
                .lineSpacing(4)
                .foregroundStyle(paragraph.kind == .unchanged ? Color.secondary : Color.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityPrefix(paragraph.kind) + (paragraph.newText ?? paragraph.oldText ?? ""))
    }

    private func barColor(_ kind: TextDiffEngine.Paragraph.Kind) -> Color {
        switch kind {
        case .unchanged: Color.secondary.opacity(0.25)
        case .removed: DiffTint.removedText.opacity(0.7)
        case .added: DiffTint.addedText.opacity(0.7)
        case .modified: UpdateTint.foreground.opacity(0.8)
        }
    }

    private func accessibilityPrefix(_ kind: TextDiffEngine.Paragraph.Kind) -> String {
        switch kind {
        case .unchanged: ""
        case .removed: "Paragraf eliminat: "
        case .added: "Paragraf adăugat: "
        case .modified: "Paragraf modificat: "
        }
    }

    private func section<Content: View>(_ title: String, time: Date?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(title.uppercased())
                    .font(.caption.weight(.bold))
                    .tracking(0.5)
                    .foregroundStyle(.secondary)
                if let time {
                    Text("· Actualizat la \(RomanianDate.hourMinute(time))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private func note(_ text: String) -> some View {
        Label(text, systemImage: "info.circle")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var legend: some View {
        HStack(spacing: 14) {
            Text(DiffText.attributed([TextDiffEngine.Segment(.removed, "text eliminat")]))
            Text(DiffText.attributed([TextDiffEngine.Segment(.added, "text adăugat")]))
            Spacer()
        }
        .font(.caption)
    }
}
