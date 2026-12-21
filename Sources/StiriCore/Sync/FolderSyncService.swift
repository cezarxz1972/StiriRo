import Foundation

/// What a sync changed on this Mac, so the app reloads only that.
public struct SyncChanges: Sendable, Equatable {
    public var library = false
    public var reads = false
    public var smartFolders = false
    public var customSources = false
    public var alerts = false
    /// Preferences to store, by key.
    public var settings: [String: SyncSettingValue] = [:]

    public init() {}

    public var isEmpty: Bool { self == SyncChanges() }

    mutating func formUnion(_ other: SyncChanges) {
        library = library || other.library
        reads = reads || other.reads
        smartFolders = smartFolders || other.smartFolders
        customSources = customSources || other.customSources
        alerts = alerts || other.alerts
        settings.merge(other.settings) { _, new in new }
    }
}

public struct SyncReport: Sendable, Equatable {
    /// Records taken over from the file.
    public var imported = 0
    /// Records the file did not have, or had in an older version.
    public var exported = 0
    /// Conflicting file versions merged.
    public var conflicts = 0
    public var changes = SyncChanges()

    public init() {}

    /// „Primite 3 · trimise 12 · 1 conflict rezolvat".
    public var summary: String {
        var parts: [String] = []
        if imported > 0 { parts.append("primite \(imported)") }
        if exported > 0 { parts.append("trimise \(exported)") }
        if conflicts > 0 { parts.append(RomanianCount.format(conflicts, one: "conflict rezolvat", many: "conflicte rezolvate")) }
        guard let first = parts.first else { return "Totul era deja la zi" }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + parts.dropFirst()).joined(separator: " · ")
    }
}

/// Sync through one file, `NewsRO-Sync.json`, in a folder the user chose (iCloud Drive, Dropbox,
/// a network share…). Each run reads the file, merges it with the local store in one step and
/// writes it back only when something changed. Nothing runs between two calls.
public struct FolderSyncService: Sendable {
    public static let fileName = "NewsRO-Sync.json"
    private static let attempts = 3

    private let store: ArticleStore
    private let access: any SyncFileAccess

    #if os(macOS)
    public init(store: ArticleStore) { self.init(store: store, access: CoordinatedSyncFileAccess()) }
    #endif

    public init(store: ArticleStore, access: any SyncFileAccess) {
        self.store = store
        self.access = access
    }

    /// - Parameter settings: this Mac's stored preferences.
    public func synchronize(folder: URL, settings: [String: SyncSettingValue], now: Date = .now) async throws -> SyncReport {
        let file = folder.appending(path: Self.fileName)
        var settings = settings
        var report = SyncReport()
        for attempt in 1...Self.attempts {
            let contents = try await blocking { [access] in
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false), isDirectory: &isDirectory), isDirectory.boolValue else {
                    throw SyncError.folderMissing
                }
                return try access.read(file)
            }
            // Unreadable or newer: stop here, with nothing imported and the file untouched.
            let current = try contents.current.map(SyncPayload.decode)
            var remote = current
            var merged: [URL] = []
            for conflict in contents.conflicts {
                guard let payload = try? SyncPayload.decode(conflict.data) else { continue }
                remote = remote.map { SyncPayload.merge($0, payload, now: now) } ?? payload
                merged.append(conflict.url)
            }
            let (result, changes, imported) = await store.synchronize(with: remote, settings: settings, now: now)
            settings.merge(changes.settings) { _, new in new }
            report.changes.formUnion(changes)
            report.imported += imported
            if result == current, merged.isEmpty { return report }
            do {
                let data = try result.encoded(), conflicts = merged, stamp = contents.stamp
                try await blocking { [access] in try access.write(data, to: file, stamp: stamp, merged: conflicts) }
                report.exported += result.differences(from: current)
                report.conflicts += merged.count
                return report
            } catch SyncError.changedMeanwhile where attempt < Self.attempts {
                continue
            }
        }
        throw SyncError.changedMeanwhile
    }

    /// Coordinated file access may wait for a download: never on a thread of the concurrency pool.
    private func blocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(with: Result { try work() }) }
        }
    }
}
