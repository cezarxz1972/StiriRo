import StiriCore
import SwiftUI

/// "Backup" in Settings › Sincronizare & Backup.
struct BackupSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let backup = model.backup
        @Bindable var bindable = backup
        Section("Copie de rezervă într-un fișier") {
            HStack {
                Button("Exportă backup…", systemImage: "square.and.arrow.up") { Task { await backup.export(from: model) } }
                Button("Importă backup…", systemImage: "square.and.arrow.down") { Task { await backup.chooseFile() } }
                if backup.isWorking { Spinner(.small) }
            }
            .disabled(backup.isWorking || model.store == nil)
            if let message = backup.message {
                Label(message, systemImage: backup.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(backup.isError ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Un singur fișier cu articolele salvate (inclusiv textul offline), sursele custom, dosarele inteligente, alertele, setările și ultimele 2.000 de articole citite. Același fișier merge și în NewsRO pentru Windows.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .sheet(item: $bindable.pending) { pending in
            BackupImportSheet(pending: pending)
        }
    }
}

private struct BackupImportSheet: View {
    let pending: BackupModel.Pending
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Importă „\(pending.fileName)”").font(.title3.weight(.semibold))
                Text("Creat pe \(RomanianDate.full(pending.backup.exportedAt)) pe \(pending.backup.platform == "windows" ? "Windows" : "Mac")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Text("Conține: \(pending.backup.contents).")
            VStack(alignment: .leading, spacing: 8) {
                Text("**Îmbină** adaugă ce lipsește. Setările și sursele de pe acest Mac rămân cum sunt.")
                Text("**Înlocuiește setările** preia și setările, alertele și numele surselor din fișier. Articolele salvate aici nu se șterg.")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            HStack {
                Button("Anulează", role: .cancel) { model.backup.pending = nil }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Înlocuiește setările") { apply(.replaceSettings) }
                Button("Îmbină cu datele existente (recomandat)") { apply(.merge) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 560)
    }

    private func apply(_ mode: BackupImportMode) {
        Task { await model.backup.apply(pending.backup, mode: mode, to: model) }
    }
}
