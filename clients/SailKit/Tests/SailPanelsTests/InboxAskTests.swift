import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailPanels
import SailSession
import Testing

/// What a row settles itself, from the recorded items (WIRE.md 4v): a company agent's post and plan in the thread's card's words, a
/// paused agent with Resume; who asks and where; what each action sends, and nothing for an item its thread answers.
@MainActor
@Suite struct InboxAskTests {
    /// The recorded item `index` of the inbox page `name` (`wire-next/`).
    private func item(_ name: String, _ index: Int = 0) throws -> InboxItem {
        let exchange = try Goldens.object("wire-next/\(name).json")
        let body = try #require((exchange["response"] as? [String: Any])?["body"])
        let page = try SailJSON.decode(InboxPage.self, from: JSONSerialization.data(withJSONObject: body), route: name)
        return try #require(page.items.dropFirst(index).first)
    }

    @Test func aPostIsAskedInItsCardsWordsWithItsWordsQuotedAndAnsweredAsItsCardIs() throws {
        let ask = try #require(InboxAsk(try item("inbox-approval-post-message"), channel: "company"))
        #expect(ask.question == "Reply in Northwind renewal?")
        #expect(ask.byline == "Chief of Staff · # company", "the asking thread is the agent's own, so its channel says where")
        #expect(ask.words == "“Heads up: Northwind legal redlines are ready for sign-off before Friday.”")
        let text = "Heads up: Northwind legal redlines are ready for sign-off before Friday."
        #expect(ask.actions == InboxAskActions(
            main: [InboxAskAction(title: "Approve and send", does: .answer(.allow), primary: true), InboxAskAction(title: "Edit first", does: .edit(text))],
            more: [InboxAskAction(title: "Deny", does: .answer(.deny(nil))), InboxAskAction(title: "Always allow in # sales", does: .answer(.allowAlways))]
        ))
    }

    @Test func aPlanIsAskedByHowManyThreadsWithTheirTitlesAndStartOrNotNow() throws {
        let ask = try #require(InboxAsk(try item("inbox-approval-spawn-plan"), channel: "acme"))
        #expect(ask.question == "Start 2 sub-threads?" && ask.words == "Verify staging deploy, Draft renewal summary")
        #expect(ask.byline == "Chief of Staff · # acme")
        #expect(ask.actions == InboxAskActions(
            main: [InboxAskAction(title: "Start", does: .answer(.allow), primary: true), InboxAskAction(title: "Not now", does: .answer(.deny(nil)))], more: []
        ))
    }

    @Test func aPausedAgentIsNamedWithWhyAndResumed() throws {
        let ask = try #require(InboxAsk(try item("inbox-agent-paused"), channel: "acme"))
        #expect(ask.question == "Chief of Staff is paused" && ask.byline == "# acme")
        #expect(ask.words == "3 runs failed in a row. Container failed to start")
        #expect(ask.asks == .paused(routine: "00000000-0000-7000-8000-000000000072"))
        #expect(ask.actions == InboxAskActions(main: [InboxAskAction(title: "Resume", does: .resume, primary: true)], more: []))
    }

    /// The asking thread named for itself is where; a post with no standing grant offers Deny alone under its ⋯.
    @Test func anAskInAThreadOfItsOwnNamesTheThreadAndAPostWithNoGrantOffersDenyAlone() throws {
        let recorded = try item("inbox-approval-post-message")
        let approval = try #require(recorded.approval)
        let plain = Approval(action: approval.action, routineName: "Chief of Staff", targetChannelName: "sales", text: "Ship it")
        let other = InboxItem(
            id: "i", kind: .known(.approval), threadID: "t", channelID: "c", message: "t.2", text: "Ship it", options: [.known(.allow), .known(.deny)],
            at: recorded.at, state: .known(.open), threadTitle: "Northwind renewal", approval: plain
        )
        let ask = try #require(InboxAsk(other, channel: "sales"))
        #expect(ask.question == "Post in # sales?" && ask.byline == "Chief of Staff · Northwind renewal")
        #expect(ask.actions.more == [InboxAskAction(title: "Deny", does: .answer(.deny(nil)))])
    }

    /// A question, a permission's approval with no `approval`, and an approval the card cannot say whole are answered in their thread.
    @Test func anythingElseIsAnsweredInItsThread() throws {
        let recorded = try item("inbox-approval-post-message")
        let task = InboxItem(
            id: "i", kind: .known(.approval), threadID: "t", channelID: "c", message: "t.2", text: "Set the task", options: [.known(.allow), .known(.deny)],
            at: recorded.at, state: .known(.open), approval: Approval(action: .known(.taskSet))
        )
        let permission = InboxItem(id: "i", kind: .known(.approval), threadID: "t", channelID: "c", message: "t.2", text: "Write", at: recorded.at, state: .known(.open))
        let pausedWithNone = InboxItem(id: "i", kind: .known(.agentPaused), threadID: "t", channelID: "c", text: "Paused", at: recorded.at, state: .known(.open))
        #expect(InboxAsk(task, channel: "app") == nil && InboxAsk(permission, channel: "app") == nil && InboxAsk(pausedWithNone, channel: "app") == nil)
    }

    @Test func whyAPausedAgentStoppedIsSaidWithWhatTheServerSent() {
        #expect(InboxWords.failed(1, reason: nil) == "A run failed.")
        #expect(InboxWords.failed(nil, reason: "Out of credit") == "Out of credit")
        #expect(InboxWords.failed(nil, reason: nil) == nil)
    }

    /// The action whose write is on its way, which its button shows: an answer by its own, Edit first by an edited allow, Resume by
    /// a resume.
    @Test func anActionKnowsItsWriteOnItsWay() {
        let allow = InboxAskAction(title: "Approve and send", does: .answer(.allow)), edit = InboxAskAction(title: "Edit first", does: .edit("Hi"))
        let answering = InboxWrite.Kind.answer(.allow, ask: "t.2", thread: "t", clientID: ClientID())
        let editing = InboxWrite.Kind.answer(.allowEdited("Hello"), ask: "t.2", thread: "t", clientID: ClientID())
        #expect(allow.sends(answering) && !allow.sends(editing) && edit.sends(editing) && !edit.sends(answering))
        #expect(InboxAskAction(title: "Resume", does: .resume).sends(.resume(routine: "r")) && !allow.sends(nil))
    }
}
