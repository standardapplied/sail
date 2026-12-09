#if HAS_SQLITE
import Foundation

/// Opens the copy's file for one person on one server, and carries a session's unsent messages into
/// it. A file that is damaged or not a database, of another format, or held for another person or
/// server, is deleted and made again, whenever it is opened; any other failure (busy, full, an I/O
/// error) leaves the file alone and is thrown.
struct Opener {
    let url: URL
    let person: String
    let server: String?

    /// The file's connection, waited for `busyMilliseconds` while it is opened and never after.
    func open(busyMilliseconds: Int32) throws -> Database {
        do {
            return try attach(busyMilliseconds: busyMilliseconds)
        } catch let error as LocalCopyError where error.isDamage {
            try? LocalCopyFile.remove(at: url)
            return try attach(busyMilliseconds: busyMilliseconds)
        }
    }

    private func attach(busyMilliseconds: Int32) throws -> Database {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if LocalCopyFile.isMarked(url) { try LocalCopyFile.remove(at: url) }
        var database = try Database(path: url.path, busyMilliseconds: busyMilliseconds)
        if try !belongs(database) {
            database.close()
            try LocalCopyFile.remove(at: url)
            database = try Database(path: url.path, busyMilliseconds: busyMilliseconds)
        }
        if try (database.first(SQL.format) { $0.int(0) } ?? 0) == 0 {
            try Self.create(database)
            try database.run(SQL.setMeta, [.text(Meta.person), .text(person)])
        }
        for statement in SQL.connection { try database.run(statement) }
        database.waitForBusy(milliseconds: 0)
        return database
    }

    /// Whether what the file holds is of this format and of this person on this server.
    private func belongs(_ database: Database) throws -> Bool {
        let version = try database.first(SQL.format) { $0.int(0) } ?? 0
        guard version != 0 else { return true }
        guard version == LocalCopy.format else { return false }
        let meta = Dictionary(uniqueKeysWithValues: try database.rows(SQL.allMeta) { ($0.text(0), $0.text(1)) })
        let samePerson = meta[Meta.person].map { $0 == person } ?? true
        let sameServer = server.flatMap { wanted in meta[Meta.server].map { $0 == wanted } } ?? true
        return samePerson && sameServer
    }

    /// Before anything else touches a new file: the way it gives back space is fixed with its first
    /// table, and the journal mode would write its header first.
    static func create(_ database: Database) throws {
        try database.run(SQL.beforeTables)
        try database.transaction {
            for statement in SQL.schema { try database.run(statement) }
            try database.run(SQL.stamp(LocalCopy.format))
        }
    }

    /// What the person sent in a session kept in memory, and the reads it owes the server, go into the file, as they were, a message
    /// the file holds already staying as it is.
    static func carryOutbox(from session: Database, to file: Database) throws {
        let owed = try session.rows(SQL.owedAll) { ($0.text(0), $0.text(1), $0.int(2)) }
        let unsent = try session.rows(SQL.allOutbox) { row in
            (row.text(0), row.text(1), row.text(2), row.text(3), row.real(4), row.optionalText(5))
        }
        try file.transaction {
            for (id, thread, text, delivery, at, failure) in unsent {
                try file.run(SQL.carryOutbox, [.text(id), .text(thread), .text(text), .text(delivery), .real(at), Bind(failure)])
            }
            for (kind, id, seq) in owed { try file.run(SQL.owe, [.text(kind), .text(id), .int(seq)]) }
        }
    }
}
#endif
