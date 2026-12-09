#if HAS_SQLITE
import Foundation
import SailAPI
@testable import SailLocalCopy
import Testing

@MainActor
@Suite struct CeilingLoadTests {
    private let chatter = String(repeating: "words of a long conversation ", count: 8)

    private func bulky(_ seqs: ClosedRange<Int>, in thread: String) -> MessagePage {
        MessagePage(messages: seqs.reversed().map { message($0, in: thread, text: "\($0) \(chatter)") })
    }

    private func fileBytes(_ disk: Disk) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: disk.folder.file.path)
        return (attributes?[.size] as? Int) ?? 0
    }

    private func fill(_ disk: Disk, channels: Int, threads: Int, messages: Int, openedAt open: (Int, Int) -> Date? = { _, _ in nil }) throws {
        let ids = (0 ..< channels).map { "c\($0)" }
        try disk.copy.write { try $0.put(me(channels: ids), at: Cursor(1)) }
        for (number, channel) in ids.enumerated() {
            let rows = (0 ..< threads).map { thread("\(channel)-t\($0)", in: channel, last: messages, lastAt: $0) }
            try disk.copy.write { try $0.put(channelPage(rows), in: channel, after: nil, at: Cursor(2)) }
            for (index, row) in rows.enumerated() {
                try disk.copy.write { try $0.put(bulky(1 ... messages, in: row.id), in: row.id, at: Cursor(3)) }
                if let when = open(number, index) { disk.copy.opened(thread: row.id, at: when) }
            }
        }
    }

    @Test func theFileStaysUnderTheCeilingAfterEveryWriteWhateverIsPouredIn() throws {
        let ceiling = 1_500_000
        let disk = Disk(ceiling: Ceiling(bytes: ceiling))
        let ids = (0 ..< 8).map { "c\($0)" }
        try disk.copy.write { try $0.put(me(channels: ids), at: Cursor(1)) }
        var worst = 0
        for channel in ids {
            let rows = (0 ..< 25).map { thread("\(channel)-t\($0)", in: channel, last: 60, lastAt: $0) }
            for row in rows {
                try disk.copy.write {
                    try $0.put(row, at: Cursor(2))
                    try $0.put(bulky(1 ... 60, in: row.id), in: row.id, at: Cursor(3))
                }
                disk.copy.opened(thread: row.id, at: at(Int(row.last.at.timeIntervalSince(epoch))))
                worst = max(worst, disk.copy.usedBytes())
            }
        }
        #expect(worst <= ceiling)
        #expect(fileBytes(disk) <= ceiling + 100_000)
        #expect(disk.copy.me()?.value.channels.map(\.id) == ids)
    }

    @Test func theLeastRecentlyOpenedThreadLosesItsOlderMessagesFirstAndKeepsTheNewestPage() throws {
        let disk = Disk()
        try fill(disk, channels: 1, threads: 6, messages: 200) { _, index in at(100 - index * 10) }
        try disk.copy.write { _ in }
        let before = disk.copy.usedBytes()
        try disk.copy.setCeiling(Ceiling(bytes: before * 9 / 10))
        #expect(disk.copy.messages(in: "c0-t5", limit: 1000).map(\.seq) == Array(151 ... 200))
        #expect(disk.copy.held(in: "c0-t5")?.value == HeldRange(lo: 151, hi: 200))
        #expect(disk.copy.messages(in: "c0-t0", limit: 1000).map(\.seq) == Array(1 ... 200))
        #expect(disk.copy.usedBytes() <= before * 9 / 10 / 10 * 9)
    }

    @Test func openingAThreadCostsNoWriteUntilTheNextWriteCarriesItToTheDisk() throws {
        let disk = Disk()
        try fill(disk, channels: 1, threads: 3, messages: 120) { _, index in at(index) }
        let statements = disk.copy.database.statements
        disk.copy.opened(thread: "c0-t0", at: at(500))
        _ = disk.copy.messages(in: "c0-t0")
        #expect(disk.copy.database.statements == statements + 1)
        let before = disk.copy.usedBytes()
        try disk.copy.setCeiling(Ceiling(bytes: before * 85 / 100))
        #expect(disk.copy.held(in: "c0-t0")?.value == HeldRange(lo: 1, hi: 120))
        #expect(disk.copy.held(in: "c0-t1")?.value == HeldRange(lo: 71, hi: 120))
    }

    @Test func whatIsPinnedIsNeverEvictedAndNeitherAreUnsentMessagesChannelsOrMembers() throws {
        let disk = Disk()
        try fill(disk, channels: 2, threads: 4, messages: 120)
        try disk.copy.write {
            try $0.put(MemberList(members: [Member(channelID: "c0", kind: .known(.person), id: ada, name: "Ada", left: false)]), in: "c0", at: Cursor(4))
            try $0.send("unsent", in: "c1-t0", clientID: ClientID(rawValue: "u"), delivery: .now, at: at(1))
        }
        disk.copy.pinned = Pinned(threads: ["c1-t3"], channels: ["c0"])
        try disk.copy.setCeiling(Ceiling(bytes: 60_000))
        #expect(disk.copy.messages(in: "c1-t3", limit: 1000).map(\.seq) == Array(1 ... 120))
        #expect(disk.copy.thread("c1-t3") != nil)
        #expect(disk.copy.threads(in: "c0")?.threads.count == 4)
        #expect(disk.copy.messages(in: "c0-t0", limit: 1000).isEmpty)
        #expect(disk.copy.threads(in: "c1") == nil)
        #expect(disk.copy.pending(in: "c1-t0").map(\.text) == ["unsent"])
        #expect(disk.copy.members(of: "c0")?.value.map(\.id) == [ada])
        #expect(disk.copy.me()?.value.channels.count == 2)
    }

    @Test func raisingTheCeilingKeepsWhatIsHeldAndLoweringItAgainBringsTheFileDown() throws {
        let disk = Disk(ceiling: Ceiling(bytes: 400_000))
        try fill(disk, channels: 1, threads: 10, messages: 100)
        let small = disk.copy.usedBytes()
        try disk.copy.setCeiling(Ceiling(bytes: 5_000_000))
        try fill(disk, channels: 1, threads: 10, messages: 100)
        let large = disk.copy.usedBytes()
        #expect(large > small)
        try disk.copy.setCeiling(Ceiling(bytes: 300_000))
        #expect(disk.copy.usedBytes() <= 300_000)
        #expect(fileBytes(disk) <= 300_000 + 100_000)
    }

    private func statementsOfAMessage(_ disk: Disk, _ seq: Int) throws -> Int {
        let before = disk.copy.database.statements
        try disk.copy.write { try $0.messageAdded(message(seq, in: "c0-t0", by: bob), in: "c1", at: Cursor(10 + seq)) }
        return disk.copy.database.statements - before
    }

    @Test func aFileBroughtOverItsCeilingIsEvictedToNineTenthsSoTheNextWritesEvictNothing() throws {
        let ceiling = 600_000
        let disk = Disk(ceiling: Ceiling(bytes: ceiling))
        try fill(disk, channels: 1, threads: 40, messages: 100)
        disk.copy.pinned = Pinned(threads: ["c0-t0"])
        #expect(disk.copy.usedBytes() <= ceiling)
        try disk.copy.write { try $0.put(bulky(1 ... 100, in: "c0-t0"), in: "c0-t0", at: Cursor(5)) }
        try disk.copy.setCeiling(Ceiling(bytes: disk.copy.usedBytes() * 98 / 100))
        #expect(disk.copy.usedBytes() <= ceiling * 9 / 10)
        let costs = try (101 ... 105).map { try statementsOfAMessage(disk, $0) }
        #expect(costs == [9, 9, 9, 9, 9])
    }

    @Test func whenNothingMayGoAWriteAsksOnlyWhatIsHeldAndNeverReclaims() throws {
        let disk = Disk()
        try fill(disk, channels: 1, threads: 3, messages: 100)
        disk.copy.pinned = Pinned(threads: ["c0-t0", "c0-t1", "c0-t2"], channels: ["c0"])
        try disk.copy.setCeiling(Ceiling(bytes: 1))
        disk.forget()
        let costs = try (101 ... 105).map { try statementsOfAMessage(disk, $0) }
        #expect(costs == [11, 11, 11, 11, 11])
        #expect(!disk.told.contains(.everything))
    }
}
#endif
