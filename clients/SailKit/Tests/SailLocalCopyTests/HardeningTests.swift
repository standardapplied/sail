#if HAS_SQLITE
import Foundation
import SailAPI
@testable import SailLocalCopy
import Testing

private final class Box {
    var statements: Int?
}

@MainActor
@Suite struct HardeningTests {
    private func held(last: Int = 3, busyMilliseconds: Int32 = 3000) throws -> Disk {
        let disk = Disk(busyMilliseconds: busyMilliseconds)
        try disk.copy.write {
            try $0.put(me(), at: Cursor(1))
            try $0.put(channelPage([thread("t1", last: last)]), in: "c1", after: nil, at: Cursor(1))
            try $0.put(page(1 ... last), in: "t1", at: Cursor(1))
        }
        return disk
    }

    @Test func aFileThatIsBusyIsLeftAloneAndTheCopyIsInMemoryWithTheReason() throws {
        let folder = TempFolder()
        let blocker = try Database(path: folder.file.path)
        try blocker.run("CREATE TABLE kept (note TEXT)")
        try blocker.run("INSERT INTO kept VALUES ('mine')")
        try blocker.run("BEGIN EXCLUSIVE")
        let copy = LocalCopy.open(at: folder.file, ceiling: Ceiling(bytes: 10_000_000), person: ada, busyMilliseconds: 10)
        try blocker.run("COMMIT")
        #expect(!copy.isKept)
        #expect(copy.problem != nil)
        let notes = try blocker.rows("SELECT note FROM kept") { $0.text(0) }
        #expect(notes == ["mine"])
        blocker.close()
    }

    @Test func aFileThatCannotBeMadeSaysWhy() throws {
        let folder = TempFolder()
        try Data("a file".utf8).write(to: folder.url.appending(path: "block"))
        let copy = LocalCopy.open(at: folder.url.appending(path: "block").appending(path: "c.sqlite3"), ceiling: Ceiling(bytes: 1_000_000), person: ada)
        #expect(!copy.isKept)
        #expect(copy.problem != nil)
        #expect(FileManager.default.fileExists(atPath: folder.url.appending(path: "block").path))
    }

    @Test func aCopyIsDeletedJournalFirstAndTheDatabaseBeforeTheNoteOfDamage() {
        let names = LocalCopyFile.files(of: URL(filePath: "/x/copy.sqlite3")).map(\.lastPathComponent)
        #expect(names == ["copy.sqlite3-wal", "copy.sqlite3-shm", "copy.sqlite3", "copy.sqlite3.damaged"])
    }

    @Test func aCopyOfAnotherPersonAnswersNothingAtFirstPaint() throws {
        let disk = try held()
        disk.copy.database.close()
        let bobs = LocalCopy.open(at: disk.folder.file, ceiling: disk.ceiling, person: bob)
        #expect(bobs.isKept)
        #expect(bobs.me() == nil)
        #expect(bobs.thread("t1") == nil)
        #expect(bobs.messages(in: "t1").isEmpty)
    }

    @Test func aCopyOfAnotherServerAnswersNothingAtFirstPaintButTheSameServerKeepsIt() throws {
        let disk = try held()
        disk.copy.database.close()
        let other = LocalCopy.open(at: disk.folder.file, ceiling: disk.ceiling, person: ada, server: "server-2")
        #expect(other.thread("t1") == nil)
        let disk2 = try held()
        disk2.copy.database.close()
        let same = LocalCopy.open(at: disk2.folder.file, ceiling: disk2.ceiling, person: ada, server: "server-1")
        #expect(same.thread("t1") != nil)
    }

