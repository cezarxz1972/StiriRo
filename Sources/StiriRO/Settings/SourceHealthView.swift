import StiriCore
import SwiftUI

/// "Stare surse & endpoint-uri": compact per-outlet status from the passive health tracker,
/// plus one on-demand concurrent check. Nothing here polls; the table only reads snapshots
/// left by fetches the app already made.
struct SourceHealthView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text("Sursă")
                        Text("Știri").gridColumnAlignment(.trailing)
                        Text("Strategie")
                        Text("Ultima verificare")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(model.sourceHealth) { report in
                        row(report)
                    }
                }
                HStack {
                    Button {
                        Task { await model.checkAllSources() }
                    } label: {
                        Label("Verifică toate sursele acum", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(model.isCheckingSources)
                    if model.isCheckingSources {
                        ProgressView().controlSize(.small)
                        Text("Se verifică…").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Stare surse & endpoint-uri")
            } footer: {
                Text("Verde: sursa principală funcționează. Galben: s-a folosit o rută de rezervă (RSS ↔ pagina de listă, WordPress REST sau parserul generic). Roșu: nicio rută nu a adus știri. Starea se actualizează doar din încărcările obișnuite, fără verificări în fundal.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await model.reloadSourceHealth() }
    }

    @ViewBuilder
    private func row(_ report: SourceHealthReport) -> some View {
        let snapshot = report.primary
        GridRow {
            HStack(spacing: 6) {
                Circle()
                    .fill(color(report.level))
                    .frame(width: 9, height: 9)
                    .accessibilityLabel(levelLabel(report.level))
                Text(report.source.displayName)
            }
            Text(snapshot.map { $0.httpStatus == 304 ? "—" : "\($0.itemCount)" } ?? "—")
                .monospacedDigit()
            VStack(alignment: .leading, spacing: 1) {
                Text(snapshot.map { "\($0.strategy.label) · \($0.endpoint)" } ?? "Neverificată")
                    .lineLimit(1)
                ForEach([SourceChannel.latest, .archive], id: \.self) { channel in
                    if let other = report.channels[channel], other.strategy != .primary || other.level == .down {
                        Text("\(channel.label): \(other.strategy.label) · \(other.itemCount)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Text(report.lastChecked.map { $0.formatted(date: .omitted, time: .shortened) } ?? "—")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .help(detail(report))
    }

    private func detail(_ report: SourceHealthReport) -> String {
        let lines = SourceChannel.allCases.compactMap { channel -> String? in
            guard let snapshot = report.channels[channel] else { return nil }
            let status = snapshot.httpStatus.map { "HTTP \($0)" } ?? "fără răspuns"
            let error = snapshot.error.map { " — \($0)" } ?? ""
            return "\(channel.label): \(snapshot.strategy.label), \(snapshot.endpoint), \(status), \(snapshot.itemCount) știri\(error)"
        }
        return lines.isEmpty ? "Încă nu a fost încărcată." : lines.joined(separator: "\n")
    }

    private func color(_ level: SourceHealthLevel?) -> Color {
        switch level {
        case .healthy: .green
        case .degraded: .orange
        case .down: .red
        case nil: .gray.opacity(0.5)
        }
    }

    private func levelLabel(_ level: SourceHealthLevel?) -> String {
        switch level {
        case .healthy: "Funcționează"
        case .degraded: "Pe rută de rezervă"
        case .down: "Indisponibilă"
        case nil: "Neverificată"
        }
    }
}
