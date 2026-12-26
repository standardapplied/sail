import Foundation
import SailAPI
import SailChat
import SailDesign
import SailSession
import SwiftUI
import Testing
import UIKit
@testable import SailTouchChat
import SailTouchLook

extension LineDraws {
    /// The rows of a thread's conversation as the phone says them: a message's head to VoiceOver, an agent's folded work, the
    /// sub-threads block, a routine's wake as a divider, and an ask's card with its answers.
    @MainActor
    struct RowsTests {
        // MARK: A message's head

        /// The outlined square says agent to the eye; VoiceOver says it in words, with the short age said as one.
        @Test func aHeadSaysItsAuthorThatItIsAnAgentAndWhen() {
            #expect(HeadSpeech.said(name: "Claude Code", agent: true, comment: false, time: "12 min") == "Claude Code, agent, 12 min ago")
            #expect(HeadSpeech.said(name: "Uday", agent: false, comment: false, time: "14 min") == "Uday, 14 min ago")
            #expect(HeadSpeech.said(name: "Uday", agent: false, comment: false, time: "now") == "Uday, now")
            #expect(HeadSpeech.said(name: "Ravi", agent: false, comment: true, time: "40 s") == "Ravi, Comment, 40 s ago")
            #expect(HeadSpeech.said(name: "Chief of Staff", agent: true, comment: false, time: "8:31") == "Chief of Staff, agent, 8:31")
            #expect(HeadSpeech.said(name: "Claude Code", agent: true, comment: false, time: nil, working: true) == "Claude Code, agent, working")
        }

        // MARK: Folded work

        @Test func foldedWorkLaysOutNoStepAndOpenAtMostAHundred() {
            let many = (0 ..< 5_000).map { MessageFacts.Step("Read", target: "file\($0).swift") }
            #expect(StepsRow.laidOut(MessageFacts.Steps(count: 5_000, worked: 600, open: false, lines: many)) == 0)
            #expect(StepsRow.laidOut(MessageFacts.Steps(count: 5_000, worked: 600, open: true, lines: many)) == StepsRow.shown)
            #expect(StepsRow.laidOut(MessageFacts.Steps(count: 3, worked: 40, open: true, lines: Array(many.prefix(3)))) == 3)
            #expect(StepsRow.laidOut(MessageFacts.Steps(count: 3, worked: 40, open: true)) == 0, "open while its steps are read")
            #expect(StepsRow.more(4_900) == "and 4900 more")
        }

        /// An agent's folded work stands right under the words it did, and a press of it asks its line's key to open or fold.
        @Test func foldedWorkStandsUnderItsWordsAndTogglesByItsKey() {
            let steps = ThreadLine(key: .message("t.3"), facts: .message(.steps(.init(count: 14, worked: 130))))
            #expect(ThreadLineView(steps).above == 0)
            #expect(ThreadLineView(ThreadLine(key: .message("t.2"), facts: .message(.said(by: .init("Claude Code", agent: true), at: "12 min", text: "Done.", grouped: false)))).above == ConversationMeasure.gap)
            #expect(ThreadWords.folded(steps: 14, seconds: 130) == "14 steps · 2 min")
        }

        // MARK: Sub-threads

        @Test func theBlocksHeadCountsItsWorkingAndARowSaysHowLongOrWhatItIsDoing() {
            let facts = SpawnFacts(rows: [
                .init(id: "c1", title: "Drive steps", status: Status(.working, said: "Working"), agent: ProgramMark(.claudeCode, said: "Claude Code"), said: "Working · 6 min", takesOver: true, span: "6 min"),
                .init(id: "c2", title: "Update the design spec", status: Status(.done, said: "Done"), agent: ProgramMark(.codex, said: "Codex"), said: "Done"),
            ], running: 1)
            #expect(SpawnBlockView.head(facts) == "2 sub-threads · 1 working")
            #expect(facts.rows.map(\.short) == ["6 min", "Done"])
            #expect(SpawnBlockView.head(SpawnFacts(rows: [facts.rows[1]], running: 0)) == "1 sub-thread")
            #expect(facts.rows[0].voiced == "Drive steps, Claude Code, Working · 6 min")
        }

        // MARK: A routine's wake

        private static let calendar = Calendar(identifier: .gregorian)
        private static let now = Date(timeIntervalSince1970: 1_798_000_000)

        private func wake(_ trigger: ChannelMessage.Woke.Trigger?, _ label: String?, text: String = "Woke", day: Date? = nil) -> ThreadLine {
            let woke = ChannelMessage.Woke(trigger: trigger.map(Open.known), label: label)
            return ThreadLine(key: .message("t.1"), facts: .message(.line(text)), day: day, divider: WakeDivider(woke, text: text))
        }

        @Test func aWakeIsADividerOfWhatWokeItForEachTrigger() {
            let words = { (line: ThreadLine) in line.divider.map { ThreadLineView.words(of: $0, day: line.day, now: Self.now, calendar: Self.calendar) } }
            #expect(words(wake(.schedule, "weekdays 08:30")) == "Woke on schedule · weekdays 08:30")
            #expect(words(wake(.event, "a new thread in # sales")) == "Woke on a new thread in # sales")
            #expect(words(wake(.manual, "Uday")) == "Woke on request · Uday")
            #expect(words(wake(nil, nil, text: "Woke on a push")) == "Woke on a push")
            #expect(ThreadLineView(wake(.schedule, "weekdays 08:30")).saysDay && ThreadLineView(wake(.schedule, "weekdays 08:30")).above == ConversationMeasure.gap)
        }

