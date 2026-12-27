import Foundation
import SQLite3

/// Minimal SQLite wrapper. Not thread-safe on its own; always owned by an actor.
final class SQLiteDatabase {
    enum DatabaseError: Error, LocalizedError {
        case open(String)
        case statement(String)

        var errorDescription: String? {
            switch self {
            case .open(let message), .statement(let message): message
            }
        }
    }

    enum Value {
        case text(String)
        case double(Double)
        /// 64 bits kept exactly (hashes).
        case integer(Int64)
        case blob(Data)
        case null
    }

    private let handle: OpaquePointer
    /// When set, every statement's `EXPLAIN QUERY PLAN` is recorded here before it runs
    /// (query-plan tests); nil in the app, where nothing extra happens.
    var planLog: [QueryPlan]?

    struct QueryPlan {
        var sql: String
        var steps: [String]
    }

    init(path: String) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite open failed"
            sqlite3_close(db)
            throw DatabaseError.open(message)
        }
        handle = db
        // Another copy of the app (or the same one still closing) may hold the file for a moment:
        // wait for it instead of starting without a database.
        sqlite3_busy_timeout(db, 5_000)
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA synchronous=NORMAL")
        // Keep SQLite's page cache small: ~1 MB.
        try execute("PRAGMA cache_size=-1024")
        // Checkpoint every ~1000 pages (the default, made explicit) and truncate the WAL file
        // back to at most 4 MB afterwards so it never grows without bound.
        try execute("PRAGMA wal_autocheckpoint=1000")
        try execute("PRAGMA journal_size_limit=4194304")
    }

    deinit {
        sqlite3_close(handle)
    }

    func execute(_ sql: String, _ values: [Value] = []) throws {
        explain(sql, values)
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        // Step to completion: some PRAGMAs (incremental_vacuum, wal_checkpoint) do their work
        // across several steps or return a row first.
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW { result = sqlite3_step(statement) }
        guard result == SQLITE_DONE else {
            throw DatabaseError.statement(String(cString: sqlite3_errmsg(handle)))
        }
    }

    /// Runs a query and maps each row with `transform`.
    func query<T>(_ sql: String, _ values: [Value] = [], _ transform: (Row) -> T?) throws -> [T] {
        explain(sql, values)
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var output: [T] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let item = transform(Row(statement: statement)) { output.append(item) }
        }
        return output
    }

    /// Rows changed by the last INSERT / UPDATE / DELETE.
    func changes() -> Int {
        Int(sqlite3_changes(handle))
    }

    /// First column of the first row as an integer (PRAGMA values, counts).
    func integer(_ sql: String, _ values: [Value] = []) -> Int {
        ((try? query(sql, values) { Int($0.double(0)) })?.first) ?? 0
    }

    /// Inside another transaction `body` simply joins it.
    func transaction(_ body: () throws -> Void) throws {
        guard sqlite3_get_autocommit(handle) != 0 else { return try body() }
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func explain(_ sql: String, _ values: [Value]) {
        guard planLog != nil, let statement = try? prepare("EXPLAIN QUERY PLAN " + sql, values) else { return }
        defer { sqlite3_finalize(statement) }
        var steps: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW { steps.append(Row(statement: statement).text(3) ?? "") }
        if !steps.isEmpty { planLog?.append(QueryPlan(sql: sql, steps: steps)) }
    }

    private func prepare(_ sql: String, _ values: [Value]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DatabaseError.statement(String(cString: sqlite3_errmsg(handle)))
        }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .text(let text):
                sqlite3_bind_text(statement, index, text, -1, Self.transient)
            case .double(let number):
                sqlite3_bind_double(statement, index, number)
            case .integer(let number):
                sqlite3_bind_int64(statement, index, number)
            case .blob(let data):
                _ = data.withUnsafeBytes { buffer in
                    sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(buffer.count), Self.transient)
                }
            case .null:
                sqlite3_bind_null(statement, index)
            }
        }
        return statement
    }

    private static var transient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }

    struct Row {
        let statement: OpaquePointer

        func text(_ column: Int32) -> String? {
            sqlite3_column_text(statement, column).map { String(cString: $0) }
        }

        func double(_ column: Int32) -> Double {
            sqlite3_column_double(statement, column)
        }

        func isNull(_ column: Int32) -> Bool {
            sqlite3_column_type(statement, column) == SQLITE_NULL
        }

        func blob(_ column: Int32) -> Data? {
            guard let pointer = sqlite3_column_blob(statement, column) else { return nil }
            return Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, column)))
        }
    }
}
