#if HAS_SQLITE
import Foundation
import SailAPI

extension LocalCopy {
    /// Once the file is over the ceiling, brings it down to nine tenths of it, in the transaction
    /// that grew it, so the next writes find room: older messages of the least recently opened
    /// threads go first, then whole threads' messages, then a channel's list of threads. Whether
    /// anything went. With nothing left that may go it asks nothing more than the size.
    func enforceCeiling(pinned: Pinned, writer: Writer) throws -> Bool {
        guard try used() > ceiling.bytes else { return false }
        let held = try database.rows(SQL.heldThreads) { Eviction.Held(thread: $0.text(0), openedAt: Date(timeIntervalSince1970: $0.real(1)), count: $0.int(2)) }
        let opened = try database.rows(SQL.openedChannels) { Eviction.Opened(channel: $0.text(0), openedAt: Date(timeIntervalSince1970: $0.real(1))) }
        var carried = false
        for step in Eviction.plan(threads: held, channels: opened, pinned: pinned, keeping: Self.page) {
            try carryOut(step, pinned: pinned)
            carried = true
            if try used() <= ceiling.bytes / 10 * 9 { break }
        }
        if carried { writer.touched(.everything) }
        return carried
    }

    private func used() throws -> Int {
        try database.first(SQL.used) { $0.int(0) } ?? 0
    }

    private func carryOut(_ step: Eviction.Step, pinned: Pinned) throws {
        switch step {
        case let .trim(thread, keeping):
            guard let range = try database.first(SQL.heldRange, [.text(thread)], { HeldState($0).range }) ?? nil else { return }
            let from = max(range.lo, range.hi - keeping + 1)
            try database.run(SQL.trimMessages, [.text(thread), .int(from)])
            try database.run(SQL.setRange, [.text(thread), .int(from), .int(range.hi), .int(try cursor(of: thread))])
        case let .dropMessages(thread):
            try database.run(SQL.clearMessages, [.text(thread)])
            try database.run(SQL.clearRange, [.text(thread)])
        case let .dropThreads(channel):
            let kept = Writer.json(Array(pinned.threads))
            let through = try database.first(SQL.letGoThrough, [.text(channel), kept]) { $0.int(0) } ?? 0
            try database.run(SQL.messagesExcept, [.text(channel), kept])
            try database.run(SQL.dropThreadsExcept, [.text(channel), kept])
            try database.run(SQL.forgetThreadList, [.text(channel), .int(through)])
            try database.run(SQL.forgetWantedIn, [.text(channel), .int(.max)])
            try database.run(SQL.putGone, [.text(Gone.threadsForgotten.rawValue), .text(channel), .text(""), .int(through)])
        }
    }

    private func cursor(of thread: String) throws -> Int {
        try database.first(SQL.heldRange, [.text(thread)]) { $0.int(2) } ?? 0
    }
}
#endif
