import StiriCore
import SwiftUI

/// Settings › Sincronizare & Backup.
struct SyncSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var sync = model.sync
        Form {
            Section("Folder") {
                if let path = sync.folderPath {
                    LabeledContent("Folder conectat") {
                        Text(path)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    HStack {
                        Button("Alege alt folder…", action: sync.chooseFolder)
                        Button("Arată în Finder", action: sync.revealInFinder)
                        Spacer()
                        Button("Deconectează folderul", role: .destructive, action: sync.disconnect)
                    }
                    .disabled(sync.isSyncing)
                } else {
                    Button("Alege folderul de sincronizare…", action: sync.chooseFolder)
                }
                Text("Alege același folder (iCloud Drive, Dropbox, disc partajat) pe fiecare Mac. NewsRo păstrează acolo un singur fișier, \(FolderSyncService.fileName), care este și copia ta de siguranță.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Sincronizare") {
                Toggle("Sincronizează automat", isOn: $sync.isAutomatic)
                    .disabled(!sync.isConnected)
                Text("La pornire și la câteva secunde după o modificare. Nu există verificări periodice în fundal.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent("Ultima sincronizare") {
                    if let date = sync.lastSyncAt {
                        Text(RomanianDate.full(date)).monospacedDigit()
                    } else {
                        Text("niciodată").foregroundStyle(.secondary)
                    }
                }
                if let summary = sync.lastSummary {
                    LabeledContent("Rezultat", value: summary)
                }
                if let error = sync.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button("Sincronizează acum", action: sync.syncNow)
                        .disabled(!sync.isConnected || sync.isSyncing)
                    if sync.isSyncing { Spinner(.small) }
                }
            }

            BackupSection()

            Section("Ce se sincronizează") {
                Text("Articolele salvate cu textul lor offline, ultimele 2.000 de articole citite, sursele RSS personalizate, dosarele inteligente, alertele și preferințele. Când același lucru a fost schimbat pe două Mac-uri, rămâne ultima modificare.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
