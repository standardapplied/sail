import Foundation
import SailAPI
import SailPanels
@testable import SailPhoneConfigure
@testable import SailPhoneConnectors
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo
import SailSession
@testable import SailTouchChat
import Testing

/// A presenter that ends its page with the callback the demo's provider would send: a code for the state the page names.
@MainActor
private final class Provider: WebSignInPresenter {
    var cancels = 0

    func present(_ page: URL, callbackScheme: String, sharesBrowser _: Bool) async -> WebSignInEnd {
        let state = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
        return URL(string: callbackScheme + "://oauth/callback?state=" + state + "&code=demo-code").map(WebSignInEnd.callback) ?? .cancelled
    }

    func cancel() {
        cancels += 1
    }
}

/// The connectors' and machines' pages on the demo's server: where Compute's and Connectors' rows and "+" go, a credential copied, the
/// key's prompt, and a native sign-in and an enrolment carried to their end through the store.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ConnectorsPhoneTests {
    private func started(_ script: DemoConnectors = DemoConnectors()) async -> PhoneSession {
        let server = DemoServer(goldens: Goldens.root, scripts: [script, DemoFoundations()])
        let session = PhoneSession(client: SailClient(transport: server, token: "demo"))
        session.start()
        await Self.until(session) { session.store.me != nil }
        return session
    }

    @Test func aRowOpensItsPageAndPlusGoesWhereThePersonMayAdd() {
        #expect(ConfigurePanelModel.Page.compute.opened("r1") == .runner("r1") && ConfigurePanelModel.Page.connectors.opened("c1") == .connector("c1"))
        #expect(ConfigurePanelModel.Page.skills.opened("s1") == .skill("s1"))
        let member = AgentsStanding(admin: false, writes: true)
        #expect(ConfigurePanelModel.Page.compute.adds(member) == .enroll && ConfigurePanelModel.Page.connectors.adds(member) == .catalog())
        #expect(ConfigurePanelModel.Page.skills.adds(member) == nil)
        #expect(ConfigurePanelModel.Page.connectors.adds(AgentsStanding(admin: true, writes: false)) == nil && ConfigurePanelModel.Page.compute.adds(.unread("down")) == nil)
        #expect(FoundationScreen.addSaid(.compute) == ConnectorWords.enrollMachine && FoundationScreen.addSaid(.connectors) == ConnectorWords.addConnector)
    }

    @Test func aKeySetSaysSoAndNeverItsValue() throws {
        let stripe = try #require(DemoConnectors.connectors.first { $0.slug == "stripe" })
        let edit = ConnectorDraft(editing: stripe, standing: AgentsStanding(admin: true, writes: true))
        #expect(edit.keyPrompt == "Set. Type a new key to replace it")
        let new = ConnectorDraft(new: .httpAPI, standing: AgentsStanding(admin: true, writes: true))
        #expect(new.keyPrompt == ConnectorWords.keyPrompt)
        #expect(ConnectorEditScreen.channel(.channel("c")) == "c" && ConnectorEditScreen.channel(.yours) == nil)
    }

    /// Added from a channel's Setup, a connector keeps that channel from the catalog to its form, which starts as the channel's; added
    /// from the company's list, it names none.
    @Test func aConnectorAddedFromAChannelStaysThatChannels() async {
        let session = await started()
        let catalog = { (home: String?) in ConnectorCatalogScreen(session: session, hub: ConnectorsHub(), home: home, standing: { AgentsStanding(admin: true, writes: true) }) }
        #expect(catalog("c").adds("github") == .configure(.addConnector("github", channel: "c")))
        #expect(catalog(nil).adds("github") == .configure(.addConnector("github")))
        #expect(ConnectorEditScreen.Mode.new(.httpAPI, preset: "github", home: "c").place == .addConnector("github", channel: "c"))
    }

    /// Use theirs waits for a save on its way, and takes the connector as they left it once it may be pressed.
    @Test func useTheirsWaitsForASaveOnItsWayAndTakesTheirs() throws {
        let stripe = try #require(DemoConnectors.connectors.first { $0.slug == "stripe" })
        func written(at seconds: TimeInterval, name: String) -> Connector {
            Connector(
                id: stripe.id, slug: stripe.slug, name: name, provider: stripe.provider, scope: stripe.scope, status: stripe.status, config: stripe.config,
                credentialKeys: stripe.credentialKeys, updatedAt: Date(timeIntervalSince1970: seconds), updatedBy: "ada"
            )
        }
        var draft = ConnectorDraft(editing: written(at: 0, name: "Stripe"), standing: AgentsStanding(admin: true, writes: true))
        draft.name = "Mine"
        #expect(!draft.usesTheirs)
        draft.arrived(written(at: 60, name: "Theirs"))
        #expect(draft.usesTheirs)
        let sent = draft.save(replacing: draft.notice)
        #expect(sent != nil && draft.notice != nil && !draft.usesTheirs)
        draft.useTheirs()
        #expect(draft.name == "Mine", "what is on its way is not let go under it")
        draft.unsent()
        draft.useTheirs()
        #expect(draft.name == "Theirs" && draft.notice == nil && !draft.changed)
    }

    /// Sign in again on the demo's server: the sign-in's page ends with its callback, and the connector it signed in to is held.
    @Test func signInAgainIsCarriedToItsEnd() async throws {
        let session = await started()
        let holds = ConfigureHolds(store: session.store, kinds: ConfigurePanelModel.Page.connectors.foundations)
        holds.appear()
        await Self.until(session) { session.store.foundations.connectors?.value != nil && session.store.foundations.personalConnectors?.value != nil }
        let provider = Provider()
        let signIn = ConnectorSignIn(door: .store(session.store), presenter: provider)
        await signIn.begin(.again("con_demo_1", provider: .googleWorkspace), personal: false)
        guard case let .done(connector) = signIn.stage else { Issue.record("not done: \(signIn.stage)"); return }
        #expect(connector.status == .known(.connected) && connector.accountEmail == "ada@standardapplied.com")
        #expect(session.store.foundations.connectors?.value?.contains { $0.id == connector.id } == true)
        holds.disappear()
    }

    @Test func aSignInTheServerRefusesIsSaidInItsWords() async {
        let session = await started(DemoConnectors(refusal: .providerRefused))
        let signIn = ConnectorSignIn(door: .store(session.store), presenter: Provider())
        await signIn.begin(.new(.googleWorkspace, slug: "google-workspace", name: "Google Workspace"), personal: true)
        #expect(signIn.stage == .refused("OAuth token exchange failed for google_workspace (HTTP 400, invalid_grant)."))
    }

    /// The token is handed to its sheet alone: the form and the store hold none, and no second showing can come from them.
    @Test func anEnrolledMachineIsListedAndItsTokenIsHeldOnlyByItsSheet() async throws {
        let session = await started()
        let holds = ConfigureHolds(store: session.store, kinds: [.runners])
        holds.appear()
        await Self.until(session) { session.store.foundations.runners?.value != nil }
        #expect(session.store.foundations.runners?.value?.first?.isLocal == true)
        var draft = RunnerEnrollDraft(standing: AgentsStanding(admin: false, writes: true))
        draft.name = "Studio Mac"
        let sent = draft.enroll()
        let enroll = try #require(sent)
        let answer = try #require(await session.store.enrollRunner(enroll))
        let landed = draft.enrolled(answer)
        let shown = try #require(landed)
        let prefixed = shown.token.hasPrefix("sail_run_")
        #expect(shown.name == "Studio Mac" && prefixed)
        #expect(session.store.foundations.runners?.value?.contains { $0.name == "Studio Mac" } == true)
        let held = String(reflecting: draft).contains(shown.token) || String(reflecting: session.store.foundations).contains(shown.token)
        #expect(!held, "only the sheet holds it")
        let well = RunnerTokenSheet(token: shown, done: {}).tokenWell
        let drawsMasked = well.shown == shown.masked && !well.shown.contains(shown.token), copiesWhole = well.value == shown.token
        #expect(drawsMasked, "the sheet draws the token masked")
        #expect(copiesWhole && well.secret, "and its Copy takes it whole")
        let command = try #require(RunnerTokenSheet(token: shown, done: {}).commandWell)
        let masked = command.shown == shown.maskedCommand && !command.shown.contains(shown.token), whole = command.value == shown.command
        #expect(masked && whole && command.secret, "the server's command is drawn with the token masked, and copied whole")
        let again = draft.enroll()
        #expect(again == nil, "no second enrolment, so no second showing")
        holds.disappear()
    }

    @Test func aMemberEnrollingACloudServerIsRefusedInTheServersWords() async throws {
        let session = await started(DemoConnectors(refusal: .notAdmin))
        var draft = RunnerEnrollDraft(standing: AgentsStanding(admin: true, writes: true))
        draft.kind = .cloud
        draft.name = "cloud-eu-9"
        let sent = draft.enroll()
        let enroll = try #require(sent)
        let answer = try #require(await session.store.enrollRunner(enroll))
        let landed = draft.enrolled(answer)
        #expect(landed == nil && draft.refusal == FieldProblem("Only an admin may manage people. Ask an admin to do it."))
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
