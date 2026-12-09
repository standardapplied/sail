import SailAPI
@testable import SailLocalCopy
import Testing

@MainActor
@Suite struct StepsLastLineTests {
    private func held() throws -> Disk {
        let disk = Disk()
        try disk.copy.write {
            try $0.put(Me(person: .init(id: ada, name: "Ada"), server: .init(id: "s"), channels: [Channel(id: "c1", name: "c1", agentsPaused: false, unread: false)], inboxOpen: 0), at: Cursor(1))
            try $0.put(channelPage([thread("t1", last: 1, lastAt: 1, read: 1)]), in: "c1", after: nil, at: Cursor(2))
        }
        return disk
    }

    private func steps(_ seq: Int) -> ChannelMessage {
        ChannelMessage(id: "t1.\(seq)", threadID: "t1", seq: seq, author: "codex", at: at(seq), kind: .known(.steps), steps: .init(count: 2, seconds: 3), event: 5)
    }

    @Test func aStepsMessageThatBecomesTheNewestLineMovesItsAuthorAndSeqButKeepsTheTextTheLineHad() throws {
        let disk = try held()
        let before = try #require(disk.copy.thread("t1")?.value.last)
        try disk.copy.write { _ = try $0.messageAdded(steps(2), in: "c1", at: Cursor(5)) }
        let last = try #require(disk.copy.thread("t1")?.value.last)
        #expect(last.seq == 2 && last.author == "codex" && last.text == before.text)
    }

    @Test func aPageThatEndsInAStepsMessageDoesTheSameAndStepsAreHeldWithNoText() throws {
        let disk = try held()
        let text = ChannelMessage(id: "t1.2", threadID: "t1", seq: 2, author: "codex", at: at(2), kind: .known(.text), text: "done", event: 4)
        try disk.copy.write { _ = try $0.messageAdded(text, in: "c1", at: Cursor(4)) }
        try disk.copy.write { _ = try $0.messageAdded(steps(3), in: "c1", at: Cursor(5)) }
        let thread = try #require(disk.copy.thread("t1")?.value)
        #expect(thread.last.seq == 3 && thread.last.text == "done")
    }

    private func heardBeforeHeld(_ steps: ChannelMessage, textFirst: Bool) throws -> ChannelThread {
        let disk = Disk()
        try disk.copy.write { try $0.put(Me(person: .init(id: ada, name: "Ada"), server: .init(id: "s"), channels: [Channel(id: "c1", name: "c1", agentsPaused: false, unread: false)], inboxOpen: 0), at: Cursor(1)) }
        if textFirst {
            let text = ChannelMessage(id: "t9.2", threadID: "t9", seq: 2, author: "codex", at: at(2), kind: .known(.text), text: "done", event: 9)
            try disk.copy.write { _ = try $0.messageAdded(text, in: "c1", at: Cursor(9)) }
        }
        try disk.copy.write { _ = try $0.messageAdded(steps, in: "c1", at: Cursor(10)) }
        try disk.copy.write { try $0.put(channelPage([thread("t9", last: 1, lastAt: 1, read: 1)]), in: "c1", after: nil, at: Cursor(8)) }
        return try #require(disk.copy.thread("t9")?.value)
    }

    @Test func aStepsMessageHeardBeforeItsThreadWasHeldLaysItsLineOnTheRowWithTheTextTheLineHad() throws {
        let line = ChannelMessage(id: "t9.3", threadID: "t9", seq: 3, author: "codex", at: at(3), kind: .known(.steps), steps: .init(count: 1, seconds: 0), event: 10)
        let both = try heardBeforeHeld(line, textFirst: true)
        #expect(both.last.seq == 3 && both.last.author == "codex" && both.last.text == "done")
        let alone = try heardBeforeHeld(line, textFirst: false)
        #expect(alone.last.seq == 3 && alone.last.author == "codex" && alone.last.text == thread("t9", last: 1, lastAt: 1).last.text, "the text the thread had when it came")
    }
}
