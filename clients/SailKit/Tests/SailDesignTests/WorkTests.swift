import Foundation
import SailAPI
import SailDesign
import SailVT
import Testing

/// A thread's state read from the wire's facts, its words and marks; what a two-line row, a card
/// on the board and an ask's card say and how they are drawn.
@Suite struct WorkTests {
    static func state(_ facts: ThreadState.Facts) -> ThreadState {
        ThreadState(facts, me: "ada", name: { ["grace": "Grace"][$0] ?? $0 })
    }

    /// An ask before the task's own wait, a wait before a pause, a pause before a turn, a turn
    /// before a done task; nothing else is quiet.
    @Test func aThreadsStateIsTheOneThatAsksMostOfThePerson() {
        #expect(Self.state(.init()) == .quiet)
        #expect(Self.state(.init(stage: .inProgress)) == .quiet)
        #expect(Self.state(.init(stage: .done)) == .done)
        #expect(Self.state(.init(turn: true, stage: .done)) == .working)
        #expect(Self.state(.init(turn: true, agent: true, agentsPaused: true)) == .paused)
        #expect(Self.state(.init(agentsPaused: true)) == .quiet, "a channel's pause says nothing of a thread with no agent")
        #expect(Self.state(.init(turn: true, askTo: "ada", agent: true, agentsPaused: true)) == .needsYou)
        #expect(Self.state(.init(needs: "ada")) == .needsYou)
        #expect(Self.state(.init(turn: true, askTo: "grace", needs: "ada")) == .waiting(on: "Grace"), "the open ask comes before the task's wait")
        #expect(Self.state(.init(needs: "maxi")) == .waiting(on: "maxi"))
    }

