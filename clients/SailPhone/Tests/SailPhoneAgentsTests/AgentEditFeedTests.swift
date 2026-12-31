import Foundation
import SailAPI
import SailPanels
@testable import SailPhoneAgents
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo
import SailPhoneShell
import SailSession
import Testing

/// An agent's edit page's feed on the demo's server: it reads the agent whole as it shows and lets it go when it goes; a new agent's
/// page is saved as one create then its triggers and grants, its webhook's secret shown once; the launch fills and types the page as
/// the frames need.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct AgentEditFeedTests {
    private func started(_ mode: DemoAgentWrites.Mode = .ok) async -> PhoneSession {
        let server = DemoServer(goldens: Goldens.root, scripts: [DemoAgentWrites(mode: mode), DemoAgents(mode: .busy)])
        let session = PhoneSession(client: SailClient(transport: server, token: "demo"))
        session.start()
        await AgentsFeedTests.until(session) { session.store.me != nil }
        return session
    }

    private let reading = AgentsReading(standing: { AgentsStanding(admin: true, writes: true) }, refresh: {}, server: { URL(string: "https://sail.example.com") })

    @Test func anAgentsPageReadsItWholeAndLetsItGo() async {
        let session = await started()
        var feed: AgentEditFeed? = AgentEditFeed(session: session, agent: DemoAgentWrites.deal, reading: reading)
        feed?.start()
        await AgentsFeedTests.until(session) { feed?.editor.form != nil }
        let form = feed?.editor.form
        #expect(form?.values.name == "Deal Desk" && form?.triggers.count == 3 && form?.granted(.knowledgeRead).count == 2 && form?.mayEdit == true)
        feed = nil
        #expect(session.store.heldAgent(DemoAgentWrites.deal) == nil, "gone, it lets go of what it held")
    }

    @Test func aNewAgentOfAChannelStartsAtHomeThereWithNothingToDiscard() async {
        let session = await started()
        let feed = AgentEditFeed(session: session, agent: nil, home: DemoCompany.recordedChannel, reading: reading)
        feed.start()
        #expect(feed.editor.form?.values.channelID == DemoCompany.recordedChannel && feed.editor.form?.changed == false)
    }

    @Test func aNewAgentFilledByTheLaunchIsSavedAndItsWebhookShownOnce() async {
        let session = await started()
        let feed = AgentEditFeed(session: session, agent: nil, reading: reading)
        feed.start()
        var launch = AgentFormLaunch()
        launch.fills = true
        var sheet: AgentEditSheet?
        var advanced = false, asks = false
        launch.apply(to: feed.editor, sheet: &sheet, advanced: &advanced, asksDelete: &asks)
        #expect(feed.editor.form?.saves == true && feed.editor.form?.triggers.count == 3 && sheet == nil && !advanced && !asks)
        await feed.editor.save()
        #expect(feed.editor.id == DemoAgentWrites.made && feed.editor.form?.changed == false)
        #expect(feed.editor.webhooks.map(\.address) == ["https://sail.example.com/v1/webhooks/triggers/trg_demo_webhook"])
        feed.editor.closeWebhook("trg_demo_webhook")
        #expect(feed.editor.webhooks.isEmpty)
    }

    @Test func aNameTakenIsSaidUnderTheName() async {
        let session = await started(.nameTaken)
        let feed = AgentEditFeed(session: session, agent: nil, reading: reading)
        feed.start()
        var launch = AgentFormLaunch()
        launch.fills = true
        var sheet: AgentEditSheet?
        var advanced = false, asks = false
        launch.apply(to: feed.editor, sheet: &sheet, advanced: &advanced, asksDelete: &asks)
        await feed.editor.save()
        #expect(feed.editor.id == nil && feed.editor.form?.refusals[.name] == FieldProblem("Agent slug 'morning-triage' already exists.", remedy: "Try 'morning-triage-2'."))
    }

    @Test func theLaunchOpensWhatEachFrameShows() {
        var launch = AgentFormLaunch()
        launch.trigger = "cron"
        launch.cron = "not-a-cron"
        let typed = launch.typed(TriggerDraft(kind: .schedule, zone: "UTC", channel: nil))
        #expect(launch.triggerKind == .schedule && typed.preset == .custom && typed.cron == "not-a-cron" && typed.problem == AgentFormWords.cronFields)
        launch.trigger = "event"
        #expect(launch.triggerKind == .event && launch.typed(typed) == typed)
        launch.trigger = nil
        #expect(launch.triggerKind == nil)
    }

    @Test func aRowSaysItsFirstLineAndEachKindItsGlyph() {
        #expect(AgentRow.firstLine("  You keep every renewal moving.\nStart from the quotes.") == "You keep every renewal moving.")
        #expect(AgentRow.firstLine("\n\n") == nil && AgentRow.firstLine("") == nil)
        #expect([RoutineTrigger.Kind.schedule, .event, .webhook, .manual].map(AgentTriggerRowView.glyph) == [.calendar, .bolt, .webhook, .byHand])
        var values = AgentValues()
        values.dailyBudgetCents = 2000
        values.budgetCents = 1250
        let english = Locale(identifier: "en_US"), german = Locale(identifier: "de_DE")
        #expect(AgentFieldSheet.shown(.dailyBudget, values, locale: english) == "20" && AgentFieldSheet.shown(.budget, values, locale: english) == "12.50")
        #expect(AgentFieldSheet.shown(.budget, values, locale: german) == "12,50")
        values.dailyBudgetCents = 0
        #expect(AgentFieldSheet.shown(.dailyBudget, values, locale: english) == "")
    }

    /// The page's guard holds neither the editor nor itself: gone, the page lets the editor go.
    @Test func thePagesGuardKeepsNothingAliveOnceThePageGoes() async {
        let session = await started()
        var feed: AgentEditFeed? = AgentEditFeed(session: session, agent: DemoAgentWrites.deal, reading: reading)
        let watcher = EditWatcher()
        feed?.guarding(watcher, page: .agentEdit(DemoAgentWrites.deal)) {}
        feed?.start()
        weak var editor = feed?.editor
        weak var guarded = watcher
        #expect(editor != nil && guarded != nil)
        feed = nil
        #expect(editor == nil, "the guard's closures hold the editor weakly")
        #expect(!watcher.holdsUnsaved)
    }

    /// Leaving while a save is on its way waits, asking nothing; it waits too for the secret the save made to be seen; then, nothing
    /// left unsaved, the leave goes on by itself.
    @Test func aLeaveWhileASaveIsOnItsWayWaitsForItAndForItsSecret() async {
        let session = await started()
        let feed = AgentEditFeed(session: session, agent: nil, reading: reading)
        let watcher = EditWatcher()
        var asked = 0, left = 0
        feed.guarding(watcher, page: .agentEdit(nil)) { asked += 1 }
        feed.start()
        var launch = AgentFormLaunch()
        launch.fills = true
        var sheet: AgentEditSheet?
        var advanced = false, asks = false
        launch.apply(to: feed.editor, sheet: &sheet, advanced: &advanced, asksDelete: &asks)
        let saving = Task { await feed.editor.save() }
        var turns = 0
        while feed.editor.form?.saving != true, turns < 1000 {
            await Task.yield()
            turns += 1
        }
        #expect(feed.editor.form?.saving == true && watcher.holdsUnsaved)
        watcher.askToLeave { left += 1 }
        #expect(asked == 0 && left == 0 && watcher.leave != nil, "no discard question while the save is on its way")
        await saving.value
        feed.settle(watcher) { asked += 1 }
        #expect(asked == 0 && left == 0 && feed.editor.webhooks.count == 1, "its secret not seen yet: still waiting")
        feed.editor.closeWebhook("trg_demo_webhook")
        feed.settle(watcher) { asked += 1 }
        #expect(asked == 0 && left == 1 && watcher.leave == nil, "saved and seen: the leave goes on")
    }
}
