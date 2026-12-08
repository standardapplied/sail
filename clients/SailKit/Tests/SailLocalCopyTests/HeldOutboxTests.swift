#if HAS_SQLITE
import Foundation
import SailAPI
@testable import SailLocalCopy
import Testing

@MainActor
@Suite struct HeldOutboxTests {
    private func held() throws -> Disk {
        let disk = Disk()
        try disk.copy.write {
            try $0.put(me(), at: Cursor(1))
            try $0.put(channelPage([thread("t1", last: 3)]), in: "c1", after: nil, at: Cursor(1))
            try $0.put(page(1 ... 3), in: "t1", at: Cursor(1))
        }
        return disk
    }

    @Test func aMessageSentIsHeldAtOnceUnderItsClientIDInTheOrderSent() throws {
        let disk = try held()
        let first = ClientID(rawValue: "m-1"), second = ClientID(rawValue: "m-2")
        let shown = try disk.copy.write { try $0.send("one", in: "t1", clientID: first, delivery: .now, at: at(10)) }
        try disk.copy.write { try $0.send("two", in: "t1", clientID: second, delivery: .afterThisStep, at: at(11)) }
        #expect(shown == PendingMessage(clientID: first, threadID: "t1", text: "one", delivery: .now, at: at(10), notSent: nil))
        #expect(disk.copy.pending(in: "t1").map(\.text) == ["one", "two"])
        #expect(disk.copy.pending(in: "t1").map(\.delivery) == [.now, .afterThisStep])
        #expect(disk.copy.pending(in: "elsewhere").isEmpty)
    }

    @Test func theServersMessageWithTheSameClientIDReplacesItInTheSameWrite() throws {
        let disk = try held()
        let id = ClientID(rawValue: "m-1")
        try disk.copy.write { try $0.send("hello", in: "t1", clientID: id, delivery: .now, at: at(10)) }
        disk.forget()
        try disk.copy.write { try $0.messageAdded(message(4, by: ada, clientID: "m-1", text: "hello"), in: "c1", at: Cursor(2)) }
        #expect(disk.copy.pending(in: "t1").isEmpty)
        #expect(disk.copy.messages(in: "t1").last?.clientID == id)
        #expect(disk.told.contains(.pending(thread: "t1")))
    }

    @Test func aPageThatCarriesTheMessageConfirmsItToo() throws {
        let disk = try held()
        try disk.copy.write { try $0.send("hello", in: "t1", clientID: ClientID(rawValue: "m-1"), delivery: .now, at: at(10)) }
        try disk.copy.write { try $0.put(MessagePage(messages: [message(4, by: ada, clientID: "m-1"), message(3)]), in: "t1", at: Cursor(2)) }
        #expect(disk.copy.pending(in: "t1").isEmpty)
    }

    @Test func anotherAuthorsMessageWithTheSameClientIDConfirmsNothingOfOurs() throws {
        let disk = try held()
        try disk.copy.write { try $0.send("hello", in: "t1", clientID: ClientID(rawValue: "m-1"), delivery: .now, at: at(10)) }
        try disk.copy.write { try $0.messageAdded(message(4, by: bob, clientID: "m-1"), in: "c1", at: Cursor(2)) }
        #expect(disk.copy.pending(in: "t1").map(\.text) == ["hello"])
    }

    @Test func aMessageTheServerRefusedStaysNotSentWithWhyAndARetryKeepsTheSameID() throws {
        let disk = try held()
        let id = ClientID(rawValue: "m-1")
        try disk.copy.write { try $0.send("hello", in: "t1", clientID: id, delivery: .now, at: at(10)) }
        try disk.copy.write { try $0.failed(id, because: "Sail could not reach the control plane.", in: "t1") }
        #expect(disk.copy.pending(in: "t1").first?.notSent == "Sail could not reach the control plane.")
        try disk.copy.write { try $0.retry(id, in: "t1") }
        let retried = try #require(disk.copy.pending(in: "t1").first)
        #expect(retried.clientID == id)
        #expect(retried.notSent == nil)
        #expect(retried.at == at(10))
    }

    @Test func aMessageGivenUpIsGoneAndWhatWasUnsentSurvivesALaunch() throws {
        let disk = try held()
        try disk.copy.write {
            try $0.send("keep", in: "t1", clientID: ClientID(rawValue: "k"), delivery: .now, at: at(10))
            try $0.send("drop", in: "t1", clientID: ClientID(rawValue: "d"), delivery: .now, at: at(11))
            try $0.failed(ClientID(rawValue: "k"), because: "no", in: "t1")
        }
        try disk.copy.write { try $0.discard(ClientID(rawValue: "d"), in: "t1") }
        disk.reopen()
        #expect(disk.copy.pending(in: "t1").map(\.text) == ["keep"])
        #expect(disk.copy.pending(in: "t1").first?.notSent == "no")
    }

    @Test func aThreadGoneLeavesWhatThePersonTypedInIt() throws {
        let disk = try held()
        try disk.copy.write { try $0.send("typed", in: "t1", clientID: ClientID(rawValue: "m-1"), delivery: .now, at: at(10)) }
        try disk.copy.write { try $0.removeThread("t1", at: Cursor(50)) }
        #expect(disk.copy.pending(in: "t1").map(\.text) == ["typed"])
    }
}
#endif
