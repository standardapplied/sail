import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// The quiet checks a routine folds (WIRE.md section 4zh, O1), as the recorded wire carries them: on a desk thread's routine, those
/// since its newest loud run; on the note of a wake, those between the run before it and the wake; absent where there were none.
@Suite struct QuietBeforeWireTests {
    private func body(_ name: String) throws -> [String: Any] {
        let exchange = try Goldens.object("wire-next/\(name).json")
        return try #require((exchange["response"] as? [String: Any])?["body"] as? [String: Any])
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ object: Any) throws -> Value {
        try SailJSON.decode(type, from: JSONSerialization.data(withJSONObject: object), route: "test")
    }

    /// 2026-11-11T09:01:05.656Z, the earliest of the recorded quiet runs.
    private static let since = Date(timeIntervalSince1970: 1_794_387_665.656)

    @Test func aDeskThreadsRoutineCarriesTheQuietChecksSinceItsLastLoudRun() throws {
        let thread = try decode(ChannelThread.self, try body("routine-desk-thread-quiet-before"))
        let quiet = try #require(thread.routine?.quietBefore)
        #expect(quiet.count == 2)
        #expect(abs(quiet.since.timeIntervalSince(Self.since)) < 0.001)
        #expect(thread.routine?.lastRun?.status == .known(.skippedPrecheck))
    }

    @Test func aWakesNoteCarriesTheQuietChecksBeforeIt() throws {
        let page = try decode(MessagePage.self, try body("thread-messages-routine-woke-quiet-before"))
        let woke = try #require(page.messages.first?.woke)
        #expect(woke.trigger == .known(.schedule) && woke.label == "weekdays 14:00")
        let quiet = try #require(woke.quietBefore)
        #expect(quiet.count == 2)
        #expect(abs(quiet.since.timeIntervalSince(Self.since)) < 0.001)
    }

    @Test func aWakeWithNoQuietChecksBeforeItCarriesNoneAndAFoldSurvivesItsOwnEncoding() throws {
        let page = try decode(MessagePage.self, try body("thread-messages-routine-woke-and-ask"))
        #expect(page.messages.compactMap(\.woke).allSatisfy { $0.quietBefore == nil })
        let note = ChannelMessage(
            id: "t.1", threadID: "t", seq: 1, author: "claude-code", at: Date(timeIntervalSince1970: 0), kind: .known(.note), text: "Woke",
            woke: .init(trigger: .known(.schedule), label: "weekdays 14:00", quietBefore: .init(count: 6, since: Date(timeIntervalSince1970: 3600)))
        )
        let read = try decode(ChannelMessage.self, try JSONSerialization.jsonObject(with: SailJSON.encode(note)))
        #expect(read.woke == note.woke && read.woke?.quietBefore?.count == 6)
    }
}
