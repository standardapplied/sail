import AppKit
import Foundation
import SailAPI
import SailChat
@testable import SailControls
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
    static func pane(_ transport: any Transport, to seq: Int64, look: Look = .light, width: Double = 900, height: Double = 2000) async throws -> ChatPane {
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
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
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

    /// The disclosure of what Always Allow keeps on `card`, opened.
    static func opened(_ card: RequestCard) throws -> MessageText {
        let always = try #require(card.always, "no disclosure of what Always Allow keeps")
        always.onToggle()
        return try #require(card.parts.compactMap { $0 as? MessageText }.first { !$0.isHidden && $0.string.hasPrefix("Allow") })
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
    /// mono, and one quiet line that opens every sentence Always Allow keeps in place, its code plain
    /// secondary mono; Allow the one primary, Always Allow only where offered, Don't Allow at the
    /// end; nothing invented where the harness gave no reason. While it waits the composer says its
    /// words tell the agent what to do instead, and its Send is secondary.
    @Test(arguments: [Look.light, Look.dark]) func aPermissionCardSaysWhatTheAgentWantsToDo(look: Look) async throws {
        let view = try await Self.pane(try ChatDesk("chat-items-answered", through: 6), to: 6, look: look)
        let card = try #require(Self.cards(view).first)
        #expect(card.eyebrow.stringValue == "NEEDS YOU · CLAUDE CODE WANTS TO RUN A COMMAND")
        let words = card.parts.filter { !$0.isHidden }.map { ChatPaneTests.words(in: $0) }
        #expect(words == ["Create empty always.txt file", "touch always.txt", ChatWords.alwaysKeeps], "\(words)")
        let always = try Self.opened(card)
        #expect(always.string.hasPrefix("Allow this exact command: touch always.txt, also when") && always.string.hasSuffix("It stays for the rest of this chat."))
        let code = (always.string as NSString).range(of: "touch always.txt")
        #expect(always.textStorage?.attribute(InlineCode.wash, at: code.location, effectiveRange: nil) == nil, "the kept words' code is a chip")
        #expect((always.textStorage?.attribute(.font, at: code.location, effectiveRange: nil) as? NSFont)?.isFixedPitch == true)
        #expect(always.textStorage?.attribute(.foregroundColor, at: code.location, effectiveRange: nil) as? NSColor == NSColor(look.textSecondary))
        try #require(card.always).onToggle()
        #expect(card.parts.filter { !$0.isHidden }.count == 3, "the kept words did not close")
        #expect(view.composer.send.kind == .secondary, "two primaries while the card waits")
        #expect(Self.titles(card.foot.leading) == ["Allow", "Always Allow"] && Self.titles(card.foot.trailing) == ["Don’t Allow"])
        #expect(card.foot.buttons.filter { $0.kind == .primary }.map(\.title) == ["Allow"] && !card.foot.buttons.contains { $0.isDefault })
        #expect(view.composer.placeholder.stringValue == "Or tell Claude Code what to do instead")
        card.pressed(try #require(card.foot.buttons.first { $0.title == "Always Allow" }))
        #expect(await RunnerTabTests.until { Self.cards(view).isEmpty }, "Always Allow with its words closed did not answer")
        view.composer.text = "Go on"
        #expect(view.composer.send.kind == .primary, "Send stayed secondary with words to send and no card waiting")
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
        ("chat-request-allowed", Int64(8), Press.button("Allow"), "Create probe-c.txt via xargs touch · Allowed"),
        ("chat-request-allowed-always", 6, .button("Always Allow"), "Create empty always.txt file · Always allowed"),
        ("chat-request-denied", 4, .words("use the existing spinner instead", button: "Don’t Allow"), "Write twice to twice.txt via printf · Not allowed: use the existing spinner instead"),
        ("chat-question-answered", 12, .question, "Colors: Red, Blue · Size: teal, but only on weekends"),
        ("chat-plan-approved", 14, .button("Approve"), "Plan approved"),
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
            #expect(!other.isBordered && !other.isBezeled && !other.drawsBackground, "Other's field is a box in its row")
            other.stringValue = "teal, but only on weekends"
            card.choices[6].controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: other))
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
        #expect(await RunnerTabTests.until { Self.lines(view).last == "Create probe-c.txt via xargs touch · Allowed" }, "\(Self.lines(view))")
        view.stopFollowing()
    }

    /// A denial's words not taken come back only into an empty field: words typed while it was
    /// sent stay.
    @Test func aRefusedDenialsWordsNeverReplaceWordsTypedSince() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 10), gate = HoldingDesk(desk, holding: "/requests/\(Self.ids.stamp)")
        desk.refuse(.answer, as: "refusal-chat-request-withdrawn")
        let view = try await Self.pane(gate, to: 10)
        let card = try #require(Self.cards(view).first)
        view.composer.text = "not now"
        card.pressed(try #require(card.foot.buttons.first { $0.title == "Don’t Allow" }))
        await gate.holding()
        view.composer.text = "something else"
        gate.release()
        #expect(await RunnerTabTests.until { Self.cards(view).first?.refusal?.isHidden == false })
        #expect(view.composer.text == "something else", "the denial's words replaced words typed since: \(view.composer.text)")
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
        #expect(shown.foot.isHidden == closes && shown.refusal?.isHidden == false && !shown.subviews.contains { $0 is StateGlyph })
        #expect(await RunnerTabTests.until { view.composer.text == "not now" }, "the words of a denial not taken did not come back")
        view.stopFollowing()
    }

    /// A request this app cannot read is one line, in words alone: "Needs you" in crimson, then
    /// what it is in the secondary ink, and no mark before it, in both looks.
    @Test(arguments: [Look.light, Look.dark]) func aRequestThisAppCannotReadSaysItNeedsYouInWords(look: Look) async throws {
        let desk = try ChatDesk("chat-items-answered", through: 11)
        let seq = try desk.append("permission", to: Self.six, ["id": 1])
        let view = try await Self.pane(desk, to: seq, look: look)
        let row = try #require(view.rows.live.values.compactMap { $0 as? LineRow }.first { $0.text.string.hasPrefix("Needs you") }, "the lines say \(Self.lines(view))")
        let said = try #require(row.text.textStorage)
        #expect(Self.cards(view).isEmpty && said.string == "Needs you · A request this app cannot read")
        let needs = said.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let rest = said.attribute(.foregroundColor, at: said.length - 1, effectiveRange: nil) as? NSColor
        #expect(needs == NSColor(look.error) && rest == NSColor(look.textSecondary))
        #expect(!row.subviews.contains { $0 is StateGlyph })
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
        #expect(await RunnerTabTests.until { Self.lines(view).last == "Run the tests · Not allowed" && Self.cards(view).count == 1 }, "\(Self.lines(view))")
        try desk.append("answered", to: Self.six, ["request": Self.ids.stamp, "decision": "allow", "by": "dana"])
        #expect(await RunnerTabTests.until { Self.lines(view).suffix(2) == ["Write current date into stamp.txt · Allowed · dana on another Mac", "Run the tests · Not allowed"] }, "\(Self.lines(view))")
        try desk.append("permission", to: Self.six, ["id": "req-9"])
        try desk.append("withdrawn", to: Self.six, ["id": "req-9"])
        #expect(await RunnerTabTests.until { Self.lines(view).last == "Run the tests · Claude Code no longer waits for this" }, "\(Self.lines(view))")
        view.layoutSubtreeIfNeeded()
        let folds = view.rows.live.sorted { $0.key < $1.key }.compactMap { $0.value as? LineRow }.suffix(3)
        let text = try #require(folds.last?.text.textStorage), asked = ("Run the tests" as NSString).length
        #expect(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor(Look.light.textSecondary) && text.attribute(.foregroundColor, at: asked + 3, effectiveRange: nil) as? NSColor == NSColor(Look.light.textTertiary), "a fold's words and outcome are one ink")
        let tops = folds.map { Double($0.frame.minY) }
        #expect(zip(tops, tops.dropFirst()).allSatisfy { $1 - $0 == ToolRow.height + ConversationMeasure.listedGap }, "folds are not at the tool rows' pitch: \(tops)")
        view.stopFollowing()
    }

    /// The longest Always Allow sentence of the goldens, opened, wraps whole, never cut, at the least
    /// window, at 380 pt and at 520 pt, and the card's buttons stay inside it; its eyebrow, the one
    /// eyebrow style at its own tracking, says who asks and what for at every one of them: on one
    /// line at 520 pt, on two where one does not hold it, and short only where two do not (4o).
    @Test(arguments: [520.0, 416, 380]) func theLongestAlwaysSentenceWrapsWhole(width: Double) async throws {
        #expect(width == 380 || width == 520 || width == Double(ShellApp.leastFrame.width) - Rail.width - 4, "416 pt is no longer the least window's chat")
        let view = try await Self.pane(try ChatDesk("chat-items-answered", through: 6), to: 6, width: width)
        let card = try #require(Self.cards(view).first)
        let always = try Self.opened(card)
        view.layoutSubtreeIfNeeded()
        let layout = try #require(always.layoutManager), container = try #require(always.textContainer)
        layout.ensureLayout(for: container)
        let glyphs = layout.glyphRange(for: container), used = layout.usedRect(for: container)
        #expect(layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).length == (always.string as NSString).length)
        #expect(Double(used.height) <= Double(always.frame.height) + 0.5 && used.width <= always.frame.width + 0.5, "the sentence is cut: \(used) in \(always.frame)")
        #expect(card.bounds.contains(always.frame) && card.foot.buttons.allSatisfy { card.foot.bounds.contains($0.alignmentRect(forFrame: $0.frame)) })
        let eyebrow = card.eyebrow, whole = "NEEDS YOU · CLAUDE CODE WANTS TO RUN A COMMAND"
        let line = Double(Draw.eyebrow("M", mono: try LabelFont(directory: LookTests.fonts), ink: Look.light.textTertiary).size().height), lines = width < 520 ? 2.0 : 1
        let room = NSSize(width: Double(eyebrow.frame.width) - 2 * NSTextField.labelPadding, height: .greatestFiniteMagnitude)
        let drawn = eyebrow.attributedStringValue.boundingRect(with: room, options: .usesLineFragmentOrigin)
        #expect(eyebrow.stringValue == whole, "the eyebrow lost words at \(width) pt: \(eyebrow.stringValue)")
        #expect(abs(Double(drawn.height) - lines * line) <= 0.5 && Double(drawn.height) <= Double(eyebrow.frame.height) && Double(drawn.width) <= Double(room.width) + 0.5, "the eyebrow is not whole on \(lines) lines: \(drawn) in \(eyebrow.frame)")
        #expect(card.top == 10 + Double(eyebrow.frame.height) + 6 && card.parts.filter { !$0.isHidden }.allSatisfy { Double($0.frame.minY) >= Double(eyebrow.frame.maxY) }, "the card's parts stand under its eyebrow")
        card.frame.size.height = card.fit(140)
        #expect(eyebrow.stringValue == "NEEDS YOU" && Double(eyebrow.frame.height) == line, "a 140 pt card's eyebrow is not short on one line: \(eyebrow.stringValue)")
        card.foot.layoutSubtreeIfNeeded()
        let boxes = card.foot.buttons.map { $0.alignmentRect(forFrame: $0.frame) }
        #expect(boxes.allSatisfy { card.foot.bounds.contains($0) }, "a button runs out of a 140 pt card: \(boxes) in \(card.foot.bounds)")
        #expect(zip(boxes, boxes.dropFirst()).allSatisfy { !$0.intersects($1) }, "buttons overlap in a 140 pt card: \(boxes)")
        view.stopFollowing()
    }

    /// A desk on chat six through seq 11 and then `count` messages: more than a 684 pt pane shows.
    static func long(_ count: Int = 30) throws -> ChatDesk {
        let desk = try ChatDesk("chat-items-answered", through: 11)
        for index in 1 ... count {
            try desk.append("message", to: six, ["text": "Message \(index), long enough to take a line or two in the column."])
        }
        return desk
    }

    /// Two questions of five choices with what each means: taller than a 684 pt pane shows.
    static func tall(_ id: String) -> [String: any Sendable] {
        func asked(_ question: String, _ header: String, multiple: Bool, _ choices: [(String, String)]) -> [String: any Sendable] {
            ["question": question, "header": header, "multi_select": multiple, "clipped": false, "choices": choices.map { ["label": $0.0, "about": $0.1, "clipped": false] as [String: any Sendable] }]
        }
        return ["id": id, "call": "toolu_\(id)", "questions": [
            asked("Which colors should the pier signs use?", "Colors", multiple: true, [("Red", "As the harbor office’s signs"), ("Blue", "As the harbor map"), ("Green", "As the berth markers")]),
            asked("Which size?", "Size", multiple: false, [("Small", "Fits on a phone"), ("Large", "Fills the welcome page")]),
        ]]
    }

    static func inSight(_ part: NSView, of view: ChatPane) -> Bool {
        view.rows.scroll.contentView.bounds.contains(part.convert(part.bounds, to: view.rows.document))
    }

    /// `part` is clear of Jump to Latest: the pill is hidden or does not meet it.
    static func clearOfJump(_ part: NSView, of view: ChatPane) -> Bool {
        view.rows.jump.isHidden || !part.convert(part.bounds, to: view.rows).intersects(view.rows.jump.frame)
    }

    static func atBottom(_ view: ChatPane) -> Bool {
        abs(Double(view.rows.scroll.contentView.bounds.maxY) - Double(view.rows.document.frame.height)) < 1
    }

    /// A card taller than what is in sight lands once with its top in sight and the pane follows the
    /// bottom no more; the person scrolled down to Answer stays there through a draw, a change of
    /// look and a narrower window; a request after it that fits lands at the bottom as before; and
    /// scrolled up elsewhere, the person stays where they are.
    @Test func aTallCardLandsOnceWithItsTopInSight() async throws {
        let desk = try Self.long()
        let view = try await Self.pane(desk, to: 41, height: 684 - WorkbenchBar.height)
        let clip = view.rows.scroll.contentView
        #expect(view.rows.pinned && Self.atBottom(view))
        try desk.append("question", to: Self.six, Self.tall("q-1"))
        #expect(await RunnerTabTests.until { Self.cards(view).count == 1 })
        let card = try #require(Self.cards(view).first)
        try #require(card.frame.height > clip.bounds.height, "the card fits: \(card.frame.height) pt in \(clip.bounds.height)")
        #expect(Self.inSight(card.eyebrow, of: view) && !view.rows.pinned && !view.rows.jump.isHidden, "the card landed with its eyebrow out of sight")
        clip.scroll(to: NSPoint(x: 0, y: Double(view.rows.document.frame.height) - Double(clip.bounds.height)))
        view.rows.scroll.reflectScrolledClipView(clip)
        try desk.append("mode_changed", to: Self.six, ["mode": "plan"])
        #expect(await RunnerTabTests.until { view.conversation.model.mode == "plan" && !view.drawPending })
        view.paint(.dark)
        view.frame.size.width = 700
        view.layoutSubtreeIfNeeded()
        #expect(view.rows.pinned && Self.atBottom(view), "the card took the person back to its top")
        try desk.append("permission", to: Self.six)
        #expect(await RunnerTabTests.until { Self.cards(view).count == 2 })
        view.layoutSubtreeIfNeeded()
        let fits = try #require(Self.cards(view).last)
        #expect(view.rows.pinned && Self.atBottom(view) && Self.inSight(fits, of: view), "a card that fits did not land at the bottom")
        clip.scroll(to: NSPoint(x: 0, y: 300))
        view.rows.scroll.reflectScrolledClipView(clip)
        let shown = Double(clip.bounds.minY)
        try desk.append("question", to: Self.six, Self.tall("q-2"))
        #expect(await RunnerTabTests.until { view.conversation.model.held.count == 3 && !view.drawPending })
        view.layoutSubtreeIfNeeded()
        #expect(abs(Double(clip.bounds.minY) - shown) < 1 && !view.rows.pinned, "a card moved the person scrolled up from \(shown) to \(clip.bounds.minY)")
        view.stopFollowing()
    }

    static let keeps: [String: any Sendable] = ["words": "Run the berth tests", "always": [["words": ["Allow any command that starts with `./gradlew test`, from now on, for every Claude Code chat and terminal in this workspace (kept in the workspace’s .claude/settings.local.json)."]]]]

    /// Where `line` is on screen, in the conversation's own points.
    static func onScreen(_ line: NSView, in view: ChatPane) -> Double {
        Double(line.convert(line.bounds, to: view.rows).minY)
    }

    /// Opening what Always Allow keeps on the card at the bottom, the card's buttons stay in sight:
    /// it grows upward and the pane goes on following the bottom, no Jump to Latest over the words;
    /// closing it puts the line back.
    @Test func whatAlwaysAllowKeepsOpensWithTheButtonsInSight() async throws {
        let desk = try Self.long()
        try desk.append("permission", to: Self.six, Self.keeps)
        let view = try await Self.pane(desk, to: 42, height: 684)
        let card = try #require(Self.cards(view).first), line = try #require(card.always)
        #expect(view.rows.pinned && Self.inSight(card.foot, of: view))
        let at = Self.onScreen(line, in: view)
        let words = try Self.opened(card)
        view.layoutSubtreeIfNeeded()
        #expect(Self.inSight(card.foot, of: view) && view.rows.pinned && view.rows.jump.isHidden, "the buttons left sight, or Jump to Latest came, as the words opened")
        #expect(Self.onScreen(line, in: view) < at - 1 && words.frame.minY >= line.frame.maxY)
        line.onToggle()
        view.layoutSubtreeIfNeeded()
        #expect(abs(Self.onScreen(line, in: view) - at) < 1 && view.rows.pinned && view.rows.jump.isHidden, "closing did not put the line back")
        view.stopFollowing()
    }

    /// Where the opened card fits with its line in place, as on a card scrolled up to with rows
    /// under it, the line stays where it is on screen and the words open under it; closing too.
    /// Where it does not, the buttons stay in sight and the line moves up; with the buttons out of
    /// sight before, the line stays.
    @Test func whatAlwaysAllowKeepsOpensUnderItsLineWhereItFits() async throws {
        let desk = try Self.long()
        try desk.append("permission", to: Self.six, Self.keeps)
        for index in 1 ... 8 {
            try desk.append("message", to: Self.six, ["text": "After \(index), long enough to take a line or two in the column."])
        }
        let view = try await Self.pane(desk, to: 50, height: 684)
        let clip = view.rows.scroll.contentView
        let card = try #require(view.rows.live.values.compactMap { $0 as? RequestCard }.first)
        clip.scroll(to: NSPoint(x: 0, y: Double(card.frame.minY) - 40))
        view.rows.scroll.reflectScrolledClipView(clip)
        view.layoutSubtreeIfNeeded()
        let line = try #require(card.always), at = Self.onScreen(line, in: view)
        let words = try Self.opened(card)
        view.layoutSubtreeIfNeeded()
        #expect(abs(Self.onScreen(line, in: view) - at) < 1 && words.frame.minY >= line.frame.maxY, "the line moved from \(at) to \(Self.onScreen(line, in: view)) as it opened")
        #expect(Self.inSight(card.foot, of: view))
        line.onToggle()
        view.layoutSubtreeIfNeeded()
        #expect(abs(Self.onScreen(line, in: view) - at) < 1, "the line moved as it closed")
        func scroll(roomUnderTheFoot room: Double) {
            clip.scroll(to: NSPoint(x: 0, y: Double(card.frame.maxY) - Double(clip.bounds.height) + room))
            view.rows.scroll.reflectScrolledClipView(clip)
            view.layoutSubtreeIfNeeded()
        }
        scroll(roomUnderTheFoot: 10)
        let near = Self.onScreen(line, in: view)
        line.onToggle()
        view.layoutSubtreeIfNeeded()
        #expect(Self.inSight(card.foot, of: view) && Self.onScreen(line, in: view) < near - 1, "where the words do not fit under the line, the buttons left sight")
        #expect(Self.clearOfJump(card.foot, of: view), "the buttons came to rest under Jump to Latest")
        line.onToggle()
        scroll(roomUnderTheFoot: -40)
        let low = Self.onScreen(line, in: view)
        try #require(Self.inSight(line, of: view) && !Self.inSight(card.foot, of: view))
        line.onToggle()
        view.layoutSubtreeIfNeeded()
        #expect(abs(Self.onScreen(line, in: view) - low) < 1, "a foot out of sight before was pulled into sight")
        view.stopFollowing()
    }

    /// Opening what Always Allow keeps on a card followed at the bottom with a row under it, at a
    /// wide window and at the least window's width: the buttons stay in sight, clear of Jump to Latest.
    @Test(arguments: [900.0, 416]) func whatAlwaysAllowKeepsOpensClearOfJumpToLatestOverARowUnder(width: Double) async throws {
        let desk = try Self.long()
        try desk.append("permission", to: Self.six, Self.keeps)
        try desk.append("message", to: Self.six, ["text": "After it, long enough to take a line or two in the column."])
        let view = try await Self.pane(desk, to: 43, width: width, height: 684)
        let card = try #require(Self.cards(view).first)
        #expect(view.rows.pinned && Self.inSight(card.foot, of: view))
        _ = try Self.opened(card)
        view.layoutSubtreeIfNeeded()
        #expect(Self.inSight(card.foot, of: view) && Self.clearOfJump(card.foot, of: view), "the buttons came to rest under Jump to Latest")
        view.stopFollowing()
    }

    /// In a conversation shorter than the pane, its rows at its foot (1a), the opened card grows
    /// upward with its buttons where they were, following the bottom; closing puts the line back.
    @Test func whatAlwaysAllowKeepsOpensUpwardInAShortConversation() async throws {
        let view = try await Self.pane(try ChatDesk("chat-items-answered", through: 6), to: 6, height: 684)
        let card = try #require(Self.cards(view).first), line = try #require(card.always)
        let foot = Self.onScreen(card.foot, in: view), at = Self.onScreen(line, in: view)
        try #require(Double(view.rows.document.frame.height) <= Double(view.rows.scroll.contentView.bounds.height) + 1, "the conversation fills the pane")
        _ = try Self.opened(card)
        view.layoutSubtreeIfNeeded()
        #expect(abs(Self.onScreen(card.foot, in: view) - foot) < 1 && Self.onScreen(line, in: view) < at - 1 && view.rows.pinned && view.rows.jump.isHidden)
        line.onToggle()
        view.layoutSubtreeIfNeeded()
        #expect(abs(Self.onScreen(line, in: view) - at) < 1 && view.rows.pinned)
        view.stopFollowing()
    }

    /// A change of look keeps the keys where they were: in Other's field of the card made again,
    /// after its words, not over them; or in the composer; also while the window is not key.
    @Test func aChangeOfLookKeepsTheKeysWhereTheyWere() async throws {
        let view = try await Self.pane(try ChatDesk("chat-items-answered", through: 12), to: 12)
        let window = KeyWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        view.layoutSubtreeIfNeeded()
        let card = try #require(Self.cards(view).first), other = try #require(card.choices[3].field)
        window.makeFirstResponder(other)
        other.stringValue = "teal"
        card.choices[3].controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: other))
        view.paint(.dark)
        let again = try #require(Self.cards(view).first), field = try #require(again.choices[3].field)
        #expect(again !== card && field.stringValue == "teal" && KeyHolder.holds(field), "the card made again did not take the keys back")
        #expect(field.currentEditor()?.selectedRange == NSRange(location: 4, length: 0), "the words came back selected, for the next key to replace")
        window.makeFirstResponder(view.composer.field)
        view.paint(.light)
        #expect(view.holdsKeys, "the composer lost the keys to a change of look")
        window.key = false
        view.paint(.dark)
        let composerHolds = KeyHolder.isFirst(view.composer.field)
        #expect(composerHolds, "the composer lost the keys to a change of look while the window was not key")
        let unkeyed = try #require(Self.cards(view).first?.choices[3].field)
        window.makeFirstResponder(unkeyed)
        view.paint(.light)
        let back = try #require(Self.cards(view).first?.choices[3].field)
        #expect(back !== unkeyed && KeyHolder.isFirst(back), "Other's field lost the keys to a change of look while the window was not key")
        view.stopFollowing()
    }

    /// A card holding the keys that folds, withdrawn or answered on another Mac, gives them to the
    /// composer, so what is typed next is in the composer, never lost: Other's field typed into, a
    /// permission's words selected.
    @Test(arguments: [
        (Int64(12), "withdrawn", ["id": "00000000-0000-7000-8000-000000000012"]),
        (10, "answered", ["request": "00000000-0000-7000-8000-000000000011", "decision": "allow", "by": "dana"]),
    ])
    func aFoldedCardGivesItsKeysToTheComposer(seq: Int64, outcome: String, fields: [String: String]) async throws {
        let desk = try ChatDesk("chat-items-answered", through: seq)
        let view = try await Self.pane(desk, to: seq)
        let window = KeyWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        view.layoutSubtreeIfNeeded()
        let card = try #require(Self.cards(view).first)
        if let other = card.choices.compactMap(\.field).first {
            window.makeFirstResponder(other)
            try Self.typed("teal", in: window)
            #expect(other.stringValue == "teal", "the keys typed did not reach Other's field: \(other.stringValue)")
        } else {
            window.makeFirstResponder(try #require(card.parts.compactMap { $0 as? MessageText }.first))
        }
        try desk.append(outcome, to: Self.six, fields)
        try #require(await RunnerTabTests.until { Self.cards(view).isEmpty }, "the card did not fold")
        try Self.typed("next", in: window)
        #expect(view.composer.text == "next" && view.holdsKeys, "the keys the folded card held went nowhere: the composer holds “\(view.composer.text)”")
        view.stopFollowing()
    }

    /// A question card made again, as a change of look makes it, shows what was chosen: the chosen
    /// answer on the chosen tile with no edge, only its mark (a checked control) in the accent.
    @Test func aCardMadeAgainShowsWhatWasChosen() async throws {
        let view = try await Self.pane(try ChatDesk("chat-items-answered", through: 12), to: 12)
        let card = try #require(Self.cards(view).first)
        try #require(card.choices.count == 7)
        card.choices[1].onChoose()
        #expect(view.composer.send.kind == .secondary, "Queue is a second primary under the card's Answer")
        view.paint(.dark)
        view.layoutSubtreeIfNeeded()
        let again = try #require(Self.cards(view).first)
        #expect(again !== card && again.choices[1].chosen && !again.choices[0].chosen)
        #expect(again.choices.allSatisfy { ($0.layer?.borderWidth ?? 0) == 0 }, "a choice is boxed")
        let chosen = again.choices[1]
        #expect(chosen.fill == Look.dark.fillChosen && chosen.layer?.backgroundColor == NSColor(Look.dark.fillChosen).cgColor, "the chosen answer stands on \(String(describing: chosen.fill))")
        let scale = 2.0, image = try FilesChangeTests.drawn(chosen, scale: scale)
        var inMark = 0, elsewhere = 0
        for x in 0 ..< image.pixelsWide {
            for y in 0 ..< image.pixelsHigh {
                guard let pixel = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), pixel.alphaComponent > 0.3,
                      pixel.redComponent - pixel.greenComponent > 0.25 && pixel.redComponent - pixel.blueComponent > 0.3 else { continue }
                if Double(x) / scale <= ChoiceRow.pad + ChoiceRow.mark + 1 { inMark += 1 } else { elsewhere += 1 }
            }
        }
        #expect(inMark > 0 && elsewhere == 0, "the chosen answer: \(inMark) accent pixels in its mark, \(elsewhere) elsewhere")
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
        let opened = try ChatDesk("chat-items-answered", through: 6)
        let always = try await Self.pane(opened, to: 6)
        _ = try Self.opened(try #require(Self.cards(always).first))
        always.paint(.dark)
        always.layoutSubtreeIfNeeded()
        #expect(Self.cards(always).first?.parts.contains { ($0 as? MessageText)?.string.hasPrefix("Allow") == true && !$0.isHidden } == true, "the kept words closed when the card was made again")
        always.stopFollowing()
        view.stopFollowing()
    }

    /// "/" lists the skills as typed, and no other command, in the chat box's picker 4 pt over the
    /// box, the keys left in the field; ⏎ puts "/name " in the field; nothing is listed before the
    /// session item; Escape closes it until the draft changes; the foot holds no Skills button. A
    /// command that is no skill lists nothing, and ⏎ leaves it in the box, said and not sent.
    @Test func slashListsTheSkillsAndPutsOneInTheField() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 2)
        let view = try await Self.pane(desk, to: 2, height: 684)
        let window = Self.window(holding: view)
        defer { window.orderOut(nil) }
        let picker = view.picker, list = picker.list, field = view.composer.field
        picker.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        window.makeFirstResponder(field)
        view.composer.text = "/"
        #expect(!picker.isOpen, "skills before the session item")
        try desk.append("session", to: Self.six, ["skills": ["code-review", "simplify"], "commands": ["code-review", "simplify", "compact"]])
        #expect(await RunnerTabTests.until { picker.isOpen }, "the session's skills were not listed under the / already typed")
        view.layoutSubtreeIfNeeded()
        #expect(list.words == ["SKILLS", "/code-review", "/simplify"] && picker.anchor === view.composer.box && KeyHolder.isFirst(field) && list.highlighted == 0)
        let box = picker.popover.frame, chat = window.convertToScreen(view.composer.box.convert(view.composer.box.bounds, to: nil))
        #expect(near(box.minY, chat.maxY + Picker.gap) && near(box.minX, chat.minX), "the list \(box) does not hang over the chat box \(chat)")
        let foot = view.composer.box.subviews.compactMap { $0 as? SailButton }.filter { !$0.isHidden }.map(\.title)
        #expect(foot.first == view.composer.mode.button.title && foot.dropFirst().allSatisfy(["Stop", "Send", "Queue"].contains), "the chat box's foot holds \(foot)")
        view.composer.text = "/re"
        #expect(list.words == ["SKILLS", "/code-review"])
        field.setMarkedText("べ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!view.composer.textView(field, doCommandBy: #selector(NSResponder.insertNewline(_:))) && picker.isOpen, "⏎ was taken from the input method by the list")
        field.unmarkText()
        view.composer.text = "/re"
        #expect(view.composer.textView(field, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(view.composer.text == "/code-review " && !picker.isOpen && view.conversation.model.sending.isEmpty)
        view.composer.text = "/"
        _ = view.composer.textView(field, doCommandBy: #selector(NSResponder.moveDown(_:)))
        _ = view.composer.textView(field, doCommandBy: #selector(NSResponder.insertTab(_:)))
        #expect(view.composer.text == "/simplify " && KeyHolder.isFirst(field))
        view.composer.text = "/co"
        #expect(picker.isOpen && list.words == ["SKILLS", "/code-review"])
        #expect(view.composer.textView(field, doCommandBy: #selector(NSResponder.cancelOperation(_:))) && !picker.isOpen && KeyHolder.isFirst(field), "Escape left the list open or took the keys")
        #expect(!view.composer.textView(field, doCommandBy: #selector(NSResponder.moveDown(_:))), "the arrows went to a closed list")
        view.drawNow()
        #expect(!picker.isOpen && view.composer.text == "/co", "the list Escape closed came back with the draft unchanged")
        view.composer.text = "/cod"
        #expect(picker.isOpen && list.words == ["SKILLS", "/code-review"], "a changed draft did not list again")
        view.composer.text = "/compact"
        #expect(!picker.isOpen, "a command that is no skill is listed")
        #expect(view.composer.textView(field, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(await RunnerTabTests.until { view.conversation.notices == [.refused("/compact is not available in a chat.")] })
        #expect(view.composer.text == "/compact" && !desk.requests.contains { $0.path.hasSuffix("/messages") } && view.conversation.model.sending.isEmpty)
        view.composer.text = "/sim"
        desk.end(Self.six)
        #expect(await RunnerTabTests.until { view.composer.closed }, "the chat did not end")
        #expect(!picker.isOpen, "the list floats over an ended chat")
        view.stopFollowing()
    }

    /// The mode control and "/" open the one picker, one at a time: the modes take it from the /
    /// list, which stays closed until the draft changes; a draft that names a skill takes it back.
    /// Escape gives the keys back to the field. A change of look keeps the / list and closes the
    /// modes; a pane dimmed, hidden or gone closes either.
    @Test func theModesAndTheSlashListAreOnePickerOneAtATime() async throws {
        let desk = try ChatDesk("chat-items"), view = try ChatPaneTests.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        try #require(view.conversation.model.session != nil, "the chat has no session item")
        let window = Self.keyWindow(holding: view)
        defer { window.orderOut(nil) }
        let picker = view.picker, field = view.composer.field, mode = view.composer.mode
        picker.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        window.makeFirstResponder(field)
        view.composer.text = "/"
        try #require(picker.isOpen && picker.anchor === view.composer.box && mode.button.menu == nil)
        Self.press(mode.button)
        #expect(picker.isOpen && picker.anchor === mode.button && picker.list.rows.map(\.content.title) == ["Asks first", "Edits freely", "Plans first"], "the modes did not take the picker: \(picker.list.words)")
        #expect(mode.button.held && !KeyHolder.isFirst(field) && picker.list.highlighted == nil)
        window.firstResponder?.keyDown(with: try NewSessionPanelTests.key(53, "\u{1B}"))
        view.drawNow()
        #expect(!picker.isOpen && !mode.button.held && KeyHolder.isFirst(field) && view.composer.text == "/", "Escape left the modes open, kept the keys or brought the / list back")
        view.composer.text = "/s"
        #expect(picker.isOpen && picker.anchor === view.composer.box)
        Self.press(mode.button)
        view.composer.text = "/si"
        #expect(picker.isOpen && picker.anchor === view.composer.box && !mode.button.held && KeyHolder.isFirst(field) && picker.list.words.first == "SKILLS" && picker.list.words.contains("/simplify"), "the / list did not take the picker back: \(picker.list.words)")
        view.paint(.dark)
        #expect(picker.isOpen && picker.anchor === view.composer.box && picker.look == .dark && picker.list.rows.allSatisfy { $0.look == .dark }, "a change of look lost the / list")
        #expect(KeyHolder.isFirst(view.composer.field) && view.composer.text == "/si")
        Self.press(view.composer.mode.button)
        try #require(picker.anchor === view.composer.mode.button)
        view.paint(.light)
        #expect(!picker.isOpen && KeyHolder.isFirst(view.composer.field) && !view.composer.mode.button.held, "a change of look left the modes open or lost the keys")
        view.composer.text = "/"
        try #require(picker.isOpen)
        view.isDimmed = true
        #expect(!picker.isOpen, "the list floats over a pane another took the keys from")
        view.isDimmed = false
        view.composer.text = "/s"
        try #require(picker.isOpen)
        view.isHidden = true
        #expect(!picker.isOpen, "the list floats over a hidden pane")
        view.isHidden = false
        view.drawNow()
        #expect(!picker.isOpen)
        view.composer.text = "/c"
        try #require(picker.isOpen)
        window.contentView = NSView()
        #expect(!picker.isOpen, "the list floats where its pane was")
        view.stopFollowing()
    }

    /// With the skills list open, ⇧⏎ (a real key) makes a new line as ⌥⏎ does, picking and sending
    /// nothing; ⏎ picks.
    @Test func shiftReturnMakesANewLineOverTheSkillsListAndReturnPicks() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 2)
        let view = try await Self.pane(desk, to: 2)
        try desk.append("session", to: Self.six, ["skills": ["code-review", "simplify"], "commands": ["code-review", "simplify", "compact"]])
        #expect(await RunnerTabTests.until { view.conversation.model.session != nil })
        let window = KeyWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let field = view.composer.field, picker = view.picker
        picker.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        window.makeFirstResponder(field)
        func typed(_ words: String) {
            view.composer.text = words
            field.setSelectedRange(NSRange(location: (words as NSString).length, length: 0))
            view.layoutSubtreeIfNeeded()
        }
        typed("/re")
        #expect(picker.isOpen && picker.list.words == ["SKILLS", "/code-review"], "the list is \(picker.list.words)")
        field.keyDown(with: try NewSessionPanelTests.key(36, "\r", .shift))
        #expect(view.composer.text == "/re\n", "⇧⏎ over the list made \(view.composer.text.debugDescription)")
        #expect(view.conversation.model.sending.isEmpty && !desk.requests.contains { $0.path.hasSuffix("/messages") }, "⇧⏎ over the list sent")
        typed("/re")
        #expect(picker.isOpen)
        field.keyDown(with: try NewSessionPanelTests.key(36, "\r"))
        #expect(view.composer.text == "/code-review " && !picker.isOpen && view.conversation.model.sending.isEmpty, "⏎ over the list made \(view.composer.text.debugDescription)")
        view.stopFollowing()
    }

    /// `view` in a window of its size, on screen, where what a click reaches is asked.
    static func window(holding view: ChatPane) -> NSWindow {
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        view.layoutSubtreeIfNeeded()
        return window
    }

    /// `view` in a window that says it is key, as the person's front window is.
    static func keyWindow(holding view: ChatPane) -> KeyWindow {
        let window = KeyWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        view.layoutSubtreeIfNeeded()
        return window
    }

    /// `button` pressed, as a click, Space or Return presses it.
    static func press(_ button: NSButton) {
        button.sendAction(button.action, to: button.target)
    }

    /// The pointer come onto `view` at `point`, as AppKit tells its ``Hover``.
    static func enter(_ view: NSView, at point: NSPoint) throws {
        let event = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil,
            eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        try #require(Hover.of(view)).mouseEntered(with: event)
    }

    /// A click on `view` at `point`: pressed and let go there.
    static func click(_ view: NSView, at point: NSPoint) throws {
        view.mouseDown(with: try UserMenuTests.mouse(.leftMouseDown, at: point, in: view))
        view.mouseUp(with: try UserMenuTests.mouse(.leftMouseUp, at: point, in: view))
    }

    /// A card that cannot be answered is still: while its answer is sending, and once the server
    /// refused it, a choice under the pointer takes no fill and a click on it changes nothing, so
    /// the card never shows a choice that was not sent.
    @Test func aCardThatCannotBeAnsweredIsStill() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 12), gate = HoldingDesk(desk, holding: "/requests/00000000-0000-7000-8000-000000000012")
        desk.refuse(.answer, as: "refusal-chat-request-withdrawn")
        let view = try await Self.pane(gate, to: 12)
        let window = Self.window(holding: view)
        defer { window.orderOut(nil) }
        let card = try #require(Self.cards(view).first)
        try #require(card.choices.count == 7)
        let at = NSPoint(x: 20, y: card.choices[1].bounds.midY)
        try Self.click(card.choices[0], at: at)
        try Self.click(card.choices[4], at: at)
        try #require(card.choices[0].chosen && card.choices[4].chosen)
        let answer = try #require(card.foot.buttons.first { $0.title == "Answer" })
        card.pressed(answer)
        await gate.holding()
        try #require(await RunnerTabTests.until { answer.held && !view.drawPending }, "the card never drew its answer sending")
        for state in ["sending", "refused"] {
            let shown = try #require(Self.cards(view).first), blue = shown.choices[1]
            try Self.enter(blue, at: at)
            try #require(Hover.of(blue)?.inside == true, "the pointer did not reach the choice")
            #expect(blue.fill == nil, "a choice on a card \(state) lit under the pointer")
            try Self.click(blue, at: at)
            #expect(!blue.chosen && shown.choices[0].chosen, "a click on a card \(state) changed its choices")
            #expect(shown.choices[3].field?.isEnabled == false, "Other's words take keys on a card \(state)")
            guard state == "sending" else { continue }
            gate.release()
            #expect(await RunnerTabTests.until { Self.cards(view).first?.refusal?.isHidden == false }, "the answer was not refused")
        }
        view.stopFollowing()
    }

    /// One question of two choices: a card that fits a 684 pt pane.
    static let small: [String: any Sendable] = ["id": "q-s", "call": "toolu_q-s", "questions": [[
        "question": "Which size?", "header": "Size", "multi_select": false, "clipped": false,
        "choices": [["label": "Small", "about": "Fits on a phone", "clipped": false] as [String: any Sendable], ["label": "Large", "about": "Fills the welcome page", "clipped": false]],
    ] as [String: any Sendable]]]

    /// Two questions worded the same cannot both be answered: Answer stays off with every choice
    /// made, and the card says why where a refusal would.
    @Test func aCardOfTwoQuestionsWordedTheSameSaysItCannotBeAnswered() async throws {
        let desk = try Self.long(1)
        let twice = (Self.small["questions"] as? [[String: any Sendable]] ?? []) + (Self.small["questions"] as? [[String: any Sendable]] ?? [])
        try desk.append("question", to: Self.six, ["id": "q-t", "call": "toolu_q-t", "questions": twice])
        let view = try await Self.pane(desk, to: 13)
        let card = try #require(Self.cards(view).first), answer = try #require(card.foot.buttons.first { $0.title == "Answer" })
        card.choices[0].onChoose()
        card.choices[3].onChoose()
        #expect(!answer.isEnabled && card.refusal?.isHidden == false && card.refusal?.string == ChatWords.repeatedQuestions)
        view.stopFollowing()
    }

    /// A choice the pointer rests on goes dark as the conversation moves it away, following the
    /// text that comes after its card, and lights as it is scrolled back under the pointer: the
    /// pointer never moved.
    @Test func aChoiceUnderAStillPointerFollowsTheConversationsScrolls() async throws {
        let desk = try Self.long()
        try desk.append("question", to: Self.six, Self.small)
        let view = try await Self.pane(desk, to: 42, height: 684)
        let window = Self.window(holding: view)
        defer { window.orderOut(nil) }
        let choice = try #require(Self.cards(view).first?.choices.first), resting = NSPoint(x: 20, y: choice.bounds.midY)
        try #require(view.rows.pinned && Self.inSight(choice, of: view))
        let at = choice.convert(resting, to: nil)
        view.rows.pointer = { at }
        try Self.enter(choice, at: resting)
        try #require(choice.fill == view.look.fillHover)
        let clip = view.rows.scroll.contentView, shown = clip.bounds.origin
        for index in 1 ... 3 {
            try desk.append("message", to: Self.six, ["text": "Streamed \(index), long enough to take a line or two in the column."])
        }
        #expect(await RunnerTabTests.until { view.conversation.model.last >= 45 && !view.drawPending })
        view.layoutSubtreeIfNeeded()
        try #require(Double(clip.bounds.minY) > Double(shown.y) + 1, "the conversation did not follow the text")
        #expect(choice.fill == nil, "the choice moved from under the pointer kept its hover")
        clip.scroll(to: shown)
        view.rows.scroll.reflectScrolledClipView(clip)
        #expect(choice.fill == view.look.fillHover, "the choice scrolled back under the pointer stayed dark")
        view.stopFollowing()
    }

    /// A choice the pointer rests on goes dark as the / list floats up over it, and lights again
    /// as the list goes: the pointer never moved.
    @Test func theSlashListOverAChoiceUnderAStillPointerPutsItOut() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 11)
        try desk.append("session", to: Self.six, ["skills": ["code-review", "simplify", "verify", "debug", "dataviz", "design", "loop", "schedule", "batch", "run", "review"], "commands": ["compact"]])
        try desk.append("question", to: Self.six, Self.small)
        let view = try await Self.pane(desk, to: 13, height: 684)
        let window = Self.window(holding: view)
        defer { window.orderOut(nil) }
        let choice = try #require(Self.cards(view).first?.choices.last), resting = NSPoint(x: 20, y: choice.bounds.midY), at = choice.convert(resting, to: nil)
        view.picker.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        view.rows.pointer = { at }
        try Self.enter(choice, at: resting)
        try #require(choice.fill == view.look.fillHover, "the choice did not light under the pointer")
        view.composer.text = "/"
        view.layoutSubtreeIfNeeded()
        try #require(view.picker.isOpen && view.picker.popover.frame.contains(window.convertPoint(toScreen: at)), "the / list does not cover the choice: \(view.picker.popover.frame)")
        #expect(choice.fill == nil, "the choice under the / list kept its hover")
        view.composer.text = ""
        view.layoutSubtreeIfNeeded()
        try #require(!view.picker.isOpen, "the / list stayed")
        #expect(choice.fill == view.look.fillHover, "the choice the / list left under the pointer stayed dark")
        view.stopFollowing()
    }

    /// A permission or plan card is still while its answer sends: every decision is held, none
    /// lights under the pointer, and a click on any sends nothing and leaves the composer's words;
    /// refused and still open, it lights and answers again.
    @Test(arguments: [(Int64(6), "00000000-0000-7000-8000-000000000009", "Allow"), (14, "00000000-0000-7000-8000-000000000013", "Approve")])
    func aCardSendingHoldsEveryDecision(seq: Int64, id: String, title: String) async throws {
        let desk = try ChatDesk("chat-items-answered", through: seq), gate = HoldingDesk(desk, holding: "/requests/\(id)")
        desk.refuse(.answer, as: "refusal-chat-answer-not-taken")
        let view = try await Self.pane(gate, to: seq)
        let window = Self.window(holding: view)
        defer { window.orderOut(nil) }
        view.composer.text = "kept"
        let card = try #require(Self.cards(view).first), pressed = try #require(card.foot.buttons.first { $0.title == title })
        try #require(card.foot.buttons.count > 1)
        card.pressed(pressed)
        await gate.holding()
        try #require(await RunnerTabTests.until { pressed.held && !view.drawPending }, "the card never drew its answer sending")
        for button in card.foot.buttons where button !== pressed {
            let rest = button.paint
            try Self.enter(button, at: NSPoint(x: button.box.midX, y: button.box.midY))
            try #require(button.hovered, "the pointer did not reach \(button.title)")
            #expect(button.paint == rest, "\(button.title) lit under the pointer while \(title) sent")
            try #require(!button.isEnabled, "\(button.title) takes a click while \(title) sends")
            button.mouseDown(with: try UserMenuTests.mouse(.leftMouseDown, at: NSPoint(x: button.box.midX, y: button.box.midY), in: button))
        }
        #expect(gate.arrived == 1 && view.composer.text == "kept", "a click on a card sending answered it or took the composer's words: \(view.composer.text)")
        gate.release()
        try #require(await RunnerTabTests.until { Self.cards(view).first?.refusal?.isHidden == false && !view.drawPending }, "the answer was not refused")
        let again = try #require(Self.cards(view).first?.foot.trailing.last)
        try Self.enter(again, at: NSPoint(x: again.box.midX, y: again.box.midY))
        #expect(again.isEnabled && again.paint.fill == view.look.fillHover, "refused and still open, \(again.title) stayed dark under the pointer")
        card.pressed(again)
        #expect(await RunnerTabTests.until { Self.cards(view).isEmpty }, "refused and still open, \(again.title) did not answer")
        view.stopFollowing()
    }

    /// Don't Allow held while it sends answers once: pressed again, it sends nothing and leaves the
    /// words typed in the composer meanwhile as they are, the caret after them.
    @Test func aHeldDontAllowPressedAgainSendsNothing() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 6), gate = HoldingDesk(desk, holding: "/requests/00000000-0000-7000-8000-000000000009")
        let view = try await Self.pane(gate, to: 6)
        let window = KeyWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        view.layoutSubtreeIfNeeded()
        let card = try #require(Self.cards(view).first), deny = try #require(card.foot.buttons.first { $0.title == "Don’t Allow" })
        card.pressed(deny)
        await gate.holding()
        try #require(await RunnerTabTests.until { deny.held && !view.drawPending }, "the card never drew its answer sending")
        window.makeFirstResponder(view.composer.field)
        try Self.typed("wait", in: window)
        try #require(view.composer.text == "wait", "the keys typed did not reach the composer: \(view.composer.text)")
        card.pressed(deny)
        #expect(view.composer.text == "wait" && view.composer.field.selectedRange() == NSRange(location: 4, length: 0), "Don't Allow pressed again while it sent took the composer's words: “\(view.composer.text)”")
        #expect(gate.arrived == 1, "Don't Allow pressed again while it sent answered again")
        gate.release()
        #expect(await RunnerTabTests.until { Self.cards(view).isEmpty }, "Don't Allow did not answer")
        #expect(view.composer.text == "wait", "the composer's words changed as the answer came: “\(view.composer.text)”")
        view.stopFollowing()
    }

    /// Keys typed into `window` as a person types them, each a key-down through the window.
    static func typed(_ text: String, in window: NSWindow) throws {
        for character in text {
            window.sendEvent(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: String(character), charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: 0
            )))
        }
    }

    /// Other's field holding the keys as Answer is pressed gives them to the composer: what is
    /// typed next is in the composer, never on the card, whose words stay those sent; refused and
    /// still open, the card is chosen in again.
    @Test func otherHoldingTheKeysAsItsAnswerSendsGivesThemToTheComposer() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 12), gate = HoldingDesk(desk, holding: "/requests/00000000-0000-7000-8000-000000000012")
        desk.refuse(.answer, as: "refusal-chat-answer-not-taken")
        let view = try await Self.pane(gate, to: 12)
        let window = KeyWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        view.layoutSubtreeIfNeeded()
        let card = try #require(Self.cards(view).first), id = try #require(card.request?.id)
        try #require(card.choices.count == 7)
        let at = NSPoint(x: 20, y: card.choices[1].bounds.midY), other = try #require(card.choices[6].field)
        try Self.click(card.choices[0], at: at)
        try Self.click(card.choices[6], at: at)
        try Self.typed("teal", in: window)
        try #require(other.stringValue == "teal" && card.choices[6].chosen, "the keys typed did not reach Other's field: \(other.stringValue)")
        let answer = try #require(card.foot.buttons.first { $0.title == "Answer" })
        card.pressed(answer)
        await gate.holding()
        try #require(await RunnerTabTests.until { answer.held && !view.drawPending }, "the card never drew its answer sending")
        try Self.typed("next", in: window)
        #expect(view.composer.text == "next" && view.holdsKeys, "the keys Other's field held went nowhere: the composer holds “\(view.composer.text)”")
        #expect(other.stringValue == "teal" && view.conversation.drafts[id]?.words(in: 1) == "teal", "Other's words changed while its answer sent: \(other.stringValue)")
        gate.release()
        try #require(await RunnerTabTests.until { Self.cards(view).first?.refusal?.isHidden == false && !view.drawPending }, "the answer was not refused")
        let shown = try #require(Self.cards(view).first), blue = shown.choices[1]
        try Self.enter(blue, at: at)
        #expect(blue.fill == view.look.fillHover, "refused and still open, a choice stayed dark under the pointer")
        try Self.click(blue, at: at)
        #expect(blue.chosen && shown.choices[6].field?.isEnabled == true, "refused and still open, the card took no choice")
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
        try #require(await RunnerTabTests.until { desk.messages(in: Self.six) == ["Fix the berths", "Fix the berths"] }, "the message sent again never came into the log: \(desk.messages(in: Self.six))")
        try desk.append("text", to: Self.six)
        try desk.append("turn_ended", to: Self.six)
        #expect(await RunnerTabTests.until { view.conversation.model.state == .yourTurn && view.drawPending == false })
        #expect(card.foot.buttons.isEmpty, "Try Again came back on a failure a later turn passed")
        view.stopFollowing()
    }
}
