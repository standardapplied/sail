import AppKit
import SailAPI
import SailChat
@testable import SailControls
import SailKitTestSupport
import SailLook
import Testing

/// A thread's header, its conversation's rows and an ask's questions, each laid out offscreen (no
/// window ordered in) and put in its states through what it takes: its facts, its width, its
/// direction, a choice made, a button's click.
@MainActor @Suite struct ThreadComponentsTests {
    init() {
        ExitWatch.install()
    }

    static let long = String(repeating: "Move the billing consumers to the event stream ", count: 3)
    static let owner = ThreadHeaderFacts(title: long, restricted: true, parts: ThreadPart.offered(owner: true))

    static func header(_ facts: ThreadHeaderFacts = owner, state: ThreadState = .quiet, width: Double = 640, direction: NSUserInterfaceLayoutDirection = .leftToRight, chose: @escaping @MainActor (ThreadPart) -> Void = { _ in }) -> ThreadHeader {
        let header = ThreadHeader(facts, state: state, look: .light, onChoose: chose)
        header.userInterfaceLayoutDirection = direction
        header.frame = NSRect(x: 0, y: 0, width: width, height: ThreadHeaderMeasure.height)
        header.layoutSubtreeIfNeeded()
        return header
    }

    /// The owner switches between the thread's three parts, the conversation chosen first, and a
    /// choice is the header's to pass on; anyone else gets no switch at all; a restricted thread's
    /// lock says on hover who reads it, and an open thread has none.
    @Test func onlyTheOwnerSwitchesAndARestrictedThreadIsLocked() throws {
        var chosen: [ThreadPart] = []
        let header = Self.header { chosen.append($0) }
        let parts = try #require(header.parts)
        #expect(parts.choices == [.conversation, .terminal, .files] && parts.chosen == .conversation && parts.superview === header)
        parts.step(1)
        #expect(chosen == [.terminal] && parts.chosen == .terminal)
        #expect(header.lock?.tip == "Only its participants can read this thread" && header.lock?.icon == .lock)
        let member = Self.header(ThreadHeaderFacts(title: "Fix the flaky upload test"))
        #expect(member.parts == nil && member.lock == nil)
        #expect(header.title.tip == Self.long && Double(header.title.frame.width) < Double(header.title.cell?.cellSize.width ?? 0), "a long title is cut and said on hover")
    }

    /// The state stands before the switch, its word whole while the title keeps its least, else its
    /// mark alone with its word on hover; a new state is said in place.
    @Test func theStateIsItsWordOrItsMarkAlone() throws {
        let wide = Self.header(state: .needsYou)
        let parts = try #require(wide.parts)
        #expect(wide.arrangement.fit == .word && wide.stateLabel.tip == nil && !wide.stateLabel.isHidden)
        #expect(near(wide.stateLabel.frame.maxX, Double(parts.frame.minX) - ThreadHeaderMeasure.gap), "the state at \(wide.stateLabel.frame), the switch at \(parts.frame)")
        let narrow = Self.header(state: .needsYou, width: wide.least)
        #expect(narrow.arrangement.fit == .mark && narrow.stateLabel.tip == "Needs you" && narrow.stateLabel.fittedWords?.length == 0)
        wide.state = .done
        wide.layoutSubtreeIfNeeded()
        #expect(wide.stateLabel.state == .done && wide.stateLabel.fittedWords?.string == "Done")
        wide.state = .quiet
        wide.layoutSubtreeIfNeeded()
        #expect(wide.stateLabel.isHidden)
    }

