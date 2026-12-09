#if HAS_SQLITE
import Foundation
import SailAPI

/// What the copy holds, and the cursor of the server's one sequence it is true at.
public struct Held<Value: Equatable & Sendable>: Equatable, Sendable {
    public let value: Value
    public let cursor: Cursor

    public init(_ value: Value, at cursor: Cursor) {
        self.value = value
        self.cursor = cursor
    }
}

/// A channel's threads as held: the newest first, down to the last page read. `next` is the token
/// for the page after them, nil when the oldest thread is held.
public struct ThreadList: Equatable, Sendable {
    public let threads: [ChannelThread]
    public let next: String?
    public let cursor: Cursor

    public init(threads: [ChannelThread], next: String?, cursor: Cursor) {
        self.threads = threads
        self.next = next
        self.cursor = cursor
    }
}

/// A message the person sent that the server has not confirmed: shown at once under its `ClientID`,
/// and replaced by the server's message that carries the same one.
public struct PendingMessage: Equatable, Sendable, Identifiable {
    public let clientID: ClientID
    public let threadID: String
    public let text: String
    public let delivery: Delivery
    public let at: Date
    /// Why it was not sent, in words for the person; nil while it is being sent.
    public let notSent: String?

    public var id: String {
        clientID.rawValue
    }
}

/// The local copy of what a person has seen of one server: a cache with a ceiling, never a mirror.
/// Reads answer from the disk at once and a failed read is a miss; writes are transactions, each
/// all or nothing, and tell ``onChange`` what they touched once they are kept.
@MainActor
public final class LocalCopy {
    /// What a view may need to read again.
    public enum Change: Hashable, Sendable {
        case everything
        case channels
        case members(channel: String)
        case threads(channel: String)
        case thread(String)
        case messages(thread: String)
        /// A message was added to a thread the copy does not hold, in a channel whose list it
        /// holds: the thread belongs at the top of that list. Read it with `GET /v1/threads/{id}` and
        /// put it; until then ``LocalCopy/wantedThreads(in:)`` names it. Told once for each thread.
        case threadWanted(channel: String, thread: String)
        case pending(thread: String)
        /// A read met damage in the file: it is deleted at the next launch, and what it held is
        /// read again.
        case damaged
        /// The copy is not being kept on the disk: see ``LocalCopy/problem``. Told after each write
        /// until it is.
        case notKept
        /// A write that failed for want of the file went through again: the copy is kept.
        case keeping
        /// The file the copy lives in opened after a session in memory: what the session heard is
        /// not in it, and the stream must be taken up again from ``LocalCopy/earliestCursor()``. A
        /// read still in flight is asked again: the file knows nothing that says it is out of date. A
        /// screen can step back between this and the replay (a thread's line 4 and then 3); it follows
        /// only a failed open and heals itself.
        case reopened
    }

    /// What a `reset` of the stream drops.
    public enum Scope: Equatable, Sendable {
        case all
        case channel(String)
        /// A thread, named with its channel as the stream names it.
        case thread(String, in: String)
    }

    /// The format of the file. A file of any other, older or newer, is deleted and made again: the
    /// client carries nothing of an older one.
    public nonisolated static let format = 3
    /// A page of messages or of threads, and what a thread keeps when it is trimmed.
    public static let page = 50

    /// Told on the main actor after a write is kept, once for each thing it touched.
    public var onChange: @MainActor (Change) -> Void = { _ in }
    /// What is on screen: eviction leaves it alone.
    public var pinned = Pinned()
    public private(set) var ceiling: Ceiling
    /// Whether the copy has a file: false while it lives in memory alone.
    public var isKept: Bool {
        url != nil
    }

    /// Why the copy is not being kept, nil when it is: the file could not be made or opened, or a
    /// write to it failed.
    public private(set) var problem: String?

    private(set) var database: Database
    private(set) var url: URL?
    private var retry: Opener?
    private var lossTold = false
    var damaged = false
    /// How many removals of a kind are remembered; fewer than the default only in a test.
    var tombstoneLimit = 1000
    private var person: String?
    private var openings: [String: Date] = [:]
    private var channelOpenings: [String: Date] = [:]

    private init(database: Database, url: URL?, ceiling: Ceiling, problem: String? = nil, retry: Opener? = nil) throws {
        self.database = database
        self.url = url
        self.ceiling = ceiling
        self.problem = problem
        self.retry = retry
        person = try database.first(SQL.getMeta, [.text(Meta.person)]) { $0.text(0) }
    }