    /// Each state says its word, which its glyph's tooltip and VoiceOver say (``Status``), and its mark where the conversation
    /// still says it beside its word.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func eachStateSaysItsWordBesideItsMark(_ name: String, _ look: Look) {
        let states: [ThreadState] = [.quiet, .working, .needsYou, .waiting(on: "Grace"), .paused, .done]
        #expect(states.map(\.said) == [nil, "Working", "Needs you", "Waits on Grace", "Paused", "Done"])
        #expect(states.map { Status($0, stage: nil)?.glyph } == [nil, .working, .needsYou, .waiting, .paused, nil], "a card's glyph is its agent's alone")
        #expect(states.map { $0.mark(look) } == [
            nil, StateMarkPaint(ink: look.text), .needsYou(look), StateMarkPaint(ink: look.textTertiary, hollow: true), StateMarkPaint(ink: look.textSecondary),
            StateMarkPaint(ink: look.textTertiary),
        ], "\(name)")
        #expect(states.map(\.pulses) == [false, true, false, false, false, false])
        #expect(states.map { $0.ink(look) } == [look.textTertiary, look.textTertiary, look.text, look.textTertiary, look.textTertiary, look.textTertiary], "\(name)")
    }

    /// A thread's row: how long ago its newest message came, without "ago", its author's name and words on one line, new while
    /// unread, the one state it leads with as its glyph, its glyph's slot kept; its words for VoiceOver its title and that state's.
    @Test func aThreadsRowSaysItsNewestMessage() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func thread(read: Int, stage: TaskStage? = nil) -> ChannelThread {
            ChannelThread(
                id: "t", channelID: "app", title: "Ship it", visibility: .known(.channel), owner: "ada", participants: ["ada"],
                last: .init(seq: 4, author: "grace", text: "Pushed.\nReady\r\nfor a look.", at: now.addingTimeInterval(-240)), lastReadSeq: read,
                computer: .init(kind: .known(.none), state: .known(.none)), createdAt: now,
                task: stage.map { ChannelThread.BoardTask(stage: .known($0), stageAt: now, accountable: "ada") }
            )
        }
        let unread = TwoLineRow.thread(thread(read: 3), author: "Grace", state: .working, now: now)
        #expect(unread == TwoLineRow(title: "Ship it", time: "4 min", detail: "Grace: Pushed. Ready for a look.", new: true, status: Status(.working, said: "Working"), keepsGlyphSlot: true))
        #expect(unread.said == "Ship it, Working")
        let quiet = TwoLineRow.thread(thread(read: 4), author: "Grace", state: .quiet, now: now)
        #expect(!quiet.new && quiet.status == nil && quiet.keepsGlyphSlot && quiet.said == "Ship it")
        let staged = thread(read: 4, stage: .inReview)
        #expect(TwoLineRow.thread(staged, author: "Grace", state: .quiet, now: now).status == Status(.inReview, said: "In review"), "at rest it says its stage")
        #expect(TwoLineRow.thread(staged, author: "Grace", state: .needsYou, now: now).status == Status(.needsYou, said: "Needs you"), "the agent over the stage")
        #expect(Ago.short(0.4) == "now" && Ago.short(-5) == "now" && Ago.short(30) == "30 s" && Ago.short(61) == "1 min" && Ago.short(2 * 86400) == "2 d")
    }

    /// A thread started with no title (the server's `""`) is named "Untitled thread" by its row, never left a blank row with only
    /// its glyph; one titled keeps its title.
    @Test func anUntitledThreadsRowNamesItUntitled() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func row(_ title: String) -> TwoLineRow {
            let thread = ChannelThread(
                id: "t", channelID: "app", title: title, visibility: .known(.channel), owner: "ada", participants: ["ada"],
                last: .init(seq: 4, author: "grace", text: "Pushed.", at: now), lastReadSeq: 4,
                computer: .init(kind: .known(.none), state: .known(.none)), createdAt: now
            )
            return TwoLineRow.thread(thread, author: "Grace", state: .quiet, now: now)
        }
        #expect(row("").title == "Untitled thread" && row("").said == "Untitled thread")
        #expect(row(" \n").title == "Untitled thread")
        #expect(row("Ship it").title == "Ship it")
        #expect(ThreadWords.title("") == ThreadWords.untitled && ThreadWords.title("Ship it") == "Ship it")
    }

    /// An inbox item's row: its kind's glyph, its thread's title on one line with its own words under it (its words alone where the
    /// thread has no title), its channel and until when it is snoozed folded after them, its time; its words for VoiceOver its kind's
    /// word too, snoozed or not; a kind this client does not know shows no glyph.
    @Test func anInboxItemsRowSaysItsThreadKindChannelAndSnooze() {
        #expect(InboxKind.allCases.map(\.said) == ["Question", "Approval", "Limit reached", "Review", "Waiting on you", "Mention"])
        let ask = InboxLine(kind: .ask, thread: "Deploy\nnotes", text: "Claude wants\nto run", channel: "app", snoozed: nil, time: "4 min")
        #expect(ask.status == Status(.question, said: "Question") && ask.title == "Deploy notes" && ask.text == "Claude wants to run" && ask.time == "4 min")
        #expect(ask.place == "Claude wants to run · # app" && ask.said == "Deploy notes · Claude wants to run · # app · Question")
        let mention = InboxLine(kind: .mention, thread: "", text: "Hi", channel: "acme", snoozed: .nextReply, time: "1 d")
        #expect(mention.title == "Hi" && mention.place == "# acme · until the next reply" && mention.said == "Hi · # acme · Mention · Snoozed until the next reply")
        let review = InboxLine(kind: .review, thread: nil, text: "Hi", channel: "app", snoozed: .until("tomorrow at 9:00"), time: "1 d")
        #expect(review.place == "# app · until tomorrow at 9:00" && review.said == "Hi · # app · Review · Snoozed until tomorrow at 9:00")
        let unknown = InboxLine(kind: nil, thread: nil, text: "Hi", channel: "app", snoozed: nil, time: "1 d")
        #expect(unknown.status == nil && unknown.said == "Hi · # app")
        #expect(InboxLine.Snoozed.nextReply.said == "Snoozed until the next reply" && InboxLine.Snoozed.until("9:00").said == "Snoozed until 9:00")
        #expect(Snooze.allCases.map(\.title) == ["Snooze for an hour", "Snooze until tomorrow", "Snooze until the next reply"])
        #expect(TaskStage.allCases.map(\.said) == ["Ready", "In progress", "In review", "Done", "Dropped"])
        #expect(TaskStage.allCases.map(\.rawValue) == ["ready", "in_progress", "in_review", "done", "dropped"])
    }

    /// The two-line row's measures are the system's steps and styles.
    @Test func aTwoLineRowsMeasuresAreSteps() {
        #expect(TwoLineRowMeasure.title == .label && TwoLineRowMeasure.time == .micro && TwoLineRowMeasure.detail == .small)
        #expect(TwoLineRowMeasure.glyphSlot == 24 && TwoLineRowMeasure.gap == 8)
        #expect(TwoLineRowMeasure.title.lineHeight + TwoLineRowMeasure.detail.lineHeight < Look.Size.rowTwoLine - Look.hairline)
    }

    /// A card on the board is filled as a row is and never at rest, pressed over chosen over hover;
    /// pending, it is dimmed and answers neither the pointer nor a press, chosen or not.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aBoardCardIsFilledAsARowIs(_ name: String, _ look: Look) {
        func paint(_ state: BoardCardState) -> BoardCardPaint {
            BoardCardPaint(state, look: look)
        }
        #expect(paint(.init()).fill == nil && !paint(.init()).strong && paint(.init()).opacity == 1, "\(name)")
        #expect(paint(.init(hovered: true)).fill == look.fillHover && paint(.init(hovered: true)).strong)
        #expect(paint(.init(chosen: true, hovered: true)).fill == look.fillChosen)
        #expect(paint(.init(chosen: true, hovered: true, pressed: true)).fill == look.fillPressed)
        let pending = paint(.init(hovered: true, pressed: true, pending: true))
        #expect(pending.fill == nil && !pending.strong && pending.opacity == Look.dim)
        #expect(paint(.init(chosen: true, pending: true)).fill == look.fillChosen && paint(.init(chosen: true, pending: true)).strong)
        #expect(Set([BoardCardState(), .init(hovered: true), .init(chosen: true), .init(pending: true)].map { paint($0).edge }) == [look.separatorStrong])
        #expect(BoardCardFacts(title: "t", claimant: nil, state: .quiet).claim == "Unclaimed" && BoardCardFacts(title: "t", claimant: "Grace", state: .quiet).claim == "Grace")
        #expect(BoardCardMeasure.padding == Look.Space.m && BoardCardMeasure.radius == Look.Corner.box && BoardCardMeasure.titleLines == 2)
    }

    /// An ask's card is edged in the strong line while it waits for the person, sent or not, the
    /// design's approval card; once answered or withdrawn, in the line, its eyebrow quiet.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func anOpenAsksCardIsEdgedInTheStrongLine(_ name: String, _ look: Look) {
        for state in [AskState.open, .sending(.allow)] {
            #expect(state.open && AskCardPaint(state, look: look) == AskCardPaint(.open, look: look) && AskCardPaint(state, look: look).edge == look.separatorStrong, "\(name)")
            #expect(AskCardPaint(state, look: look).eyebrow == look.text)
        }
        for state in [AskState.answered("Ada allowed it."), .withdrawn("Claude stopped.")] {
            #expect(!state.open && AskCardPaint(state, look: look).edge == look.separator && AskCardPaint(state, look: look).eyebrow == look.textTertiary, "\(name)")
        }
        #expect(AskCardMeasure.radius == Look.Corner.box && AskCardMeasure.padding == Look.Space.l && AskCardMeasure.question == TextStyle.body.weighted(.semibold))
    }
}
