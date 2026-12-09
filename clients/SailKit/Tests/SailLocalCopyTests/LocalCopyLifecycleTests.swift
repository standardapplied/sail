#if HAS_SQLITE
import Foundation
import SailAPI
@testable import SailLocalCopy
import Testing

private struct Boom: Error {}

@MainActor
@Suite struct LocalCopyLifecycleTests {
    private func fill(_ copy: LocalCopy) throws {
        try copy.write {
            try $0.put(me(), at: Cursor(3))
            try $0.put(channelPage([thread("t1", last: 3)]), in: "c1", after: nil, at: Cursor(4))
            try $0.put(page(1 ... 3), in: "t1", at: Cursor(5))
            try $0.send("unsent", in: "t1", clientID: ClientID(rawValue: "u"), delivery: .now, at: at(9))
        }
    }

    @Test func aCopyReopenedFromTheDiskReadsBackWhatWasWritten() throws {
        let disk = Disk()
        try fill(disk.copy)
        let (before, thread, messages, pending) = (disk.copy.me(), disk.copy.thread("t1"), disk.copy.messages(in: "t1"), disk.copy.pending(in: "t1"))
        disk.reopen()
        #expect(disk.copy.isKept)
        #expect(disk.copy.me() == before)
        #expect(disk.copy.thread("t1") == thread)
        #expect(disk.copy.messages(in: "t1") == messages)
        #expect(disk.copy.pending(in: "t1") == pending)
        #expect(disk.copy.held(in: "t1") == Held(HeldRange(lo: 1, hi: 3), at: Cursor(5)))
    }

    @Test func aFileThatIsNotADatabaseIsDroppedAndMadeAgain() throws {
        let folder = TempFolder()
        try Data(repeating: 0x41, count: 5000).write(to: folder.file)
        let copy = LocalCopy.open(at: folder.file, ceiling: Ceiling(bytes: 10_000_000), person: ada)
        #expect(copy.isKept)
        #expect(copy.me() == nil)
        try fill(copy)
        #expect(copy.messages(in: "t1").map(\.seq) == [1, 2, 3])
    }

    @Test func aTruncatedFileIsDroppedAndMadeAgain() throws {
        let disk = Disk()
        try fill(disk.copy)
        disk.copy.database.close()
        let data = try Data(contentsOf: disk.folder.file)
        try data.prefix(1500).write(to: disk.folder.file)
        try? FileManager.default.removeItem(at: URL(filePath: disk.folder.file.path + "-wal"))
        disk.reopen()
        #expect(disk.copy.isKept)
        #expect(disk.copy.me() == nil)
        try fill(disk.copy)
        #expect(disk.copy.messages(in: "t1").map(\.seq) == [1, 2, 3])
    }

    @Test(arguments: [LocalCopy.format - 1, LocalCopy.format + 38])
    func aFileOfAnotherFormatIsDroppedNotReadAndNotMigrated(format: Int) throws {
        let disk = Disk()
        try fill(disk.copy)
        try disk.copy.database.run(SQL.stamp(format))
        disk.reopen()
        #expect(disk.copy.isKept)
        #expect(disk.copy.me() == nil)
        #expect(disk.copy.messages(in: "t1").isEmpty)
        #expect(disk.copy.pending(in: "t1").isEmpty)
        try fill(disk.copy)
        disk.reopen()
        #expect(disk.copy.me() != nil)
    }

    @Test func aFileThatCannotBeMadeLeavesACopyInMemoryThatWorks() throws {
        let folder = TempFolder()
        try Data("a file, where a folder is wanted".utf8).write(to: folder.url.appending(path: "block"))
        let copy = LocalCopy.open(at: folder.url.appending(path: "block").appending(path: "copy.sqlite3"), ceiling: Ceiling(bytes: 10_000_000), person: ada)
        #expect(!copy.isKept)
        try fill(copy)
        #expect(copy.messages(in: "t1").map(\.seq) == [1, 2, 3])
    }