    /// The copy kept in `url`, for `person` (and `server`, when known); see ``Opener`` for what is
    /// deleted and made again. A failure to open it (busy, full, an I/O error) leaves the file alone
    /// and gives a copy in memory, which says why in ``problem`` and tries the file again at each
    /// write: what is sent meanwhile is carried into the file when it opens, and ``Change/reopened``
    /// says the stream must be taken up again from ``earliestCursor()``. The file is waited for
    /// `busyMilliseconds` here and never after: a write finding it busy fails at once and says so.
    public static func open(
        at url: URL, ceiling: Ceiling, person: String, server: String? = nil, busyMilliseconds: Int32 = 3000
    ) -> LocalCopy {
        let opener = Opener(url: url, person: person, server: server)
        do {
            return try LocalCopy(database: try opener.open(busyMilliseconds: busyMilliseconds), url: url, ceiling: ceiling)
        } catch {
            return inMemory(ceiling: ceiling, problem: "\(error)", retry: opener)
        }
    }

    public static func inMemory(ceiling: Ceiling, problem: String? = nil) -> LocalCopy {
        inMemory(ceiling: ceiling, problem: problem, retry: nil)
    }

    private static func inMemory(ceiling: Ceiling, problem: String?, retry: Opener?) -> LocalCopy {
        guard let database = try? Database(path: ":memory:"), (try? Opener.create(database)) != nil,
              let copy = try? LocalCopy(database: database, url: nil, ceiling: ceiling, problem: problem ?? "kept in memory", retry: retry)
        else { preconditionFailure("SQLite cannot make a database in memory") }
        return copy
    }

    /// The copy and its file are gone: Sign Out. The object answers nothing after it.
    public func deleteFromDisk() throws {
        database.close()
        if let url { try LocalCopyFile.remove(at: url) }
    }

    /// The most the copy may use from now on; what is over it goes at once.
    public func setCeiling(_ ceiling: Ceiling) throws {
        self.ceiling = ceiling
        try write { _ in }
    }

    /// Note that the person opened a thread or a channel at `now`. It costs no write: the next
    /// write takes the note to the disk, which is where least recently opened is read from.
    public func opened(thread id: String, at now: Date) {
        openings[id] = now
    }

    public func opened(channel id: String, at now: Date) {
        channelOpenings[id] = now
    }

    /// Run `body` and keep all it wrote or none of it. What was held under the ceiling is brought
    /// under it before the transaction ends, and `onChange` hears of each thing touched after it.
    /// The writer is dead when `body` returns. Once the writes are kept nothing that follows
    /// fails them: bringing the file's size down is best effort. A copy in memory tries its file
    /// again first. Not being kept is told once, and being kept again once.
    @discardableResult
    public func write<Value>(_ body: (Writer) throws -> Value) throws -> Value {
        let reopened = reopenIfPossible()
        let writer = Writer(database: database, person: person, tombstoneLimit: tombstoneLimit)
        defer { writer.end() }
        let value: Value
        let evicted: Bool
        do {
            (value, evicted) = try database.transaction {
                let value = try body(writer)
                try writer.noteOpenings(threads: openings, channels: channelOpenings)
                return (value, try enforceCeiling(pinned: pinned, writer: writer))
            }
        } catch {
            noteFailure(error)
            throw error
        }
        openings = [:]
        channelOpenings = [:]
        person = writer.person
        let recovered = problem != nil && isKept && !reopened
        if recovered { problem = nil }
        for change in writer.changes { onChange(change) }
        if recovered { lossTold = false; onChange(.keeping) }
        if problem != nil, !lossTold { lossTold = true; onChange(.notKept) }
        if evicted { reclaim() }
        return value
    }

    /// A write that fails for want of the file (busy, full, an I/O error) is a problem the screens
    /// can say; any other failure is the caller's.
    private func noteFailure(_ error: any Error) {
        guard (error as? LocalCopyError)?.isTrouble == true else { return }
        problem = "\(error)"
        guard !lossTold else { return }
        lossTold = true
        onChange(.notKept)
    }

    /// A copy in memory because its file would not open tries it again, and when it opens the
    /// session's unsent messages go into it, and ``Change/reopened`` is told: what the session
    /// heard is not in the file, so the stream is taken up again from the file's ``earliestCursor()``.
    private func reopenIfPossible() -> Bool {
        guard let opener = retry, let fresh = try? opener.open(busyMilliseconds: 0) else { return false }
        guard (try? Opener.carryOutbox(from: database, to: fresh)) != nil else { fresh.close(); return false }
        database.close()
        database = fresh
        url = opener.url
        retry = nil
        problem = nil
        lossTold = false
        person = try? fresh.first(SQL.getMeta, [.text(Meta.person)]) { $0.text(0) }
        openings = [:]
        channelOpenings = [:]
        onChange(.reopened)
        return true
    }

    private func reclaim() {
        for statement in SQL.reclaim { try? database.run(statement) }
    }

    /// A read met an error: damage in the file is remembered, so that the file is deleted at the
    /// next launch, and said through ``onChange``.
    func failed(_ error: any Error) {
        guard (error as? LocalCopyError)?.isDamage == true, !damaged else { return }
        damaged = true
        if let url { LocalCopyFile.markDamaged(url) }
        onChange(.damaged)
    }
}

enum Meta {
    static let server = "server"
    static let person = "person"
    static let personName = "person_name"
    static let inbox = "inbox_open"
    static let cursor = "cursor"
}
#endif
