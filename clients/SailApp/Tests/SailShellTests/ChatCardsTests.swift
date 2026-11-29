import AppKit
import Foundation
import SailAPI
import SailChat
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// The cards a chat draws for what its agent asks: what each says, what each press posts, how each
/// outcome folds, the / list and Try Again.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ChatCardsTests {
    static let six = "00000000-0000-7000-8000-000000000006"
    static let ids = (always: "00000000-0000-7000-8000-000000000009", allow: "00000000-0000-7000-8000-000000000010", stamp: "00000000-0000-7000-8000-000000000011")

    /// A pane on chat six over `transport`, signed in as the desk's person, having read up to `seq`.
    static func pane(_ transport: any Transport, to seq: Int64, look: Look = .light, width: Double = 900) async throws -> ChatPane {
        var bench = Workbench()
        let id = bench.newChat(in: ChatPaneTests.dock, agent: ChatPaneTests.claude)
        bench.bind(id, to: six)
        let readers = ChatReaders(), calls = ChatPaneTests.client(transport)
        readers.signedIn(calls)
        let conversation = ChatConversation(chat: six, place: ChatPaneTests.dock, agent: ChatPaneTests.claude) { calls }
        conversation.person = { "dana" }
        let view = ChatPane(
            try #require(bench.panes[id]), conversation: conversation, readers: readers, look: look, mono: try LabelFont(directory: LookTests.fonts),
            titles: try TitleFont(directory: LookTests.fonts)
        )
        view.frame = NSRect(x: 0, y: 0, width: width, height: 2000)
        view.follow()
        try #require(await RunnerTabTests.until { view.conversation.model.last >= seq })
        view.layoutSubtreeIfNeeded()
        return view
    }

    static func cards(_ view: ChatPane) -> [RequestCard] {
        view.rows.live.sorted { $0.key < $1.key }.compactMap { $0.value as? RequestCard }
    }

    static func lines(_ view: ChatPane) -> [String] {
        view.rows.live.sorted { $0.key < $1.key }.compactMap { ($0.value as? LineRow)?.text.string }
    }

    static func titles(_ buttons: [SailButton]) -> [String] {
        buttons.map(\.title)
    }

    /// The last call of `desk` that is not a read is the golden's request exactly.
    static func posted(_ desk: ChatDesk, as golden: String) throws -> Bool {
        let exchange = try Exchange(golden)
        guard let sent = desk.requests.last(where: { $0.method != .get }) else { return false }
        func object(_ data: Data?) -> NSDictionary? {
            data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
        }
        return sent.method.rawValue == exchange.method && sent.path == exchange.path && object(sent.body) == object(exchange.requestBody)
    }

    /// A permission card (2a, 4c) says needs you and what kind of call, its words, its command in
    /// mono and every sentence Always Allow keeps; Allow the one primary, Always Allow only where
    /// offered, Don't Allow at the end; nothing invented where the harness gave no reason. While it
    /// waits the composer says its words tell the agent what to do instead.
    @Test(arguments: [Look.light, Look.dark]) func aPermissionCardSaysWhatTheAgentWantsToDo(look: Look) async throws {
        let view = try await Self.pane(try ChatDesk("chat-items-answered", through: 6), to: 6, look: look)
        let card = try #require(Self.cards(view).first)
        #expect(card.eyebrow.stringValue == "NEEDS YOU · CLAUDE CODE WANTS TO RUN A COMMAND")
        let words = card.parts.map { ChatPaneTests.words(in: $0) }
        #expect(words.first == "Create empty always.txt file" && words.contains("touch always.txt"))
        let always = try #require(words.first { $0.hasPrefix(ChatWords.alwaysKeeps) })
        #expect(always.contains("Allow this exact command: touch always.txt, also when") && always.hasSuffix("It stays for the rest of this chat."))
        #expect(Self.titles(card.foot.leading) == ["Allow", "Always Allow"] && Self.titles(card.foot.trailing) == ["Don’t Allow"])
        #expect(card.foot.buttons.filter { $0.kind == .primary }.map(\.title) == ["Allow"] && !card.foot.buttons.contains { $0.isDefault })
        #expect(view.composer.placeholder.stringValue == "Or tell Claude Code what to do instead")
        view.stopFollowing()
        let redirect = try await Self.pane(try ChatDesk("chat-items-answered", through: 10), to: 10, look: look)
        let plain = try #require(Self.cards(redirect).first)
        #expect(Self.titles(plain.foot.leading) == ["Allow"] && plain.parts.filter { !$0.isHidden }.count == 2, "a reason or Always Allow was invented: \(plain.parts.map { ChatPaneTests.words(in: $0) })")
        redirect.stopFollowing()
    }

    enum Press: Sendable {
        case button(String)
        case words(String, button: String)
        case question
    }

    /// Each press posts the golden's body exactly; the button pressed stays down and none takes
    /// another press until the log answers, which folds the card into one line in the person's
    /// words; the words a denial carries leave the field.
    @Test(arguments: [
        ("chat-request-allowed", Int64(8), Press.button("Allow"), "Allowed"),
        ("chat-request-allowed-always", 6, .button("Always Allow"), "Always allowed"),
        ("chat-request-denied", 4, .words("use the existing spinner instead", button: "Don’t Allow"), "Not allowed: use the existing spinner instead"),
        ("chat-question-answered", 12, .question, "Answered: Red, Blue; teal, but only on weekends"),
        ("chat-plan-approved", 14, .button("Approve"), "Approved"),
    ])
    func eachPressPostsTheGoldensBody(golden: String, seq: Int64, press: Press, folded: String) async throws {
        let desk = try ChatDesk("chat-items-answered", through: seq)
        let view = try await Self.pane(desk, to: seq)
        let card = try #require(Self.cards(view).first)
        func button(_ title: String) throws -> SailButton {
            try #require(card.foot.buttons.first { $0.title == title }, "no \(title) in \(Self.titles(card.foot.buttons))")
        }
        switch press {
        case let .button(title): card.pressed(try button(title))
        case let .words(words, title):
            view.composer.text = words
            card.pressed(try button(title))
            #expect(view.composer.text.isEmpty, "the words stayed in the field")
        case .question:
            let answer = try button("Answer")
            try #require(card.choices.count == 7)
            #expect(!answer.isEnabled)
            card.choices[0].onChoose()
            card.choices[1].onChoose()
            card.choices[4].onChoose()
            #expect(card.choices[0].chosen && card.choices[1].chosen && card.choices[4].chosen && answer.isEnabled)
            let other = try #require(card.choices[6].field)
            other.field.stringValue = "teal, but only on weekends"
            card.choices[6].controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: other.field))
            #expect(card.choices[6].chosen && !card.choices[4].chosen && answer.isEnabled, "typing under Other did not choose it in place of Small")
            card.pressed(answer)
        }
        #expect(await RunnerTabTests.until { (try? Self.posted(desk, as: golden)) == true }, "\(golden) was not posted: \(desk.requests.map(\.route))")
        #expect(await RunnerTabTests.until { Self.lines(view).last == folded }, "the card did not fold into “\(folded)”: \(Self.lines(view))")
        #expect(Self.cards(view).isEmpty)
        view.stopFollowing()
    }

    /// Pressed, the button stays down and the card takes no other press until the log answers.
    @Test func aCardSendingHoldsItsButtonDownAndStill() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 8), gate = HoldingDesk(desk, holding: "/requests/\(Self.ids.allow)")
        let view = try await Self.pane(gate, to: 8)
        let card = try #require(Self.cards(view).first)
        let allow = try #require(card.foot.buttons.first), deny = try #require(card.foot.buttons.last)
        card.pressed(allow)
        await gate.holding()
        #expect(allow.held && !deny.held)
        card.pressed(deny)
        #expect(gate.arrived == 1, "a second press was sent while the first was")
        gate.release()
        #expect(await RunnerTabTests.until { Self.lines(view).last == "Allowed" }, "\(Self.lines(view))")
        view.stopFollowing()
    }

    /// A refusal is said on the card in the server's words and action: closed elsewhere, its buttons
    /// go; Always not offered, they stay.
    @Test(arguments: [("refusal-chat-request-withdrawn", "Claude Code no longer waits for this answer, so it was not sent. Answer what it asks next, or send a message.", true),
                      ("refusal-chat-always-not-offered-redirect", "Sail does not offer always for a command that redirects with > or <: Claude Code asks again for one that writes to a file with >, even with its rule kept; allow it once instead.", false)])
    func aRefusalIsSaidOnTheCard(golden: String, words: String, closes: Bool) async throws {
        let desk = try ChatDesk("chat-items-answered", through: 10)
        desk.refuse(.answer, as: golden)
        let view = try await Self.pane(desk, to: 10)
        let card = try #require(Self.cards(view).first)
        view.composer.text = "not now"
        card.pressed(try #require(card.foot.buttons.first { $0.title == "Don’t Allow" }))
        #expect(await RunnerTabTests.until { Self.cards(view).first?.refusal?.string == words }, "the card says \(String(describing: Self.cards(view).first?.refusal?.string))")
        let shown = try #require(Self.cards(view).first)
        #expect(shown.foot.isHidden == closes && shown.refusal?.isHidden == false && shown.glyph.isHidden == closes)
        #expect(await RunnerTabTests.until { view.composer.text == "not now" }, "the words of a denial not taken did not come back")
        view.stopFollowing()
    }

    /// Another Mac's answer folds the card with who answered; two held stack in order, each
    /// answerable on its own.
    @Test func heldRequestsStackAndAnotherMacsAnswerFoldsOne() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 10)
        try desk.append("permission", to: Self.six)
        let view = try await Self.pane(desk, to: 11)
        #expect(Self.cards(view).count == 2)
        let second = try #require(Self.cards(view).last)
        second.pressed(try #require(second.foot.buttons.first { $0.title == "Don’t Allow" }))
        #expect(await RunnerTabTests.until { Self.lines(view).last == "Not allowed" && Self.cards(view).count == 1 }, "\(Self.lines(view))")
        try desk.append("answered", to: Self.six, ["request": Self.ids.stamp, "decision": "allow", "by": "dana"])
        #expect(await RunnerTabTests.until { Self.lines(view).suffix(2) == ["Allowed · dana on another Mac", "Not allowed"] }, "\(Self.lines(view))")
        try desk.append("permission", to: Self.six, ["id": "req-9"])
        try desk.append("withdrawn", to: Self.six, ["id": "req-9"])
        #expect(await RunnerTabTests.until { Self.lines(view).last == "Claude Code no longer waits for this" }, "\(Self.lines(view))")
        view.stopFollowing()
    }

    /// The longest Always Allow sentence of the goldens wraps whole, never cut, at the least window
    /// and at 380 pt, and the card's buttons stay inside it; its eyebrow is short there (4o).
    @Test(arguments: [416.0, 380]) func theLongestAlwaysSentenceWrapsWhole(width: Double) async throws {
        #expect(width == 380 || width == Double(ShellApp.leastFrame.width) - Rail.width - 4, "416 pt is no longer the least window's chat")
        let view = try await Self.pane(try ChatDesk("chat-items-answered", through: 6), to: 6, width: width)
        let card = try #require(Self.cards(view).first)
        let always = try #require(card.parts.compactMap { $0 as? MessageText }.first { $0.string.hasPrefix(ChatWords.alwaysKeeps) })
        let layout = try #require(always.layoutManager), container = try #require(always.textContainer)
        layout.ensureLayout(for: container)
        let glyphs = layout.glyphRange(for: container), used = layout.usedRect(for: container)
        #expect(layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).length == (always.string as NSString).length)
        #expect(Double(used.height) <= Double(always.frame.height) + 0.5 && used.width <= always.frame.width + 0.5, "the sentence is cut: \(used) in \(always.frame)")
        #expect(card.bounds.contains(always.frame) && card.foot.buttons.allSatisfy { card.foot.bounds.contains($0.alignmentRect(forFrame: $0.frame)) })
        let eyebrow = card.eyebrow
        #expect(Double(eyebrow.attributedStringValue.size().width) <= Double(eyebrow.frame.width), "the eyebrow is cut: \(eyebrow.stringValue) in \(eyebrow.frame.width) pt")
        #expect(eyebrow.stringValue == "NEEDS YOU", "a narrow card's eyebrow is not short (4o): \(eyebrow.stringValue)")
        card.frame.size.height = card.fit(140)
        card.foot.layoutSubtreeIfNeeded()
        let boxes = card.foot.buttons.map { $0.alignmentRect(forFrame: $0.frame) }
        #expect(boxes.allSatisfy { card.foot.bounds.contains($0) }, "a button runs out of a 140 pt card: \(boxes) in \(card.foot.bounds)")
        #expect(zip(boxes, boxes.dropFirst()).allSatisfy { !$0.intersects($1) }, "buttons overlap in a 140 pt card: \(boxes)")
        view.stopFollowing()
    }

    /// A question card made again, as a change of look makes it, shows what was chosen.
    @Test func aCardMadeAgainShowsWhatWasChosen() async throws {
        let view = try await Self.pane(try ChatDesk("chat-items-answered", through: 12), to: 12)
        let card = try #require(Self.cards(view).first)
        try #require(card.choices.count == 7)
        card.choices[1].onChoose()
        view.paint(.dark)
        view.layoutSubtreeIfNeeded()
        let again = try #require(Self.cards(view).first)
        #expect(again !== card && again.choices[1].chosen && !again.choices[0].chosen)
        view.stopFollowing()
    }

    /// A plan is drawn as Markdown; Keep Planning denies it with the composer's words.
    @Test func keepPlanningDeniesThePlanWithTheComposersWords() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 14)
        let view = try await Self.pane(desk, to: 14)
        let card = try #require(Self.cards(view).first)
        #expect(card.eyebrow.stringValue == "NEEDS YOU · CLAUDE CODE HAS A PLAN" && card.parts.first is BlockStack)
        #expect(ChatPaneTests.words(in: try #require(card.parts.first)) == "Create /home/dev/workspace/hello.txt containing \"bye\".")
        view.composer.text = "smaller steps"
        card.pressed(try #require(card.foot.buttons.first { $0.title == "Keep Planning" }))
        #expect(await RunnerTabTests.until { Self.lines(view).last == "Kept planning: smaller steps" }, "\(Self.lines(view))")
        view.stopFollowing()
    }

    /// "/" lists the skills, then the commands, as typed; ⏎ puts "/name " in the field; Skills is
    /// not drawn before the session item, and opens the list whole; Escape closes it.
    @Test func slashListsTheSkillsAndPutsOneInTheField() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 2)
        let view = try await Self.pane(desk, to: 2)
        view.composer.text = "/"
        #expect(view.skills.isHidden && view.composer.skills.isHidden, "skills before the session item")
        try desk.append("session", to: Self.six, ["skills": ["code-review", "simplify"], "commands": ["code-review", "simplify", "compact"]])
        #expect(await RunnerTabTests.until { view.conversation.model.session != nil })
        view.layoutSubtreeIfNeeded()
        #expect(!view.composer.skills.isHidden && !view.skills.isHidden && view.skills.listed.map(\.name) == ["code-review", "simplify", "compact"])
        view.composer.text = "/re"
        #expect(view.skills.listed.map(\.name) == ["code-review"])
        #expect(view.composer.textView(view.composer.field, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(view.composer.text == "/code-review " && view.skills.isHidden && view.conversation.model.sending.isEmpty)
        view.composer.text = "the berths"
        view.composer.skillsPressed()
        #expect(!view.skills.isHidden && view.skills.listed.count == 3)
        _ = view.composer.textView(view.composer.field, doCommandBy: #selector(NSResponder.moveDown(_:)))
        _ = view.composer.textView(view.composer.field, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(view.composer.text == "/simplify the berths")
        view.composer.skillsPressed()
        #expect(view.composer.textView(view.composer.field, doCommandBy: #selector(NSResponder.cancelOperation(_:))) && view.skills.isHidden)
        #expect(!view.composer.textView(view.composer.field, doCommandBy: #selector(NSResponder.moveDown(_:))), "the arrows went to a hidden list")
        view.stopFollowing()
    }

    /// A failed turn is a card with its words and its login's outcome; Try Again sends the message
    /// before it again, and goes once a turn is open.
    @Test func aFailedTurnIsACardWhoseTryAgainSendsAgain() async throws {
        let desk = try ChatDesk()
        for (type, fields) in [("message", ["text": "Fix the berths"]), ("retrying", [:]), ("failed", ["login": ["type": "limited", "resets": "15:00 UTC"]]), ("turn_ended", [:])] as [(String, [String: any Sendable])] {
            try desk.append(type, to: Self.six, fields)
        }
        let view = try await Self.pane(desk, to: 4)
        let card = try #require(view.rows.live.values.compactMap { $0 as? FailedCard }.first)
        #expect(card.parts.map { ChatPaneTests.words(in: $0) } == ["Your login was refused.", "The login is out of quota until 15:00 UTC."])
        #expect(Self.titles(card.foot.buttons) == ["Try Again"] && Self.lines(view).count == 1)
        view.composer.text = "half typed"
        card.tryAgain()
        #expect(await RunnerTabTests.until { desk.requests.contains { $0.path.hasSuffix("/messages") } })
        #expect(view.composer.text == "half typed")
        #expect(await RunnerTabTests.until { card.foot.buttons.isEmpty }, "Try Again stayed while a turn was open")
        view.stopFollowing()
    }
}
