import Foundation

/// Everything known about one article's edits, for the "ACTUALIZAT" diff sheet.
public struct RevisionSnapshot: Sendable, Hashable {
    public var id: String
    public var title: String
    public var previousTitle: String?
    public var summary: String
    public var previousSummary: String?
    /// When the headline or summary edit was detected.
    public var headlineUpdatedAt: Date?
    /// Plain-text body before the most recent meaningful edit (paragraphs separated by newlines).
    public var previousBody: String?
    /// Body as last extracted (nil when the cached body was already cleaned away).
    public var currentBody: String?
    public var bodyUpdatedAt: Date?

    public var hasHeadlineChange: Bool {
        previousTitle.map { RevisionDetector.key($0) != RevisionDetector.key(title) } ?? false
    }

    public var hasSummaryChange: Bool {
        previousSummary.map { RevisionDetector.key($0) != RevisionDetector.key(summary) } ?? false
    }

    /// A body edit is recorded (the diff also needs `currentBody`, which may have been cleaned).
    public var hasBodyChange: Bool { previousBody != nil && bodyUpdatedAt != nil }

    /// Most recent edit of any kind.
    public var updatedAt: Date? { [headlineUpdatedAt, bodyUpdatedAt].compactMap { $0 }.max() }

    /// Word / paragraph diff of the body (nil when no body edit is recorded).
    public func bodyDiff() -> TextDiffEngine.Result? {
        guard let previousBody, let currentBody, bodyUpdatedAt != nil else { return nil }
        return TextDiffEngine.diff(old: previousBody, new: currentBody)
    }

    /// Word diff of the headline (nil when the headline did not change).
    public func headlineDiff() -> [TextDiffEngine.Segment]? {
        guard hasHeadlineChange, let previousTitle else { return nil }
        return TextDiffEngine.wordDiff(old: previousTitle, new: title)
    }

    /// Word diff of the summary / lead (nil when it did not change).
    public func summaryDiff() -> [TextDiffEngine.Segment]? {
        guard hasSummaryChange, let previousSummary else { return nil }
        return TextDiffEngine.wordDiff(old: previousSummary, new: summary)
    }
}

/// Decides whether a re-extracted body is a real newsroom edit rather than extraction noise.
public enum BodyRevisionDetector {
    /// Fewer changed words than this, with no paragraph added or removed, is noise (a fixed
    /// typo in an ad label, a counter, a changed "citește și" link).
    public static let minimumChangedWords = 3

    public static func isMeaningfulChange(from old: String, to new: String) -> Bool {
        let oldKey = RevisionDetector.key(old), newKey = RevisionDetector.key(new)
        guard !oldKey.isEmpty, !newKey.isEmpty, oldKey != newKey else { return false }
        let stats = TextDiffEngine.diff(old: old, new: new).stats
        guard stats.hasChanges else { return false }
        let wordsInParagraphs = stats.addedParagraphs + stats.removedParagraphs > 0 && stats.changedWords >= 2
        return stats.changedWords >= minimumChangedWords || wordsInParagraphs
    }
}

extension ArticleStore {
    /// Unsaved body snapshots kept at most (newest edits first); saved stories keep theirs.
    public static let bodyRevisionLimit = 150

    static func addBodyRevisionColumns(_ db: SQLiteDatabase) throws {
        let columns = Set((try db.query("PRAGMA table_info(revisions)") { $0.text(1) }).compactMap { $0 })
        try db.transaction {
            if !columns.contains("previous_body_text") {
                try db.execute("ALTER TABLE revisions ADD COLUMN previous_body_text TEXT")
            }
            if !columns.contains("body_updated_at") {
                try db.execute("ALTER TABLE revisions ADD COLUMN body_updated_at REAL")
            }
            try db.execute("CREATE INDEX IF NOT EXISTS revisions_body_updated ON revisions(body_updated_at) WHERE body_updated_at IS NOT NULL")
        }
    }

    /// The body text last stored for a URL: the search index copy, else the rich extraction.
    func storedBodyText(id: String) -> String? {
        if let text = (try? db.query("SELECT body_text FROM catalog WHERE id = ? AND body_text IS NOT NULL", [.text(id)]) { $0.text(0) })?
            .first.flatMap({ $0 }), !text.isEmpty {
            return text
        }
        guard let extracted = extracted(id: id), extracted.method != .feedSummary else { return nil }
        let text = Self.plainText(of: extracted)
        return text.isEmpty ? nil : text
    }

