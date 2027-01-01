import AppKit
import SailAccount
import SailAPI
import SailControls
import SailFiles
import SailLook
import SailPanels
import SailRenderer
import SailSession
import SailTerminal
import SailTerminalView


/// Who is signed in and what is theirs: the company, the account's menu, signing in and out, and the store of their channels held
/// while they stay.
extension ShellApp {
    /// Who is signed in changed, or what the control plane said of them: the account's menu, and the rail and the company.
    func updateMenu() {
        model.account = flow.menuContent
        showTheCompany()
    }

    /// The company where it is said: the rail's tile, its logo where the server names one, Home's title, the search line and
    /// Settings' Company; whether the person is an admin, who names it and archives a channel; who is signed in, the Inbox's
    /// count (what needs the person there, I19) and the Dock's (what needs them in the inbox and in terminals).
    func showTheCompany() {
        model.admin = (flow.standing.flatMap { try? $0.whoami.get() })?.capabilities.contains(.known(.admin)) == true
        model.company = companies.company
        showTheTitle()
        logo.show(companies.server)
        model.logoSet = companies.server?.logo != nil
        model.signedIn = flow.standing != nil && !welcoming
        model.inboxCount = channels.store?.me?.inboxNeedsYou ?? 0
        showTheBadge(model.signedIn ? channels.store?.appBadge ?? 0 : 0)
        channels.channelsPanel.admin = model.admin
        settings.pages.standingChanged()
        channels.setup.heard()
        channels.terminalsPanel.standing = agentsStanding()
        settings.showTheTitle(company: model.company.name)
    }

    /// What the person may do in Settings, as their sign-in's `whoami` says it, read each time the pages draw; where it
    /// could not be read, nothing is offered and the refusal's words say why. As the phone reads it.
    func agentsStanding() -> AgentsStanding {
        guard let standing = flow.standing else { return AgentsStanding(nil) }
        switch standing.whoami {
        case let .success(whoami): return AgentsStanding(whoami)
        case let .failure(refusal): return .unread(refusal.lines(on: .mac).joined(separator: " "))
        }
    }

    /// The Dock tile says how many things need the person, the server's count, and nothing while it is none or no one is signed in.
    /// Set only when the number changes.
    func showTheBadge(_ count: Int) {
        guard count != badged else { return }
        badged = count
        setBadge(count > 0 ? String(count) : nil)
    }

    /// Sign In where a lapsed sign-in offers it (a thread's terminal, the channels): the passkey ceremony at once, as Account's
    /// Sign In Again in Settings while someone is signed in here (once Account shows there: a form open may be kept, or wait on its write, and the new session would start its pages afresh), else as the welcome's Sign In with Passkey. While the launch's check is still
    /// out, the welcome's sign-in runs once it answers and leaves no one signed in.
    func signInAgain() {
        guard flow.standing == nil else {
            return settings.show(ConfigurePlace(.account), landed: { [weak self] in self?.account.signInAgainNow() })
        }
        if welcoming { welcome.signInWithPasskey(nil) } else { signInOnceChecked = true }
    }

    /// Sign Out, from the menu bar, the user menu or a card: the open thread's unsaved file asks
    /// first (``ThreadPane/askToLeave(then:otherwise:)``), as a form in Settings does, then the account forgets the session at
    /// once. A refusal is seen: in Settings' Account where someone still stands, else in a sheet, as
    /// the check that lands would clear what the pane says.
    @objc func signOut(_: Any?) {
        signOut(then: {})
    }

    /// Signs out as Sign Out does, then `after` once the session is forgotten.
    func signOut(then after: @escaping @MainActor () -> Void) {
        guard !asking else { return }
        askAboutUnsaved(then: { [weak self] in
            guard let self else { return }
            let lines = account.signOutRefusal()
            guard !lines.isEmpty else { return after() }
            if flow.standing != nil { settings.show(ConfigurePlace(.account)) } else { tell("Sail could not sign out", lines.joined(separator: " ")) }
        }, otherwise: {})
    }

    /// Change Server: signed out as Sign Out does, then the welcome, where it shows, asks for the
    /// address again with this one in its field. A session that was not forgotten leaves no welcome.
    @objc func changeServer(_: Any?) {
        signOut(then: { [weak self] in
            guard let self, welcoming else { return }
            welcome.change(nil)
        })
    }

