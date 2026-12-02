import AppKit
import SailAPI
import SailFiles
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminal
import Synchronization
import Testing

/// How many times a client said the session it was asked with ended.
final class Told: Sendable {
    private let count = Mutex(0)

    var times: Int {
        count.withLock { $0 }
    }

    @Sendable func tell() {
        count.withLock { $0 += 1 }
    }
}

/// Whatever call learns that the server ended the session, nothing of the server's words is drawn
/// where the call was, Sail's own are, the client tells it once a call, and the person is taken to
/// the ended-session welcome once, however many calls learnt it together.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct SessionEndedViewTests {
    init() {
        ExitWatch.install()
    }

    static let ended = ["Your sign-in ended.", "Your sessions on the runner kept running.", "Sign in again with your passkey."]

    /// `route` answered as `golden` refused a session the server ended.
    static func ending(_ route: String, _ golden: String = "refusal-missing-bearer-token") throws -> Exchange {
        let refusal = try Exchange(golden)
        let parts = route.split(separator: " ", maxSplits: 1).map(String.init)
        return Exchange(method: parts[0], path: parts[1], status: refusal.status, body: refusal.body)
    }

    /// Whether `text` holds nothing of the server's refusal of a session.
    static func sailsOwn(_ text: String) -> Bool {
        !text.lowercased().contains("bearer") && !text.contains("Authorization")
    }

    @Test(arguments: [false, true])
    func theProjectsListingSaysTheEndInSailsWords(_ listedBefore: Bool) async throws {
        let desk = try Desk(["projects", "workspaces-three"])
        let told = Told()
        let (view, window) = try WorkspacesViewTests.view(desk, ended: told)
        defer { window.orderOut(nil) }
        if listedBefore {
            view.shown()
            try #require(await RunnerTabTests.until { !view.busy && view.text.contains("dock") }, "\(view.text)")
        }
        await desk.answer(try Self.ending("GET /v1/projects"))
        view.shown()
        await view.projectsAsked?.value
        #expect(Self.sailsOwn(view.text) && view.text.contains("Your sign-in ended."), "\(view.text)")
        #expect(told.times == 1)
        let offered = ReattachTests.buttons(view).filter { $0.title == "Try Again" && !$0.isHiddenOrHasHiddenAncestor }
        #expect(offered.isEmpty, "an ended sign-in's \(listedBefore ? "banner" : "card") offers Try Again")
    }

    /// Home's page shown while the first listing finds the session ended: the panel says it
    /// under the control plane's head with no Try Again.
    @Test func thePanelOffersNoTryAgainForAnEndedFirstListing() async throws {
        let desk = try Desk([])
        await desk.answer(try Self.ending("GET /v1/projects"))
        let locals = try LocalWorkspacesViewTests.locals()
        let (view, window) = try WorkspacesViewTests.view(desk, chosenLast: locals.home, locals: locals)
        defer { window.orderOut(nil) }
        view.shown()
        await view.projectsAsked?.value
        try #require(!view.local.isHidden && !view.panel.emptyLine.isHidden, "\(view.text)")
        #expect(view.panel.emptyLine.stringValue == "Couldn’t list your projects." && view.panel.tryAgain.isHidden, "an ended sign-in's panel offers Try Again")
    }

    /// Create Project's agents found the session ended: AGENTS says so with no Try Again.
    @Test func createProjectsAgentsOfferNoTryAgainForAnEndedSignIn() throws {
        var unlisted = NewProject(agents: [])
        unlisted.agentsListed(.failure(.signIn(.ended)), at: "sail.example.com")
        let sheet = try CreateProjectSheetTests.sheet(unlisted)
        defer { sheet.orderOut(nil) }
        #expect(Driverless.words(sheet.contentView).contains("Sail could not list the agents: Your sign-in ended."))
        #expect(sheet.agentsAgain.superview == nil, "an ended sign-in's agents offer Try Again")
    }

    @Test func aProjectsWorkspacesListingSaysTheEndInSailsWords() async throws {
        let desk = try Desk(["projects"])
        await desk.answer(try Self.ending("GET /v1/projects/harbor/workspaces"))
        let told = Told()
        let (view, window) = try WorkspacesViewTests.view(desk, ended: told)
        defer { window.orderOut(nil) }
        view.shown()
        #expect(await RunnerTabTests.until { told.times == 1 && view.text.contains("Couldn’t list harbor’s workspaces") }, "\(view.text)")
        #expect(Self.sailsOwn(view.text) && view.text.contains("Your sign-in ended."), "\(view.text)")
    }

    @Test(arguments: [("Delete", "Delete Workspace", "DELETE /v1/projects/harbor/workspaces/dock"), ("Stop", "Stop", "POST /v1/projects/harbor/workspaces/dock/stop")])
    func aWorkspaceActionSaysTheEndInSailsWords(_ action: String, _ confirm: String, _ route: String) async throws {
        let desk = try Desk(["projects", "workspaces-three", "workspace-sessions"])
        await desk.answer(try Self.ending(route))
        let told = Told()
        let (view, window) = try WorkspacesViewTests.view(desk, ended: told)
        defer { window.orderOut(nil) }
        view.shown()
        try #require(await RunnerTabTests.until { !view.busy && view.text.contains("dock") }, "\(view.text)")
        view.project.on(action == "Delete" ? .delete("dock") : .stop("dock"))
        try #require(await RunnerTabTests.until { Driverless.button(confirm, in: window.attachedSheet?.contentView) != nil }, "\(action) asked nothing")
        Driverless.button(confirm, in: window.attachedSheet?.contentView)?.performClick(nil)
        #expect(await RunnerTabTests.until { !view.busy && window.attachedSheet == nil && view.text.contains("Your sign-in ended.") }, "\(view.text)")
        #expect(Self.sailsOwn(view.text) && told.times == 1, "told \(told.times): \(view.text)")
    }

    @Test func aCreateSaysTheEndInSailsWords() async throws {
        let desk = try Desk(["projects", "workspaces-three"])
        await desk.answer(try Self.ending("POST /v1/projects/harbor/workspaces"))
        let told = Told()
        let (view, window) = try WorkspacesViewTests.view(desk, ended: told)
        defer { window.orderOut(nil) }
        view.shown()
        try #require(await RunnerTabTests.until { !view.busy && view.text.contains("dock") }, "\(view.text)")
        view.project.on(.newWorkspace)
        view.project.field.field.stringValue = "quay"
        view.project.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        view.project.on(.create)
        #expect(await RunnerTabTests.until { told.times == 1 && !view.busy && view.text.contains("Your sign-in ended.") }, "\(view.text)")
        #expect(Self.sailsOwn(view.text), "\(view.text)")
    }

    @Test func theNewSessionPopoverSaysTheEndInSailsWords() async throws {
        let (view, window, server) = try await NewSessionPanelTests.listed([], also: [try Self.ending("GET /v1/projects/harbor/workspaces/dock/agents")])
        defer { window.orderOut(nil) }
        let told = Told()
        view.client = SailClient(transport: server, token: "tok", ended: told.tell)
        let panel = try await NewSessionPanelTests.open("dock", in: view)
        let words = panel.view.words.joined(separator: "\n")
        #expect(Self.sailsOwn(words) && words.contains("Your sign-in ended.") && told.times == 1, "told \(told.times): \(words)")
    }

    @Test func storeAKeySaysTheEndInSailsWords() async throws {
        let (view, window, server) = try await NewSessionPanelTests.listed(["workspace-agents-dock-no-login"], also: [try Self.ending("GET /v1/logins")])
        defer { window.orderOut(nil) }
        let told = Told()
        view.client = SailClient(transport: server, token: "tok", ended: told.tell)
        let panel = try await NewSessionPanelTests.open("dock", in: view)
        try NewSessionPanelTests.storeKey(panel)
        try #require(await RunnerTabTests.until { !view.busy && panel.line != nil }, "the ask of the logins never ended")
        #expect(window.attachedSheet == nil && panel.line == .unread("Your sign-in ended."), "\(String(describing: panel.line))")
        #expect(Self.sailsOwn(panel.view.words.joined(separator: "\n")) && told.times == 1)
    }

    /// A runner tab's ticket refused for an ended session says, in the welcome's words, that its
    /// session kept running, and offers Sign In.
    @Test func aTerminalSaysItsSessionKeptRunning() async throws {
        let told = Told()
        let tickets = SailClient(transport: RecordedServer([try Self.ending("POST /v1/terminal/tickets", "refusal-invalid-bearer-token")]), token: "tok", ended: told.tell)
        let pane = try RunnerTabTests.pane(.workspace(project: "harbor", name: "dock"), runner: tickets, person: "uday")
        pane.begin()
        #expect(await RunnerTabTests.until { pane.status.says == Self.ended.joined(separator: " ") }, "the banner says \(pane.status.says ?? "nothing")")
        #expect(pane.status.offers == ["Sign In"] && told.times == 1, "told \(told.times), offers \(pane.status.offers)")
        pane.detach()
    }

    /// The files panel's ticket refused for an ended session says the same in its line.
    @Test func theFilesPanelSaysItsSessionsKeptRunning() async throws {
        let told = Told()
        let tickets = SailClient(transport: RecordedServer([try Self.ending("POST /v1/terminal/tickets")]), token: "tok", ended: told.tell)
        let panel = FilesPanel(project: "harbor", workspace: "dock", tickets: tickets, look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts))
        panel.open()
        defer { panel.close() }
        #expect(await RunnerTabTests.until { panel.shownLine?.words == Self.ended.joined(separator: " ") }, "the line says \(panel.shownLine?.words ?? "nothing")")
        #expect(told.times == 1)
    }

    /// The projects listing and a Start in a workspace's files find the session ended together,
    /// whichever first, with Terminals in front: each says it in Sail's words, who is signed in is
    /// asked once, and the welcome says the sign-in ended, in front. A call made with that sign-in
    /// afterwards asks nothing more. It waits for the sweep Terminals started to end before the
    /// server's answers change: the sweep lists the projects too, in a task of its own, and one
    /// still under way could find the end first and have the check answered before it is held.
    @Test(arguments: [false, true])
    func callsFindingTheSessionEndedTogetherShowTheWelcomeOnce(_ startFirst: Bool) async throws {
        let desk = try Desk(Self.signingIn)
        let shell = try await Self.signedIn(desk)
        defer { shell.window.orderOut(nil) }
        let client = try #require(shell.workspaces.client)
        shell.select(.sessions)
        try #require(await RunnerTabTests.until { shell.thisMac.sweeping != nil }, "Terminals shown swept nothing")
        await shell.thisMac.sweeping?.value
        try await Self.endedEverywhere(desk)
        await desk.hold("GET /v1/whoami")
        if !startFirst { await shell.workspaces.refresh() }
        let started = await shell.thisMac.startWorkspace("harbor", "dock")
        if startFirst { await shell.workspaces.refresh() }
        let said = shell.workspaces.text
        #expect(started == ["Your sign-in ended."] && Self.sailsOwn(said) && said.contains("Your sign-in ended."), "Start said \(started ?? []), the page \(said)")
        let ending = try #require(shell.flow.ending, "who is signed in was not asked")
        await desk.arrived(during: ending)
        await shell.workspaces.refresh()
        await desk.release()
        await ending.value
        let asked = await desk.asked
        #expect(asked.filter { $0 == "GET /v1/whoami" }.count == 2, "\(asked)")
        #expect(shell.flow.standing == nil && shell.rail.selected == .workspaces && !shell.welcome.isHidden, "the window shows \(shell.rail.selected?.rawValue ?? "nothing")")
        #expect(shell.welcome.text.contains("Your sign-in ended on ") && Self.sailsOwn(shell.welcome.text), "\(shell.welcome.text)")
        _ = try? await client.send(.projects)
        let checks = await Self.checks(desk)
        #expect(shell.flow.ending == nil && checks == 2, "a call after the check asked again: \(checks) checks")
        #expect(shell.welcome.text.contains("Your sign-in ended on "), "a call after the check said otherwise: \(shell.welcome.text)")
    }

    /// The sweep Terminals starts finds the session ended before the projects listing and a Start
    /// are asked: who is signed in is asked once, the welcome says the sign-in ended, in front, and
    /// the two, with no one signed in by then, ask the server nothing.
    @Test func theSweepFindingTheSessionEndedFirstShowsTheWelcomeOnce() async throws {
        let desk = try Desk(Self.signingIn)
        let shell = try await Self.signedIn(desk)
        defer { shell.window.orderOut(nil) }
        await desk.hold("GET /v1/projects")
        shell.select(.sessions)
        try #require(await RunnerTabTests.until { shell.thisMac.sweeping != nil }, "Terminals shown swept nothing")
        await desk.arrived(during: shell.thisMac.sweeping)
        try await Self.endedEverywhere(desk)
        await desk.release()
        try #require(await RunnerTabTests.until { Self.welcomed(shell) && shell.flow.ending == nil }, "the window shows \(shell.rail.selected?.rawValue ?? "nothing"): \(shell.welcome.text)")
        let listings = await desk.asked.filter { $0 == "GET /v1/projects" }.count
        await shell.workspaces.refresh()
        let started = await shell.thisMac.startWorkspace("harbor", "dock")
        let asked = await desk.asked
        #expect(started == SignIn.signedOut.lines && !shell.workspaces.text.contains("Your sign-in ended."), "Start said \(started ?? []), the page \(shell.workspaces.text)")
        #expect(asked.filter { $0 == "GET /v1/projects" }.count == listings && !asked.contains("POST /v1/projects/harbor/workspaces/dock/start"), "\(asked)")
        #expect(asked.filter { $0 == "GET /v1/whoami" }.count == 2, "\(asked)")
        #expect(Self.welcomed(shell) && Self.sailsOwn(shell.welcome.text), "\(shell.welcome.text)")
    }

    /// From now on the projects listing, dock's Start and who is signed in find the session ended.
    static func endedEverywhere(_ desk: Desk) async throws {
        for route in ["GET /v1/projects", "POST /v1/projects/harbor/workspaces/dock/start"] {
            await desk.answer(try Self.ending(route))
        }
        await desk.answer(try Self.ending("GET /v1/whoami", "refusal-invalid-bearer-token"))
    }

    static let signingIn = ["whoami", "projects", "workspaces-three", "passkey-login-start", "passkey-login-finish"]

    /// A shell at `desk` signed in as uday, its projects listed: the launch's check answered.
    static func signedIn(_ desk: Desk) async throws -> ShellApp {
        let shell = try WelcomeViewTests.shell(desk, defaults: WelcomeViewTests.reached(), vault: OneSession(fde: "uday", lasts: AccountPaneTests.month))
        await shell.checking?.value
        try #require(await RunnerTabTests.until { shell.flow.standing != nil && !shell.workspaces.busy && shell.workspaces.text.contains("dock") }, "\(shell.workspaces.text)")
        return shell
    }

    /// How many times who is signed in was asked.
    static func checks(_ desk: Desk) async -> Int {
        await desk.asked.filter { $0 == "GET /v1/whoami" }.count
    }

    /// From now on Store a Key's keys and who is signed in find the session ended.
    static func ended(_ desk: Desk) async throws {
        await desk.answer(try Self.ending("GET /v1/logins", "refusal-invalid-bearer-token"))
        await desk.answer(try Self.ending("GET /v1/whoami", "refusal-invalid-bearer-token"))
    }

    /// The welcome is in front, saying the sign-in ended.
    static func welcomed(_ shell: ShellApp) -> Bool {
        shell.flow.standing == nil && shell.rail.selected == .workspaces && !shell.welcome.isHidden && shell.welcome.text.contains("Your sign-in ended on ")
    }

    /// A call made before the app was activated (a Store a Key sheet held open while the key is
    /// copied from elsewhere) that finds the session ended still takes the person to the welcome:
    /// the check an activation asks leaves the sign-in it was made under standing.
    @Test func aCallFromBeforeAnActivationStillHandsOver() async throws {
        let desk = try Desk(Self.signingIn)
        let shell = try await Self.signedIn(desk)
        defer { shell.window.orderOut(nil) }
        let client = try #require(shell.workspaces.client)
        shell.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        await shell.checking?.value
        let activated = await Self.checks(desk)
        try #require(activated == 2 && shell.flow.standing != nil, "the activation's check did not answer signed in: \(activated) checks")
        try await Self.ended(desk)
        _ = try? await client.send(.logins)
        let ending = try #require(shell.flow.ending, "a call from before the activation asked nothing")
        await ending.value
        let checks = await Self.checks(desk)
        #expect(checks == 3 && Self.welcomed(shell), "\(checks) checks: \(shell.welcome.text)")
    }

    /// A call that finds the session ended while a check is under way that asked before the end, and
    /// answers signed in, has who is signed in asked once more once that check is shown.
    @Test func aCheckUnderWayThatAnsweredBeforeTheEndIsFollowedByOne() async throws {
        let desk = try Desk(Self.signingIn)
        let shell = try await Self.signedIn(desk)
        defer { shell.window.orderOut(nil) }
        let client = try #require(shell.workspaces.client)
        await desk.hold("GET /v1/whoami", answering: try Exchange("whoami"))
        try await Self.ended(desk)
        shell.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        await desk.arrived(during: shell.checking)
        _ = try? await client.send(.logins)
        await desk.release()
        await shell.checking?.value
        let ending = try #require(shell.flow.ending, "the check under way answered signed in, and nothing asked again")
        await ending.value
        let checks = await Self.checks(desk)
        #expect(checks == 3 && Self.welcomed(shell), "\(checks) checks: \(shell.welcome.text)")
    }

    /// A check under way that finds the session ended serves the call that found it meanwhile: the
    /// welcome, and nothing asked again.
    @Test func aCheckUnderWayThatFindsTheEndServes() async throws {
        let desk = try Desk(Self.signingIn)
        let shell = try await Self.signedIn(desk)
        defer { shell.window.orderOut(nil) }
        let client = try #require(shell.workspaces.client)
        await desk.hold("GET /v1/whoami")
        try await Self.ended(desk)
        shell.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        await desk.arrived(during: shell.checking)
        _ = try? await client.send(.logins)
        await desk.release()
        await shell.checking?.value
        await shell.flow.ending?.value
        let checks = await Self.checks(desk)
        #expect(checks == 2 && shell.flow.ending == nil && Self.welcomed(shell), "\(checks) checks: \(shell.welcome.text)")
    }

    /// A call made with a sign-in since replaced (Sign In Again) that finds that session ended asks
    /// nothing: the new sign-in stands.
    @Test func aCallOfASignInSinceReplacedAsksNothing() async throws {
        let desk = try Desk(Self.signingIn)
        let shell = try await Self.signedIn(desk)
        defer { shell.window.orderOut(nil) }
        let old = try #require(shell.workspaces.client)
        try #require(shell.flow.signInAgain { _ in })
        await shell.flow.underWay?.value
        try #require(shell.flow.standing != nil, "Sign In Again did not sign in")
        let before = await Self.checks(desk)
        try await Self.ended(desk)
        _ = try? await old.send(.logins)
        #expect(shell.flow.ending == nil && shell.flow.standing != nil, "the old sign-in's call asked who is signed in")
        let after = await Self.checks(desk)
        #expect(after == before, "\(after - before) checks asked")
    }

    /// A call that finds the session ended during Sign In Again's ceremony is kept until the ceremony
    /// ends: refused, who is signed in is asked then and the welcome shows.
    @Test func anEndDuringARefusedSignInAgainIsAskedOnceItEnds() async throws {
        let desk = try Desk(Self.signingIn)
        let shell = try await Self.signedIn(desk)
        defer { shell.window.orderOut(nil) }
        let client = try #require(shell.workspaces.client)
        await desk.hold("POST /v1/auth/login/start", answering: try Exchange("refusal-forbidden"))
        try #require(shell.flow.signInAgain { _ in })
        await desk.arrived(during: shell.flow.underWay)
        try await Self.ended(desk)
        _ = try? await client.send(.logins)
        let before = await Self.checks(desk)
        await desk.release()
        await shell.flow.underWay?.value
        let ending = try #require(shell.flow.ending, "the end found during the ceremony was dropped")
        await ending.value
        let after = await Self.checks(desk)
        #expect(after == before + 1 && Self.welcomed(shell), "\(after - before) checks: \(shell.welcome.text)")
    }

    /// The same, the ceremony signing in: the new sign-in stands and nothing more is asked.
    @Test func anEndDuringASignInAgainThatSignsInAsksNothing() async throws {
        let desk = try Desk(Self.signingIn)
        let shell = try await Self.signedIn(desk)
        defer { shell.window.orderOut(nil) }
        let client = try #require(shell.workspaces.client)
        await desk.hold("POST /v1/auth/login/start")
        try #require(shell.flow.signInAgain { _ in })
        await desk.arrived(during: shell.flow.underWay)
        await desk.answer(try Self.ending("GET /v1/logins", "refusal-invalid-bearer-token"))
        _ = try? await client.send(.logins)
        let before = await Self.checks(desk)
        await desk.release()
        await shell.flow.underWay?.value
        let after = await Self.checks(desk)
        #expect(shell.flow.ending == nil && shell.flow.standing != nil && after == before + 1, "\(after - before) checks, the sign-in's own whoami one")
    }

    /// Signed in again after the welcome, a call that finds the new session ended takes the person
    /// to the welcome again.
    @Test func aSecondEndAfterSigningInAgainIsHandedOverAgain() async throws {
        let desk = try Desk(Self.signingIn)
        let shell = try await Self.signedIn(desk)
        defer { shell.window.orderOut(nil) }
        try await Self.ended(desk)
        for end in 1 ... 2 {
            let client = try #require(shell.flow.client(), "no one is signed in before end \(end)")
            _ = try? await client.send(.logins)
            let ending = try #require(shell.flow.ending, "end \(end) asked nothing")
            await ending.value
            #expect(Self.welcomed(shell), "end \(end): \(shell.welcome.text)")
            await desk.answer(try Exchange("whoami"))
            try #require(shell.flow.signIn(at: WelcomeViewTests.plane) { _ in })
            await shell.flow.underWay?.value
            await desk.answer(try Self.ending("GET /v1/whoami", "refusal-invalid-bearer-token"))
        }
        let asked = await desk.asked
        #expect(asked.filter { $0 == "GET /v1/whoami" }.count == 5, "\(asked)")
    }
}
