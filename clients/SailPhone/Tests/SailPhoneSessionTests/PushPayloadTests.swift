import Foundation
import SailAPI
import SailKitTestSupport
import SailPhoneShell
import Testing
@testable import SailPhoneSession

/// What the server's pushes carry, read from its recorded payloads (`wire-next/push-payload-*.json`), and where each takes the person.
struct PushPayloadTests {
    private static let thread = "00000000-0000-7000-8000-000000000101", inbox = "00000000-0000-7000-8000-000000000100"

    @Test(arguments: PushGoldens.names)
    func everyRecordedPushIsRead(name: String) throws {
        let payload = try PushGoldens.decoded(name)
        #expect(payload.threadID == Self.thread)
        if name != "terminal-attention" { #expect(payload.inboxID == Self.inbox) }
    }

    @Test func anApprovalNamesItsAskItsDecisionsAndItsCategory() throws {
        let payload = try PushGoldens.decoded("approval")
        #expect(payload.kind == .approval && payload.message == "\(Self.thread).2" && payload.options == ["allow", "allow_always", "deny"])
        #expect(payload.category == "SAIL_APPROVAL" && payload.badge == 2 && payload.channelID == "00000000-0000-7000-8000-000000000102")
    }

    @Test func aSilentWithdrawalNamesWhatItTakesBackAndTheCountAfterIt() throws {
        let payload = try PushGoldens.decoded("withdraw")
        #expect(payload.kind == .withdraw && payload.collapseID == "inbox:\(Self.inbox)" && payload.badge == 1 && payload.category == nil)
    }

    /// An ask whose choices are the agent's own words (`Staging`, `Production`) names no category: it is a plain alert, which opens its thread.
    @Test func anAskWithFreeChoicesIsAPlainAlertThatOpensItsThread() throws {
        let payload = try PushGoldens.decoded("ask-custom-choices")
        #expect(payload.kind == .approval && payload.options == ["Staging", "Production"] && payload.category == nil && payload.badge == 2)
        #expect(payload.destination == .thread(Self.thread) && payload.message == "\(Self.thread).8")
        #expect(PushCategory.answer(action: "allow", for: payload) == nil && PushCategory.answer(action: "Staging", for: payload) == nil)
    }

    @Test func aTerminalNamesItsSession() throws {
        let payload = try PushGoldens.decoded("terminal-attention")
        #expect(payload.kind == .terminalAttention && payload.sessionID == "app-claude" && payload.inboxID == nil)
    }

    @Test func everyKindTheServerNamesIsOneThisAppKnows() throws {
        let kinds = try PushGoldens.names.map { try PushGoldens.decoded($0).kind }
        #expect(kinds == [.approval, .approval, .ask, .mention, .waits, .agentPaused, .terminalAttention, .withdraw])
    }

    @Test func aKindALaterServerAddsIsKeptAndRoutedByItsIds() throws {
        var payload = try PushGoldens.payload("mention")
        var sail = try #require(payload["sail"] as? [String: Any])
        sail["kind"] = "reminder"
        payload["sail"] = sail
        let read = try #require(PushPayload(userInfo: payload))
        #expect(read.kind == .other("reminder") && read.destination == .thread(Self.thread))
    }

    @Test func aNotificationThatIsNotSails() {
        #expect(PushPayload(userInfo: ["aps": ["alert": "Hello"]]) == nil)
        #expect(PushPayload(userInfo: [:]) == nil)
        #expect(PushPayload(userInfo: ["sail": ["thread_id": "t"]]) == nil)
    }

    // MARK: Where a tap lands

    @Test(arguments: ["approval", "ask-choices", "ask", "mention", "waits", "agent-paused"])
    func aTapOnAnAlertOfAThreadOpensTheThread(name: String) throws {
        #expect(try PushGoldens.decoded(name).destination == .thread(Self.thread))
    }

    @Test func aTapOnATerminalOpensTheTerminal() throws {
        #expect(try PushGoldens.decoded("terminal-attention").destination == .terminal("\(Self.thread)/app-claude"))
    }

    @Test func aTapOnAnythingWithNoThreadOpensTheInbox() {
        #expect(PushPayload(kind: .waits).destination == .inbox)
        #expect(PushPayload(kind: .terminalAttention, threadID: nil, sessionID: "s").destination == .inbox)
        #expect(PushPayload(kind: .terminalAttention, threadID: "t", sessionID: nil).destination == .thread("t"))
    }

    // MARK: The buttons

    /// The category the server names and the buttons the system takes at launch are the same words: its two categories are the only
    /// ones it names, and each push's `options` are exactly its category's buttons.
    @Test(arguments: PushGoldens.names)
    func theCategoryOfEveryRecordedPushOffersExactlyItsOptions(name: String) throws {
        let payload = try PushGoldens.decoded(name)
        guard let category = payload.category else {
            #expect(payload.options.isEmpty, "\(name) offers choices with no category")
            return
        }
        let held = try #require(PushCategory.all.first { $0.id == category })
        #expect(held.actions.map(\.id) == payload.options)
        #expect(category == (payload.options.contains("allow_always") ? PushCategory.approval.id : PushCategory.choices.id))
    }

    @Test func eachButtonAnswersWithItsDecision() throws {
        let approval = try PushGoldens.decoded("approval")
        #expect(PushCategory.answer(action: "allow", for: approval) == .allow)
        #expect(PushCategory.answer(action: "allow_always", for: approval) == .allowAlways)
        #expect(PushCategory.answer(action: "deny", for: approval) == .deny(nil))
    }

    @Test func aButtonTheAskDoesNotOfferAnswersNothing() throws {
        let choices = try PushGoldens.decoded("ask-choices")
        #expect(PushCategory.answer(action: "allow_always", for: choices) == nil)
        #expect(PushCategory.answer(action: "answer", for: PushPayload(kind: .ask, options: ["answer"])) == nil)
        #expect(PushCategory.answer(action: "allow", for: try PushGoldens.decoded("ask")) == nil)
        #expect(PushCategory.answer(action: "nonsense", for: try PushGoldens.decoded("approval")) == nil)
    }

    @Test func everyAnswerNeedsTheDeviceUnlockedSoNoneIsTriedWithTheVaultLocked() {
        let actions = PushCategory.all.flatMap(\.actions)
        #expect(actions.allSatisfy { $0.needsUnlock })
    }

    // MARK: What the server takes back

    @Test func aWithdrawalTakesTheAlertUnderItsCollapseId() throws {
        let withdraw = try PushGoldens.decoded("withdraw")
        let delivered = [try PushGoldens.notice("approval"), try PushGoldens.notice("terminal-attention")]
        #expect(PushWithdrawal.identifiers(withdrawn: withdraw, among: delivered) == ["inbox:\(Self.inbox)"])
    }

    @Test func aWithdrawalTakesAnAlertOfTheSameInboxItemWhateverItsId() throws {
        let withdraw = try PushGoldens.decoded("withdraw")
        let renamed = DeliveredNotice(identifier: "other", payload: try PushGoldens.decoded("mention"))
        #expect(PushWithdrawal.identifiers(withdrawn: withdraw, among: [renamed]) == ["other"])
    }

    @Test func aWithdrawalNeverTakesAnotherItemOfTheSameThread() throws {
        let withdraw = PushPayload(kind: .withdraw, threadID: Self.thread, inboxID: "another", collapseID: "inbox:another")
        #expect(PushWithdrawal.identifiers(withdrawn: withdraw, among: [try PushGoldens.notice("approval"), try PushGoldens.notice("terminal-attention")]).isEmpty)
    }

    @Test func aTerminalIsWithdrawnByItsSessionAndThread() throws {
        let terminal = try PushGoldens.notice("terminal-attention")
        let take = PushPayload(kind: .withdraw, threadID: Self.thread, sessionID: "app-claude")
        #expect(PushWithdrawal.identifiers(withdrawn: take, among: [terminal, try PushGoldens.notice("approval")]) == [terminal.identifier])
        let other = PushPayload(kind: .withdraw, threadID: "elsewhere", sessionID: "app-claude")
        #expect(PushWithdrawal.identifiers(withdrawn: other, among: [terminal]).isEmpty)
    }

    @Test func whatIsNotOpenAnyMoreIsTakenOffTheScreenAndTerminalsAreLeftAlone() throws {
        let delivered = [try PushGoldens.notice("approval"), try PushGoldens.notice("terminal-attention"), DeliveredNotice(identifier: "x", payload: nil)]
        #expect(PushWithdrawal.identifiers(closed: [], among: delivered) == ["inbox:\(Self.inbox)"])
        #expect(PushWithdrawal.identifiers(closed: [Self.inbox], among: delivered).isEmpty)
    }
}
