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

    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func eachStateSaysItsWordBesideItsMark(_ name: String, _ look: Look) {
        let states: [ThreadState] = [.quiet, .working, .needsYou, .waiting(on: "Grace"), .paused, .done]
        #expect(states.map(\.said) == [nil, "Working", "Needs you", "Waits on Grace", "Paused", "Done"])
        #expect(states.map { $0.mark(look) } == [
            nil, StateMarkPaint(ink: Tint(look.accent)), .needsYou(look), StateMarkPaint(ink: look.textTertiary, hollow: true), StateMarkPaint(ink: Tint(look.warning)),
            StateMarkPaint(ink: Tint(look.success)),
        ], "\(name)")
        #expect(states.map(\.pulses) == [false, true, false, false, false, false])
        #expect(states.map { $0.ink(look) } == [look.textTertiary, look.textTertiary, look.text, look.textTertiary, look.textTertiary, look.textTertiary], "\(name)")
    }

    /// A thread's row: how long ago its newest message came, its author's name and words on one
    /// line, new while unread, its mark's slot kept.
    @Test func aThreadsRowSaysItsNewestMessage() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func thread(read: Int) -> ChannelThread {
            ChannelThread(
                id: "t", channelID: "app", title: "Ship it", visibility: .known(.channel), owner: "ada", participants: ["ada"],
                last: .init(seq: 4, author: "grace", text: "Pushed.\nReady\r\nfor a look.", at: now.addingTimeInterval(-240)), lastReadSeq: read,
                computer: .init(kind: .known(.none), state: .known(.none)), createdAt: now
            )
        }
        let unread = TwoLineRow.thread(thread(read: 3), author: "Grace", state: .working, now: now)
        #expect(unread == TwoLineRow(title: "Ship it", time: "4 min ago", detail: "Grace: Pushed. Ready for a look.", new: true, keepsMarkSlot: true, state: .working))
        #expect(!TwoLineRow.thread(thread(read: 4), author: "Grace", state: .quiet, now: now).new)
    }

    /// An inbox item's row: what it says on one line, its channel and what it asks, or until when
    /// it is snoozed; no mark and no slot.
    @Test func anInboxItemsRowSaysItsChannelAndWhatItAsks() {
        #expect(InboxKind.allCases.map(\.said) == ["Question", "Approval", "Limit reached", "Review", "Waiting on you", "Mention"])
        #expect(TwoLineRow.inbox(.ask, text: "Claude wants\nto run", channel: "app", ago: "4 min ago", snoozed: nil)
            == TwoLineRow(title: "Claude wants to run", time: "4 min ago", detail: "# app · Question"))
        #expect(TwoLineRow.inbox(.mention, text: "Hi", channel: "acme", ago: "1 d ago", snoozed: .nextReply).detail == "# acme · Snoozed until the next reply")
        #expect(TwoLineRow.inbox(.review, text: "Hi", channel: "app", ago: "1 d ago", snoozed: .until("tomorrow at 9:00")).detail == "# app · Snoozed until tomorrow at 9:00")
        #expect(Snooze.allCases.map(\.title) == ["Snooze for an Hour", "Snooze Until Tomorrow", "Snooze Until the Next Reply"])
        #expect(TaskStage.allCases.map(\.said) == ["Ready", "In progress", "In review", "Done", "Dropped"])
        #expect(TaskStage.allCases.map(\.rawValue) == ["ready", "in_progress", "in_review", "done", "dropped"])
    }

    /// The two-line row's measures are the system's steps and styles.
    @Test func aTwoLineRowsMeasuresAreSteps() {
        #expect(TwoLineRowMeasure.title == .label && TwoLineRowMeasure.time == .micro && TwoLineRowMeasure.detail == .small)
        #expect(TwoLineRowMeasure.markSlot == 12 && TwoLineRowMeasure.gap == 8 && TwoLineRowMeasure.markGap == 4)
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
        #expect(BoardCardMeasure.padding == Look.Space.m && BoardCardMeasure.radius == Look.Corner.panel && BoardCardMeasure.titleLines == 2)
    }

    /// An ask's card is edged in the accent while it waits for the person, sent or not; once
    /// answered or withdrawn, in the strong hairline, its eyebrow quiet.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func anOpenAsksCardIsEdgedInTheAccent(_ name: String, _ look: Look) {
        for state in [AskState.open, .sending(.allow)] {
            #expect(state.open && AskCardPaint(state, look: look) == AskCardPaint(.open, look: look) && AskCardPaint(state, look: look).edge == Tint(look.accent), "\(name)")
            #expect(AskCardPaint(state, look: look).eyebrow == look.text)
        }
        for state in [AskState.answered("Ada allowed it."), .withdrawn("Claude stopped.")] {
            #expect(!state.open && AskCardPaint(state, look: look).edge == look.separatorStrong && AskCardPaint(state, look: look).eyebrow == look.textTertiary, "\(name)")
        }
        #expect(AskCardMeasure.radius == Look.Corner.surface && AskCardMeasure.padding == Look.Space.l && AskCardMeasure.question == TextStyle.body.weighted(.semibold))
    }
}
