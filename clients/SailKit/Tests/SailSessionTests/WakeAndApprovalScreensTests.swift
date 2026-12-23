import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailSession
import Testing

/// What a thread's screen says of a routine's wake and of a company agent's ask for leave (`wire-next/thread-messages-routine-woke-and-ask`,
/// WIRE.md section 4v): the wake's note is still its quiet line, with the divider it may be drawn as; the ask's card carries what the
/// approval says, its buttons the ask's own.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct WakeAndApprovalScreensTests {
    /// The recorded wake and ask, as messages `seq` and `seq + 1` of the recorded thread, the ask put to `to`.
    private static func recorded(from seq: Int, to: String) throws -> [[String: Any]] {
        let answer = try #require(try Goldens.object("wire-next/thread-messages-routine-woke-and-ask.json")["response"] as? [String: Any])
        let messages = try #require((answer["body"] as? [String: Any])?["messages"] as? [[String: Any]])
        return messages.reversed().enumerated().map { index, recorded in
            var message = recorded
            message["thread_id"] = threadID
            message["id"] = "\(threadID).\(seq + index)"
            message["seq"] = seq + index
            if var ask = message["ask"] as? [String: Any] {
                ask["to"] = to
                message["ask"] = ask
            }
            return message
        }
    }

    @Test func aWakesNoteIsItsQuietLineWithTheDividerItMayBeDrawnAs() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(notes: try Self.recorded(from: 3, to: recordedBob), at: 3)
        let lines = try #require(bench.store.threadScreen(now: Date())?.lines)
        let woke = try #require(lines.first { $0.key == .message("\(threadID).3") })
        #expect(woke.facts == .message(.line("Woke on schedule, weekdays 08:30")), "the Mac draws its text as before")
        #expect(woke.divider?.words == "Woke on schedule · weekdays 08:30")
        #expect(lines.filter { $0.divider != nil }.count == 1, "no other line is a divider")
    }

    @Test func anApprovalsCardSaysWhereItWouldPostAndOffersTheAsksOwnButtonsToWhomItAsks() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(notes: try Self.recorded(from: 3, to: recordedBob), at: 3)
        let line = try #require(bench.store.threadScreen(now: Date())?.lines.first { $0.key == .message("\(threadID).4") })
        guard case let .ask(card) = line.facts else {
            Issue.record("the ask is no card")
            return
        }
        #expect(card.approval == ApprovalFacts(
            asks: .post(text: "Heads up: Northwind legal redlines are ready for sign-off before Friday."), question: "Reply in Northwind renewal?",
            allow: "Approve and send", deny: "Deny", alwaysAllow: "Always allow in # sales"
        ))
        #expect(card.buttons.map(\.decision) == [.allow, .allowAlways, .deny], "the Mac's card is the ask's as before")
        #expect(card.state == .open)
    }

    @Test func anApprovalPutToSomeoneElseOffersNoButtons() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(notes: try Self.recorded(from: 3, to: recordedAda), at: 3)
        let line = try #require(bench.store.threadScreen(now: Date())?.lines.first { $0.key == .message("\(threadID).4") })
        guard case let .ask(card) = line.facts else {
            Issue.record("the ask is no card")
            return
        }
        #expect(card.buttons.isEmpty && card.approval?.question == "Reply in Northwind renewal?")
    }

    @Test func aScreensTimesAreSaidAsItsCallerAsks() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(notes: [], at: 3)
        let said = { (screen: ThreadScreen?) in
            screen?.lines.compactMap { line -> String? in
                switch line.facts {
                case let .message(.said(_, at, _, _)), let .message(.mine(_, at, _, _, _)): at
                default: nil
                }
            } ?? []
        }
        let now = Date()
        let long = said(bench.store.threadScreen(now: now)), short = said(bench.store.threadScreen(now: now, ago: Ago.short))
        #expect(!long.isEmpty && long.count == short.count)
        #expect(long.allSatisfy { $0.hasSuffix(" ago") } && short.allSatisfy { !$0.hasSuffix(" ago") })
    }
}
