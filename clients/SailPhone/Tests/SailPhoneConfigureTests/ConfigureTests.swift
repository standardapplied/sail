import Foundation
import SailAPI
import SailPanels
import SailPhoneAgents
@testable import SailPhoneConfigure
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo
import SailSession
import Testing

/// Configure on the demo's server: its pages hold what they show while they show and give it back once as they go, and draw from the
/// store; Configure counts what each page lists, the day's spend and the company's agents; a channel's Environment is read as its page
/// shows and let go as it goes.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ConfigureTests {
    private func started(_ script: DemoFoundations = DemoFoundations(spend: .capped)) async -> PhoneSession {
        let server = DemoServer(goldens: Goldens.root, scripts: [DemoAgents(mode: .busy), DemoConnectors(mode: script.mode), script])
        let session = PhoneSession(client: SailClient(transport: server, token: "demo"))
        session.start()
        await Self.until(session) { session.store.me != nil }
        return session
    }

    @Test func configureHoldsItsListsAndTheAgentsWhileItShowsAndCountsThem() async {
        let session = await started()
        let holds = ConfigureHolds(store: session.store, kinds: Set(Foundation.allCases), agents: true)
        holds.appear()
        holds.appear()
        await Self.until(session) {
            let held = session.store.foundations
            return held.runners?.value != nil && held.skills?.value != nil && held.personalSkills?.value != nil && held.connectors?.value != nil
                && held.personalConnectors?.value != nil && session.store.companyAgents?.list != nil
        }
        let panel = ConfigurePanelModel(ConfigureScreen.facts(session.store, standing: AgentsStanding(admin: true, writes: true)))
        #expect(panel.rows.map(\.count) == ["3 online", "7", "6"], "the server and two clouds online; the company's skills and the person's; the connectors and the person's")
        #expect(panel.rows.map(\.page.place) == [.compute, .skills, .connectors])
        #expect(panel.spend?.said == AgentWords.spend(4180, of: 12000) && panel.spend?.share == 4180.0 / 12000.0)
        #expect(panel.running?.hold.act == .pauseAll)
        holds.disappear()
        holds.disappear()
        #expect(session.store.companyAgents == nil, "gone, it gives back its hold of the agents once")
        #expect(session.store.foundations.skills?.value?.count == 5, "what was read is kept for the next visit")
    }

    @Test func aViewerIsOfferedNoHold() async {
        let session = await started()
        let panel = ConfigurePanelModel(ConfigureScreen.facts(session.store, standing: AgentsStanding(admin: false, writes: false)))
        #expect(panel.running?.hold.act == nil)
        let unread = ConfigurePanelModel(ConfigureScreen.facts(session.store, standing: .unread("The server did not answer.")))
        #expect(unread.standingUnread == AgentWords.standingUnread + " The server did not answer.")
    }

    @Test func skillsAreNarrowedByWhatIsTypedAndOpenTheirPage() async {
        let session = await started()
        let holds = ConfigureHolds(store: session.store, kinds: ConfigurePanelModel.Page.skills.foundations)
        holds.appear()
        await Self.until(session) { session.store.foundations.skills?.value != nil && session.store.foundations.personalSkills?.value != nil }
        let page = FoundationScreen.drawn(.skills, session.store.foundations, finding: "tax")
        #expect(page.sections.flatMap(\.rows).map(\.id) == ["skill_demo_3"])
        let all = FoundationScreen.drawn(.skills, session.store.foundations, finding: "")
        #expect(all.sections.map(\.title) == [FoundationWords.yours, FoundationWords.company])
        #expect(all.sections.first?.rows.map(\.id) == ["skill_demo_mine_1", "skill_demo_mine_2"])
        let foundations = session.store.foundations
        let skill = SkillPageModel("skill_demo_1", read: foundations.skills, personal: foundations.personalSkills, now: Date())
        #expect(skill.state == .shown && skill.auto && skill.content?.hasPrefix("# Office documents") == true)
        #expect(skill.version?.hasSuffix("by Ada Lovelace") == true)
        let mine = SkillPageModel("skill_demo_mine_1", read: foundations.skills, personal: foundations.personalSkills, now: Date())
        #expect(mine.state == .shown && mine.name == "PR checklist")
        holds.disappear()
    }

    @Test func withoutSkillsOfTheirOwnSkillsDrawsNoYours() async {
        let session = await started(DemoFoundations(personal: false))
        let holds = ConfigureHolds(store: session.store, kinds: ConfigurePanelModel.Page.skills.foundations)
        holds.appear()
        await Self.until(session) { session.store.foundations.skills?.value != nil && session.store.foundations.personalSkills?.value != nil }
        #expect(FoundationScreen.drawn(.skills, session.store.foundations, finding: "").sections.map(\.title) == [FoundationWords.company])
        holds.disappear()
    }

    @Test func connectorsListTheCompanysThenTheirChannelsAndComputeSaysDraining() async {
        let session = await started()
        let holds = ConfigureHolds(store: session.store, kinds: ConfigurePanelModel.Page.connectors.foundations.union([.runners]))
        holds.appear()
        await Self.until(session) {
            let held = session.store.foundations
            return held.connectors?.value != nil && held.personalConnectors?.value != nil && held.runners?.value != nil
        }
        let names = FoundationScreen.channelNames(session.store)
        let page = FoundationScreen.drawn(.connectors, session.store.foundations, finding: "", channelNames: names)
        #expect(page.sections.map(\.title) == [FoundationWords.yours, FoundationWords.company, FoundationWords.channels])
        #expect(page.sections.flatMap(\.rows).allSatisfy { $0.opens }, "each opens its page")
        let channels = page.sections.last?.rows ?? []
        #expect(channels.map(\.title) == ["Ops SharePoint", "Pricing API"])
        #expect(channels.map(\.detail) == ["Microsoft 365 · # infra · Its sign-in ended", "An API, over HTTP · # app"])
        #expect(channels.map(\.note) == ["Needs you", nil])
        #expect(page.sections.dropFirst().first?.rows.map(\.title) == ["Google Workspace", "Linear MCP", "Stripe"], "the company's connectors, no integration among them")
        #expect(FoundationScreen.watched(.connectors) == [.connectors, .me] && FoundationScreen.watched(.compute) == .runners)
        let compute = FoundationScreen.drawn(.compute, session.store.foundations, finding: "")
        #expect(compute.sections.map(\.title) == [FoundationWords.server, FoundationWords.cloud, FoundationWords.yourMacs], "the server itself first")
        let machines = compute.sections.flatMap(\.rows)
        #expect(machines.first { $0.id == "run_demo_3" }?.note == FoundationWords.draining)
        #expect(machines.first { $0.id == "run_demo_1" }?.detail == "6 of 16 sandboxes running · linux amd64")
        #expect(FoundationScreen.emptySaid(.connectors) == FoundationWords.noConnectorsSaid && FoundationScreen.emptySaid(.compute) == FoundationWords.noComputeSaid)
        holds.disappear()
    }

    @Test func aListTheServerRefusesSaysSoInItsWords() async {
        let session = await started(DemoFoundations(mode: .failed))
        let holds = ConfigureHolds(store: session.store, kinds: [.runners])
        holds.appear()
        await Self.until(session) { session.store.foundations.runners?.failure != nil }
        let page = FoundationScreen.drawn(.compute, session.store.foundations, finding: "")
        #expect(page.state == .failed(session.store.foundations.runners?.failure?.description ?? "", mayTryAgain: true))
        holds.disappear()
    }

    @Test func aWriteIsFeltDoneOnlyAsItEndsTakenAndRefusedOnlyAsItEndsRefused() {
        let idle = ConfigureWrite(underWay: false, refused: false), sent = ConfigureWrite(underWay: true, refused: false)
        let refused = ConfigureWrite(underWay: false, refused: true)
        #expect(ConfigureWrite.took(sent, idle) && !ConfigureWrite.refused(sent, idle))
        #expect(ConfigureWrite.refused(sent, refused) && !ConfigureWrite.took(sent, refused))
        #expect(!ConfigureWrite.took(idle, sent) && !ConfigureWrite.refused(idle, sent), "a write going is not felt")
        #expect(!ConfigureWrite.took(refused, idle) && !ConfigureWrite.refused(idle, refused), "words let go or said with no write are not felt")
    }

    @Test func anEnvironmentIsReadForItsChannelAndNamesWhoBuildsIt() async {
        let session = await started(DemoFoundations(environment: .building))
        let channel = DemoCompany.recordedChannel
        session.store.open(environment: channel)
        await Self.until(session) { session.store.environment?.environment != nil }
        let page = EnvironmentPageModel(EnvironmentScreen.facts(session.store, channel: channel))
        #expect(page.state == .shown && page.head?.title == FoundationWords.building)
        #expect(EnvironmentPageModel(EnvironmentScreen.facts(session.store, channel: "another")).state == .reading, "another channel's is not this one's")
        session.store.closeEnvironment()
        let none = await started(DemoFoundations(environment: .notSetUp))
        none.store.open(environment: channel)
        await Self.until(none) { none.store.environment?.environment != nil }
        #expect(EnvironmentPageModel(EnvironmentScreen.facts(none.store, channel: channel)).state == .notSetUp)
    }

    /// The demo's Environment with its template not built.
    private struct Unbuilt: DemoScript {
        func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
            guard let recorded = await DemoFoundations().answer(request, goldens: goldens), request.path.hasSuffix("/environment"),
                var body = try? JSONSerialization.jsonObject(with: recorded.body) as? [String: Any],
                var template = body["template"] as? [String: Any] else { return nil }
            template["state"] = "missing"
            body["template"] = template
            return (try? JSONSerialization.data(withJSONObject: body)).map { HTTPResponse(status: recorded.status, headers: recorded.headers, body: $0) }
        }
    }

    @Test func aChannelWhoseTemplateIsNotBuiltSaysSoWithNoGlyph() async {
        let session = PhoneSession(client: SailClient(transport: DemoServer(goldens: Goldens.root, scripts: [Unbuilt()]), token: "demo"))
        session.start()
        await Self.until(session) { session.store.me != nil }
        let channel = DemoCompany.recordedChannel
        session.store.open(environment: channel)
        await Self.until(session) { session.store.environment?.environment != nil }
        let head = EnvironmentPageModel(EnvironmentScreen.facts(session.store, channel: channel)).head
        #expect(head?.title == FoundationWords.noTemplate && head?.glyph == nil)
        session.store.closeEnvironment()
    }

    static func until(_ session: PhoneSession, _ holds: @escaping @MainActor () -> Bool) async {
        guard !holds() else { return }
        let waiting = Waiting()
        await withCheckedContinuation { (held: CheckedContinuation<Void, Never>) in
            waiting.subscription = session.subscribe(to: SessionStore.Changed(rawValue: ~0)) { _ in
                guard let subscription = waiting.subscription, holds() else { return }
                subscription.cancel()
                waiting.subscription = nil
                held.resume()
            }
        }
    }

    private final class Waiting {
        var subscription: Subscription?
    }
}

enum Goldens {
    static let root = DemoGoldens(
        root: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "SailKit/Tests/Goldens")
    )
}
