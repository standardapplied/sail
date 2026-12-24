import Observation
import SailAPI
import SailPhoneSession
import SailTouchChat

/// The app's one door to signing in to a harness (``AgentSignIns``), which every row asks: a harness whose sign-in the server drives
/// (`sign_in_flow` `paste_code` or `device_code` in the agents' list, WIRE.md 4zk) is signed in to on a sheet (``GuidedSignIns``);
/// any other, `terminal`, none or one this app does not know, in a sign-in terminal (``TerminalsHub``), as before the server drove
/// any. The sheets follow who is signed in: another person, or none, forgets every one.
@MainActor
public final class SignInDoors: AgentSignIns {
    public let terminals: TerminalsHub
    public let guided: GuidedSignIns?
    private let flows: @MainActor (String) -> Open<CompanyAgent.SignInFlow>?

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
        return guided?.flow(of: harness) == nil ? nil : .open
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
        let guided = GuidedSignIns(client: { [weak terminals] in terminals?.reach()?.client })
        self.init(terminals: terminals, guided: guided) { [weak app] harness in
            app?.session?.store.companyAgents?.list?.agents.first { $0.harness == harness }?.signInFlow
        }
        follow(app, held: app.session.map(ObjectIdentifier.init))
    }

    private func follow(_ app: PhoneApp, held: ObjectIdentifier?) {
        let now = app.session.map(ObjectIdentifier.init)
        if held != nil, now != held { guided?.endAll() }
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
