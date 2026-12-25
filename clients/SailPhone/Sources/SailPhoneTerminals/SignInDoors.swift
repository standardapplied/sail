import Observation
import SailAPI
import SailPanels
import SailPhoneSession
import SailSession
import SailTouchChat

/// The app's one door to signing in to a harness (``AgentSignIns``), which every row asks: a harness whose sign-in the server drives
/// (`sign_in_flow` `paste_code` or `device_code` in the agents' list, WIRE.md 4zk) is signed in to on a sheet (``GuidedSignIns``);
/// any other, `terminal`, none or one this app does not know, in a sign-in terminal (``TerminalsHub``), as before the server drove
/// any. The sheets follow who is signed in: another person, or none, forgets every one; and the agents' list read again saying the
/// person is signed in to a harness (`agent_auth.changed`) closes its sheet, done.
@MainActor
public final class SignInDoors: AgentSignIns {
    public let terminals: TerminalsHub
    public let guided: GuidedSignIns?
    private let flows: @MainActor (String) -> Open<CompanyAgent.SignInFlow>?
    /// The person's feed's word that the agents' list changed, heard while that feed is the app's.
    private var subscription: Subscription?

    /// `flows` says how the server signs the person in to a harness, as the agents' list held says it; nil where it says nothing.
    public init(terminals: TerminalsHub, guided: GuidedSignIns, flows: @escaping @MainActor (String) -> Open<CompanyAgent.SignInFlow>?) {
        self.terminals = terminals
        self.guided = guided
        self.flows = flows
    }

    /// Whether the server drives the sign-in to `harness`, so no terminal is shown for it.
    public func guides(_ harness: String) -> Bool {
        switch flows(harness) {
        case .known(.pasteCode)?, .known(.deviceCode)?: true
        case .known(.terminal)?, .unknown?, nil: false
        }
    }

    public func standing(of harness: String, in thread: String?) -> SignInStanding? {
        guard guides(harness) else { return terminals.standing(of: harness, in: thread) }
        return guided?.holds(harness) == true ? .open : nil
    }

    public func signIn(
        to harness: String, named: String, thread: String?, host: SignInHost, still: @escaping @MainActor () -> Bool, opened: @escaping @MainActor () -> Void
    ) {
        guard guides(harness), let guided else { return terminals.signIn(to: harness, named: named, thread: thread, still: still, opened: opened) }
        guided.start(harness, named: named, thread: thread, host: host)
    }
}

public extension SignInDoors {
    /// The doors of the app `app`, over its terminals: the sheets ask the server as the terminals' person, by the agents' list the
    /// person's feed holds, and are forgotten as the feed changes hands.
    convenience init(app: PhoneApp, terminals: TerminalsHub) {
        let listed: @MainActor (String) -> CompanyAgent? = { [weak app] harness in
            app?.session?.store.companyAgents?.list?.agents.first { $0.harness == harness }
        }
        let guided = GuidedSignIns(client: { [weak terminals] in terminals?.reach()?.client }, signedIn: { listed($0)?.signedIn == true })
        self.init(terminals: terminals, guided: guided) { listed($0)?.signInFlow }
        follow(app, held: app.session.map(ObjectIdentifier.init))
    }

    /// The agents' list read again: each harness it says the person is signed in to has its sheet, if one is up, closed.
    func heard(_ agents: CompanyAgents) {
        guard let guided else { return }
        for agent in agents.agents where agent.signedIn == true && guided.holds(agent.harness) { guided.signedIn(to: agent.harness) }
    }

    private func follow(_ app: PhoneApp, held: ObjectIdentifier?) {
        let now = app.session.map(ObjectIdentifier.init)
        if held != nil, now != held { guided?.endAll() }
        if now != held {
            subscription?.cancel()
            subscription = app.session?.subscribe(to: [.agents]) { [weak self, weak session = app.session] _ in
                if let agents = session?.store.companyAgents?.list { self?.heard(agents) }
            }
        }
        withObservationTracking {
            _ = app.session
        } onChange: { [weak self, weak app] in
            Task { @MainActor in
                guard let self, let app else { return }
                self.follow(app, held: now)
            }
        }
    }
}