    /// From its least width up, in both directions, owner's or not, in every state, nothing in the
    /// bar overlaps or leaves it, the title keeps its least, the lock follows the title and the
    /// switch stands at the trailing inset, whole.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func nothingInANarrowHeaderOverlaps(_ direction: NSUserInterfaceLayoutDirection) throws {
        let states: [ThreadState] = [.quiet, .working, .needsYou, .waiting(on: "Maximiliana"), .paused, .done]
        let headers = [Self.owner, ThreadHeaderFacts(title: Self.long, restricted: true)].flatMap { facts in
            stride(from: Self.header(facts).least.rounded(.up), through: 700, by: 3).flatMap { width in states.map { (facts, width, $0) } }
        }
        for (facts, width, state) in headers {
            try Self.holdsTogether(Self.header(facts, state: state, width: width, direction: direction), said: "\(width) pt \(direction) \(state) \(facts.switches)")
        }
    }

    /// Nothing in `header` overlaps or leaves its bar, its title keeps its least, its lock follows
    /// the title and its switch stands at the trailing inset, whole.
    static func holdsTogether(_ header: ThreadHeader, said: String) throws {
        let rightToLeft = header.userInterfaceLayoutDirection == .rightToLeft, width = Double(header.bounds.width)
        let shown = [("title", header.title), ("lock", header.lock), ("state", header.stateLabel), ("switch", header.parts)].compactMap { name, view in view.flatMap { $0.isHidden ? nil : (name, $0 as NSView) } }
        for (index, (name, view)) in shown.enumerated() {
            #expect(header.bounds.contains(view.frame), "\(said): \(name) \(view.frame) leaves the bar")
            for (other, beside) in shown.dropFirst(index + 1) {
                #expect(view.frame.intersection(beside.frame).width < 0.5, "\(said): \(name) \(view.frame) overlaps \(other) \(beside.frame)")
            }
        }
        #expect(Double(header.title.frame.width) >= min(ThreadHeaderMeasure.titleLeast, Double(header.title.cell?.cellSize.width ?? 0)) - 0.5, "\(said): the title is \(header.title.frame.width) pt")
        let lock = try #require(header.lock), gap = rightToLeft ? header.title.frame.minX - lock.frame.maxX : lock.frame.minX - header.title.frame.maxX
        #expect(near(gap, ThreadHeaderMeasure.lockGap), "\(said): the lock stands \(gap) pt from the title")
        if let parts = header.parts {
            #expect(near(rightToLeft ? parts.frame.minX : parts.frame.maxX, rightToLeft ? ThreadHeaderMeasure.trailing : width - ThreadHeaderMeasure.trailing) && near(parts.frame.width, parts.fittingSize.width), "\(said): the switch at \(parts.frame)")
        }
    }

    static func row(_ facts: MessageFacts, width: Double = 520, direction: NSUserInterfaceLayoutDirection = .leftToRight) throws -> MessageRow {
        let row = MessageRow(facts, look: .light, mono: try ControlsTests.mono())
        row.userInterfaceLayoutDirection = direction
        Reading.turn(row, direction)
        row.frame = NSRect(x: 0, y: 0, width: width, height: row.fit(width))
        return row
    }

    static let grace = MessageFacts.Author("Grace"), claude = MessageFacts.Author("Claude, for Ada", agent: true)

    /// Someone's message stands under its author's line, a cluster's gap down; one that follows its
    /// author's has no line, its words at its top; a person's words are as typed and an agent's
    /// Markdown.
    @Test func aGroupedMessageHasNoAuthorsLine() throws {
        let first = try Self.row(.said(by: Self.grace, at: "10:42", text: "The **test** failed.", grouped: false))
        let next = try Self.row(.said(by: Self.grace, at: "10:42", text: "Again.", grouped: true))
        let words = try #require(first.words as? MessageText), more = try #require(next.words)
        #expect(words.string == "The **test** failed." && near(words.frame.minY, MessageRowMeasure.author.lineHeight + MessageRowMeasure.under) && near(more.frame.minY, 0))
        #expect(near(first.frame.height - next.frame.height, MessageRowMeasure.author.lineHeight + MessageRowMeasure.under))
        let agent = try Self.row(.said(by: Self.claude, at: "10:44", text: "The **test** failed.", grouped: false))
        #expect(agent.words is BlockStack)
    }

    /// An agent speaking says so in the time's place, its working state after its name.
    @Test func anAgentSpeakingIsMarkedWorking() throws {
        let row = try Self.row(.speaking(by: "Claude, for Ada", text: "Looking", grouped: false))
        let working = try #require(row.working)
        #expect(working.state == .working && working.frame.minX > 0 && working.frame.maxX < 200 && row.words is BlockStack)
        #expect(try Self.row(.said(by: Self.claude, at: "10:44", text: "Done", grouped: false)).working == nil)
    }

    /// An agent speaking under its own message before shows its working mark at the trailing end of
    /// its first line, its word on hover; its words keep that room, as the message that lands in its
    /// place does, so the row is as tall before and after; right to left, at the left.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aGroupedAgentSpeakingIsMarkedWorking(_ direction: NSUserInterfaceLayoutDirection) throws {
        let text = String(repeating: "The upload test fails when the second chunk lands first. ", count: 4)
        let speaking = try Self.row(.speaking(by: "Claude, for Ada", text: text, grouped: true), direction: direction)
        let landed = try Self.row(.said(by: Self.claude, at: "10:44", text: text, grouped: true), direction: direction)
        let working = try #require(speaking.working), words = try #require(speaking.words), said = try #require(landed.words)
        #expect(!working.isHidden && working.state == .working && working.tip == "Working")
        let end = direction == .rightToLeft ? Double(working.frame.minX) : 520 - Double(working.frame.maxX)
        #expect(near(end, 0) && working.frame.minY >= 0 && working.frame.maxY <= MessageRowMeasure.author.lineHeight + 4, "the mark stands at \(working.frame)")
        #expect(!working.frame.intersects(NSRect(x: words.frame.minX, y: words.frame.minY, width: words.frame.width, height: words.frame.height)) || words.frame.width < 520, "the mark lies over the words")
        #expect(near(speaking.frame.height, landed.frame.height) && near(words.frame, said.frame), "the row is \(speaking.frame.height) pt speaking and \(landed.frame.height) pt once its message lands")
    }

    /// The person's own message is the chat's card at the trailing side, dimmed until the server
    /// has it; refused, its reason and Try Again stand under it, at the trailing side too, and Try
    /// Again is the row's to pass on; right to left, all of it at the left.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func theirOwnMessageIsDimmedUntilSentAndOffersTryAgain(_ direction: NSUserInterfaceLayoutDirection) throws {
        let rightToLeft = direction == .rightToLeft
        let sent = try Self.row(.mine(text: "On it.", sending: .sent), direction: direction), card = try #require(sent.mine)
        #expect(card.box.alphaValue == 1 && sent.again == nil && near(rightToLeft ? card.box.frame.minX : card.box.frame.maxX, rightToLeft ? 0 : 520))
        let pending = try #require(Self.row(.mine(text: "On it.", sending: .pending)).mine)
        #expect(abs(Double(pending.box.alphaValue) - Look.dim) < 0.001)
        let failed = try Self.row(.mine(text: "On it.", sending: .failed("Not sent: the connection dropped.")), direction: direction)
        let again = try #require(failed.again), reason = try #require(failed.reason), mine = try #require(failed.mine), box = again.alignmentRect(forFrame: again.frame)
        #expect(abs(Double(mine.box.alphaValue) - Look.dim) < 0.001 && reason.string == "Not sent: the connection dropped." && again.title == "Try Again")
        #expect(near(rightToLeft ? box.minX : box.maxX, rightToLeft ? 0 : 520) && box.minY >= mine.frame.maxY + MessageRowMeasure.failedGap - 0.5)
        let between = rightToLeft ? reason.frame.minX - box.maxX : box.minX - reason.frame.maxX
        #expect(near(between, MessageRowMeasure.againGap), "the reason stands \(between) pt from Try Again")
        let unconfirmed = try Self.row(.mine(text: "On it.", sending: .unconfirmed), direction: direction)
        #expect(unconfirmed.reason?.string == "Not known whether it was sent." && unconfirmed.again?.title == "Try Again")
        #expect(abs(Double(try #require(unconfirmed.mine).box.alphaValue) - Look.dim) < 0.001)
        var tried = 0
        failed.onTryAgain = { tried += 1 }
        again.performClick(nil)
        #expect(tried == 1)
    }

    /// Folded work is one line that opens in place (``FoldLine``) saying it, its chevron shut; open,
    /// its steps' lines under it, indented. The line answers the pointer: one step brighter under
    /// it, one more while a press is held, and a release over it is the row's to pass on; one
    /// dragged off, or under it, is not.
    @Test func foldedWorkOpensToItsSteps() throws {
        let shut = try Self.row(.steps(MessageFacts.Steps(count: 14, worked: 372)))
        let line = try #require(shut.fold)
        #expect(line.words.string == "Worked for 6 min, 14 steps" && !line.open && shut.steps.isEmpty && near(shut.frame.height, line.frame.height))
        let open = try Self.row(.steps(MessageFacts.Steps(count: 2, worked: 40, open: true, lines: [.init("Read", target: "A.swift"), .init("Ran", target: "swift test", meta: "failed", failed: true)])))
        let opened = try #require(open.fold)
        #expect(opened.words.string == "Worked for 40 s, 2 steps" && opened.open && open.steps.map(\.words.stringValue) == ["Read", "Ran"] && open.steps[1].meta.stringValue == "failed")
        #expect(open.steps.allSatisfy { near($0.frame.minX, ConversationMeasure.listIndent) })
        #expect(near(open.frame.height, Double(opened.frame.height) + 2 * (ConversationMeasure.listedGap + ConversationMeasure.listedRow)))
        let window = TestWindow(contentRect: open.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = open
        var toggled = 0
        open.onSteps = { toggled += 1 }
        let look = Look.light
        #expect(opened.wordsInk == look.textTertiary)
        Hover.put(over: opened, true)
        #expect(opened.wordsInk == look.textSecondary, "the line under the pointer is not one step brighter")
        let middle = NSPoint(x: opened.bounds.midX, y: opened.bounds.midY), off = NSPoint(x: opened.bounds.midX, y: Double(opened.bounds.maxY) + 20)
        opened.mouseDown(with: try Self.mouse(.leftMouseDown, at: middle, in: opened))
        #expect(opened.wordsInk == look.text && toggled == 0, "a press held is not drawn, or opened the work")
        opened.mouseDragged(with: try Self.mouse(.leftMouseDragged, at: off, in: opened))
        opened.mouseUp(with: try Self.mouse(.leftMouseUp, at: off, in: opened))
        #expect(toggled == 0 && opened.wordsInk == look.textSecondary, "a press let go off the line opened the work")
        opened.mouseDown(with: try Self.mouse(.leftMouseDown, at: middle, in: opened))
        opened.mouseUp(with: try Self.mouse(.leftMouseUp, at: middle, in: opened))
        #expect(toggled == 1)
        #expect(open.hitTest(NSPoint(x: 100, y: Double(open.steps[0].frame.midY))) !== opened, "a step's line under the work's takes its click")
    }

    /// A line hidden takes no click: a press where it stood reaches what is under it.
    @Test func aHiddenFoldLineTakesNoClick() throws {
        let row = try Self.row(.steps(MessageFacts.Steps(count: 14, worked: 372)))
        let line = try #require(row.fold), at = NSPoint(x: line.frame.midX, y: line.frame.midY)
        #expect(line.hitTest(at) === line)
        line.isHidden = true
        #expect(line.hitTest(at) == nil)
    }

    /// Right to left, folded work's line has its chevron at the right and its words end before it,
    /// aligned right; its steps stand from the right, indented.
    @Test func foldedWorkIsMirroredRightToLeft() throws {
        let row = try Self.row(.steps(MessageFacts.Steps(count: 2, worked: 40, open: true, lines: [.init("Read", target: "A.swift")])), direction: .rightToLeft)
        let fold = try #require(row.fold), side = ConversationMeasure.fold.chevron, width = 520.0
        let backdrop = Backdrop(NSColor(Tint(Look.light.surface)), holding: row)
        let tall = Double(fold.frame.height)
        #expect(backdrop.ink(in: NSRect(x: width - side, y: 0, width: side, height: tall), darkerThan: 700) != nil, "no chevron at the right")
        #expect(backdrop.ink(in: NSRect(x: 0, y: 0, width: side, height: tall), darkerThan: 700) == nil, "ink at the left of the line")
        let paragraph = fold.words.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(paragraph?.alignment == .right && near(Double(row.steps[0].frame.maxX), width - ConversationMeasure.listIndent))
    }

    static func stepLine(_ direction: NSUserInterfaceLayoutDirection, icon: Bool = false, width: Double = 300) throws -> StepLine {
        let line = StepLine(ink: ChatInk(look: .light, mono: try ControlsTests.mono()))
        line.show(icon: icon ? NSImage(size: NSSize(width: ConversationMeasure.stepIcon, height: ConversationMeasure.stepIcon)) : nil, words: "Ran", target: "swift test", meta: "failed", failed: true)
        line.chevron = false
        line.userInterfaceLayoutDirection = direction
        line.frame = NSRect(x: 0, y: 0, width: width, height: ConversationMeasure.listedRow)
        return line
    }

    /// A step's line laid out at its width sets its parts' frames and nothing else a layout pass
    /// must not change: its words' alignment follows its direction when that is set, never in `fit`.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aStepLinesFitWritesOnlyFrames(_ direction: NSUserInterfaceLayoutDirection) throws {
        let line = try Self.stepLine(direction)
        let said = { [line.words, line.target, line.meta].map { "\($0.alignment.rawValue) \($0.stringValue) \(String(describing: $0.font)) \(String(describing: $0.textColor)) \($0.lineBreakMode.rawValue)" } }
        let before = said()
        _ = line.fit(300)
        #expect(said() == before, "fit wrote a label's text, font, ink or alignment")
        #expect([line.words, line.target, line.meta].allSatisfy { $0.alignment == (direction == .rightToLeft ? .right : .left) })
    }

    /// A step's words start where the column, or its icon's gap, does, and its target a group's gap
    /// after them: the label's own padding is taken off its frame; right to left, they end there.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft], [false, true])
    func aStepsWordsStartAtTheColumn(_ direction: NSUserInterfaceLayoutDirection, icon: Bool) throws {
        let line = try Self.stepLine(direction, icon: icon)
        _ = line.fit(300)
        let lead = icon ? ConversationMeasure.stepIcon + Look.Space.s : 0, padding = NSTextField.labelPadding
        let start = direction == .rightToLeft ? 300 - Double(line.words.frame.maxX) + padding : Double(line.words.frame.minX) + padding
        #expect(near(start, lead), "the words start \(start) pt in, not \(lead)")
        let said = { (label: NSTextField) in Double(label.fittingSize.width) - 2 * padding }
        let rightToLeft = direction == .rightToLeft
        let wordsEnd = rightToLeft ? Double(line.words.frame.maxX) - padding - said(line.words) : Double(line.words.frame.minX) + padding + said(line.words)
        let targetStart = rightToLeft ? Double(line.target.frame.maxX) - padding : Double(line.target.frame.minX) + padding
        let gap = rightToLeft ? wordsEnd - targetStart : targetStart - wordsEnd
        #expect(abs(gap - Look.Space.s) < 0.5, "its target stands \(gap) pt after its words")
    }

    /// Right to left, a step's line that opens has its chevron at the left and its words, target
    /// and meta mirrored: the words at the right, the meta before the chevron's room.
    @Test func aStepLineIsMirroredRightToLeft() throws {
        let line = try Self.stepLine(.rightToLeft)
        _ = line.fit(300)
        let backdrop = Backdrop(NSColor(Tint(Look.light.surface)), holding: line)
        let room = ConversationMeasure.fold.chevron + Look.Space.s
        let side = ConversationMeasure.fold.chevron, tall = ConversationMeasure.listedRow
        #expect(backdrop.ink(in: NSRect(x: 0, y: 0, width: side, height: tall), darkerThan: 700) != nil, "no chevron at the left")
        let end = Double(line.words.frame.maxX)
        let ends = near(end, 300 + NSTextField.labelPadding)
        #expect(ends, "the words end at \(end)")
        #expect(line.meta.frame.minX >= room - NSTextField.labelPadding - 0.5 && line.target.frame.maxX <= line.words.frame.minX + 2 * NSTextField.labelPadding + 0.5)
    }

    /// A step's line that opens draws its chevron one step darker on paper under the pointer and
    /// one more while pressed: the tertiary ink, the secondary, the text's.
    @Test func aStepLinesChevronStepsUpUnderThePointerAndThePress() throws {
        let side = ConversationMeasure.fold.chevron, look = Look.light
        func chevron(_ lit: StepLine.Lit) throws -> [Double] {
            let line = try Self.stepLine(.leftToRight)
            line.lit = lit
            _ = line.fit(300)
            let backdrop = Backdrop(NSColor(Tint(look.surface)), holding: line)
            return try ControlsTests.peak(try WorkComponentsTests.pixels(backdrop, in: NSRect(x: 300 - side, y: 0, width: side, height: ConversationMeasure.listedRow)), dark: false)
        }
        let rest = try chevron(.rest), hovered = try chevron(.hovered), pressed = try chevron(.pressed)
        let sum = { (pixel: [Double]) in pixel.reduce(0, +) }
        #expect(sum(rest) > sum(hovered) + 30 && sum(hovered) > sum(pressed) + 30, "the chevron is \(rest) at rest, \(hovered) under the pointer, \(pressed) pressed")
    }

    static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in view: NSView) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 0
        ))
    }

    /// Where the unread begins is one eyebrow line tall; a quiet line is its words in the small style.
    @Test func theNewBoundaryAndAQuietLine() throws {
        #expect(near(try Self.row(.new).frame.height, TextStyle.eyebrow.lineHeight))
        let line = try Self.row(.line("Ada allowed it."))
        #expect((line.words as? MessageText)?.string == "Ada allowed it." && near(line.frame.height, MessageRowMeasure.line.lineHeight))
    }

    static let region = ChatItem.Asked(question: "Which region?", choices: [.init(label: "eu-west-1"), .init(label: "us-east-1")])
    static let checks = ChatItem.Asked(question: "Which checks?", header: "Checks", choices: [.init(label: "Unit"), .init(label: "Lint")], multiSelect: true)
    static let own = ChatItem.Asked(question: "What name?", choices: [])

    static func asking(_ questions: [ChatItem.Asked], answered: @escaping @MainActor (ChatAnswer) -> Void = { _ in }) throws -> AskCard {
        let card = AskCard(AskFacts(about: "Claude, for Ada · has a question", body: .questions(questions), buttons: CardButton.offered(.question, always: false), state: .open), look: .light, mono: try ControlsTests.mono(), onAnswer: answered)
        card.frame = NSRect(x: 0, y: 0, width: 420, height: card.height(at: 420))
        card.layoutSubtreeIfNeeded()
        return card
    }

    /// Each question offers its choices and Other; Answer takes a press only once every question
    /// has an answer, and gives the labels chosen, several where it takes several, and Other's
    /// words as the person's own.
    @Test func aQuestionIsAnsweredFromItsChoices() throws {
        var answers: [ChatAnswer] = []
        let card = try Self.asking([Self.region, Self.checks]) { answers.append($0) }
        #expect(card.choices.map(\.label) == ["eu-west-1", "us-east-1", nil, "Unit", "Lint", nil] && card.question.isHidden)
        #expect(card.asked.map(\.string) == ["Which region?", "Checks", "Which checks?"])
        let answer = try #require(card.buttons.first)
        #expect(answer.title == "Answer" && !answer.isEnabled)
        card.choices[1].onChoose()
        #expect(card.choices[1].chosen && !answer.isEnabled, "Answer took a press with a question unanswered")
        card.choices[3].onChoose()
        card.choices[4].onChoose()
        #expect(card.choices[3].chosen && card.choices[4].chosen && answer.isEnabled)
        answer.performClick(nil)
        #expect(answers == [.answer(["Which region?": .chosen(["us-east-1"]), "Which checks?": .chosen(["Unit", "Lint"])])])
        card.choices[2].onWords("eu-north-1")
        #expect(card.choices[2].chosen && !card.choices[1].chosen && card.choices[2].field?.stringValue == "eu-north-1")
        answer.performClick(nil)
        #expect(answers.last == .answer(["Which region?": .own("eu-north-1"), "Which checks?": .chosen(["Unit", "Lint"])]))
    }

    /// Made again in another look, its choices stand in the direction of the card.
    @Test func aCardMadeAgainInAnotherLookKeepsItsChoicesMirrored() throws {
        let card = try Self.asking([Self.region])
        card.userInterfaceLayoutDirection = .rightToLeft
        #expect(card.choices.allSatisfy { $0.userInterfaceLayoutDirection == .rightToLeft })
        card.look = .dark
        #expect(card.choices.count == 3 && card.choices.allSatisfy { $0.userInterfaceLayoutDirection == .rightToLeft })
    }

    /// A question with no choices is the person's own words alone: no mark, no name, never on the
    /// chosen tile.
    @Test func aQuestionWithNoChoicesTakesOwnWordsAlone() throws {
        let card = try Self.asking([Self.own])
        let row = try #require(card.choices.first)
        #expect(card.choices.count == 1 && row.alone && row.name.isHidden && row.field != nil)
        row.onWords("staging-assets")
        #expect(row.chosen && row.fill == nil && card.buttons[0].isEnabled)
    }

    /// While its answer is on its way, Answer stays down and no choice takes a press, each dimmed; once
    /// answered, the choices and the buttons go and its sentence says what came of it.
    @Test func aSendingQuestionIsStillAndAnAnsweredOneIsItsSentence() throws {
        let card = try Self.asking([Self.region])
        card.choices[0].onChoose()
        card.show(.sending(.answer))
        #expect(card.buttons[0].held && card.choices.allSatisfy { !$0.isEnabled && !$0.isHidden } && card.choices[0].chosen)
        let dimmed = card.choices.allSatisfy { row in [row.name, row.about].compactMap(\.self).allSatisfy { abs(Double($0.alphaValue) - Look.dim) < 0.001 } && row.ownWords.map { !$0.isEnabled } ?? true }
        #expect(dimmed, "a sending card's choices are not dimmed")
        let open = card.height(at: 420)
        card.show(.answered("Ada answered: eu-west-1."))
        #expect(card.choices.allSatisfy(\.isHidden) && card.buttons.allSatisfy(\.isHidden) && card.sentence.string == "Ada answered: eu-west-1." && card.height(at: 420) < open)
    }

    /// Two questions worded the same cannot both be answered: Answer stays off with each chosen, and
    /// the card says why where a refusal would; a refusal of the server's is said over it.
    @Test func twoQuestionsWordedTheSameAreSaidUnanswerable() throws {
        let card = try Self.asking([Self.region, Self.region])
        card.choices[0].onChoose()
        card.choices[3].onChoose()
        #expect(!card.buttons[0].isEnabled && !card.refusal.isHidden && card.refusal.string == ChatWords.repeatedQuestions)
        card.show(.open, refused: "Claude no longer waits for this.")
        #expect(card.refusal.string == "Claude no longer waits for this.")
    }

    /// Other's words are typed in the kit's own field, its placeholder in the tertiary ink: its box
    /// drawn pixel for pixel as any other field of the app with the same placeholder at its size.
    @Test(arguments: [Look.light, Look.dark])
    func theOwnWordsAreTheKitsFieldWithATertiaryPlaceholder(_ look: Look) throws {
        let mono = try ControlsTests.mono()
        let row = ChoiceRow(label: nil, about: nil, multiple: false, ink: ChatInk(look: look, mono: mono))
        row.frame = NSRect(x: 0, y: 0, width: 320, height: row.fit(320))
        let own = try #require(row.ownWords), placeholder = try #require(own.field.placeholderAttributedString)
        #expect(own.field === row.field && placeholder.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor(look.textTertiary))
        let ground = NSColor(Tint(look.surface)), backdrop = Backdrop(ground, holding: row)
        backdrop.layoutSubtreeIfNeeded()
        let ordinary = SailTextField(label: nil, placeholder: ChatWords.ownAnswer, size: .small, look: look, mono: mono)
        ordinary.frame = NSRect(origin: .zero, size: own.frame.size)
        let alone = Backdrop(ground, holding: ordinary)
        alone.layoutSubtreeIfNeeded()
        var area = own.convert(own.box, to: backdrop)
        if !backdrop.isFlipped { area.origin.y = backdrop.bounds.height - area.maxY }
        let drawn = try WorkComponentsTests.pixels(backdrop, in: area), plain = try WorkComponentsTests.pixels(alone, in: ordinary.box)
        #expect(!drawn.isEmpty && drawn == plain, "Other's field draws unlike the app's other fields: \(zip(drawn, plain).count { $0 != $1 }) of \(drawn.count) pixels differ")
    }

    /// The field Other's words are typed in.
    static func typing(_ row: ChoiceRow) -> NSTextField? {
        row.field
    }

    /// Right to left, a choice's mark stands at its right and its words end there.
    @Test func aChoiceIsMirroredRightToLeft() throws {
        let meant = ChatItem.Asked(question: "Which region?", choices: [.init(label: "eu-west-1", about: "Nearest the team")])
        let card = try Self.asking([meant])
        card.userInterfaceLayoutDirection = .rightToLeft
        Reading.turn(card, .rightToLeft)
        card.layoutSubtreeIfNeeded()
        let row = card.choices[0], other = card.choices[1], width = Double(row.bounds.width), start = width - ChoiceRow.pad - ChoiceRow.mark - Look.Space.s
        let about = try #require(row.about), field = try #require(other.ownWords), placeholder = try #require(other.field?.placeholderAttributedString)
        #expect(near(row.name.frame.maxX, start) && near(row.name.frame.minX, ChoiceRow.pad))
        #expect(near(about.frame.maxX, start) && near(about.frame.minX, ChoiceRow.pad) && about.alignment == .right)
        #expect(near(field.frame.maxX, start + Look.controlRoom) && near(field.frame.minX, ChoiceRow.pad - Look.controlRoom), "Other's field at \(field.frame)")
        #expect((placeholder.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.alignment == .right, "Other's placeholder is not aligned right")
        let backdrop = Backdrop(NSColor(Tint(Look.light.surface)), holding: row)
        let mark = NSRect(x: width - ChoiceRow.pad - ChoiceRow.mark, y: ChoiceRow.pad, width: ChoiceRow.mark, height: ChoiceRow.mark + ConversationMeasure.choice.drop)
        #expect(backdrop.ink(in: mark, darkerThan: 700) != nil && backdrop.ink(in: NSRect(x: 0, y: ChoiceRow.pad, width: ChoiceRow.pad + ChoiceRow.mark, height: ChoiceRow.mark), darkerThan: 700) == nil, "the mark is not at the right")
    }
}

/// Every view under a root turned to read in a direction, as a window's would be.
@MainActor
enum Reading {
    static func turn(_ view: NSView, _ direction: NSUserInterfaceLayoutDirection) {
        view.userInterfaceLayoutDirection = direction
        view.subviews.forEach { turn($0, direction) }
    }
}

/// Words drawn once, at the start of a box `size` big, on `ground`.
final class Words: NSView {
    private let words: NSAttributedString

    init(_ words: NSAttributedString, ground _: NSColor, size: NSSize) {
        self.words = words
        super.init(frame: NSRect(origin: .zero, size: size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_: NSRect) {
        words.draw(at: NSPoint(x: NSTextField.labelPadding, y: 0))
    }
}

extension ControlsTests {
    /// The brightest pixel of `pixels` (the most ink on a dark ground), or the darkest on a light one.
    static func peak(_ pixels: [[Double]], dark: Bool) throws -> [Double] {
        let sum = { (pixel: [Double]) in pixel.reduce(0, +) }
        return try #require(dark ? pixels.max { sum($0) < sum($1) } : pixels.min { sum($0) < sum($1) })
    }
}
