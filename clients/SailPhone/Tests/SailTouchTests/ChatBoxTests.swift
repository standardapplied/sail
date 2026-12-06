import Foundation
import SailAPI
import SailChat
import SailDesign
import SailKitTestSupport
import SailTouch
import Testing
import UIKit

/// What a person talks through: the chat box, the cards, the picker's sheet, and the transcript's
/// manners around them.
@MainActor
@Suite struct ChatBoxTests {
    typealias Chat = ConversationTests.Chat

    static let modes = ModeControl([], mode: "default", changes: true, unread: false)

    /// `view` at the foot of a window of a phone's width, laid out.
    static func hosted(_ view: UIView, height: Double = 600) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: height))
        window.addSubview(view)
        NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: window.leadingAnchor), view.trailingAnchor.constraint(equalTo: window.trailingAnchor), view.bottomAnchor.constraint(equalTo: window.bottomAnchor)])
        window.layoutIfNeeded()
        return window
    }

    /// The server's first item of `type`, taken by a chat's model: the request it holds.
    static func request(_ type: String) throws -> ChatModel.Request {
        let items = try Goldens.object("chat/items.json")["items"] as? [[String: Any]] ?? []
        let chat = try Chat()
        try chat.take([try #require(items.first { $0["type"] as? String == type })])
        return try #require(chat.model.held.compactMap(chat.model.request(at:)).last)
    }

    @Test func outOfAWindowNothingIsMeasuredAndInOneEveryRowIs() throws {
        let chat = try Chat()
        try chat.take([ConversationTests.said("hi"), ConversationTests.reply(ConversationTests.paragraph)])
        let type = try TouchType(directory: TouchTests.fonts)
        let transcript = Transcript(views: RowViews(type: type) { _ in ChatLine(words: "", tone: .tertiary) }, type: type), host = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        host.addSubview(transcript)
        transcript.fill(host)
        transcript.show(chat.model.rows)
        host.layoutIfNeeded()
        transcript.layoutIfNeeded()
        #expect(transcript.measured == 0 && transcript.rows.isEmpty, "\(transcript.measured) rows were measured out of a window")
        let window = UIWindow(frame: host.frame)
        window.addSubview(host)
        window.layoutIfNeeded()
        transcript.layoutIfNeeded()
        #expect(transcript.measured == 2 && transcript.rows.count == 2)
        let tall = try #require(chat.transcript.view(of: 1)).bounds.height
        #expect(transcript.view(of: 1)?.bounds.height == tall && tall > 3 * 22, "a paragraph of five lines is \(tall) pt tall")
    }

    @Test func aRowWhoseHeightChangedIsMeasuredAgain() throws {
        let chat = try Chat()
        try chat.take([ConversationTests.said("hi")])
        let measured = chat.transcript.measured
        chat.transcript.remeasure(0)
        chat.lay()
        #expect(chat.transcript.measured == measured + 1)
        chat.transcript.remeasure(7)
        chat.lay()
        #expect(chat.transcript.measured == measured + 1)
    }

    @Test func aMessageWithItsMenuUpStaysUntilTheMenuGoes() throws {
        let chat = try ConversationTests.long(), transcript = chat.transcript
        let bubble = try #require(transcript.view(of: 1998) as? MessageBubble), words = bubble.words
        let menu = try #require(bubble.interactions.compactMap { $0 as? UIContextMenuInteraction }.first, "the message offers no menu")
        let asked = try #require(menu.delegate), going = MenuGoing()
        let across: [UIContextMenuConfiguration] = Array(stride(from: Double(bubble.bounds.maxX) - 4, through: 4, by: -8)).compactMap { asked.contextMenuInteraction(menu, configurationForMenuAtLocation: CGPoint(x: $0, y: bubble.bounds.midY)) }
        let offered = try #require(across.first, "a press on the message offers nothing")
        asked.contextMenuInteraction?(menu, willDisplayMenuFor: offered, animator: nil)
        chat.drag(to: 0)
        #expect(transcript.view(of: 1998) === bubble && bubble.words == words && bubble.superview != nil, "a message under its menu was given to another row")
        asked.contextMenuInteraction?(menu, willEndFor: offered, animator: going)
        chat.lay()
        #expect(transcript.view(of: 1998) === bubble && bubble.menuUp && going.ended.count == 1, "the message went before its menu had")
        going.ended.forEach { $0() }
        chat.lay()
        #expect(transcript.view(of: 1998) == nil && !bubble.menuUp)
    }

    @Test func theNewestLineAndJumpToLatestStandAboveWhatCoversTheFoot() throws {
        let chat = try ConversationTests.long(), transcript = chat.transcript, scroll = transcript.scroll
        scroll.contentInset.bottom = 300
        chat.lay()
        let last = try #require(transcript.view(of: 1999))
        let covered = Double(scroll.bounds.height - scroll.adjustedContentInset.bottom), ends = Double(last.frame.maxY - scroll.contentOffset.y)
        #expect(transcript.pinned && chat.atFoot && scroll.adjustedContentInset.bottom >= 300 && abs(ends - (covered - Look.Space.l)) <= 0.5, "the last row ends at \(ends); what covers the foot begins at \(covered)")
        chat.drag(to: scroll.contentOffset.y - 500)
        #expect(!transcript.jump.isHidden && abs(Double(transcript.jump.frame.maxY) - (covered - Look.Space.l)) <= 0.5, "Jump to Latest ends at \(transcript.jump.frame.maxY)")
    }

    @Test func theBoxOffersWhatTheComposerDoes() throws {
        let box = ChatBox(type: try TouchType(directory: TouchTests.fonts)), window = Self.hosted(box)
        var drafted: [String] = [], sent: [String] = []
        box.onDraft = { drafted.append($0) }
        box.onSend = { sent.append($0) }
        box.show(ComposerBox(offers: ChatModel().composer, placeholder: "Ask", answering: false, queued: []), mode: Self.modes)
        #expect(!box.send.isEnabled && box.send.kind == .secondary && box.send.glyph == .up && box.stop.isHidden && box.mode.isHidden && !box.hint.isHidden && box.chips.isEmpty)
        box.field.text = "go"
        box.textViewDidChange(box.field)
        #expect(drafted == ["go"] && box.send.isEnabled && box.send.kind == .primary && box.hint.isHidden)
        box.send.sendActions(for: .touchUpInside)
        #expect(sent == ["go"])
        box.text = " \n"
        #expect(!box.send.isEnabled && box.send.kind == .secondary)

        let chat = try Chat()
        try chat.take([ConversationTests.said("Run the tests")])
        let open = chat.model.composer
        #expect(open.verb == .queue && open.stop == .stop)
        box.text = "and the piers"
        box.show(ComposerBox(offers: open, placeholder: "Ask", answering: false, queued: ["one\ntwo"]), mode: ModeControl([], mode: "plan", changes: false, unread: true))
        window.layoutIfNeeded()
        #expect(box.send.glyph == .queue && box.send.isEnabled && box.send.kind == .primary && !box.stop.isHidden && box.chips.map(\.said) == ["one\ntwo"])
        #expect(!box.mode.isHidden && box.mode.title == ChatWords.modesUnread)
        box.show(ComposerBox(offers: open, placeholder: "Or tell it", answering: true, queued: []), mode: Self.modes)
        #expect(box.send.isEnabled && box.send.kind == .secondary && box.chips.isEmpty && box.hint.text == "Or tell it")
        box.show(ComposerBox(offers: open, placeholder: "", answering: false, queued: [], ended: ChatWords.ended), mode: Self.modes)
        #expect(box.isHidden)
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func theFieldGrowsWithItsWordsToAFewLinesThenScrolls(size: UIContentSizeCategory) throws {
        let box = ChatBox(type: try TouchType(directory: TouchTests.fonts)), window = Self.hosted(box, height: 2400)
        window.traitOverrides.preferredContentSizeCategory = size
        box.show(ComposerBox(offers: ChatModel().composer, placeholder: "Ask", answering: false, queued: []), mode: Self.modes)
        func tall(_ lines: Int) -> Double {
            box.text = Array(repeating: "words", count: lines).joined(separator: "\n")
            for _ in 0 ..< 3 { window.layoutIfNeeded() }
            return box.field.bounds.height
        }
        let one = tall(1), line = Double(try #require(box.field.font).lineHeight), three = tall(3), many = tall(40)
        #expect(abs(one - line) <= 2 && abs(three - 3 * line) <= 3 && many > three, "\(one), \(three), \(many) for a line of \(line)")
        #expect(abs(many - Double(ChatBox.lines) * line) <= 1 && box.field.isScrollEnabled, "forty lines stand \(many) pt tall; six are \(6 * line)")
        #expect(tall(1) <= one + 1 && !box.field.isScrollEnabled)
        #expect(box.send.frame.width >= Look.touchTarget && box.convert(box.send.bounds, from: box.send).maxX <= box.bounds.maxX)
    }

    @Test func aPermissionCardOffersItsButtonsAndFoldsWhatAlwaysKeeps() throws {
        let request = try Self.request("permission"), card = ChatCard(type: try TouchType(directory: TouchTests.fonts)), window = Self.hosted(card)
        guard case let .permission(permission) = request.asked else {
            Issue.record("the golden's permission is \(request.asked)")
            return
        }
        var pressed: [ChatDecision] = [], disclosed = 0
        card.onPress = { pressed.append($0) }
        card.onDisclose = { disclosed += 1 }
        let eyebrow = ChatWords.asking(request.asked, harness: "Claude Code")
        card.show(ChatCard.Content(request, eyebrow: eyebrow, draft: QuestionDraft(), disclosed: false))
        window.layoutIfNeeded()
        #expect(card.buttons.map(\.button.title) == request.buttons.map(\.title) && card.buttons.map(\.button.kind) == request.buttons.map(\.kind) && card.buttons.allSatisfy(\.button.isEnabled))
        #expect(card.said.first == eyebrow && permission.words.map(card.said.contains) == true && !card.mark.isHidden)
        card.buttons.forEach { $0.button.sendActions(for: .touchUpInside) }
        #expect(pressed == request.buttons.map(\.decision))
        let keeps = try #require(ChatWords.always(permission)), closed = card.bounds.height
        #expect(!card.said.contains(keeps))
        try #require(card.fold).sendActions(for: .touchUpInside)
        card.show(ChatCard.Content(request, eyebrow: eyebrow, draft: QuestionDraft(), disclosed: true))
        window.layoutIfNeeded()
        #expect(disclosed == 1 && card.said.contains(keeps) && card.bounds.height > closed)
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        window.layoutIfNeeded()
        #expect(card.buttons.allSatisfy { $0.button.frame.maxX <= card.bounds.maxX && $0.button.frame.width > 0 } && card.bounds.height > closed)
        card.show(nil)
        #expect(card.buttons.isEmpty && card.fold == nil)
    }

    @Test func aQuestionCardAnswersOnceEachQuestionHasAnAnswerAndOtherKeepsItsField() throws {
        let request = try Self.request("question"), card = ChatCard(type: try TouchType(directory: TouchTests.fonts)), window = Self.hosted(card)
        guard case let .question(question) = request.asked, let asked = question.questions.first else {
            Issue.record("the golden's question is \(request.asked)")
            return
        }
        var draft = QuestionDraft()
        func show() {
            card.show(ChatCard.Content(request, eyebrow: "Needs you", draft: draft, disclosed: false))
            window.layoutIfNeeded()
        }
        card.onDraft = { edit in
            edit(&draft)
            show()
        }
        show()
        let rows = question.questions.reduce(0) { $0 + $1.choices.count + 1 }
        #expect(card.choices.count == rows && card.choices.last?.content.name == ChatWords.other && card.choices.allSatisfy { !$0.content.checked })
        #expect(card.buttons.map(\.button.title) == [ChatWords.answer] && card.buttons.allSatisfy { !$0.button.isEnabled })
        card.choices[0].sendActions(for: .touchUpInside)
        #expect(card.choices[0].content.checked && draft.chose(asked.choices[0].label, in: 0))
        #expect(card.buttons[0].button.isEnabled == (draft.answer(question) != nil))
        card.choices[asked.choices.count].sendActions(for: .touchUpInside)
        let field = try #require(card.own[0])
        field.input.text = "teal"
        field.input.sendActions(for: .editingChanged)
        #expect(draft.words(in: 0) == "teal" && card.own[0] === field, "typing Other's words made its field again")
        #expect(card.choices[asked.choices.count].content.checked)
    }

    @Test func aPlanCardShowsThePlanAndItsTwoButtons() throws {
        let request = try Self.request("plan"), card = ChatCard(type: try TouchType(directory: TouchTests.fonts)), window = Self.hosted(card)
        card.show(ChatCard.Content(request, eyebrow: "Needs you", draft: QuestionDraft(), disclosed: false))
        window.layoutIfNeeded()
        #expect(card.buttons.map(\.button.title) == [ChatWords.approve, ChatWords.keepPlanning] && card.bounds.height > 2 * Look.touchTarget && !card.hasAmbiguousLayout)
    }

    @Test func anIconAloneStandsInASquareAndChangesWithWhatItDoes() throws {
        let button = TouchButton("", .secondary, icon: .up, type: try TouchType(directory: TouchTests.fonts))
        #expect(button.intrinsicContentSize == CGSize(width: Look.touchTarget, height: Look.touchTarget) && button.glyph == .up)
        button.glyph = .queue
        button.kind = .primary
        #expect(button.glyph == .queue && button.kind == .primary)
        button.title = "Plans first"
        #expect(button.intrinsicContentSize.width > Look.touchTarget)
    }

    @Test func thePickerSheetListsItsRowsAndTellsThePick() throws {
        let sheet = PickerSheet(title: "Mode", type: try TouchType(directory: TouchTests.fonts))
        var first = TouchRow.Content(name: "Asks first"), second = TouchRow.Content(name: "Plans first")
        first.end = "default"
        second.checked = true
        var picked: [Int] = []
        sheet.onPick = { picked.append($0) }
        sheet.loadViewIfNeeded()
        sheet.show([first, second])
        #expect(sheet.text == ["Mode", "Asks first · default", "Plans first"])
        let rows = sheet.list.groups.flatMap(\.rows)
        #expect(rows.map(\.content.checked) == [false, true] && rows.allSatisfy(\.isEnabled))
        rows[1].sendActions(for: .touchUpInside)
        #expect(picked == [1])
        sheet.show([first, second], apart: 1)
        #expect(sheet.list.groups.map { $0.rows.map(\.content.name) } == [["Asks first"], ["Plans first"]])
        sheet.show([first, second], words: [ChatWords.modeWaits], offered: false)
        #expect(sheet.list.groups.flatMap(\.rows).allSatisfy { !$0.isEnabled } && sheet.text.last == ChatWords.modeWaits)
    }

    /// On a keyboard with keys Return sends what the box holds and Shift-Return is left to make
    /// a line; blank words go nowhere. (While an input method composes Return is its own: the
    /// kit's rule, tested there.)
    @Test func returnOnAKeyboardWithKeysSends() throws {
        let box = ChatBox(type: try TouchType(directory: TouchTests.fonts)), window = Self.hosted(box)
        var sent: [String] = []
        box.onSend = { sent.append($0) }
        box.show(ComposerBox(offers: ChatModel().composer, placeholder: "Ask", answering: false, queued: []), mode: Self.modes)
        #expect(box.field.onReturn(false) && sent.isEmpty, "Return sent blank words")
        box.field.text = "go"
        box.textViewDidChange(box.field)
        #expect(!box.field.onReturn(true) && sent.isEmpty, "Shift-Return sent")
        #expect(box.field.onReturn(false) && sent == ["go"])
        _ = window
    }

    /// A failed turn's line offers Try Again only while it is given something to do, and says
    /// when that changed how tall it is.
    @Test func aFailedLineOffersTryAgainWhileThereIsOne() throws {
        let line = FailedLine(type: try TouchType(directory: TouchTests.fonts)), window = Self.hosted(line)
        var pressed = 0
        line.show(ChatLine(words: "The agent stopped.", tone: .error))
        #expect(line.again.isHidden && !line.offer(nil))
        #expect(line.offer { pressed += 1 } && !line.again.isHidden && line.again.title == ChatWords.tryAgain && line.again.kind == .secondary)
        line.again.sendActions(for: .touchUpInside)
        #expect(pressed == 1 && !line.offer { pressed += 1 })
        #expect(line.offer(nil) && line.again.isHidden)
        _ = window
    }

    /// An icon is as large beside the words as they are: larger at the largest text size, in a
    /// square button that grew with it; a machine's word at a row's end is in the code face.
    @Test func iconsGrowWithTheTextAndAMachinesWordIsCode() throws {
        let type = try TouchType(directory: TouchTests.fonts), icon = Icon(.check, side: ButtonSize.mark), send = TouchButton("", .secondary, icon: .up, type: type)
        let stack = UIStackView(arrangedSubviews: [icon, send])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        let window = Self.hosted(stack)
        #expect(icon.side == ButtonSize.mark && icon.bounds.width == ButtonSize.mark && send.bounds.width == Look.touchTarget)
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        window.layoutIfNeeded()
        #expect(icon.side > 2 * ButtonSize.mark && abs(Double(icon.bounds.width) - icon.side) <= 0.5 && Double(send.bounds.width) >= icon.side + 2 * Look.Space.s - 0.5 && abs(send.bounds.height - send.bounds.width) <= 1, "the icon is \(icon.side) pt in a button \(send.bounds.size)")
        var content = TouchRow.Content(name: "Asks first")
        content.end = "default"
        content.endIsCode = true
        let row = TouchRow(content, type: type), plain = TouchRow(TouchRow.Content(name: "Asks first"), type: type)
        let word = try #require(row.subviews.flatMap(\.subviews).compactMap { $0 as? UILabel }.first { $0.text == "default" })
        #expect(word.font.fontName == type.font(.code).fontName && plain.content.end == nil)
    }
}

/// A menu's way out, as UIKit hands it to the message: what it is told to do once the menu has
/// gone is kept for the test to run.
@MainActor
final class MenuGoing: NSObject, UIContextMenuInteractionAnimating {
    var ended: [() -> Void] = []
    var previewViewController: UIViewController? { nil }

    func addAnimations(_ animations: @escaping () -> Void) {
        animations()
    }

    func addCompletion(_ completion: @escaping () -> Void) {
        ended.append(completion)
    }
}
