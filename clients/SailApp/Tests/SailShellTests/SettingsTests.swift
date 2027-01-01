import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailPanels
import SailSession
@testable import SailShell
import Testing

/// Settings, with no window: its sidebar's groups and what is typed to find a page, the places it showed and Back and Forward
/// through them, a form that is done giving its place up, a row destroyed leading to its list, what its pages hold while it is seen,
/// and another company's or another person's store under it. The answers are the server's recorded ones.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SettingsTests {
    /// Settings over a bench's pages, open, on Compute; what was asked, and what answers it.
    @MainActor
    final class Rig {
        let bench: ConfigureTests.Bench
        let settings: SettingsModel
        var configure: ConfigureModel { settings.configure }
        var pages: ConfigurePages { settings.pages }
        var enrollment: RunnerEnrollment { settings.pages.compute.enrollment }
        var account: [Bool] = []

        init(at place: ConfigurePlace? = ConfigurePlace(.compute)) async throws {
            bench = try await ConfigureTests.Bench()
            settings = SettingsModel(configure: ConfigureModel(defaults: Support.defaults(), asks: bench.pages.asks), pages: bench.pages)
            settings.onAccount = { [weak self] in self?.account.append($0) }
            settings.use(bench.store, of: "acme uday")
            settings.opened(at: place)
        }
    }

    static let machine = "run_00000000000070008000000000000001"

    /// The company's pages under its name in the phone's order, then the person's under You; what is typed keeps the pages whose
    /// name matches, by a word's start, case and accents aside, in their order, a group with none left out; Return shows the first
    /// and lets what was typed go; Escape lets it go, then gives the list the keys.
    @Test func theSidebarIsTheCompanysPagesThenYoursAndFindsAPageByItsName() async throws {
        let rig = try await Rig(at: nil), settings = rig.settings
        let company: [ConfigurePage] = [.company, .agents, .skills, .connectors, .templates, .environments, .compute]
        #expect(settings.groups(company: "Acme") == [SettingsGroup(title: "Acme", pages: company), SettingsGroup(title: "You", pages: [.account])])
        settings.query = "  c"
        #expect(settings.groups(company: "Acme").map(\.pages) == [[.company, .agents, .skills, .connectors, .compute].filter { Jump.match($0.title, "c") != nil }, [.account]])
        settings.query = "COMP"
        #expect(settings.groups(company: "Acme").map(\.pages) == [[.company, .compute]])
        settings.query = "you"
        #expect(settings.groups(company: "Acme").isEmpty, "a group's own name finds nothing: only its pages' do")
        settings.chooseFirstFound()
        #expect(settings.place == ConfigurePlace(.company) && settings.query == "you", "nothing found: nothing moves")
        settings.query = "acc"
        let asked = rig.configure.keysAsked
        settings.chooseFirstFound()
        #expect(settings.place == ConfigurePlace(.account) && settings.query.isEmpty && rig.configure.keysAsked == asked + 1)
        settings.query = "skills"
        settings.leaveSearch()
        #expect(settings.query.isEmpty && rig.configure.keysAsked == asked + 1)
        settings.leaveSearch()
        #expect(rig.configure.keysAsked == asked + 2)
        #expect(SettingsWords.noMatch("tax") == "No settings match “tax”.")
    }

    /// A list and its row are each a place, and the row's form is while it stands; Back and Forward walk them, and are off at their
    /// ends; the form gone back from is no longer ahead; a page chosen after going back drops what was ahead.
    @Test func backAndForwardWalkListRowAndForm() async throws {
        let rig = try await Rig(at: ConfigurePlace(.skills)), settings = rig.settings
        let list = ConfigurePlace(.skills), row = ConfigurePlace(.skills, open: .row("s1")), edit = ConfigurePlace(.skills, open: .edit("s1"))
        #expect(!settings.canGoBack && !settings.canGoForward)
        rig.configure.open(.row("s1"))
        rig.configure.open(.edit("s1"))
        #expect(settings.history.entries == [list, row, edit] && settings.canGoBack && !settings.canGoForward)
        settings.goBack()
        #expect(settings.place == row && settings.canGoBack && !settings.canGoForward && settings.history.entries == [list, row], "Forward would open the form afresh")
        settings.goBack()
        #expect(settings.place == list && !settings.canGoBack)
        settings.goBack()
        #expect(settings.place == list, "nowhere to go back to")
        settings.goForward()
        #expect(settings.place == row && !settings.canGoForward && settings.history.entries == [list, row], "walking pushed nothing")
        rig.configure.choose(.agents)
        #expect(settings.history.entries == [list, row, ConfigurePlace(.agents)] && !settings.canGoForward)
        #expect(settings.words == ["Agents"])
    }

    /// A form gives its place up to what it is left for, done, cancelled or left for another page, so neither Back nor Forward opens
    /// it afresh; a new connector's page stays under the OAuth app it is set up from, which comes back to it.
    @Test func aFormDoneOrCancelledIsNoPlaceToGoBackTo() async throws {
        let rig = try await Rig(at: ConfigurePlace(.connectors)), settings = rig.settings, configure = rig.configure
        let list = ConfigurePlace(.connectors), catalog = ConfigurePlace(.connectors, open: .new)
        configure.open(.new)
        configure.open(.adding("github"))
        configure.open(.setup(.googleWorkspace))
        #expect(settings.history.entries.count == 4 && !catalog.isForm && ConfigurePlace(.agents, open: .new).isForm)
        rig.pages.connectors.goes(.setup(.googleWorkspace), .adding("github"))
        #expect(settings.history.entries == [list, catalog, ConfigurePlace(.connectors, open: .adding("github"))], "\(settings.history.entries)")
        rig.pages.connectors.goes(.adding("github"), .row("k1"))
        #expect(settings.history.entries == [list, catalog, ConfigurePlace(.connectors, open: .row("k1"))])
        configure.choose(.compute)
        configure.open(.new)
        configure.back()
        #expect(settings.place == ConfigurePlace(.compute) && settings.history.entries.last == ConfigurePlace(.compute) && settings.history.entries.count == 4)
        configure.open(.new)
        configure.choose(.company)
        settings.goBack()
        #expect(settings.place == ConfigurePlace(.compute), "left for another page, the form is no place either: \(settings.history.entries)")
        configure.choose(.connectors)
        configure.open(.adding("microsoft-365"))
        configure.open(.setup(.microsoft365))
        settings.goBack()
        #expect(settings.place == ConfigurePlace(.connectors, open: .adding("microsoft-365")) && !settings.canGoForward)
    }

    /// A row destroyed from its page shows its list, and neither Back nor Forward opens its page or its form again.
    @Test func aRowDestroyedLeadsToItsList() async throws {
        let rig = try await Rig(), settings = rig.settings
        rig.configure.open(.row(Self.machine))
        rig.pages.compute.onRevoked(Self.machine)
        #expect(settings.place == ConfigurePlace(.compute) && !settings.canGoBack, "\(settings.history.entries)")
        rig.configure.choose(.agents)
        rig.configure.open(.row("a1"))
        rig.configure.open(.edit("a1"))
        rig.pages.agents.editing.onDone(nil)
        #expect(settings.place == ConfigurePlace(.agents))
        settings.goBack()
        #expect(settings.place == ConfigurePlace(.compute), "Back passed the agent deleted: \(settings.history.entries)")
    }

    /// A row someone else removed is no place once the store's list is read without it: Back passes its page for its list, on Compute,
    /// Skills, with the person's own read too, and Agents; one whose list is not read is offered, and its page says it is gone.
    @Test func aRowSomeoneElseRemovedIsPassed() async throws {
        let rig = try await Rig(), settings = rig.settings, bench = rig.bench
        rig.configure.open(.row("gone"))
        rig.configure.choose(.environments)
        #expect(settings.canGoBack)
        settings.goBack()
        #expect(settings.place == ConfigurePlace(.compute, open: .row("gone")), "its list is not read yet: it may be there")
        try await bench.answer("GET /v1/runners", "runners-empty")
        await bench.until { bench.store.foundations.runners?.value != nil }
        settings.told(.runners)
        #expect(rig.pages.compute.machine?.state == .gone, "its page says so where it stands")
        rig.configure.choose(.environments)
        settings.goBack()
        #expect(settings.place == ConfigurePlace(.compute) && !settings.canGoBack, "\(settings.history.entries)")
        rig.configure.choose(.skills)
        rig.configure.open(.row("gone"))
        try await bench.answer("GET /v1/skills", "skills")
        await bench.until { bench.store.foundations.skills?.value != nil }
        rig.configure.choose(.environments)
        _ = try await bench.asked("GET /v1/me/skills")
        settings.goBack()
        #expect(settings.place == ConfigurePlace(.skills, open: .row("gone")), "the person's own are not read: it may be theirs")
        bench.clock.advance(by: SessionStore.agentsFloor)
        try await bench.answer("GET /v1/me/skills", "me-skills")
        await bench.until { bench.store.foundations.personalSkills?.value != nil }
        rig.configure.choose(.environments)
        settings.goBack()
        #expect(settings.place == ConfigurePlace(.skills), "\(settings.history.entries)")
    }

    /// An agent someone else deleted while its page is gone on from within Agents is passed as well.
    @Test func anAgentSomeoneElseDeletedIsPassed() async throws {
        let rig = try await Rig(at: ConfigurePlace(.agents)), settings = rig.settings, bench = rig.bench
        rig.configure.open(.row("gone"))
        rig.configure.open(.row(ConfigureTests.chief))
        try await bench.answer("GET /v1/company/agents", "company-agents-harness-auth")
        await bench.until { bench.store.companyAgents?.list != nil }
        settings.told(.agents)
        settings.goBack()
        #expect(settings.place == ConfigurePlace(.agents) && !settings.canGoBack, "\(settings.history.entries)")
    }

    /// Back from a form with something to lose asks first: kept, it stands and Back is there to press again; let go, the place it
    /// was pressed for shows, with nothing pushed.
    @Test func backFromAFormWithSomethingToLoseAsks() async throws {
        let rig = try await Rig(), settings = rig.settings
        rig.configure.open(.new)
        rig.enrollment.draft.name = "hetzner-3"
        rig.bench.holdsAnswers = true
        settings.goBack()
        settings.goBack()
        try #require(rig.bench.asked == [ConfigureAsk(.unsaved)] && rig.bench.held.count == 1, "asked once")
        rig.bench.held[0](false)
        #expect(settings.place == ConfigurePlace(.compute, open: .new) && settings.canGoBack && settings.history.pending == nil && rig.enrollment.draft.name == "hetzner-3")
        settings.goBack()
        try #require(rig.bench.held.count == 2)
        rig.bench.held[1](true)
        #expect(settings.place == ConfigurePlace(.compute) && !settings.canGoForward && settings.history.entries == [ConfigurePlace(.compute)] && rig.enrollment.draft.name.isEmpty)
    }

    /// The pages hold what they show only while Settings is open and out of the Dock: in it or closed, nothing; back, the same page
    /// and row again. The Account page shows for as long as the window is open on it, in the Dock or not.
    @Test func thePagesHoldOnlyWhileSettingsIsSeen() async throws {
        let rig = try await Rig(at: ConfigurePlace(.agents, open: .row("a1"))), settings = rig.settings, pages = rig.pages
        #expect(pages.shown?.page == .agents && pages.agents.page == "a1")
        settings.seen(false)
        #expect(pages.shown == nil && !pages.agents.shows, "in the Dock, it holds nothing")
        settings.seen(true)
        #expect(pages.shown?.open == .row("a1") && pages.agents.shows)
        rig.configure.choose(.account)
        settings.seen(false)
        #expect(rig.account == [true], "in the Dock, the Account page keeps what it says")
        settings.closed()
        #expect(rig.account == [true, false] && pages.shown == nil)
        settings.seen(true)
        #expect(pages.shown == nil, "a window closed is not seen, whatever is told of it")
        settings.opened(at: nil)
        #expect(settings.place == ConfigurePlace(.account) && rig.account == [true, false, true], "it opens where it was left")
    }

    /// Another company's store under an open Settings: the page stays, read from the new store, what was opened is closed, and none
    /// of the last one's places or late answers are there; the same person's new session keeps the places.
    @Test func settingsFollowsTheCompany() async throws {
        let rig = try await Rig(), settings = rig.settings
        let late = try await rig.bench.asked("GET /v1/runners")
        rig.configure.open(.row(Self.machine))
        settings.query = "ski"
        let other = try await ConfigureTests.Bench()
        settings.use(other.store, of: "globex uday")
        #expect(settings.place == ConfigurePlace(.compute) && !settings.canGoBack && settings.history.entries == [ConfigurePlace(.compute)] && settings.query.isEmpty)
        late.answer(try Wire.answer("runners", seq: 1))
        let asked = try await other.asked("GET /v1/runners")
        settings.told(.runners)
        #expect(rig.pages.foundation?.state == .reading, "the last company's machines show nowhere")
        asked.answer(try Wire.answer("runners-empty", seq: 1))
        await other.until { other.store.foundations.runners?.value != nil }
        settings.told(.runners)
        #expect(rig.pages.foundation?.state == .empty(FoundationWords.noCompute))
        rig.configure.choose(.skills)
        settings.use(rig.bench.store, of: "globex uday")
        #expect(settings.place == ConfigurePlace(.skills) && settings.canGoBack, "their new session keeps their places")
    }
}

