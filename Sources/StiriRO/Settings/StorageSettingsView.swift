import StiriCore
import SwiftUI

/// Settings › Stocare & Backup.
struct StorageSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let storage = model.storage
        @Bindable var bindable = storage
        Form {
            Section("Stocare & Curățare automată") {
                if let usage = storage.usage {
                    LabeledContent("Bază de date știri (SQLite + FTS5)") {
                        Text("\(Self.megabytes(usage.databaseBytes)) · \(usage.index.articleCount.formatted(.number.locale(Self.ro))) articole")
                            .monospacedDigit()
                    }
                    if !usage.index.perSource.isEmpty {
                        Text(model.allSources.compactMap { source in
                            usage.index.perSource[source].map { "\(source.displayName) \($0.formatted(.number.locale(Self.ro)))" }
                        }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    LabeledContent("Cache imagini & media", value: Self.megabytes(usage.imageBytes))
                    LabeledContent("Cache Web / HTTP", value: Self.megabytes(usage.webBytes))
                    LabeledContent("Total", value: "\(Self.megabytes(usage.totalBytes)) din \(storage.limit.label)")
                    LabeledContent("Ultima curățare automată", value: usage.lastCleanup.map(Self.relative) ?? "niciodată")
                } else {
                    HStack(spacing: 8) {
                        Spinner(.small)
                        Text("Se calculează spațiul folosit…").foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Picker("Curățare automată cache", selection: $bindable.interval) {
                    ForEach(AutoClearInterval.allCases) { Text($0.label).tag($0) }
                }
                Picker("Limită maximă storage", selection: $bindable.limit) {
                    ForEach(StorageLimit.allCases) { Text($0.label).tag($0) }
                }
                Text("Curățarea rulează doar la pornire (după 5 secunde) și când aplicația trece în fundal sau se închide: fără procese în fundal, fără treziri ale Mac-ului. În modul Economie energie se face doar dacă limita e depășită cu peste 20%. Articolele salvate, regulile de alertă și setările nu sunt șterse niciodată.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            BackupSection()

            Section {
                HStack {
                    Button {
                        Task { await storage.cleanNow() }
                    } label: {
                        Label("Curăță cache-ul acum", systemImage: "trash")
                    }
                    .disabled(storage.isCleaning)
                    if storage.isCleaning { Spinner(.small) }
                    Spacer()
                    if let report = storage.lastReport {
                        Text("Eliberat: \(Self.megabytes(max(0, report.bytesBefore - report.bytesAfter)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Golește imaginile, cache-ul HTTP/Web și textele vechi nesalvate, apoi compactează baza de date. Titlurile indexate și articolele salvate rămân.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if storage.isExpanding {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: storage.expandProgress ?? 0)
                        HStack {
                            Text(storage.expandStatus).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Anulează", action: storage.cancelExpandingIndex)
                                .controlSize(.small)
                        }
                    }
                } else {
                    Button {
                        storage.startExpandingIndex()
                    } label: {
                        Label("Extinde indexul local (ultimele pagini)", systemImage: "square.and.arrow.down.on.square")
                    }
                    if !storage.expandStatus.isEmpty {
                        Text(storage.expandStatus).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Doar la cerere: descarcă titlurile, rezumatele, autorii și linkurile din arhivele ultimelor 7 zile ale celor 6 surse (fără imagini sau pagini HTML), oprindu-se la limita de stocare.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        // Scrolls inside the window: taller than a 13" screen with every section shown.
        .frame(height: 620)
        .task { await storage.refreshUsage() }
    }

    private static let ro = Locale(identifier: "ro_RO")

    /// "8,4 MB"
    static func megabytes(_ bytes: Int) -> String {
        let value = Double(bytes) / 1_048_576
        return value.formatted(.number.precision(.fractionLength(1)).locale(ro)) + " MB"
    }

    /// "acum 2 ore"
    static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named).locale(ro))
    }
}
