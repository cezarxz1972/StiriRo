import Foundation

/// Every database and cache the tests create lives in one folder, deleted when the run ends.
enum TestFolder {
    static let root: URL = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "newsro-tests-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: TestFolder.root) }
        return folder
    }()
}
