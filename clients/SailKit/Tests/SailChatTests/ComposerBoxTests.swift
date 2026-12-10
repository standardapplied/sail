import Foundation
import SailAPI
@testable import SailChat
import SailDesign
import SailKitTestSupport
import SailWorkbench
import Testing

/// What a composer, its mode control and a card's foot show and do, decided once for both apps.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerBoxTests {
    /// Between turns it sends; a message sent while a turn is open is queued and shown above it;
    /// blank words go nowhere; an ended chat says so in its place.
    @Test func theBoxSaysWhatTheComposerShows() async throws {
        let desk = try ChatDesk("chat-items"), readers = ChatReaders()
        let watched = Watched(conversation(desk, chat: five, readers: readers)), conversation = watched.conversation
        conversation.follow(readers)
        await watched.until { $0.model.last == 5 }
        var box = conversation.box
        #expect(box.offers.verb == .send && box.queued.isEmpty && box.line == nil && box.ended == nil && !box.answering)
        #expect(box.placeholder == "Ask Claude Code to change, explain or build something in harbor")
        #expect(box.verb(for: "go") == .send && box.verb(for: " \n") == nil)
        desk.turnOpen(five, true)
        try desk.append("message", to: five, ["text": "Run the tests"])
        await watched.until { $0.composer.stop == .stop }
        #expect(conversation.box.verb(for: "and the piers") == .queue)
        #expect(await conversation.send("and the piers", following: readers) == nil)
        await watched.until { !$0.model.queued.isEmpty }
        #expect(conversation.box.queued == ["and the piers"])
        desk.refuse(.send, as: "refusal-chat-ended")
        #expect(await conversation.send("one more", following: readers) == nil)
        await watched.until { !$0.notices.isEmpty }
        box = conversation.box
        #expect(box.line?.tone == .error && box.line?.words.isEmpty == false)
        desk.end(five)
        await watched.until { $0.model.ended }
        box = conversation.box
        #expect(box.ended == ChatWords.ended && box.offers.verb == nil && box.verb(for: "go") == nil)
        conversation.stopFollowing()
    }

    /// Off screen a conversation reads no more, and what it was sending still goes, in order;
    /// followed again, it reads on from where it stopped.
    @Test func atRestItReadsNoMoreAndWhatItSendsStillGoes() async throws {
        let desk = try ChatDesk("chat-items"), gate = HoldingDesk(desk, holding: "/messages"), readers = ChatReaders()
        let watched = Watched(conversation(gate, chat: five, readers: readers)), conversation = watched.conversation
        conversation.follow(readers)
        await watched.until { $0.model.last == 5 }
        let first = Task { await conversation.send("one", following: readers) }
        await gate.holding()
        #expect(await conversation.send("two", following: readers) == nil)
        conversation.rest()
        gate.release()
        _ = await first.value
        #expect(said(desk) == ["one", "two"] && conversation.model.unsent.isEmpty, "at rest a message waiting was let go: \(said(desk))")
        #expect(conversation.model.last == 5, "at rest it read on")
        conversation.follow(readers)
        await watched.until { $0.model.rows.filter { $0.kind == .said("two", attachments: []) }.count == 1 }
        #expect(conversation.model.rows.filter { $0.kind == .said("one", attachments: []) }.count == 1)
        conversation.stopFollowing()
    }

    /// A denial takes the composer's words with it, none while it is blank; refused, they come back.
    @Test func aDenialCarriesTheWordsAndBringsThemBackWhenNotTaken() async throws {
        #expect(ChatConversation.denial(" \n") == nil && ChatConversation.denial(" no ") == " no ")
        let desk = try ChatDesk()
        try desk.append("permission", to: six)
        let (watched, _) = ChatAsksTests.following(desk)
        await watched.until { $0.redirect != nil }
        guard case let .deny(id)? = watched.conversation.redirect else {
            Issue.record("no permission is held")
            return
        }
        #expect(watched.conversation.box.answering)
        desk.refuse(.answer, as: "refusal-chat-request-answered")
        #expect(await watched.conversation.deny(id, saying: "not that") == "not that")
        let taking = try ChatDesk()
        try taking.append("permission", to: six)
        let (again, _) = ChatAsksTests.following(taking)
        await again.until { $0.redirect != nil }
        #expect(await again.conversation.deny(id, saying: "not that") == nil)
        #expect(await again.conversation.deny(id, saying: nil) == nil, "a denial already being sent brought words back")
        watched.conversation.stopFollowing()
        again.conversation.stopFollowing()
    }

    /// The mode control says the mode in force in the person's words, lists each mode with the
    /// harness's name and what it does, marks the one in force, and changes only between turns.
    @Test func theModeControlListsTheModesAndSaysWhyItWaits() throws {
        let modes = try #require(ChatAsksTests.modes)
        let control = ModeControl(modes, mode: "plan", changes: true, unread: false)
        #expect(control.title == "Plans first" && control.shows && control.enabled && control.why == nil)
        #expect(control.rows.map(\.label) == ["Asks first", "Edits freely", "Plans first"] && control.rows.map(\.detail) == ["default", "acceptEdits", "plan"])
        #expect(control.rows.map(\.current) == [false, false, true] && control.rows.allSatisfy { $0.about?.isEmpty == false })
        #expect(control.pick(1) == .mode("acceptEdits") && control.pick(3) == nil)
        let open = ModeControl(modes, mode: "bypass", changes: false, unread: false)
        #expect(open.title == "bypass" && !open.enabled && open.why == ChatWords.modeWaits)
        let unread = ModeControl([], mode: "default", changes: false, unread: true)
        #expect(unread.title == ChatWords.modesUnread && unread.shows && unread.enabled && unread.why == nil)
        #expect(unread.rows == [ComposerBox.Choice(label: ChatWords.tryAgain, detail: nil, about: nil, current: nil)] && unread.pick(0) == .retry)
        #expect(!ModeControl([], mode: "default", changes: true, unread: false).shows)
    }

    /// The model control says the model in force by its harness's name for it, named or the one a
    /// turn ran on, lists each model with what the harness says of it on one line, marks the one
    /// in force, shows only where the harness listed any, and changes only between turns.
    @Test func theModelControlListsTheModelsAndSaysWhyItWaits() {
        let models = [
            ChatItem.Model(name: "swift", label: "Swift 2", about: "Fastest for quick answers", resolved: "swift-2"),
            ChatItem.Model(name: "deep", label: "deep"),
            ChatItem.Model(name: "also", label: "Also\nSwift\u{202E}", about: "", resolved: "swift-2"),
        ]
        let named = ModelControl(models, model: "deep", changes: true)
        #expect(named.title == "deep" && named.shows && named.why == nil)
        #expect(named.rows.map(\.label) == ["Swift 2", "deep", "Also Swift "] && named.rows.map(\.about) == ["Fastest for quick answers", nil, nil])
        #expect(named.rows.map(\.current) == [false, true, false] && named.rows.allSatisfy { $0.detail == nil })
        #expect(named.pick(0) == "swift" && named.pick(3) == nil)
        let ran = ModelControl(models, model: "swift-2", changes: false)
        #expect(ran.title == "Swift 2" && ran.rows.map(\.current) == [true, false, false] && ran.why == ChatWords.modeWaits)
        #expect(ModelControl(models, model: nil, changes: true).title == ChatWords.model)
        let unlisted = ModelControl(models, model: "gone", changes: true)
        #expect(unlisted.title == ChatWords.model && unlisted.rows.allSatisfy { $0.current == false })
        #expect(!ModelControl([], model: "deep", changes: true).shows)
    }

    /// A pick sets the mode on the server, the conversation's control following the log.
    @Test func aPickSetsTheMode() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 19)
        let (watched, _) = ChatAsksTests.following(desk)
        await watched.until { $0.model.last == 19 }
        #expect(watched.conversation.modeControl.title == "Asks first")
        await watched.conversation.take(try #require(watched.conversation.modeControl.pick(2)))
        await watched.until { $0.mode == "plan" }
        #expect(watched.conversation.modeControl.rows.map(\.current) == [false, false, true])
        watched.conversation.stopFollowing()
    }

    /// Each card's foot: the one primary leads; no is quiet at the end; Always only where offered;
    /// Answer only once every question has an answer; nothing while an answer is being sent.
    @Test func eachCardOffersItsButtons() async throws {
        let desk = try ChatDesk()
        try desk.append("permission", to: six)
        try desk.append("question", to: six)
        try desk.append("plan", to: six)
        let gate = HoldingDesk(desk, holding: "/requests/req-2")
        let (watched, _) = ChatAsksTests.following(gate)
        let conversation = watched.conversation
        await watched.until { $0.model.held.count == 3 }
        let held = conversation.model.held.compactMap(conversation.model.request(at:))
        let (permission, question, plan) = (held[0], held[1], held[2])
        #expect(permission.buttons.map(\.title) == (permission.offersAlways ? ["Allow", "Always Allow", "Don’t Allow"] : ["Allow", "Don’t Allow"]))
        #expect(permission.buttons.first?.kind == .primary && permission.buttons.last?.kind == .quiet && permission.buttons.last?.trailing == true)
        #expect(question.buttons == [CardButton(title: "Answer", kind: .primary, decision: .answer, trailing: true)])
        #expect(plan.buttons.map(\.title) == ["Approve", "Keep Planning"] && plan.buttons.map(\.decision) == [.allow, .deny])
        #expect(conversation.press(.allow, on: permission) == .answer(.allow) && conversation.press(.allowAlways, on: permission) == .answer(.allowAlways))
        #expect(conversation.press(.deny, on: plan) == .deny && conversation.press(.answer, on: plan) == nil)

        let id = try #require(question.id)
        guard case let .question(asked) = question.asked else {
            Issue.record("not a question")
            return
        }
        #expect(!question.offers(question.buttons[0], draft: conversation.drafts[id]) && conversation.press(.answer, on: question) == nil)
        conversation.drafts[id, default: QuestionDraft()].choose(asked.questions[0].choices[0].label, in: 0, multiple: asked.questions[0].multiSelect)
        #expect(question.offers(question.buttons[0], draft: conversation.drafts[id]))
        #expect(conversation.press(.answer, on: question) == conversation.drafts[id]?.answer(asked.questions).map(CardPress.answer))

        let allowed = try #require(permission.id)
        let sending = Task { await conversation.answer(allowed, with: .allow) }
        await gate.holding()
        let going = try #require(conversation.model.request(allowed))
        #expect(going.buttons.allSatisfy { !going.offers($0, draft: nil) } && conversation.press(.allow, on: going) == nil)
        gate.release()
        _ = await sending.value
        conversation.stopFollowing()
    }

    /// Send, leave, fail: the words are the model's to give to whoever keeps the chat's draft,
    /// those queued behind them too, in order and once; nothing waits in a conversation no screen
    /// will show again. A chat still shown takes its words back itself.
    @Test func aSendThatFailsAfterThePersonLeftGivesItsWordsToTheDraft() async throws {
        let desk = try ChatDesk("chat-items"), gate = HoldingDesk(desk, holding: "/messages"), readers = ChatReaders()
        let watched = Watched(conversation(gate, chat: five, readers: readers)), shown = Watched(conversation(desk, chat: five, readers: readers))
        let conversation = watched.conversation
        var left: [(words: String, reason: String?)] = []
        conversation.onLeft = { left.append(($0, $1)) }
        conversation.follow(readers)
        await watched.until { $0.model.last == 5 }
        desk.refuse(.send, as: "refusal-chat-ended")
        let first = Task { await conversation.send("Fix the berths", following: readers) }
        await gate.holding()
        #expect(await conversation.send("And the piers", following: readers) == nil)
        conversation.rest()
        #expect(left.isEmpty)
        gate.release()
        #expect(await first.value == nil)
        let reason = try #require(conversation.model.unsent.first?.reason.description)
        #expect(left.map(\.words) == ["Fix the berths\nAnd the piers"] && left.first?.reason == reason, "left: \(left)")

        shown.conversation.onLeft = { left.append(($0, $1)) }
        shown.conversation.follow(readers)
        desk.refuse(.send, as: "refusal-chat-ended")
        #expect(await shown.conversation.send("Fix the cranes", following: readers) == nil)
        let back = shown.conversation.draft("")
        #expect(left.count == 1 && back == "Fix the cranes", "left \(left), back \(back), unsent \(shown.conversation.model.unsent)")
        shown.conversation.notSent(because: reason)
        #expect(shown.conversation.notices.contains(.refused("Not sent. \(reason)")))
        #expect(ChatWords.notSent(nil) == "Not sent.")
        shown.conversation.stopFollowing()
        conversation.stopFollowing()
    }

    /// A denial's words that were not taken after the person left go the same way.
    @Test func aDenialNotTakenAfterThePersonLeftGivesItsWordsToTheDraft() async throws {
        let desk = try ChatDesk()
        try desk.append("permission", to: six)
        let (watched, _) = ChatAsksTests.following(desk)
        let conversation = watched.conversation
        await watched.until { $0.redirect != nil }
        guard case let .deny(id)? = conversation.redirect else {
            Issue.record("no permission is held")
            return
        }
        var left: [String] = []
        conversation.onLeft = { words, _ in left.append(words) }
        desk.refuse(.answer, as: "refusal-chat-request-answered")
        conversation.rest()
        #expect(await conversation.deny(id, saying: "use the wrapper") == nil)
        #expect(left == ["use the wrapper"])
        conversation.stopFollowing()
    }

    /// Try Again pressed twice sends the message once.
    @Test func tryAgainPressedTwiceSendsOnce() async throws {
        let desk = try ChatDesk()
        for (type, fields) in [("message", ["text": "Fix the berths"]), ("failed", [:]), ("turn_ended", [:])] as [(String, [String: any Sendable])] {
            try desk.append(type, to: six, fields)
        }
        let (watched, readers) = ChatAsksTests.following(desk)
        let conversation = watched.conversation
        await watched.until { $0.model.last == 3 }
        let failed = try #require(conversation.model.rows.last { if case .failed = $0.kind { true } else { false } })
        async let once: Void = conversation.tryAgain(failed, following: readers), twice: Void = conversation.tryAgain(failed, following: readers)
        _ = await (once, twice)
        #expect(said(desk) == ["Fix the berths"])
        conversation.stopFollowing()
    }

    /// Send is the one primary only with words to send and no card waiting; Return sends from a
    /// keyboard with keys, never with Shift, never while an input method composes, and never from
    /// the keyboard on the screen.
    @Test func whatSendWeighsAndWhatReturnDoes() {
        let box = ComposerBox(offers: Composer(verb: .send, stop: nil, changes: true), placeholder: "", answering: false, queued: [])
        let answering = ComposerBox(offers: box.offers, placeholder: "", answering: true, queued: [])
        #expect(box.primary(for: "go") && !box.primary(for: " ") && !answering.primary(for: "go"))
        #expect(ComposerBox.returnSends(hardware: true, shift: false, composing: false))
        #expect(!ComposerBox.returnSends(hardware: true, shift: true, composing: false))
        #expect(!ComposerBox.returnSends(hardware: true, shift: false, composing: true))
        #expect(!ComposerBox.returnSends(hardware: false, shift: false, composing: false))
    }
}