/// Settings' window in the app, never shown: every way to it, the one window, the questions it asks as it closes, as the person
/// signs out and as the app quits, what the menu bar's commands do while it holds the keys, and that the main window's places hold
/// none of its.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SettingsWindowTests {
    /// The app signed in as an admin, the person read, its windows ordered in by no one.
    static func shell() async throws -> (ShellApp, Support.Brought) {
        let shell = try await CompanyTests.read(as: CompanyTests.admin, server: "Harbor Works")
        shell.showWork()
        shell.settle()
        return (shell, Support.unshown(shell))
    }

    /// A form with a name typed, open in Settings.
    static func typed(in shell: ShellApp) -> RunnerEnrollment {
        shell.settings.show(ConfigurePlace(.compute, open: .new))
        let form = shell.settings.pages.compute.enrollment
        form.draft.name = "hetzner-3"
        return form
    }

    /// Answers the question over Settings by its button titled `title`.
    static func answer(_ title: String, in shell: ShellApp) async throws {
        let sheet = try #require(shell.settings.window.attachedSheet, "Settings asked nothing")
        Support.press(try #require(ThreadFilesTests.button(title, in: sheet.contentView)))
        #expect(await Support.until { shell.settings.window.attachedSheet == nil })
    }

    /// ⌘, opens Settings where it stood, twice pressed the one window with its keys left where they are; the account's menu, the
    /// jump field, and Name this company each open it at their place; none of it is a place of the main window, whose own stays.
    @Test func everyWayToSettingsIsTheOneWindow() async throws {
        let (shell, brought) = try await Self.shell(), settings = shell.settings
        let place = shell.currentPlace, visited = shell.history.entries
        shell.showSettings(nil)
        shell.showSettings(nil)
        #expect(brought.windows == [true, true] && settings.model.isOpen && settings.model.place == ConfigurePlace(.company) && settings.configure.keysAsked == 1)
        shell.account(.account)
        #expect(settings.model.place == ConfigurePlace(.account) && shell.account.showing)
        shell.account(.settings)
        #expect(settings.model.place == ConfigurePlace(.account), "Settings opens where it stands")
        let targets = shell.jumpTargets()
        let found = try #require(Jump.rank(targets, "conn", age: { _ in nil }).first)
        #expect(found == JumpTarget(.connectors) && found.kind.head == "Settings" && shell.shows(found))
        shell.jump(to: found)
        #expect(settings.model.place == ConfigurePlace(.connectors) && settings.pages.shown?.page == .connectors)
        #expect(!targets.contains { ["Routines", "Integrations", "Computers", "Configure"].contains($0.title) })
        shell.settle()
        #expect(shell.currentPlace == place && shell.history.entries == visited && !shell.model.offered.map(\.title).contains("Configure"))
        #expect(settings.window.title == "Harbor Works · Settings · Connectors", "\(settings.window.title)")
    }

    /// Settings with nothing to lose closes at once; a form with a name typed asks first, by its close button and ⌘W alike: Keep
    /// editing keeps it open as it was; Discard closes it, and it opens again on the list, the form empty.
    @Test func closingAsksAboutAFormWithSomethingToLose() async throws {
        let (shell, brought) = try await Self.shell(), settings = shell.settings
        shell.showSettings(nil)
        #expect(!settings.windowShouldClose(settings.window) && !settings.model.isOpen && !brought.settingsKey && settings.window.attachedSheet == nil)
        let form = Self.typed(in: shell)
        #expect(shell.closing == .window, "⌘W closes Settings while it holds the keys")
        _ = settings.windowShouldClose(settings.window)
        try await Self.answer(FormWords.keepEditing, in: shell)
        #expect(settings.model.isOpen && settings.model.place == ConfigurePlace(.compute, open: .new) && form.draft.name == "hetzner-3")
        _ = settings.windowShouldClose(settings.window)
        try await Self.answer(FormWords.discard, in: shell)
        #expect(!settings.model.isOpen && !brought.settingsKey && form.draft.name.isEmpty)
        shell.showSettings(nil)
        #expect(settings.model.place == ConfigurePlace(.compute))
    }

    /// Quitting while Settings already asks about its form is refused at once, Settings brought forward, and AppKit is answered
    /// nothing: a reply before it was told to wait for one would leave it in the quit's modal mode.
    @Test func quittingUnderSettingsQuestionIsRefusedAtOnce() async throws {
        let (shell, brought) = try await Self.shell(), settings = shell.settings
        var replies: [Bool] = []
        shell.answerTerminate = { replies.append($0) }
        let form = Self.typed(in: shell)
        _ = settings.windowShouldClose(settings.window)
        try #require(settings.question != nil)
        shell.bringForward(shell.window)
        #expect(shell.applicationShouldTerminate(NSApp) == .terminateCancel && replies.isEmpty && brought.settingsKey, "replied \(replies)")
        #expect(!shell.asking && form.draft.name == "hetzner-3")
        try await Self.answer(FormWords.keepEditing, in: shell)
        #expect(shell.applicationShouldTerminate(NSApp) == .terminateLater && replies.isEmpty)
        try await Self.answer(FormWords.keepEditing, in: shell)
        #expect(replies == [false])
    }

    /// Quitting asks where something would be lost, at once refused where the window that must ask has a sheet up already, that window
    /// the one brought forward; with nothing to lose a sheet holds nothing back.
    @Test func whatQuittingDoesFollowsWhatWouldBeLostAndWhoAsks() {
        let clean = Quit.Window(unsaved: false, asks: false), sheet = Quit.Window(unsaved: false, asks: true)
        let typed = Quit.Window(unsaved: true, asks: false), blocked = Quit.Window(unsaved: true, asks: true)
        #expect(Quit.of(asking: false, settings: clean, main: clean) == .now && Quit.of(asking: false, settings: sheet, main: sheet) == .now)
        #expect(Quit.of(asking: false, settings: typed, main: sheet) == .ask && Quit.of(asking: false, settings: sheet, main: typed) == .ask)
        #expect(Quit.of(asking: false, settings: blocked, main: typed) == .refused(.settings) && Quit.of(asking: false, settings: typed, main: blocked) == .refused(.main))
        #expect(Quit.of(asking: true, settings: blocked, main: clean) == .refused(.settings) && Quit.of(asking: true, settings: clean, main: blocked) == .refused(.main))
    }

    /// Settings covered by another window keeps what its pages hold, so nothing is read again as it is uncovered; in the Dock it
    /// lets go, and holds again as it is back.
    @Test func coveredSettingsKeepsItsHolds() async throws {
        let (shell, _) = try await Self.shell(), settings = shell.settings
        settings.show(ConfigurePlace(.compute))
        let tell = { (name: Notification.Name) in NotificationCenter.default.post(name: name, object: settings.window) }
        tell(NSWindow.didChangeOcclusionStateNotification)
        #expect(settings.pages.shown?.page == .compute, "covered, it let its page go")
        tell(NSWindow.didMiniaturizeNotification)
        #expect(settings.pages.shown == nil)
        tell(NSWindow.didDeminiaturizeNotification)
        #expect(settings.pages.shown?.page == .compute)
    }

    /// Name this company over a form with something to lose: kept, the name is not being typed anywhere; let go, Company shows
    /// with its name typed over.
    @Test func namingTheCompanyWaitsForTheForm() async throws {
        let (shell, _) = try await Self.shell(), settings = shell.settings
        _ = Self.typed(in: shell)
        shell.nameCompany()
        try await Self.answer(FormWords.keepEditing, in: shell)
        #expect(!settings.pages.company.renaming && settings.model.place == ConfigurePlace(.compute, open: .new))
        settings.configure.finish()
        #expect(!settings.pages.company.renaming)
        settings.configure.choose(.company)
        #expect(!settings.pages.company.renaming, "a naming given up on began later")
        _ = Self.typed(in: shell)
        shell.nameCompany()
        try await Self.answer(FormWords.discard, in: shell)
        #expect(settings.pages.company.renaming && settings.model.place == ConfigurePlace(.company))
    }

    /// Sign in again while a form's write is under way, with nothing to lose, begins no ceremony: its new session would let the
    /// write's answer go unread. The write done, it begins, on Account.
    @Test func signingInAgainWaitsForAWriteUnderWay() async throws {
        let (shell, _) = try await Self.shell(), settings = shell.settings, form = ConfigureComputeTests.Form()
        settings.show(ConfigurePlace(.compute, open: .new))
        form.busy = true
        settings.configure.form = { page, opened in page == .compute && opened == .new ? form : nil }
        shell.signInAgain()
        #expect(shell.flow.underWay == nil && settings.model.place == ConfigurePlace(.compute, open: .new), "a ceremony began over the write")
        form.busy = false
        shell.signInAgain()
        #expect(shell.flow.underWay != nil && settings.model.place == ConfigurePlace(.account))
        await shell.flow.underWay?.value
    }

    /// A passkey's own sheet stands over Settings while Settings or a sheet of it holds the keys, else over the main window.
    @Test func aPasskeysSheetStandsOverTheWindowWithTheKeys() throws {
        var anchor: @MainActor @Sendable () -> NSWindow? = { nil }
        let shell = try ShellApp(
            fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { anchor = $0; return Signs() }, defaults: Support.defaults(), host: ChannelsViewTests.noHost()
        )
        var keys = false
        shell.settings.isKey = { _ in keys }
        #expect(anchor() === shell.window)
        keys = true
        #expect(anchor() === shell.settings.window)
    }

    /// The company switched, as a switcher switches it: what would be lost is asked first (``ShellApp/askAboutUnsaved(then:otherwise:)``),
    /// kept, the company stays; let go, the other's store is under the same open window, on its page's list, with no place of the last
    /// one's.
    @Test func aCompanySwitchedAsksThenRepointsSettings() async throws {
        let (shell, _) = try await Self.shell(), settings = shell.settings, form = Self.typed(in: shell), before = shell.sessions
        let other = SignedIn(controlPlane: try ControlPlane(address: "https://globex.example.com"), fde: "uday", until: Date(timeIntervalSinceNow: 3600), whoami: CompanyTests.admin.whoami)
        let switches = { shell.askAboutUnsaved(then: { shell.flow.show(other) }, otherwise: {}) }
        switches()
        try await Self.answer(FormWords.keepEditing, in: shell)
        #expect(shell.sessions === before && form.draft.name == "hetzner-3")
        switches()
        try await Self.answer(FormWords.discard, in: shell)
        let now = try #require(shell.sessions)
        #expect(now !== before && settings.pages.store === now && settings.model.isOpen && settings.model.history.entries == [ConfigurePlace(.compute)])
        #expect(form.draft.name.isEmpty && settings.pages.shown?.page == .compute && settings.pages.shown?.open == nil)
    }

    /// Closed while its form's write is under way, Settings asks nothing and goes; the answer brings no window forward and moves
    /// nothing of the main one; opened again, it is there to read: a machine's token, shown once.
    @Test func closingUnderAWriteKeepsItsAnswer() async throws {
        let (shell, brought) = try await Self.shell(), settings = shell.settings
        let bench = try await ConfigureTests.Bench()
        settings.use(bench.store, of: "acme uday")
        let form = Self.typed(in: shell)
        form.submit()
        let sent = try await bench.asked("POST /v1/runners/enroll")
        _ = settings.windowShouldClose(settings.window)
        #expect(!settings.model.isOpen && settings.window.attachedSheet == nil && settings.pages.shown == nil)
        let before = brought.windows
        sent.answer(try Wire.answer("runner-enrolled-cloud", seq: 2))
        await form.sending?.value
        #expect(brought.windows == before && !settings.model.isOpen, "the answer opened the window again")
        shell.showSettings(nil)
        #expect(form.token != nil && settings.configure.formShown === form)
    }

    /// A write answered after its person signed out is no one's: Settings is closed, and nothing of it stands.
    @Test func aWriteAnsweredAfterASignOutIsNoOnes() async throws {
        let (shell, _) = try await Self.shell(), settings = shell.settings
        let bench = try await ConfigureTests.Bench()
        settings.use(bench.store, of: "acme uday")
        let form = Self.typed(in: shell)
        form.submit()
        let sent = try await bench.asked("POST /v1/runners/enroll"), sending = try #require(form.sending)
        settings.use(nil, of: nil)
        sent.answer(try Wire.answer("runner-enrolled-cloud", seq: 2))
        await sending.value
        #expect(form.token == nil && !settings.model.isOpen && settings.configure.opened == nil && settings.model.history.entries.isEmpty)
    }

    /// Quitting asks about a form in Settings first, bringing it forward: kept, the app stays; let go, it quits.
    @Test(arguments: [true, false]) func quittingAsksAboutAFormInSettings(keeps: Bool) async throws {
        let (shell, brought) = try await Self.shell()
        var replies: [Bool] = [], again = 0
        shell.answerTerminate = { replies.append($0) }
        shell.terminateAgain = { again += 1 }
        #expect(shell.applicationShouldTerminate(NSApp) == .terminateNow)
        let form = Self.typed(in: shell)
        shell.bringForward(shell.window)
        #expect(shell.applicationShouldTerminate(NSApp) == .terminateLater && brought.settingsKey, "asked where no one sees it")
        #expect(shell.applicationShouldTerminate(NSApp) == .terminateCancel, "a second quit asks nothing over the first")
        try await Self.answer(keeps ? FormWords.keepEditing : FormWords.discard, in: shell)
        #expect(replies == [false] && again == (keeps ? 0 : 1) && !shell.asking && (form.draft.name == "hetzner-3") == keeps)
        #expect((shell.applicationShouldTerminate(NSApp) == .terminateNow) == !keeps)
    }

    /// Signing out with a form in Settings asks first: kept, the person stays signed in; let go, they are signed out, Settings
    /// closed with nothing of theirs in it. The server ending the session asks nothing and closes it, whatever it was asking.
    @Test func signingOutAsksThenClosesSettings() async throws {
        let (shell, brought) = try await Self.shell(), settings = shell.settings
        _ = Self.typed(in: shell)
        shell.signOut(nil)
        try await Self.answer(FormWords.keepEditing, in: shell)
        #expect(shell.flow.standing != nil && settings.model.isOpen)
        shell.signOut(nil)
        try await Self.answer(FormWords.discard, in: shell)
        #expect(shell.flow.standing == nil && !settings.model.isOpen && !brought.settingsKey && settings.pages.store == nil && settings.pages.channels.isEmpty)
        #expect(settings.model.history.entries.isEmpty && !shell.shows(JumpTarget(.company)))
        shell.flow.show(CompanyTests.admin)
        let form = Self.typed(in: shell)
        _ = settings.windowShouldClose(settings.window)
        try #require(settings.window.attachedSheet != nil && settings.question != nil)
        shell.flow.show(nil)
        #expect(settings.window.attachedSheet == nil && settings.question == nil && !settings.model.isOpen && form.draft.name.isEmpty && settings.configure.opened == nil)
    }

    /// While Settings holds the keys the menu bar is its own: Back and Forward walk its places, ⌘W and its close close it, the
    /// keys of the main window's place are let go and ⌘S is its form's; a command that shows something in the main window brings
    /// that forward.
    @Test func theMenuBarActsOnSettingsWhileItHoldsTheKeys() async throws {
        let (shell, brought) = try await Self.shell(), settings = shell.settings
        shell.show(.terminals)
        shell.settle()
        let place = shell.currentPlace
        let back = NSMenuItem(title: "", action: #selector(ShellApp.goBack(_:)), keyEquivalent: ""), forward = NSMenuItem(title: "", action: #selector(ShellApp.goForward(_:)), keyEquivalent: "")
        try #require(shell.validateMenuItem(back))
        shell.showSettings(nil)
        #expect(!shell.validateMenuItem(back) && !shell.validateMenuItem(forward), "Settings has been nowhere yet")
        settings.configure.choose(.agents)
        #expect(shell.validateMenuItem(back))
        shell.goBack(nil)
        shell.settle()
        #expect(settings.model.place == ConfigurePlace(.company) && shell.currentPlace == place && shell.validateMenuItem(forward))
        #expect(!shell.inTerminals && shell.siblings == nil && shell.keyContexts == [.everywhere] && !shell.sidebarCommand.enabled)
        _ = Self.typed(in: shell)
        #expect(shell.keyContexts == [.everywhere, .form])
        _ = settings.windowShouldClose(settings.window)
        #expect(!shell.validateMenuItem(back) && !shell.validateMenuItem(NSMenuItem(title: "", action: #selector(ShellApp.closeTab(_:)), keyEquivalent: "")), "under its question nothing acts")
        try await Self.answer(FormWords.discard, in: shell)
        shell.showSettings(nil)
        let tasks = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        tasks.representedObject = Destination.tasks.rawValue
        shell.showDestination(tasks)
        #expect(brought.windows.last == false && shell.channels.tasksChosen && settings.model.isOpen, "the main window came forward, Settings behind it")
        shell.back()
        shell.settle()
        #expect(shell.currentPlace == place, "the band's Back is the main window's, whichever holds the keys")
    }

    /// A channel's Environment and an agent's thread, pressed in Settings, open in the main window, brought forward.
    @Test func whatSettingsLeadsToOpensInTheMainWindow() async throws {
        let (shell, brought) = try await Self.shell(), pages = shell.settings.pages
        shell.settings.show(ConfigurePlace(.environments))
        let channel = try #require(pages.channels.first?.id)
        pages.onEnvironment(channel)
        #expect(brought.windows == [true, false] && shell.currentPlace == .channel(channel, part: .environment, thread: nil) && shell.settings.model.isOpen)
        shell.settings.show()
        pages.agents.onThread(channel, "t1")
        #expect(brought.windows == [true, false, true, false] && shell.channels.destination == .home)
    }

    /// Sign in again, pressed in the main window while Settings holds a form, asks about the form first, as the new session starts
    /// its pages afresh: kept, no sign-in begins.
    @Test func signingInAgainAsksAboutAFormFirst() async throws {
        let (shell, _) = try await Self.shell(), form = Self.typed(in: shell)
        shell.signInAgain()
        try await Self.answer(FormWords.keepEditing, in: shell)
        #expect(form.draft.name == "hetzner-3" && shell.flow.underWay == nil && shell.settings.model.place == ConfigurePlace(.compute, open: .new))
    }

    /// Going to Settings and back is no return to the app: with the Inbox shown, or Tasks' board, Settings opened over the main window
    /// and closed, each window told of the keys it lost and took, asks the server for nothing the main window shows.
    @Test(arguments: [Destination.inbox, .tasks, .home]) func goingToSettingsAndBackReadsNothingAgain(_ destination: Destination) async throws {
        let (shell, desk, _) = try ChannelsViewTests.shell(inbox: true)
        shell.flow.show(CompanyTests.admin)
        try #require(await desk.asked.next()).answer(try Wire.answer("me", seq: 0))
        try #require(await Support.until { shell.sessions?.me != nil })
        Support.unshown(shell)
        shell.show(destination)
        shell.settle()
        for _ in 0 ..< 20 { await Support.turn() }
        let asked = { desk.requests.withLock { $0 } }, before = asked(), held = shell.sessions?.inbox != nil
        #expect(held == (destination == .inbox))
        let tell = { (name: Notification.Name, window: NSWindow) in NotificationCenter.default.post(name: name, object: window) }
        for _ in 0 ..< 2 {
            shell.showSettings(nil)
            tell(NSWindow.didResignKeyNotification, shell.window)
            tell(NSWindow.didBecomeKeyNotification, shell.settings.window)
            _ = shell.settings.windowShouldClose(shell.settings.window)
            tell(NSWindow.didResignKeyNotification, shell.settings.window)
            tell(NSWindow.didBecomeKeyNotification, shell.window)
            for _ in 0 ..< 20 { await Support.turn() }
        }
        #expect(asked() == before && !shell.offScreen && (shell.sessions?.inbox != nil) == held, "asked again: \(asked().dropFirst(before.count))")
    }

    /// The channels drive counts the Inbox's reads from its landing on: no step before the first count opens the Inbox again, which
    /// reads it, as a step that only wanted the thread's terminal out of sight did.
    @Test func theChannelsDriveOpensNoInboxBeforeItsFirstCount() throws {
        let script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../Drive/channels.json").standardized
        let body = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: script)) as? [String: Any])
        let steps = try #require(body["steps"] as? [[String: Any]])
        let count = try #require(steps.firstIndex { $0["name"] as? String == "i-read-once-as-the-window-landed" })
        let opens = steps[..<count].filter { step in
            ["axPress", "axClick", "select"].contains { ["rail.inbox", "inbox"].contains(step[$0] as? String) } || step["chooseInbox"] != nil
                || step["press"] as? String == "2" && step["modifiers"] as? [String] == ["option", "command"]
        }
        #expect(opens.compactMap { $0["name"] as? String } == [])
    }

    /// The Dock's icon brings the main window back where Settings alone is on screen.
    @Test func theDockBringsTheMainWindowBackFromBehindSettings() async throws {
        let (shell, brought) = try await Self.shell()
        shell.showSettings(nil)
        shell.shown = { _ in false }
        _ = shell.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
        #expect(brought.windows == [true, false])
    }
}