    /// Who is signed in, as the flow learnt it: the channels and the thread's terminals are theirs, and go with them. Signed out,
    /// the welcome shows; a person's sign-in lands as a launch does, and has every thread's terminal whose session ended for want of
    /// it attach again.
    func standing(_ signedIn: SignedIn?, byAPerson: Bool) {
        let whose = signedIn.map { "\($0.controlPlane.named) \($0.fde)" }
        if whose != historyOf {
            jumpField.shut()
            historyOf = whose
            model.history.clear()
            called = [:]
        }
        if let whoami = signedIn.flatMap({ try? $0.whoami.get() }) { updates?.check(server: whoami.version) }
        holdSessions(of: signedIn)
        updateMenu()
        if signedIn != nil, terminalsSignIn != flow.signIns {
            terminalsSignIn = flow.signIns
            channels.pane.signedInAgain()
            channels.environment.edit.signedInAgain()
            settings.pages.templates.signedInAgain()
            terminals.signedInAgain()
        }
        if signedIn == nil {
            welcome.reset()
            landing = false
            waiting = false
        }
        if byAPerson, signedIn != nil {
            landing = true
            channels.signedOut = false
            channels.showInbox(movingKeys: false)
        }
        showWork()
    }

    /// The channels of `signedIn` held: theirs kept while they stay signed in, as each check finds them; stopped, nothing asked
    /// after, when they sign out; another person's, another control plane's, or a sign-in's again with its new session, started in
    /// their place. One the server signed out waits for that new sign-in: on its own session it would only be refused again.
    func holdSessions(of signedIn: SignedIn?) {
        let holder = signedIn.map { Holder(plane: $0.controlPlane, fde: $0.fde, signIn: flow.signIns) }
        guard holder != sessionsOf else { return }
        sessions?.stop()
        sessions = nil
        sessionsOf = nil
        if let holder, let client = flow.client() {
            let store = makeSessions(client)
            sessions = store
            sessionsOf = holder
            store.start()
        }
        settings.use(sessions, of: historyOf)
        channels.store = sessions
        companies.store = sessions
    }

    /// A check found no one, or could not say who: the wait at launch ends, and the welcome shows. A session it found ended takes
    /// the person to the welcome that says so, from wherever they were.
    func checked(_ answer: Result<SignedIn?, AccountRefusal>, endedOn: Date?) {
        welcome.checked(answer, endedOn: endedOn)
        let waited = waiting
        waiting = false
        if waited || endedOn != nil { showWork() }
        if signInOnceChecked {
            signInOnceChecked = false
            if welcoming { welcome.signInWithPasskey(nil) }
        }
    }

    /// Who is signed in now and the API as them, which a thread's terminal asks at each ticket.
    func signedIn() -> (handle: String, tickets: any TicketSource)? {
        guard let standing = flow.standing, let api = client() else { return nil }
        return ((try? standing.whoami.get())?.fde ?? standing.fde, api)
    }

    /// The API as the person signed in now, nil when no one is or the vault holds no session.
    func client() -> SailClient? {
        held(flow.signedInClient)
    }

    /// The API `make` gives. A session the vault cannot give up signs no one out: every call fails
    /// in the vault's words, as not sent while the Keychain is locked (from a wake until the Mac is
    /// unlocked), which a terminal or a files panel tries again, and refused otherwise.
    func held(_ make: () throws(AccountRefusal) -> SailClient?) -> SailClient? {
        do throws(AccountRefusal) {
            return try make()
        } catch {
            return SailClient(transport: Unsent(refusal: error), token: "")
        }
    }

    /// The API of a person signed in whose session the vault cannot give up: each call fails for
    /// `refusal`, as not sent while the Keychain is locked, else refused in its words.
    struct Unsent: Transport {
        let refusal: AccountRefusal

        private var failure: SailError {
            let sentence = refusal.sentence(on: .mac)
            guard refusal.reason != .keychainLocked else { return .unsendable(sentence) }
            return .refused(Refusal(code: .unknown("keychain"), message: sentence, action: refusal.remedy(on: .mac)))
        }

        func send(_: HTTPRequest) async throws(SailError) -> HTTPResponse {
            throw failure
        }

        func open(_: HTTPRequest) async throws(SailError) -> HTTPStream {
            throw failure
        }
    }
}

extension ShellApp: ShellActions {
    package func choose(destination: Destination) {
        show(destination)
    }

    package func showCompany() {
        showWork()
    }

    package func account(_ item: UserMenuContent.Item) {
        chose(item)
    }

    package func theme(_ appearance: Appearance) {
        choose(appearance)
    }

    package func nameCompany() {
        settings.show(ConfigurePlace(.company), landed: { [weak self] in self?.settings.pages.company.beginRename() })
    }

    package func back() {
        go(-1)
    }

    package func forward() {
        go(1)
    }

    package func sidebar() {
        if settings.holdsKeys { bringForward(window) }
        toggleSidebar(nil)
    }

    package func search() {
        jump(nil)
    }
}