        /// On the first line of its day the wake and the day's name are one line, not two stacked.
        @Test func aWakeThatOpensADayJoinsItsName() {
            let today = Self.calendar.startOfDay(for: Self.now)
            let line = wake(.schedule, "weekdays 08:30", day: today)
            #expect(line.divider.map { ThreadLineView.words(of: $0, day: line.day, now: Self.now, calendar: Self.calendar) } == "Today · woke on schedule")
            #expect(ThreadLineView(line).saysDay, "the screen draws no day's name over it")
            let said = ThreadLine(key: .message("t.2"), facts: .message(.line("Started sub-thread: Drive")), day: today)
            #expect(!ThreadLineView(said).saysDay, "any other note stays its quiet line under the day")
        }

        // MARK: Asks

        private static let permission = CardButton.offered(.permission, always: true)

        private func ask(_ approval: ApprovalFacts?, buttons: [CardButton] = permission, state: AskState = .open, body: AskBody = .words("Tag and publish 0.84.18")) -> AskFacts {
            AskFacts(about: "Claude Code, for Uday · wants to run a command", body: body, buttons: buttons, state: state, approval: approval)
        }

        private static let plan = ApprovalFacts(asks: .plan([.init(title: "Answer the CTO questions", agent: ProgramMark(.claudeCode, said: "Claude Code"))]), question: "Start 1 sub-thread?", allow: "Start", deny: "Not now")
        private static let post = ApprovalFacts(asks: .post(text: "Heads up."), question: "Reply in Northwind renewal?", allow: "Approve and send", deny: "Deny", alwaysAllow: "Always allow in # sales")

        @Test func aPlanIsStartedOrPutOffAndOffersNothingMore() {
            let plan = ask(Self.plan, buttons: CardButton.offered(.permission, always: false))
            #expect(AskCardContent.title(plan) == "Start 1 sub-thread?" && AskCardContent.glyph(plan) == .approval)
            let main: [AskActions.Action] = [.init(title: "Start", decision: .allow, primary: true, busy: "Starting"), .init(title: "Not now", decision: .deny, primary: false, busy: "Declining")]
            #expect(AskActions.of(plan) == AskActions(main: main, more: []))
        }

        @Test func aPostIsApprovedOrDeniedWithTheStandingGrantInTheMenuOnlyWhereTheAskOffersIt() {
            let post = ask(Self.post)
            #expect(AskCardContent.title(post) == "Reply in Northwind renewal?")
            #expect(AskActions.of(post).main == [.init(title: "Approve and send", decision: .allow, primary: true, busy: "Sending"), .init(title: "Deny", decision: .deny, primary: false, busy: "Denying")])
            #expect(AskActions.of(post).more == [.init(title: "Always allow in # sales", decision: .allowAlways, primary: false, busy: "Allowing")])
            #expect(AskActions.of(ask(Self.post, buttons: CardButton.offered(.permission, always: false))).more.isEmpty, "the ask's options do not take allow_always")
        }

        @Test func aPlainAskKeepsItsOwnButtonsThePrimaryAndTheRefusalSideBySide() {
            let plain = ask(nil)
            #expect(AskCardContent.title(plain) == "Claude Code, for Uday · wants to run a command")
            #expect(AskActions.of(plain).main.map(\.title) == ["Allow", "Don’t allow"] && AskActions.of(plain).main.map(\.primary) == [true, false])
            #expect(AskActions.of(plain).more.map(\.decision) == [.allowAlways])
            #expect(AskActions.of(plain).main.map(\.busy) == ["Allowing", "Denying"], "an answer's busy words are its decision's, not its title's")
            let planned = ask(nil, buttons: CardButton.offered(.plan, always: false))
            #expect(AskActions.of(planned).main.map(\.busy) == ["Approving", "Sending"])
            let question = ask(nil, buttons: CardButton.offered(.question, always: false), body: .questions([]))
            #expect(AskActions.of(question).main.map(\.decision) == [.answer] && AskActions.of(question).more.isEmpty && AskCardContent.glyph(question) == .question)
        }

        @Test func anAskPutToSomeoneElseOffersNoAnswer() {
            #expect(AskActions.of(ask(Self.post, buttons: [])).isEmpty && AskActions.of(ask(nil, buttons: [])).isEmpty)
        }

        @Test func anAnsweredOrWithdrawnAskIsOneQuietLine() {
            #expect(AskCardContent.closed(ask(Self.plan, state: .answered("Uday allowed it."))) == "Start 1 sub-thread? Uday allowed it.")
            #expect(AskCardContent.closed(ask(nil, state: .withdrawn("The turn ended."))) == "Claude Code, for Uday · wants to run a command · The turn ended.")
            #expect(AskCardContent.closed(ask(nil)).isEmpty)
        }
    }
}
