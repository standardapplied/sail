#if HAS_SQLITE
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif
import Foundation

/// What went wrong with the copy, in the store's words.
public enum LocalCopyError: Error, Equatable, Sendable {
    /// SQLite refused: its result code and its message.
    case sqlite(code: Int32, message: String)
    /// A page of messages has a hole or a `seq` twice, which a thread's messages never do.
    case pageHasHole(thread: String)
    case closed

    /// Whether the file cannot be written for now: busy, locked, read-only, full, or an I/O error.
    var isTrouble: Bool {
        if case let .sqlite(code, _) = self { return [SQLITE_BUSY, SQLITE_LOCKED, SQLITE_READONLY, SQLITE_IOERR, SQLITE_FULL, SQLITE_CANTOPEN].contains(code) }
        return false
    }

    /// Whether the file itself is damaged or not a database: the only failures that make the
    /// store delete it. Busy, full or an I/O error leave it alone.
    var isDamage: Bool {
        if case let .sqlite(code, _) = self { return code == SQLITE_CORRUPT || code == SQLITE_NOTADB }
        return false
    }
}

/// A value given to a statement.
enum Bind {
    case int(Int)
    case real(Double)
    case text(String)
    case null

    init(_ text: String?) {
        self = text.map(Bind.text) ?? .null
    }

    init(_ number: Int?) {
        self = number.map(Bind.int) ?? .null
    }
}

/// One row of an answer, read by column.
struct Row {
    let statement: OpaquePointer

    func int(_ column: Int32) -> Int {
        Int(sqlite3_column_int64(statement, column))
    }

    func real(_ column: Int32) -> Double {
        sqlite3_column_double(statement, column)
    }

    func text(_ column: Int32) -> String {
        optionalText(column) ?? ""
    }

    func optionalText(_ column: Int32) -> String? {
        guard let bytes = sqlite3_column_text(statement, column) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(statement, column))), as: UTF8.self)
    }

    func optionalInt(_ column: Int32) -> Int? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : int(column)
    }

    func bool(_ column: Int32) -> Bool {
        int(column) != 0
    }
}

/// The system's SQLite, one connection: statements are prepared once and run again. Every
/// statement that runs is counted, which is what the tests read.
final class Database {
    private var handle: OpaquePointer?
    private var prepared: [String: OpaquePointer] = [:]
    private(set) var statements = 0

    /// The rows the statement that ran last changed.
    var changed: Int {
        Int(sqlite3_changes(handle))
    }

    init(path: String, busyMilliseconds: Int32 = 3000) throws {
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let failure = failure()
            sqlite3_close(handle)
            handle = nil
            throw failure
        }
        sqlite3_busy_timeout(handle, busyMilliseconds)
    }

    deinit {
        close()
    }

    func close() {
        for statement in prepared.values { sqlite3_finalize(statement) }
        prepared = [:]
        sqlite3_close(handle)
        handle = nil
    }

    /// How long a statement waits for another connection's lock before it fails.
    func waitForBusy(milliseconds: Int32) {
        sqlite3_busy_timeout(handle, milliseconds)
    }

    func run(_ sql: String, _ binds: [Bind] = []) throws {
        try rows(sql, binds) { _ in }
    }

    @discardableResult
    func rows<Value>(_ sql: String, _ binds: [Bind] = [], _ read: (Row) -> Value) throws -> [Value] {
        let statement = try prepare(sql)
        defer { sqlite3_reset(statement) }
        try bind(binds, to: statement)
        statements += 1
        var found: [Value] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: found.append(read(Row(statement: statement)))
            case SQLITE_DONE: return found
            default: throw failure()
            }
        }
    }

    func first<Value>(_ sql: String, _ binds: [Bind] = [], _ read: (Row) -> Value) throws -> Value? {
        try rows(sql, binds, read).first
    }

    /// `body` as one transaction: all of its statements are kept or none is.
    func transaction<Value>(_ body: () throws -> Value) throws -> Value {
        try run("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try run("COMMIT")
            return value
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    /// The plan SQLite makes for `sql`, one line a step.
    func plan(of sql: String, _ binds: [Bind] = []) throws -> [String] {
        try rows("EXPLAIN QUERY PLAN " + sql, binds) { $0.text(3) }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        if let known = prepared[sql] { return known }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw failure()
        }
        prepared[sql] = statement
        return statement
    }

    private func bind(_ binds: [Bind], to statement: OpaquePointer) throws {
        for (offset, value) in binds.enumerated() {
            let index = Int32(offset + 1)
            let result = switch value {
            case let .int(number): sqlite3_bind_int64(statement, index, Int64(number))
            case let .real(number): sqlite3_bind_double(statement, index, number)
            case let .text(text):
                text.withCString { sqlite3_bind_text(statement, index, $0, Int32(text.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            case .null: sqlite3_bind_null(statement, index)
            }
            guard result == SQLITE_OK else { throw failure() }
        }
    }

    private func failure() -> LocalCopyError {
        guard let handle else { return .closed }
        return .sqlite(code: sqlite3_errcode(handle), message: String(cString: sqlite3_errmsg(handle)))
    }
}
#endif
