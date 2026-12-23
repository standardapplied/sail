import Foundation
import SailAPI
import SailDesign
import Testing

/// What a card says of a company agent's ask for leave (``ApprovalFacts``), a routine's wake as a divider (``WakeDivider``), and an
/// agent's folded work on the phone's one line.
@Suite struct ApprovalsTests {
    private static let here = "c-acme", sales = "c-sales"
    private static let both: [Open<ChatDecision>] = [.known(.allow), .known(.allowAlways), .known(.deny)]

    private static func post(thread: String? = "Northwind renewal", channel: String? = "sales", scope: Bool = true, kind: String = "channel_outbound_post") -> Approval {
        Approval(
            action: .known(.postMessage), agent: "claude-code", targetChannelID: Self.sales, targetChannelName: channel, targetThreadID: thread.map { _ in "t-north" },
            targetThreadTitle: thread, text: "Heads up: redlines are ready.", alwaysAllowScope: scope ? .init(kind: kind, channelID: Self.sales, channelName: "sales") : nil
        )
    }

    @Test func aPlanAsksToStartItsThreadsNamingAChannelOnlyWhereItIsAnotherOne() throws {
        let plan = Approval(action: .known(.spawnPlan), spawnPlan: [
            .init(channelID: Self.here, channelName: "acme", title: "Verify staging deploy", agent: "claude-code"),
            .init(channelID: Self.sales, channelName: "sales", title: "Draft renewal summary", agent: "codex"),
            .init(title: "Chase the invoice", agent: "someone-else"),
        ])
        let facts = try #require(ApprovalFacts(plan, channel: Self.here, options: [.known(.allow), .known(.deny)]))
        #expect(facts.question == "Start 3 sub-threads?" && facts.allow == "Start" && facts.deny == "Not now" && facts.alwaysAllow == nil)
        #expect(facts.asks == .plan([
            .init(title: "Verify staging deploy", agent: ProgramMark.of(harness: "claude-code"), channel: nil),
            .init(title: "Draft renewal summary", agent: ProgramMark.of(harness: "codex"), channel: "sales"),
            .init(title: "Chase the invoice", agent: nil, channel: nil),
        ]))
        #expect(ApprovalFacts(Approval(action: .known(.spawnPlan), spawnPlan: [.init(title: "One")]), channel: nil, options: [])?.question == "Start 1 sub-thread?")
        #expect(ApprovalFacts(Approval(action: .known(.spawnPlan), spawnPlan: []), channel: nil, options: []) == nil)
    }

    @Test func aPostAsksWhereItGoesShowsItsWholeTextAndOffersTheGrantOnlyWhereBothSayItMay() throws {
        let thread = try #require(ApprovalFacts(Self.post(), channel: Self.here, options: Self.both))
        #expect(thread.question == "Reply in Northwind renewal?" && thread.asks == .post(text: "Heads up: redlines are ready."))
        #expect(thread.allow == "Approve and send" && thread.deny == "Deny" && thread.alwaysAllow == "Always allow in # sales")
        #expect(ApprovalFacts(Self.post(thread: nil), channel: Self.here, options: Self.both)?.question == "Post in # sales?")
        #expect(ApprovalFacts(Self.post(), channel: Self.here, options: [.known(.allow), .known(.deny)])?.alwaysAllow == nil, "options do not take it")
        #expect(ApprovalFacts(Self.post(scope: false), channel: Self.here, options: Self.both)?.alwaysAllow == nil, "no scope is named")
        #expect(ApprovalFacts(Self.post(kind: "any_outbound_post"), channel: Self.here, options: Self.both)?.alwaysAllow == nil, "a grant this app cannot say")
        #expect(ApprovalFacts(Self.post(thread: nil, channel: nil), channel: Self.here, options: Self.both) == nil, "nowhere to say")
    }

    @Test func anotherActionIsAskedInTheAsksOwnWords() {
        for action in [Approval.Action.spawnThread, .taskSet, .mcpTool] {
            #expect(ApprovalFacts(Approval(action: .known(action), text: "x"), channel: nil, options: Self.both) == nil)
        }
        #expect(ApprovalFacts(Approval(action: .unknown("send_fax"), text: "x"), channel: nil, options: Self.both) == nil)
    }

    /// Joined with its day's name a schedule's or a request's wake drops its label, so the one line stays short; an event's label
    /// is what woke it and stays.
    @Test func aWakeSaysWhatWokeItAndJoinsTheDayItOpens() {
        let schedule = WakeDivider(.init(trigger: .known(.schedule), label: "weekdays 08:30"), text: "Woke on schedule, weekdays 08:30")
        #expect(schedule.words == "Woke on schedule · weekdays 08:30")
        #expect(schedule.after(day: "Today") == "Today · woke on schedule")
        #expect(WakeDivider(.init(trigger: .known(.manual), label: "Uday"), text: "").after(day: "Today") == "Today · woke on request")
        let event = WakeDivider(.init(trigger: .known(.event), label: "a new thread in # sales"), text: "Woke")
        #expect(event.words == "Woke on a new thread in # sales" && event.after(day: "Yesterday") == "Yesterday · woke on a new thread in # sales")
        #expect(WakeDivider(.init(trigger: .known(.manual), label: "Uday"), text: "").words == "Woke on request · Uday")
    }

    @Test func aWakeWithNoLabelOrAnUnknownTriggerSaysTheNotesOwnText() {
        let unlabelled = WakeDivider(.init(trigger: .known(.schedule), label: nil), text: "Chief of Staff woke on schedule")
        #expect(unlabelled.words == "Chief of Staff woke on schedule")
        #expect(unlabelled.after(day: "Today") == "Today · Chief of Staff woke on schedule", "the server's words are not re-cased")
        #expect(WakeDivider(.init(trigger: .unknown("webhook"), label: "GitHub push"), text: "Woke on a push").words == "Woke on a push")
        #expect(WakeDivider(.init(trigger: .known(.schedule), label: ""), text: "").words == "Woke on schedule")
        #expect(WakeDivider(.init(trigger: nil, label: nil), text: "").words == "Woke")
    }

    @Test func foldedWorkOnOneLineSaysHowManyStepsAndHowLong() {
        #expect(ThreadWords.folded(steps: 14, seconds: 130) == "14 steps · 2 min")
        #expect(ThreadWords.folded(steps: 1, seconds: 40) == "1 step · 40 s")
        #expect(ThreadWords.folded(steps: 3, seconds: 0.4) == "3 steps", "a turn that took no time says none")
    }

    @Test func aSubThreadsRowSaysHowLongItsAgentHasWorkedElseWhatItIsDoing() {
        #expect(SpawnFacts.Row(id: "a", title: "Drive", said: "Working · 6 min", span: "6 min").short == "6 min")
        #expect(SpawnFacts.Row(id: "b", title: "Spec", said: "Done").short == "Done")
        #expect(SubThreadWords.compactHead(2, working: 1) == "2 sub-threads · 1 working" && SubThreadWords.compactHead(1, working: 0) == "1 sub-thread")
    }
}
