import AppKit
import SailAPI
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
        let rightToLeft = direction == .rightToLeft
        for facts in [Self.owner, ThreadHeaderFacts(title: Self.long, restricted: true)] {
            let least = Self.header(facts).least
            for width in stride(from: least.rounded(.up), through: 700, by: 3) {
                for state in states {
                    let header = Self.header(facts, state: state, width: width, direction: direction), said = "\(width) pt \(direction) \(state) \(facts.switches)"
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
            }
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
        var tried = 0
        failed.onTryAgain = { tried += 1 }
        again.performClick(nil)
        #expect(tried == 1)
    }

    /// Folded work is one line saying it, its chevron shut; open, its steps' lines under it,
    /// indented; a release on the line is the row's to pass on, one under it is not.
    @Test func foldedWorkOpensToItsSteps() throws {
        let shut = try Self.row(.steps(MessageFacts.Steps(count: 14, worked: 372)))
        #expect(shut.steps.count == 1 && shut.steps[0].words.stringValue == "Worked for 6 min, 14 steps" && shut.steps[0].chevron == false)
        #expect(near(shut.frame.height, ConversationMeasure.listedRow))
        let open = try Self.row(.steps(MessageFacts.Steps(count: 2, worked: 40, open: true, lines: [.init("Read", target: "A.swift"), .init("Ran", target: "swift test", meta: "failed", failed: true)])))
        #expect(open.steps.map(\.words.stringValue) == ["Worked for 40 s, 2 steps", "Read", "Ran"] && open.steps[0].chevron == true && open.steps[2].meta.stringValue == "failed")
        #expect(open.steps.dropFirst().allSatisfy { near($0.frame.minX, ConversationMeasure.listIndent) })
        #expect(near(open.frame.height, 3 * ConversationMeasure.listedRow + 2 * ConversationMeasure.listedGap))
        let window = TestWindow(contentRect: open.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = open
        var opened = 0
        open.onSteps = { opened += 1 }
        open.mouseUp(with: try Self.mouse(at: NSPoint(x: 100, y: ConversationMeasure.listedRow / 2), in: open))
        #expect(opened == 1)
        open.mouseUp(with: try Self.mouse(at: NSPoint(x: 100, y: ConversationMeasure.listedRow + 10), in: open))
        #expect(opened == 1, "a release on a step's line opened the work")
    }

    static func mouse(at point: NSPoint, in view: NSView) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil,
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
        #expect(answers == [.answer(["Which region?": .init(chosen: ["us-east-1"]), "Which checks?": .init(chosen: ["Unit", "Lint"])])])
        card.choices[2].onWords("eu-north-1")
        #expect(card.choices[2].chosen && !card.choices[1].chosen && card.choices[2].field?.stringValue == "eu-north-1")
        answer.performClick(nil)
        #expect(answers.last == .answer(["Which region?": .init(own: "eu-north-1"), "Which checks?": .init(chosen: ["Unit", "Lint"])]))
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

    /// While its answer is on its way, Answer stays down and no choice takes a press; once
    /// answered, the choices and the buttons go and its sentence says what came of it.
    @Test func aSendingQuestionIsStillAndAnAnsweredOneIsItsSentence() throws {
        let card = try Self.asking([Self.region])
        card.choices[0].onChoose()
        card.show(.sending(.answer))
        #expect(card.buttons[0].held && card.choices.allSatisfy { !$0.isEnabled && !$0.isHidden } && card.choices[0].chosen)
        let open = card.height(at: 420)
        card.show(.answered("Ada answered: eu-west-1."))
        #expect(card.choices.allSatisfy(\.isHidden) && card.buttons.allSatisfy(\.isHidden) && card.sentence.string == "Ada answered: eu-west-1." && card.height(at: 420) < open)
    }

    /// Right to left, a choice's mark stands at its right and its words end there.
    @Test func aChoiceIsMirroredRightToLeft() throws {
        let card = try Self.asking([Self.region])
        card.userInterfaceLayoutDirection = .rightToLeft
        Reading.turn(card, .rightToLeft)
        card.layoutSubtreeIfNeeded()
        let row = card.choices[0]
        #expect(near(row.name.frame.maxX, row.bounds.width - ChoiceRow.pad - ChoiceRow.mark - Look.Space.s) && near(row.name.frame.minX, ChoiceRow.pad))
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
