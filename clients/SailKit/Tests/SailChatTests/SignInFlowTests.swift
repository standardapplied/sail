import Foundation
import SailAPI
@testable import SailChat
import SailKitTestSupport
import SailWorkbench
import Testing

/// Whether a sign-in's reads go through the gate yet.
@MainActor private final class Gated {
    var on = false
}

/// The test's own clock, which moves only when the test moves it.
@MainActor private final class Hands {
    var now = ContinuousClock.now
}

/// A window's chats through their harness's own sign-in, each conversation called as its pane
/// calls it: made, followed and its sign-in read, then each Send with the field emptied first and
/// what comes back put into it, and the draft looked at as the pane draws. A message to a
/// workspace known to hold no sign-in waits in the draft; a chat its person opens there asks for
/// the sign-in at once; the harness's word is never sent; a turn
/// this pane sent coming back signed out opens the sheet by itself. One sheet at a time, every chat
/// of its workspace waiting on it; it opens the first link a run printed once, closes only once the
/// workspace holds a sign-in, and then each message held is sent; a cancel leaves each where it was.
/// A chat on the person's key reads no sign-in and waits for none.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SignInFlowTests {
    private static let link = URL(string: "https://claude.com/cai/oauth/authorize?code=true&state=s")!
    private static let asked = "Which tests cover the berths?"
    /// Claude Code chatting on the person's account, which signs in inside the workspace: the chat
    /// every test here makes but the key's.
    private static let account = AgentStart(harness: "claude-code", display: "Claude Code", mode: "default", inside: true, form: .chat)
    /// Claude Code chatting on the person's stored key, which no sign-in inside the workspace holds.
    private static let key = AgentStart(harness: "claude-code", display: "Claude Code", mode: "default", inside: false, form: .chat)

    /// A pane's conversation made in `place` and followed as `makeChat` and the pane do, its
    /// workspace's sign-in read, or asked first where its person `opened` it: a chat with `agent`,
    /// by default one on the person's account.
    private func made(_ transport: any Transport, _ flow: SignInFlow, readers: ChatReaders, chat: String? = nil, in place: Place = dock, agent: AgentStart = SignInFlowTests.account, opened: Bool = false) async -> Watched {
        let client = client(transport)
        readers.signedIn(client)
        let conversation = ChatConversation(chat: chat, place: place, agent: agent) { client }
        conversation.signIn = flow
        let watched = Watched(conversation)
        conversation.follow(readers)
        if opened { await conversation.signInFirst() } else { await conversation.readSignIn() }
        return watched
    }

    /// The sign-in's session of the sheet's run now ended, exiting 0 unless it did not `succeed`.
    private static func ended(_ flow: SignInFlow, succeeded: Bool = true) async {
        await flow.ended(run: flow.sheet?.run ?? 0, succeeded: succeeded)
    }

    /// How many times the workspace's agents were read.
    private static func reads(_ desk: ChatDesk) -> Int {
        desk.requests.filter { $0.path.hasSuffix("/agents?sign_ins=true") }.count
    }

    /// A chat server whose workspace holds no sign-in of its harness.
    private static func signedOut() throws -> ChatDesk {
        let desk = try ChatDesk()
        desk.agents(as: "workspace-agents-dock-signed-out")
        return desk
    }

    private func flow(_ transport: any Transport) -> SignInFlow {
        let client = client(transport)
        return SignInFlow { client }
    }

    /// Send as the pane presses it: the field emptied, `text` sent, what comes back put into the
    /// empty field; what the field then holds.
    private func pressed(_ conversation: ChatConversation, _ text: String, following readers: ChatReaders) async -> String {
        let field = conversation.draft("")
        let back = await conversation.send(text, following: readers)
        return field.isEmpty ? back ?? "" : field
    }

    private func signedOut(_ asks: Bool, _ message: String?, carrying attachments: [String] = []) -> ChatModel.Kind {
        var out = ChatModel.SignedOut(message: message, attachments: attachments)
        out.asks = asks
        return .signedOut(out)
    }

    /// Frame A: the first Send in a workspace known to hold no sign-in opens the sheet titled by
    /// the harness, nothing opened or sent, the message waiting in the field; once the sign-in
    /// ended with the workspace signed in, the sheet closes, the chat opens and the message is sent,
    /// leaving the field; the next message goes as any does.
    @Test func aMessageToAWorkspaceSignedOutWaitsInTheDraftAndIsSentOnceSignedIn() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        let watched = await made(desk, flow, readers: readers)
        let conversation = watched.conversation
        #expect(await pressed(conversation, Self.asked, following: readers) == Self.asked)
        let sheet = try #require(flow.sheet)
        #expect(sheet.workspace == SignInFlow.Workspace(place: dock, harness: "claude-code") && sheet.display == "Claude Code" && sheet.stage == .signingIn(link: nil))
        #expect(posts(desk, ending: "/chats") == 0 && said(desk).isEmpty, "a message went to a workspace that holds no sign-in")
        #expect(conversation.draft(Self.asked) == Self.asked)
        desk.agents(as: "workspace-agents-dock-signed-in")
        await Self.ended(flow)
        #expect(flow.sheet == nil)
        await watched.until { $0.model.rows.contains { $0.kind == .said(Self.asked, attachments: []) } }
        #expect(said(desk) == [Self.asked] && posts(desk, ending: "/chats") == 1)
        #expect(conversation.draft(Self.asked) == "", "the words sent stayed in the field")
        #expect(conversation.draft("Next") == "Next")
        #expect(await pressed(conversation, "Next", following: readers) == "")
        #expect(flow.sheet == nil && said(desk) == [Self.asked, "Next"])
        conversation.stopFollowing()
    }

    /// A chat its person opens in a workspace that holds no sign-in of its harness asks for it at
    /// once, nothing sent and nothing held; once signed in the sheet closes, nothing is sent, and
    /// the first message goes as any does.
    @Test func aChatOpenedInAWorkspaceSignedOutAsksForTheSignInAtOnce() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        let conversation = await made(desk, flow, readers: readers, opened: true).conversation
        let sheet = try #require(flow.sheet, "a chat opened signed out asked for no sign-in")
        #expect(sheet.workspace == conversation.signInWorkspace && sheet.display == "Claude Code" && sheet.stage == .signingIn(link: nil))
        #expect(Self.reads(desk) == 1 && posts(desk, ending: "/chats") == 0 && said(desk).isEmpty)
        desk.agents(as: "workspace-agents-dock-signed-in")
        await Self.ended(flow)
        #expect(flow.sheet == nil && said(desk).isEmpty && posts(desk, ending: "/chats") == 0, "a sign-in at open sent something")
        #expect(await pressed(conversation, Self.asked, following: readers) == "")
        #expect(flow.sheet == nil && said(desk) == [Self.asked])
        conversation.stopFollowing()
    }

    /// Cancel on the sheet a chat opened with leaves the chat as it was: its first Send then finds
    /// the workspace still signed out and asks again, holding the message, which goes once signed
    /// in.
    @Test func aSignInCancelledAtOpenIsAskedAgainAtTheFirstSend() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        let watched = await made(desk, flow, readers: readers, opened: true)
        let conversation = watched.conversation
        try #require(flow.sheet != nil)
        flow.cancel()
        #expect(conversation.composer.verb == .send)
        #expect(await pressed(conversation, Self.asked, following: readers) == Self.asked)
        #expect(flow.sheet?.stage == .signingIn(link: nil) && said(desk).isEmpty, "the first Send after a cancel took no sign-in")
        desk.agents(as: "workspace-agents-dock-signed-in")
        await Self.ended(flow)
        await watched.until { $0.model.rows.contains { $0.kind == .said(Self.asked, attachments: []) } }
        #expect(said(desk) == [Self.asked] && conversation.draft(Self.asked) == "")
        conversation.stopFollowing()
    }

    /// Opening asks nothing where the workspace holds the sign-in, gives no answer, declares no
    /// word, or where the chat runs on the person's key, which reads none; nor once a Send asked
    /// first, whose message the sign-in keeps; nor for a pane gone before the read answered.
    @Test func openingAsksNothingWhereNoSignInIsMissingOrAskedAlready() async throws {
        let readers = ChatReaders()
        for golden in ["workspace-agents-dock-signed-in", "workspace-agents-dock-unanswered", "workspace-agents-dock-no-terminal-door"] {
            let desk = try ChatDesk(), flow = flow(desk)
            desk.agents(as: golden)
            let conversation = await made(desk, flow, readers: readers, opened: true).conversation
            #expect(flow.sheet == nil && Self.reads(desk) == 1, "\(golden) asked for a sign-in at open")
            conversation.stopFollowing()
        }
        let keyed = try Self.signedOut(), keyFlow = flow(keyed)
        let key = await made(keyed, keyFlow, readers: readers, agent: Self.key, opened: true).conversation
        #expect(keyFlow.sheet == nil && Self.reads(keyed) == 0, "a chat on a key read its workspace's sign-in at open")
        key.stopFollowing()
        let desk = try Self.signedOut(), flow = flow(desk)
        let watched = await made(desk, flow, readers: readers)
        let conversation = watched.conversation
        #expect(await pressed(conversation, Self.asked, following: readers) == Self.asked)
        await conversation.signInFirst()
        desk.agents(as: "workspace-agents-dock-signed-in")
        await Self.ended(flow)
        #expect(conversation.draft(Self.asked) == "", "opening after a Send let go of the message the sign-in held")
        await watched.until { _ in said(desk) == [Self.asked] }
        conversation.stopFollowing()
        let gate = HoldingDesk(desk, holding: "/agents?sign_ins=true"), calls = client(gate), late = SignInFlow { calls }
        desk.agents(as: "workspace-agents-dock-signed-out")
        let gone = ChatConversation(chat: nil, place: dock, agent: Self.account) { calls }
        gone.signIn = late
        let opening = Task { await gone.signInFirst() }
        await gate.holding()
        gone.stopFollowing()
        gate.release()
        await opening.awaited
        #expect(late.sheet == nil && late.signedOut(gone.signInWorkspace), "a pane gone before its read answered asked for a sign-in")
    }

    /// A chat on the person's key rests on no sign-in inside the workspace: in a workspace that
    /// holds none, its first message opens the chat and is sent at once, no sheet up and the
    /// workspace's sign-in never read, neither as its pane opens nor at Send; nor by the line's
    /// Sign In.
    @Test func aChatOnAKeyIsSentAtOnceWithNoSignInRead() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        let watched = await made(desk, flow, readers: readers, agent: Self.key)
        let conversation = watched.conversation
        #expect(await pressed(conversation, Self.asked, following: readers) == "")
        #expect(flow.sheet == nil && said(desk) == [Self.asked] && posts(desk, ending: "/chats") == 1, "a chat on a key waited for a sign-in")
        await conversation.signInAgain()
        #expect(flow.sheet == nil && Self.reads(desk) == 0, "a chat on a key read its workspace's sign-in \(Self.reads(desk)) times")
        conversation.stopFollowing()
    }

    /// The harness's sign-in word opens the sheet and is never sent, signed in or not: a message
    /// whose first word is the word, in any case, with words after it or not, as the harness reads
    /// it; a cancel closes the sheet; the word further in is a message like any.
    @Test func theSignInWordOpensTheSheetAndIsNeverSent() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        desk.agents(as: "workspace-agents-dock-signed-in")
        let conversation = await made(desk, flow, readers: readers).conversation
        for word in ["  /login\n", "/LOGIN", "/login please", "/Login\tnow"] {
            #expect(await pressed(conversation, word, following: readers) == "")
            #expect(flow.sheet?.stage == .signingIn(link: nil) && posts(desk, ending: "/chats") == 0, "\(word.debugDescription) did not open the sheet")
            flow.cancel()
            #expect(flow.sheet == nil)
        }
        #expect(await pressed(conversation, "how do I /login?", following: readers) == "")
        #expect(said(desk) == ["how do I /login?"] && flow.sheet == nil)
        let calls = client(desk), unread = ChatConversation(chat: nil, place: dock, agent: Self.account) { calls }
        unread.signIn = SignInFlow { calls }
        #expect(await pressed(unread, "/login", following: readers) == "")
        #expect(unread.signIn?.sheet != nil && said(desk) == ["how do I /login?"], "the word went out before its workspace's sign-in was read")
        conversation.stopFollowing()
    }

    /// Before the sheet opens for a Send or the line's Sign In, the workspace is read again: signed
    /// in by now, in a terminal, another window or another Mac, the message is just sent, and
    /// nothing opens; a cancel leaves nothing that asks again once it is.
    @Test func aWorkspaceSignedInSinceItWasReadIsSentToWithNoSheet() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        let watched = await made(desk, flow, readers: readers)
        let conversation = watched.conversation
        desk.agents(as: "workspace-agents-dock-signed-in")
        #expect(await pressed(conversation, "hi", following: readers) == "")
        #expect(flow.sheet == nil && said(desk) == ["hi"], "a workspace signed in since its read asked for a sign-in")
        let chat = try #require(conversation.chat)
        desk.agents(as: "workspace-agents-dock-signed-out")
        try desk.append("signed_out", to: chat)
        try desk.append("turn_ended", to: chat)
        await watched.until { $0.model.signInAsked != nil }
        try #require(flow.sheet != nil)
        flow.cancel()
        #expect(await pressed(conversation, "again", following: readers) == "again")
        try #require(flow.sheet != nil, "a workspace still signed out took a message")
        flow.cancel()
        desk.agents(as: "workspace-agents-dock-signed-in")
        #expect(conversation.draft("again") == "again")
        #expect(await pressed(conversation, "again", following: readers) == "")
        #expect(flow.sheet == nil && said(desk) == ["hi", "again"], "a cancel left the workspace asking for a sign-in it holds")
        await watched.until { $0.model.rows.count == 3 }
        try desk.append("signed_out", to: chat)
        await watched.until { $0.model.signInAsked == 3 }
        flow.cancel()
        await conversation.signInAgain()
        #expect(flow.sheet == nil, "the line's Sign In opened a sheet for a workspace signed in")
        await watched.until { $0.model.rows.count == 6 }
        #expect(said(desk) == ["hi", "again", "hi", "again"], "the messages that found no sign-in were not each sent again once")
        conversation.stopFollowing()
    }

    /// Frames B and C2: a turn of the message this pane sent coming back signed out opens the sheet
    /// by itself; signed in, the message is sent again in the same chat, the line staying below the
    /// first and asking no more, the message said again below it.
    @Test func aTurnThisPaneSentThatComesBackSignedOutOpensTheSheetByItself() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        desk.agents(as: "workspace-agents-dock-signed-in")
        let watched = await made(desk, flow, readers: readers)
        let conversation = watched.conversation
        #expect(await pressed(conversation, Self.asked, following: readers) == "")
        let chat = try #require(conversation.chat)
        try desk.append("signed_out", to: chat)
        try desk.append("turn_ended", to: chat)
        await watched.until { $0.model.state == .needsYou }
        #expect(conversation.model.rows.map(\.kind) == [.said(Self.asked, attachments: []), signedOut(true, Self.asked)])
        #expect(flow.sheet?.stage == .signingIn(link: nil), "the sheet did not open for the turn just sent")
        await Self.ended(flow)
        await watched.until { $0.model.rows.count == 3 }
        #expect(conversation.model.rows.map(\.kind) == [.said(Self.asked, attachments: []), signedOut(false, Self.asked), .said(Self.asked, attachments: [])])
        #expect(said(desk) == [Self.asked, Self.asked] && posts(desk, ending: "/chats") == 1 && conversation.model.signInAsked == nil)
        conversation.stopFollowing()
    }

    /// A signed-out turn read from before this pane sent anything, or of a message it did not send
    /// last, opens nothing: its line's Sign In is there for it.
    @Test func aSignedOutTurnFromBeforeOpensNothing() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        try desk.append("message", to: five, ["text": "From before"])
        try desk.append("signed_out", to: five)
        let watched = await made(desk, flow, readers: readers, chat: five)
        await watched.until { $0.model.signInAsked != nil }
        #expect(flow.sheet == nil)
        desk.agents(as: "workspace-agents-dock-signed-in")
        await watched.conversation.readSignIn()
        #expect(await pressed(watched.conversation, "Mine", following: readers) == "")
        try desk.append("message", to: five, ["text": "Someone else's"])
        try desk.append("signed_out", to: five)
        await watched.until { $0.model.rows.count == 5 }
        #expect(flow.sheet == nil, "a turn of a message this pane did not send last opened the sheet")
        watched.conversation.stopFollowing()
    }

    /// Frame D1 and Cancel after A: a cancel leaves each message where it was, in the field or in
    /// the chat under its line, which still asks; its Sign In opens the sheet again for its turn's
    /// message, which is sent again once signed in.
    @Test func aCancelLeavesEachMessageWhereItWas() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        let watched = await made(desk, flow, readers: readers)
        let conversation = watched.conversation
        #expect(await pressed(conversation, Self.asked, following: readers) == Self.asked)
        flow.cancel()
        #expect(flow.sheet == nil && conversation.draft(Self.asked) == Self.asked && said(desk).isEmpty)
        desk.agents(as: "workspace-agents-dock-signed-in")
        await conversation.readSignIn()
        #expect(await pressed(conversation, Self.asked, following: readers) == "")
        let chat = try #require(conversation.chat)
        try desk.append("signed_out", to: chat)
        await watched.until { $0.model.signInAsked != nil }
        flow.cancel()
        #expect(conversation.model.signInAsked == 1 && said(desk) == [Self.asked])
        desk.agents(as: "workspace-agents-dock-signed-out")
        await conversation.signInAgain()
        #expect(flow.sheet?.stage == .signingIn(link: nil))
        desk.agents(as: "workspace-agents-dock-signed-in")
        await Self.ended(flow)
        await watched.until { $0.model.rows.count == 3 }
        #expect(said(desk) == [Self.asked, Self.asked])
        await conversation.signInAgain()
        #expect(flow.sheet == nil && said(desk) == [Self.asked, Self.asked], "a line that asks no more signed in again")
        conversation.stopFollowing()
    }

    /// Frame D2: a sign-in that ended with the workspace still signed out, or unknown, failed: the
    /// sheet stays with the link printed; Try Again runs it once more, a new run whose own first
    /// link opens; only the first link of a run opens; an end read after a Try Again or a cancel
    /// does nothing.
    @Test func aSignInThatEndsSignedOutFailsAndTriesAgain() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        #expect(flow.printed { [Self.link.absoluteString] } == nil, "a link opened with no sheet up")
        flow.retry()
        flow.cancel()
        await Self.ended(flow)
        #expect(flow.sheet == nil)
        let conversation = await made(desk, flow, readers: readers).conversation
        _ = await pressed(conversation, Self.asked, following: readers)
        flow.retry()
        #expect(flow.sheet?.run == 1, "a sign-in still running ran again")
        #expect(flow.printed { [Self.link.absoluteString] } == Self.link && flow.printed { ["https://claude.com/other"] } == nil)
        #expect(flow.sheet?.link == Self.link)
        await Self.ended(flow)
        #expect(flow.sheet?.stage == .failed(link: Self.link) && flow.sheet?.link == Self.link)
        flow.retry()
        #expect(flow.sheet?.stage == .signingIn(link: nil) && flow.sheet?.run == 2)
        await flow.ended(run: 1, succeeded: true)
        #expect(flow.sheet?.stage == .signingIn(link: nil), "the end of a run Try Again left failed the next")
        desk.agents(as: "workspace-agents-dock-unanswered")
        await Self.ended(flow, succeeded: false)
        #expect(flow.sheet?.stage == .failed(link: nil), "a sign-in that failed, its workspace unanswered, closed the sheet")
        let gate = HoldingDesk(desk, holding: "/agents?sign_ins=true")
        let gated = Gated()
        let held = SignInFlow { client(gated.on ? gate : desk) }
        desk.agents(as: "workspace-agents-dock-signed-out")
        let other = await made(desk, held, readers: readers)
        _ = await pressed(other.conversation, Self.asked, following: readers)
        desk.agents(as: "workspace-agents-dock-signed-in")
        try #require(held.sheet != nil, "no sheet up whose end to read")
        gated.on = true
        let ending = Task { await held.ended(run: 1, succeeded: true) }
        await gate.holding()
        held.cancel()
        desk.agents(as: "workspace-agents-dock-signed-out")
        _ = await pressed(other.conversation, Self.asked, following: readers)
        gate.release()
        await ending.awaited
        #expect(held.sheet?.run == 2 && held.sheet?.stage == .signingIn(link: nil), "an end read for a run a cancel left closed the next")
        #expect(said(desk).isEmpty, "an end read after a cancel sent the message")
        conversation.stopFollowing()
        other.conversation.stopFollowing()
    }

    /// A status that gives no answer is never taken for signed out: a message to a workspace whose
    /// read gave none is sent, and the workspace is read again only once that answer has stood
    /// ``SignInFlow/unknownStands``; a sign-in that failed with no answer fails, and one that
    /// succeeded with no answer lets its message go, never Try Again with no way out.
    @Test func aReadWithNoAnswerNeverHoldsAMessage() async throws {
        let desk = try ChatDesk(), readers = ChatReaders(), hands = Hands(), calls = client(desk)
        desk.agents(as: "workspace-agents-dock-unanswered")
        let flow = SignInFlow(client: { calls }, now: { hands.now })
        let watched = await made(desk, flow, readers: readers)
        let conversation = watched.conversation
        #expect(await pressed(conversation, "one", following: readers) == "")
        #expect(await pressed(conversation, "two", following: readers) == "")
        #expect(flow.sheet == nil && said(desk) == ["one", "two"], "a workspace with no answer held a message")
        #expect(Self.reads(desk) == 1, "each Send read a workspace with no answer again")
        hands.now += SignInFlow.unknownStands
        desk.agents(as: "workspace-agents-dock-signed-out")
        #expect(await pressed(conversation, "three", following: readers) == "three")
        #expect(Self.reads(desk) == 2 && flow.sheet?.stage == .signingIn(link: nil), "an answer that stood its while was not read again")
        desk.agents(as: "workspace-agents-dock-unanswered")
        await Self.ended(flow, succeeded: false)
        #expect(flow.sheet?.stage == .failed(link: nil), "a sign-in that failed let its message go")
        flow.retry()
        await Self.ended(flow)
        #expect(flow.sheet == nil, "a sign-in that succeeded, its workspace then unanswered, kept asking")
        await watched.until { $0.model.rows.count == 3 }
        #expect(said(desk) == ["one", "two", "three"] && conversation.draft("three") == "")
        conversation.stopFollowing()
    }

    /// A message queued behind one whose turn came back signed out comes back signed out too: the
    /// sheet opens for it, holding both, and once signed in each is sent again once, in order.
    @Test func aMessageQueuedBehindASignedOutOneIsSentAgainAfterIt() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        desk.agents(as: "workspace-agents-dock-signed-in")
        let watched = await made(desk, flow, readers: readers)
        let conversation = watched.conversation
        #expect(await pressed(conversation, "The berths", following: readers) == "")
        let chat = try #require(conversation.chat)
        desk.turnOpen(chat, true)
        #expect(await pressed(conversation, "The piers", following: readers) == "")
        let queued = try #require(desk.queued(in: chat).first)
        desk.turnOpen(chat, false)
        desk.agents(as: "workspace-agents-dock-signed-out")
        try desk.append("signed_out", to: chat)
        try desk.append("turn_ended", to: chat)
        await watched.until { $0.model.signInAsked == 1 }
        #expect(flow.sheet == nil, "the sheet opened for a turn this pane did not send last")
        try desk.append("delivered", to: chat, ["message": queued])
        try desk.append("signed_out", to: chat)
        try desk.append("turn_ended", to: chat)
        await watched.until { $0.model.signInAsked == 3 }
        try #require(flow.sheet != nil, "the queued message's turn did not open the sheet")
        desk.agents(as: "workspace-agents-dock-signed-in")
        await Self.ended(flow)
        await watched.until { $0.model.rows.count == 6 }
        #expect(said(desk) == ["The berths", "The piers", "The berths", "The piers"])
        #expect(conversation.model.rows.suffix(2).map(\.kind) == [.said("The berths", attachments: []), .said("The piers", attachments: [])])
        try desk.append("signed_out", to: chat)
        await watched.until { $0.model.signInAsked == 6 }
        #expect(conversation.model.heldBySignIn(at: 6).map(\.message) == ["The piers"], "a message a sign-in sent again was held again")
        conversation.stopFollowing()
    }

    /// The chats of one workspace read its sign-in once between them: a read asked while one is
    /// under way waits for it, so N chats start one status run, not N.
    @Test func theChatsOfAWorkspaceShareOneReadOfItsSignIn() async throws {
        let desk = try Self.signedOut(), gate = HoldingDesk(desk, holding: "/agents?sign_ins=true")
        let calls = client(gate), flow = SignInFlow { calls }
        let conversations = (0 ..< 3).map { _ in ChatConversation(chat: nil, place: dock, agent: Self.account) { calls } }
        conversations.forEach { $0.signIn = flow }
        let first = Task { await conversations[0].readSignIn() }
        await gate.holding()
        let others = conversations.dropFirst().map { conversation in Task { await conversation.readSignIn() } }
        await Task.yield()
        gate.release()
        await first.awaited
        for other in others {
            await other.awaited
        }
        #expect(gate.arrived == 1, "\(gate.arrived) reads of one workspace's sign-in")
        #expect(flow.word(of: conversations[2].signInWorkspace) == "/login" && flow.signedOut(conversations[2].signInWorkspace))
    }

    /// Frame A's link: only an `https` one on a host the harness declares for its sign-in opens,
    /// by itself or from the button, Claude Code's Console page among them; a link the workspace's
    /// profile printed first, or one on a host that only looks like it, never does, and the button
    /// stays off until the real one.
    @Test func onlyALinkOnTheHarnesssOwnHostOpens() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        let conversation = await made(desk, flow, readers: readers).conversation
        _ = await pressed(conversation, Self.asked, following: readers)
        let sheet = try #require(flow.sheet)
        #expect(sheet.signIn.lineSaid == "Sign in in your browser, then paste the code here." && sheet.signIn.hosts == ["claude.com", "platform.claude.com"])
        let lookalikes = [
            "https://evil.example/login", "https://claude.com.evil.example/x", "https://claude.com@evil.example/",
            "https://CLAUDE.COM/x", "https://claude.com./x", "https://claude.com:443/x", "http://claude.com/x",
            "https://platform.claude.com.evil.example/x", "https://evil.platform.claude.com/x", "https://platformclaude.com/x",
            "https://platform.claude.com@evil.example/", "http://platform.claude.com/x",
        ]
        #expect(flow.printed { lookalikes } == nil && flow.sheet?.link == nil, "a link not on the harness's host was taken")
        #expect(flow.printed { ["https://evil.example/login", Self.link.absoluteString] } == Self.link)
        #expect(flow.sheet?.link == Self.link)
        let console = try #require(URL(string: "https://platform.claude.com/oauth/authorize?code=true&state=s"))
        #expect(sheet.signIn.opens(console.absoluteString) == console, "Claude Code's Console page did not open")
        conversation.stopFollowing()
    }

    /// A second chat in the same workspace waits on the one sheet up; signed in, both go on, each
    /// its own message; a chat in another workspace opens no second sheet.
    @Test func twoChatsInAWorkspaceWaitOnOneSheetAndBothGoOn() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        let one = await made(desk, flow, readers: readers), two = await made(desk, flow, readers: readers)
        let pier = await made(desk, flow, readers: readers, in: .workspace(project: "harbor", name: "pier"))
        #expect(await pressed(one.conversation, "The berths", following: readers) == "The berths")
        let sheet = flow.sheet
        #expect(await pressed(two.conversation, "The piers", following: readers) == "The piers")
        #expect(flow.sheet == sheet, "a second sheet opened for the same workspace")
        #expect(await pressed(pier.conversation, "/login", following: readers) == "")
        #expect(await pressed(pier.conversation, "The quay", following: readers) == "", "a message to another workspace waited on this one's sheet")
        #expect(flow.sheet == sheet && said(desk) == ["The quay"], "another workspace's sheet took this one's place")
        desk.agents(as: "workspace-agents-dock-signed-in")
        await Self.ended(flow)
        await one.until { $0.model.rows.count == 1 }
        await two.until { $0.model.rows.count == 1 }
        #expect(Set(said(desk)) == ["The quay", "The berths", "The piers"] && flow.sheet == nil)
        for watched in [one, two, pier] {
            watched.conversation.stopFollowing()
        }
    }

    /// The tab closed or Sail signed out while the sheet is up: the chat waits no more, and the last
    /// to go closes the sheet, nothing sent; the words wait in the draft the tab keeps.
    @Test func theLastChatToGoClosesTheSheet() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        let one = await made(desk, flow, readers: readers), two = await made(desk, flow, readers: readers)
        _ = await pressed(one.conversation, "The berths", following: readers)
        _ = await pressed(two.conversation, "/login", following: readers)
        one.conversation.stopFollowing()
        #expect(flow.sheet != nil, "the sheet closed with a chat still waiting on it")
        two.conversation.stopFollowing()
        two.conversation.stopFollowing()
        #expect(flow.sheet == nil)
        desk.agents(as: "workspace-agents-dock-signed-in")
        await Self.ended(flow)
        #expect(said(desk).isEmpty)
    }

    /// Where the harness declares no word (no terminal door, or a server before chats signed people
    /// in) nothing signs in: the word and every message are sent as before; a sign-in held with
    /// nothing to send it with sends nothing.
    @Test func whereTheHarnessDeclaresNoWordNothingSignsIn() async throws {
        let desk = try Self.signedOut(), readers = ChatReaders(), flow = flow(desk)
        desk.agents(as: "workspace-agents-dock-no-terminal-door")
        let watched = await made(desk, flow, readers: readers), conversation = watched.conversation
        #expect(await pressed(conversation, "/login", following: readers) == "")
        #expect(await pressed(conversation, Self.asked, following: readers) == "")
        let chat = try #require(conversation.chat)
        try desk.append("signed_out", to: chat)
        await watched.until { $0.model.signInAsked != nil }
        await conversation.signInAgain()
        #expect(flow.sheet == nil && said(desk) == ["/login", Self.asked])
        let unfollowed = ChatConversation(chat: nil, place: dock, agent: Self.account) { nil }
        unfollowed.signIn = SignInFlow { nil }
        await unfollowed.readSignIn()
        unfollowed.signedIn([SignInFlow.Held(text: Self.asked, attachments: [], inDraft: false)])
        #expect(unfollowed.model.sending.isEmpty)
        conversation.stopFollowing()
    }

    /// A message a sign-in sends again goes with the files it carried, which are in the chat's
    /// folder still: its own attachments, never what a box holds for the next message.
    @Test func aMessageSentAgainByASignInCarriesItsOwnAttachments() async throws {
        let desk = try ChatDesk(), readers = ChatReaders(), flow = flow(desk)
        let chat = "00000000-0000-7000-8000-000000000031", carried = ["/home/dev/.sail/drops/\(chat)/1-shot.png", "/home/dev/.sail/drops/\(chat)/2-notes.txt"]
        for (type, fields) in [("message", ["text": "look", "attachments": carried]), ("signed_out", [:]), ("turn_ended", [:])] as [(String, [String: any Sendable])] {
            try desk.append(type, to: chat, fields)
        }
        desk.agents(as: "workspace-agents-dock-signed-in")
        let watched = await made(desk, flow, readers: readers, chat: chat), conversation = watched.conversation
        await watched.until { $0.model.signInAsked != nil }
        #expect(conversation.model.rows.last { $0.id == 2 }?.kind == signedOut(true, "look", carrying: carried))
        await conversation.signInAgain()
        await watched.until { _ in said(desk) == ["look"] }
        #expect(ChatAttachmentsTests.attached(desk) == [carried])
        conversation.stopFollowing()
    }

    /// The signed-out row names the message its turn was sent for and asks for a sign-in until a
    /// message is said after it, a queued one delivered included; such a turn needs the person,
    /// whose sign-in alone mends it, and is no error.
    @Test func aSignedOutTurnIsARowThatAsksUntilAMessageFollows() throws {
        func items(_ list: String) throws -> ChatPage {
            try SailJSON.decode(ChatPage.self, from: Data(#"{"ended": false, "items": [\#(list)]}"#.utf8), route: "chat")
        }
        let at = #""at": "2026-11-29T09:00:00.000Z""#
        var model = ChatModel()
        model.take(.page(try items(#"{"seq": 1, \#(at), "type": "signed_out"}"#)))
        #expect(model.rows.map(\.kind) == [signedOut(true, nil)])
        model.take(.page(try items("""
        {"seq": 2, \(at), "type": "message", "text": "hi", "queued": false},
        {"seq": 3, \(at), "type": "signed_out"},
        {"seq": 4, \(at), "type": "turn_ended", "tokens_in": 0, "tokens_out": 0, "duration_ms": 99}
        """)))
        #expect(model.rows.map(\.kind) == [signedOut(false, nil), .said("hi", attachments: []), signedOut(true, "hi")])
        #expect(model.signInAsked == 2 && model.state == .needsYou)
        model.drawn()
        model.take(.page(try items("""
        {"seq": 5, \(at), "type": "message", "text": "queued", "queued": true},
        {"seq": 6, \(at), "type": "delivered", "message": 5}
        """)))
        #expect(model.signInAsked == nil && model.changed == [2])
    }
}
