#if HAS_SQLITE
import Foundation
import SailAPI
@testable import SailLocalCopy
import Testing

/// What opening a thread seen before costs, on a copy of 200 channels of 100 threads each holding
/// their newest 50 messages: counted in statements and read from the query plans, as WIRE.md
/// section 5 counts the server's. Times are not read here: they are for a person to measure.
@MainActor
@Suite struct OpeningASeenThreadTests {
    static let channels = 200
    static let threads = 100
    static let messages = 50

    private func filled() throws -> Disk {
        let disk = Disk(ceiling: Ceiling(bytes: 4_000_000_000))
        let ids = (0 ..< Self.channels).map { "c\($0)" }
        try disk.copy.write { try $0.put(me(channels: ids), at: Cursor(1)) }
        for channel in ids {
            let rows = (0 ..< Self.threads).map { thread("\(channel)-t\($0)", in: channel, last: Self.messages, lastAt: Self.messages) }
            try disk.copy.write { writer in
                try writer.put(channelPage(rows), in: channel, after: nil, at: Cursor(2))
                for row in rows { try writer.put(page(1 ... Self.messages, in: row.id), in: row.id, at: Cursor(3)) }
            }
        }
        print("OpeningASeenThreadTests filled \(Self.channels * Self.threads * Self.messages) messages")
        return disk
    }

    private func counted<Value>(_ disk: Disk, _ body: () -> Value) -> (Value, Int) {
        let before = disk.copy.database.statements
        let value = body()
        return (value, disk.copy.database.statements - before)
    }

    @Test func openingWhatWasSeenBeforeNeedsNoRequestAndOneIndexedReadEach() throws {
        let disk = try filled()
        try aThreadOpensWithOneIndexedRangeRead(disk)
        try aChannelListsItsNewestThreadsWithTwoReadsAndNoSort(disk)
        try theChannelsComeWithAFixedNumberOfReads(disk)
        try aMessageIsKeptWithAFixedNumberOfStatements(disk)
    }

    private func aThreadOpensWithOneIndexedRangeRead(_ disk: Disk) throws {
        let opened = "c137-t42"
        let (messages, statements) = counted(disk) { disk.copy.messages(in: opened) }
        #expect(messages.map(\.seq) == Array(1 ... Self.messages))
        #expect(statements == 1)
        let plan = try disk.copy.database.plan(of: SQL.newestMessages, [.text(opened), .int(.max), .int(LocalCopy.page)])
        #expect(plan == ["SEARCH messages USING PRIMARY KEY (thread_id=? AND seq<?)"])
        let (row, rowStatements) = counted(disk) { disk.copy.thread(opened) }
        #expect(row?.value.id == opened)
        #expect(rowStatements == 1)
        let (waiting, pendingStatements) = counted(disk) { disk.copy.pending(in: opened) }
        #expect(waiting.isEmpty)
        #expect(pendingStatements == 1)
    }

    private func aChannelListsItsNewestThreadsWithTwoReadsAndNoSort(_ disk: Disk) throws {
        let (list, statements) = counted(disk) { disk.copy.threads(in: "c9", limit: 50) }
        #expect(list?.threads.map(\.id) == (0 ..< Self.threads).map { "c9-t\($0)" }.sorted(by: >).prefix(50).map { $0 })
        #expect(statements == 2)
        let plan = try disk.copy.database.plan(of: SQL.threadsOfChannel, [.text("c9"), .real(-1e300), .text(""), .int(50)])
        #expect(plan.first?.hasPrefix("SEARCH threads USING INDEX threads_by_activity (channel_id=?") == true)
        #expect(plan.filter { $0.contains("TEMP B-TREE") || $0.hasPrefix("SCAN") }.isEmpty)
    }

    private func theChannelsComeWithAFixedNumberOfReads(_ disk: Disk) throws {
        let (me, statements) = counted(disk) { disk.copy.me() }
        #expect(me?.value.channels.map(\.id) == (0 ..< Self.channels).map { "c\($0)" })
        #expect(statements == 2)
    }

    private func aMessageIsKeptWithAFixedNumberOfStatements(_ disk: Disk) throws {
        let (_, statements) = counted(disk) { try? disk.copy.write { try $0.messageAdded(message(51, in: "c3-t3", by: bob), in: "c1", at: Cursor(4)) } }
        let (_, again) = counted(disk) { try? disk.copy.write { try $0.messageAdded(message(51, in: "c150-t90", by: bob), in: "c1", at: Cursor(5)) } }
        #expect(statements == again)
        #expect(statements == 8)
    }
}
#endif