    @Test func signOutTakesTheFileAndItsJournalOffTheDiskAndTheCopyAnswersNothingAfter() throws {
        let disk = Disk()
        try fill(disk.copy)
        #expect(FileManager.default.fileExists(atPath: disk.folder.file.path))
        try disk.copy.deleteFromDisk()
        let left = try FileManager.default.contentsOfDirectory(atPath: disk.folder.url.path)
        #expect(left.isEmpty)
        #expect(disk.copy.me() == nil)
        #expect(throws: LocalCopyError.closed) { try disk.copy.write { try $0.put(me(), at: Cursor(1)) } }
    }

    @Test func twoWritesInOneTransactionAreAllOrNothing() throws {
        let disk = Disk()
        try fill(disk.copy)
        disk.forget()
        #expect(throws: Boom.self) {
            try disk.copy.write {
                try $0.put(thread("t1", last: 3, title: "Renamed"), at: Cursor(8))
                try $0.messageAdded(message(4), in: "c1", at: Cursor(8))
                try $0.send("second", in: "t1", clientID: ClientID(rawValue: "s"), delivery: .now, at: at(12))
                throw Boom()
            }
        }
        #expect(disk.copy.thread("t1")?.value.title == "Thread t1")
        #expect(disk.copy.messages(in: "t1").map(\.seq) == [1, 2, 3])
        #expect(disk.copy.pending(in: "t1").map(\.text) == ["unsent"])
        #expect(disk.told.isEmpty)
    }

    @Test func aWriteThatFailsInsideSQLiteKeepsNoneOfItsRows() throws {
        let disk = Disk()
        try fill(disk.copy)
        #expect(throws: LocalCopyError.self) {
            try disk.copy.write {
                try $0.put(thread("t1", last: 3, title: "Renamed"), at: Cursor(8))
                try $0.send("again", in: "t1", clientID: ClientID(rawValue: "u"), delivery: .now, at: at(12))
            }
        }
        #expect(disk.copy.thread("t1")?.value.title == "Thread t1")
    }

    @Test func eachThingAWriteTouchedIsToldOnceAfterItIsKept() throws {
        let disk = Disk()
        disk.forget()
        try disk.copy.write {
            try $0.put(me(), at: Cursor(1))
            try $0.put(channelPage([thread("t1")]), in: "c1", after: nil, at: Cursor(1))
            try $0.put(page(1 ... 2), in: "t1", at: Cursor(1))
            try $0.messageAdded(message(3), in: "c1", at: Cursor(2))
        }
        let told = disk.told
        let (heard, distinct) = (told.count, Set(told).count)
        #expect(heard == distinct)
        #expect(Set(told) == [.channels, .threads(channel: "c1"), .thread("t1"), .messages(thread: "t1")])
    }

    @Test func aThreadHeldAtAnOldCursorHoldsTheEarliestCursorBack() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(), at: Cursor(10)) }
        try disk.copy.write { try $0.put(thread("old"), at: Cursor(4)) }
        #expect(disk.copy.earliestCursor() == Cursor(4))
    }

    @Test func theEarliestCursorIsTheOldestOneAnythingHeldIsTrueAt() throws {
        let disk = Disk()
        try fill(disk.copy)
        #expect(disk.copy.earliestCursor() == Cursor(3))
        try disk.copy.write { try $0.put(me(), at: Cursor(10)) }
        #expect(disk.copy.earliestCursor() == Cursor(4))
        try disk.copy.write { try $0.put(thread("t1", last: 3), at: Cursor(11)) }
        try disk.copy.write { try $0.put(channelPage([thread("t1", last: 3)]), in: "c1", after: nil, at: Cursor(12)) }
        #expect(disk.copy.earliestCursor() == Cursor(5))
        try disk.copy.write { try $0.put(page(1 ... 3), in: "t1", at: Cursor(13)) }
        #expect(disk.copy.earliestCursor() == Cursor(10))
    }
}
#endif