    /// Archives `previous` as the body revision when it differs meaningfully from `current`.
    @discardableResult
    func captureBodyRevision(for article: Article, previous: String, current: String, now: Date) -> Bool {
        guard BodyRevisionDetector.isMeaningfulChange(from: previous, to: current) else { return false }
        try? db.transaction {
            try db.execute(
                """
                INSERT INTO revisions (id, published, title, summary, title_keys, summary_keys) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO NOTHING
                """,
                [.text(article.id), .double(article.publishedAt.timeIntervalSince1970), .text(article.title),
                 .text(article.summary), .text(RevisionDetector.key(article.title)), .text(RevisionDetector.key(article.summary))]
            )
            try db.execute(
                "UPDATE revisions SET previous_body_text = ?, body_updated_at = ? WHERE id = ?",
                [.text(previous), .double(now.timeIntervalSince1970), .text(article.id)]
            )
        }
        return true
    }

    /// Headline, summary and body revisions of one URL (nil when nothing was ever edited).
    public func revisionSnapshot(id: String) -> RevisionSnapshot? {
        let row = (try? db.query(
            """
            SELECT title, summary, previous_title, previous_summary, updated, previous_body_text, body_updated_at
            FROM revisions WHERE id = ?
            """,
            [.text(id)]
        ) { row in
            RevisionSnapshot(
                id: id, title: row.text(0) ?? "", previousTitle: row.text(2), summary: row.text(1) ?? "",
                previousSummary: row.text(3), headlineUpdatedAt: row.isNull(4) ? nil : Date(timeIntervalSince1970: row.double(4)),
                previousBody: row.text(5), currentBody: nil,
                bodyUpdatedAt: row.isNull(6) ? nil : Date(timeIntervalSince1970: row.double(6)))
        })?.first
        guard var snapshot = row else { return nil }
        if snapshot.previousBody != nil { snapshot.currentBody = storedBodyText(id: id) }
        guard snapshot.hasHeadlineChange || snapshot.hasSummaryChange || snapshot.hasBodyChange else { return nil }
        if !snapshot.hasBodyChange { snapshot.previousBody = nil; snapshot.bodyUpdatedAt = nil }
        return snapshot
    }

    /// Whether an unsaved body snapshot exists (tests / diagnostics).
    public func hasBodyRevision(id: String) -> Bool {
        db.integer("SELECT count(*) FROM revisions WHERE id = ? AND previous_body_text IS NOT NULL", [.text(id)]) > 0
    }

    /// Drops body snapshots of unsaved articles older than `bodyRetention` and beyond the newest
    /// `bodyRevisionLimit`; saved stories keep theirs permanently. Returns snapshots dropped.
    @discardableResult
    public func pruneBodyRevisions(now: Date = .now) -> Int {
        let cutoff = now.addingTimeInterval(-Self.bodyRetention).timeIntervalSince1970
        var dropped = 0
        try? db.execute("""
            UPDATE revisions SET previous_body_text = NULL, body_updated_at = NULL
            WHERE previous_body_text IS NOT NULL AND body_updated_at < ? AND id NOT IN (SELECT id FROM saved)
            """, [.double(cutoff)])
        dropped += db.changes()
        try? db.execute("""
            UPDATE revisions SET previous_body_text = NULL, body_updated_at = NULL
            WHERE rowid IN (SELECT rowid FROM revisions WHERE previous_body_text IS NOT NULL AND body_updated_at IS NOT NULL AND id NOT IN (SELECT id FROM saved)
                            ORDER BY body_updated_at DESC LIMIT -1 OFFSET \(Self.bodyRevisionLimit))
            """)
        dropped += db.changes()
        return dropped
    }

    /// Storage-cap pass: the oldest unsaved body snapshots go first (25 at a time).
    func stripOldestBodyRevisions(batch: Int = 25) -> Int {
        try? db.execute("""
            UPDATE revisions SET previous_body_text = NULL, body_updated_at = NULL
            WHERE rowid IN (SELECT rowid FROM revisions WHERE previous_body_text IS NOT NULL AND body_updated_at IS NOT NULL AND id NOT IN (SELECT id FROM saved)
                            ORDER BY body_updated_at ASC LIMIT \(batch))
            """)
        return db.changes()
    }
}
