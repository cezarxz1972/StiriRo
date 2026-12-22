import AppKit
import Observation
import StiriCore
import UniformTypeIdentifiers

/// Settings › Sincronizare & Backup: export to and import from a NewsRO backup file. The file is read
/// and checked in full, then summarized in a sheet; nothing changes before the user chooses.
@Observable
@MainActor
final class BackupModel {
    struct Pending: Identifiable {
        let id = UUID()
        let fileName: String
        let backup: NewsBackup
    }

    /// A valid file waiting for "Îmbină" or "Înlocuiește".
    var pending: Pending?
    private(set) var isWorking = false
    private(set) var message: String?
    private(set) var isError = false

    func export(from model: AppModel) async {
        guard !isWorking, let store = model.store else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = BackupCodec.fileName(for: .now)
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        isWorking = true
        defer { isWorking = false }
        let backup = await store.backup(settings: model.backupSettings)
        do {
            try await Task.detached { try BackupCodec.encode(backup).write(to: url, options: .atomic) }.value
            show("Backup salvat în \(url.lastPathComponent): \(backup.contents).")
        } catch {
            show("Backupul nu a putut fi salvat: \(error.localizedDescription)", isError: true)
        }
    }

    func chooseFile() async {
        guard !isWorking else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Alege un backup NewsRO (de pe Mac sau Windows)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let backup = try await Task.detached {
                // Checked before reading, so a wrong huge file never fills the memory.
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= BackupCodec.maxBytes else { throw BackupError.tooLarge }
                return try BackupCodec.decode(Data(contentsOf: url))
            }.value
            message = nil
            pending = Pending(fileName: url.lastPathComponent, backup: backup)
        } catch {
            show(error.localizedDescription, isError: true)
        }
    }

    func apply(_ backup: NewsBackup, mode: BackupImportMode, to model: AppModel) async {
        pending = nil
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await model.restore(backup, mode: mode)
            var parts = ["\(result.savedAdded) articole salvate noi", "\(result.sourcesAdded) surse noi", "\(result.readsAdded) marcaje de citire"]
            if result.foldersAdded > 0 { parts.append("\(result.foldersAdded) dosare inteligente noi") }
            if result.savedKept > 0 { parts.append("\(result.savedKept) articole erau deja salvate") }
            show("Import reușit: " + parts.joined(separator: ", ") + ".")
        } catch {
            show(error.localizedDescription, isError: true)
        }
    }

    private func show(_ text: String, isError: Bool = false) {
        message = text
        self.isError = isError
    }
}