    @Test func aReadThatMeetsDamageSaysSoAndTheFileIsDeletedAtTheNextOpen() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(), at: Cursor(1)) }
        for number in 0 ..< 30 {
            try disk.copy.write {
                try $0.put(thread("t\(number)", last: 40), at: Cursor(2))
                try $0.put(MessagePage(messages: (1 ... 40).reversed().map { message($0, in: "t\(number)", text: String(repeating: "x", count: 200)) }), in: "t\(number)", at: Cursor(2))
            }
        }
        disk.copy.database.close()
        var bytes = try Data(contentsOf: disk.folder.file)
        let from = bytes.count / 2 / 4096 * 4096
        bytes.replaceSubrange(from ..< bytes.count, with: Data(repeating: 0xFF, count: bytes.count - from))
        try bytes.write(to: disk.folder.file)
        let copy = LocalCopy.open(at: disk.folder.file, ceiling: disk.ceiling, person: ada)
        var told: [LocalCopy.Change] = []
        copy.onChange = { told.append($0) }
        _ = copy.messages(in: "t29")
        #expect(told == [.damaged])
        #expect(LocalCopyFile.isMarked(disk.folder.file))
        copy.database.close()
        let fresh = LocalCopy.open(at: disk.folder.file, ceiling: disk.ceiling, person: ada)
        #expect(fresh.isKept)
        #expect(fresh.thread("t29") == nil)
        #expect(!LocalCopyFile.isMarked(disk.folder.file))
    }

    @Test func aWriterIsDeadOnceItsWriteHasEnded() throws {
        let disk = try held()
        var escaped: Writer?
        try disk.copy.write { escaped = $0 }
        let writer = try #require(escaped)
        #expect(throws: LocalCopyError.closed) { try writer.put(thread("t2"), at: Cursor(5)) }
        #expect(disk.copy.thread("t2") == nil)
    }

    @Test func textWithAnEmbeddedNulIsKeptWhole() throws {
        let disk = try held()
        let odd = "a\u{0}b"
        try disk.copy.write {
            try $0.put(thread("t2", title: odd), at: Cursor(2))
            try $0.send(odd, in: "t2", clientID: ClientID(rawValue: "n"), delivery: .now, at: at(1))
            try $0.put(MessagePage(messages: [message(1, in: "t2", text: odd)]), in: "t2", at: Cursor(2))
        }
        #expect(disk.copy.thread("t2")?.value.title == odd)
        #expect(disk.copy.pending(in: "t2").map(\.text) == [odd])
        #expect(disk.copy.messages(in: "t2").map(\.text) == [odd])
    }

    @Test func aMessageEventOfAThreadWhoseMessagesAreNotHeldMovesItsLineAndHoldsNothing() throws {
        let disk = Disk()
        try disk.copy.write {
            try $0.put(me(), at: Cursor(1))
            try $0.put(channelPage([thread("t1", last: 3)]), in: "c1", after: nil, at: Cursor(1))
            try $0.messageAdded(message(4, by: bob, text: "news"), in: "c1", at: Cursor(5))
        }
        #expect(disk.copy.thread("t1")?.value.last.seq == 4)
        #expect(disk.copy.thread("t1")?.value.last.text == "news")
        #expect(disk.copy.held(in: "t1") == nil)
        #expect(disk.copy.messages(in: "t1").isEmpty)
    }

    @Test func aMessageSentInAThreadNotHeldAnymoreIsStillConfirmed() throws {
        let disk = try held()
        try disk.copy.write { try $0.send("hi", in: "t1", clientID: ClientID(rawValue: "x"), delivery: .now, at: at(1)) }
        try disk.copy.write { try $0.reset(.thread("t1", in: "c1"), at: Cursor(3)) }
        try disk.copy.write { try $0.messageAdded(message(4, by: ada, clientID: "x", text: "hi"), in: "c1", at: Cursor(4)) }
        #expect(disk.copy.pending(in: "t1").isEmpty)
    }

    @Test func aMessageUnsentInAThreadThatIsRemovedIsMarkedNotSentAndTheViewIsToldOfIt() throws {
        let disk = try held()
        try disk.copy.write { try $0.send("hi", in: "t1", clientID: ClientID(rawValue: "x"), delivery: .now, at: at(1)) }
        disk.forget()
        try disk.copy.write { try $0.removeThread("t1", at: Cursor(9)) }
        #expect(disk.copy.pending(in: "t1").first?.notSent == "This thread is gone.")
        #expect(disk.told.contains(.pending(thread: "t1")))
    }

    @Test func aMessageUnsentInAChannelThatIsRemovedIsMarkedNotSent() throws {
        let disk = try held()
        try disk.copy.write { try $0.send("hi", in: "t1", clientID: ClientID(rawValue: "x"), delivery: .now, at: at(1)) }
        try disk.copy.write { try $0.removeChannel("c1", at: Cursor(9)) }
        #expect(disk.copy.pending(in: "t1").first?.notSent == "This thread is gone.")
    }

    @Test func aThreadListTakenAwayByAReadMarksWhatWasUnsentInItsThreads() throws {
        let disk = try held()
        try disk.copy.write { try $0.send("hi", in: "t1", clientID: ClientID(rawValue: "x"), delivery: .now, at: at(1)) }
        try disk.copy.write { try $0.put(channelPage([]), in: "c1", after: nil, at: Cursor(9)) }
        #expect(disk.copy.pending(in: "t1").first?.notSent == "This thread is gone.")
    }

    @Test func evictionNeverTakesAThreadThatHasAnUnsentMessage() throws {
        let disk = try held()
        try disk.copy.write { try $0.send("hi", in: "t1", clientID: ClientID(rawValue: "x"), delivery: .now, at: at(1)) }
        try disk.copy.setCeiling(Ceiling(bytes: 1))
        #expect(disk.copy.thread("t1") != nil)
        try disk.copy.write { try $0.messageAdded(message(4, by: ada, clientID: "x", text: "hi"), in: "c1", at: Cursor(2)) }
        #expect(disk.copy.pending(in: "t1").isEmpty)
    }

    @Test func aThreadOpenedInTheSameWriteThatWroteItKeepsItsOpening() throws {
        let disk = Disk()
        try disk.copy.write { try $0.put(me(), at: Cursor(1)) }
        disk.copy.opened(thread: "t9", at: at(500))
        try disk.copy.write { try $0.put(thread("t9"), at: Cursor(2)) }
        let opened = try disk.copy.database.first("SELECT opened_at FROM threads WHERE id = 't9'") { $0.real(0) }
        #expect(opened == at(500).timeIntervalSince1970)
    }

    @Test func theViewIsToldBeforeTheFileIsReclaimed() throws {
        let disk = try held(last: 40)
        let at = Box()
        disk.copy.onChange = { [unowned disk] _ in at.statements = at.statements ?? disk.copy.database.statements }
        try disk.copy.setCeiling(Ceiling(bytes: 1))
        let told = try #require(at.statements)
        #expect(told < disk.copy.database.statements)
    }

    @Test func aWriteThatEvictsGoesThroughWithItsValueAndTheViewHearsOfIt() throws {
        let disk = try held(last: 40)
        disk.forget()
        let value = try disk.copy.write { writer in
            try writer.send("hi", in: "t1", clientID: ClientID(rawValue: "x"), delivery: .now, at: at(1))
            return 7
        }
        try disk.copy.setCeiling(Ceiling(bytes: 1))
        #expect(value == 7)
        #expect(disk.told.contains(.everything))
    }

    @Test func aCopyInMemoryTriesItsFileAtTheNextWriteAndCarriesWhatWasSentIntoItAndSaysSoMeanwhile() throws {
        let folder = TempFolder()
        let kept = folder.url.appending(path: "plane")
        let first = LocalCopy.open(at: kept.appending(path: "c.sqlite3"), ceiling: Ceiling(bytes: 10_000_000), person: ada)
        try first.write { try $0.send("old", in: "t1", clientID: ClientID(rawValue: "old"), delivery: .now, at: at(1)) }
        first.database.close()
        let aside = folder.url.appending(path: "aside")
        try FileManager.default.moveItem(at: kept, to: aside)
        try Data("a file where the folder goes".utf8).write(to: kept)
        let copy = LocalCopy.open(at: kept.appending(path: "c.sqlite3"), ceiling: Ceiling(bytes: 10_000_000), person: ada)
        var told: [LocalCopy.Change] = []
        copy.onChange = { told.append($0) }
        #expect(!copy.isKept)
        #expect(copy.pending(in: "t1").isEmpty)
        try copy.write { try $0.send("new", in: "t1", clientID: ClientID(rawValue: "new"), delivery: .now, at: at(2)) }
        #expect(told.contains(.notKept))
        #expect(copy.problem != nil)
        try copy.write { try $0.send("again", in: "t1", clientID: ClientID(rawValue: "again"), delivery: .now, at: at(2)) }
        #expect(told.filter { $0 == .notKept }.count == 1)
        try FileManager.default.removeItem(at: kept)
        try FileManager.default.moveItem(at: aside, to: kept)
        told = []
        try copy.write { try $0.send("newer", in: "t1", clientID: ClientID(rawValue: "newer"), delivery: .now, at: at(3)) }
        #expect(copy.isKept)
        #expect(copy.problem == nil)
        #expect(told.filter { $0 == .reopened }.count == 1)
        #expect(!told.contains(.notKept))
        #expect(Set(copy.pending(in: "t1").map(\.text)) == ["old", "new", "again", "newer"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aWriteFindingTheFileBusyFailsAtOnceSaysSoAndTheNextWriteThatGoesThroughSaysItIsKeptAgain() throws {
        let disk = try held(busyMilliseconds: 100_000)
        let blocker = try Database(path: disk.folder.file.path)
        try blocker.run("BEGIN IMMEDIATE")
        var told: [LocalCopy.Change] = []
        disk.copy.onChange = { told.append($0) }
        #expect(throws: LocalCopyError.self) { try disk.copy.write { try $0.put(thread("t2"), at: Cursor(5)) } }
        #expect(disk.copy.problem != nil)
        #expect(told == [.notKept])
        try blocker.run("ROLLBACK")
        blocker.close()
        try disk.copy.write { try $0.put(thread("t2"), at: Cursor(6)) }
        #expect(disk.copy.problem == nil)
        #expect(told.contains(.keeping))
    }

    /// A copy in memory because its folder is a file; `release` puts the folder back, `file` is where the copy lives.
    private func inMemoryBecauseTheFolderIsAFile(_ folder: TempFolder, keeping first: (LocalCopy) throws -> Void = { _ in }) throws -> (copy: LocalCopy, release: () throws -> Void, file: URL) {
        let kept = folder.url.appending(path: "plane")
        let file = kept.appending(path: "c.sqlite3")
        let before = LocalCopy.open(at: file, ceiling: Ceiling(bytes: 10_000_000), person: ada)
        try first(before)
        before.database.close()
        let aside = folder.url.appending(path: "aside")
        try FileManager.default.moveItem(at: kept, to: aside)
        try Data("a file where the folder goes".utf8).write(to: kept)
        let copy = LocalCopy.open(at: file, ceiling: Ceiling(bytes: 10_000_000), person: ada)
        return (copy, { try FileManager.default.removeItem(at: kept); try FileManager.default.moveItem(at: aside, to: kept) }, file)
    }

    @Test func theCursorACopyReopenedAfterAMemorySessionReportsIsTheFilesAndNotTheSessions() throws {
        let folder = TempFolder()
        let (copy, release, _) = try inMemoryBecauseTheFolderIsAFile(folder) { file in
            try file.write { try $0.put(me(), at: Cursor(3)) }
        }
        var told: [LocalCopy.Change] = []
        copy.onChange = { told.append($0) }
        try copy.write {
            try $0.put(me(), at: Cursor(7))
            try $0.put(channelPage([thread("t1", last: 3)]), in: "c1", after: nil, at: Cursor(7))
            try $0.messageAdded(message(4, in: "t1", by: bob), in: "c1", at: Cursor(8))
        }
        #expect(copy.earliestCursor() == Cursor(7))
        try release()
        try copy.write { try $0.put(thread("t2"), at: Cursor(20)) }
        #expect(told.contains(.reopened))
        #expect(copy.earliestCursor() == Cursor(3))
        #expect(copy.thread("t1") == nil)
    }

    @Test func aFileFoundDamagedWhenTheCopyTriesItAgainIsMadeAgainAndTheSessionsUnsentMessagesGoIn() throws {
        let folder = TempFolder()
        let (copy, release, file) = try inMemoryBecauseTheFolderIsAFile(folder)
        try copy.write { try $0.send("typed", in: "t1", clientID: ClientID(rawValue: "x"), delivery: .now, at: at(1)) }
        try FileManager.default.removeItem(at: file.deletingLastPathComponent())
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 5000).write(to: file)
        try? release()
        try copy.write { try $0.put(me(), at: Cursor(2)) }
        #expect(copy.isKept)
        #expect(copy.pending(in: "t1").map(\.text) == ["typed"])
    }

    @Test func anUnsentMessageCarriedIntoTheFileKeepsItsTimeExactly() throws {
        let folder = TempFolder()
        let (copy, release, _) = try inMemoryBecauseTheFolderIsAFile(folder)
        let sent = at(1).addingTimeInterval(0.123456789)
        try copy.write { try $0.send("typed", in: "t1", clientID: ClientID(rawValue: "x"), delivery: .afterThisStep, at: sent) }
        try release()
        try copy.write { try $0.put(me(), at: Cursor(2)) }
        let stored = try copy.database.first("SELECT at FROM outbox") { $0.real(0) }
        #expect(stored == sent.timeIntervalSince1970)
        #expect(copy.pending(in: "t1").first?.delivery == .afterThisStep)
    }
}
#endif
