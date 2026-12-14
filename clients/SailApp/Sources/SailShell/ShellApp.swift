import AppKit
import SailAccount
import SailAPI
import SailControls
import SailFiles
import SailLook
import SailRenderer
import SailSession
import SailTerminal
import SailTerminalView
import SailWorkbench

/// "Sail": one window, 1180 by 800 and no smaller than `leastFrame`: one band across the window's
/// top on the chrome (``WindowBand``), the window buttons' home and its drag surface; under it the
/// rail on the chrome at the leading side, and beside the rail one sheet (``SectionSheet``) holding
/// the selected section (Workspaces, or the welcome while no one is signed in; Channels; Sessions,
/// the tabs and splits; or the account), its top leading corner rounded where it meets the band and
/// the rail, its other edges the window's, a hairline along its top and leading edges
/// (``CardEdge``). The band's row is the title bar–toolbar area of a full-size-content window with
/// an empty toolbar in the compact unified style, so AppKit gives it its height and centres the
/// window buttons in it; the band itself is a title bar accessory (`.left`) after the buttons, whose
/// empty part is inside the title bar's own view: a drag there moves the window and a double-click
/// does what System Settings says, as AppKit does it. In full screen, where macOS hides the title
/// bar and the buttons, the toolbar is hidden and the band is laid in the window's top row. In
/// Sessions its tabs stand in a row of their own on the chrome between the band and the sheet, the
/// sheet a row lower, the selected tab opening into it. The look follows the appearance while the
/// app runs. It opens on Workspaces at every launch and after every sign-in, and asks the control
/// plane who it is signed in as at launch and each time the app is activated.
@MainActor
public final class ShellApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    public static let title = "Sail"
    /// Said once a launch when macOS runs the app from the temporary copy it makes of a download.
    static let translocated = "Sail is running from a copy macOS made of the download. Move Sail to Applications and open it from there."
    public let window: NSWindow
    public let rail: Rail
    /// Who is signed in, and every action that changes it.
    public let flow: AccountFlow
    public let account: AccountPane
    /// The signed-out Workspaces card: welcome, enroll, sign in.
    public let welcome: WelcomeView
    /// The card's outline on the chrome, over its edge, taking no clicks; none in light.
    let cardEdge: CardEdge
    /// The menu behind the rail's user button: who is signed in and where, Account, Keys (the
    /// Account view at its keys), Appearance and Sign Out.
    package let userMenu: UserMenu
    /// Where the app keeps what a person chose: the Appearance among it.
    package let defaults: UserDefaults
    public let workspaces: WorkspacesView
    public let thisMac: WorkbenchView
    /// The person's channels, shown where the rail offers them.
    public let channels: ChannelsView
    /// Whether the rail offers Channels: this setting alone, off unless set (`defaults write` or a
    /// launch's `-SailChannels YES`), until the old screens go.
    package static let channelsKey = "SailChannels"
    /// What the app holds of the channels of the person signed in, while the rail offers them: one
    /// at a time, started at their sign-in and stopped when they sign out or another signs in.
    package private(set) var sessions: SessionStore?
    /// Whose sessions are held: the control plane, the person and the sign-in whose session asks.
    private var sessionsOf: Holder?
    /// The person's sign-in the terminals last stood on: one made since has each terminal whose
    /// session ended for want of it attach again.
    private var terminalsSignIn = 0
    private struct Holder: Equatable {
        let plane: ControlPlane, fde: String, signIn: Int
    }
    /// Makes the store of a person's channels over the API as them: a test's own waits in its place.
    package var makeSessions: @MainActor (SailClient) -> SessionStore = { SessionStore(client: $0) }
    public private(set) var look: Look

    private let root = NSView()
    private let content = SectionSheet()
    private var appearanceWatch: NSKeyValueObservation?
    private lazy var editorWatch = HolderWatch { [weak self] in self?.paintFieldEditor() }
    private var contrastWatch: (any NSObjectProtocol)?
    private var reach: Reach?
    private let titleBarRow = NSTitlebarAccessoryViewController()
    /// The empty toolbar whose compact unified style makes the title row AppKit's and centres the
    /// window buttons in it.
    private let toolbar = NSToolbar(identifier: "sh.standardapplied.sail.band")
    /// The band across the window's top: the title bar accessory's view, or the top row in full
    /// screen.
    package let band: WindowBand
    /// The places the window showed, for Back, Forward and the jump field.
    package private(set) var history = History()
    /// Whose places the history holds, by their control plane and handle: another person signing
    /// in, or signing out, starts it afresh; a check that finds them again keeps it.
    private var historyOf: String?
    /// What each place was called when last shown, for the jump field to say places it no longer
    /// holds the names of (a thread of a channel not open).
    private var called: [WindowPlace: Called] = [:]

    /// A place's words as last shown, and whether it was a thread only some of its channel see:
    /// such a thread's title is said only while the store holds the thread.
    private struct Called {
        let words: [String]
        let restricted: Bool
    }
    /// A settle asked for the next turn, once.
    private var settling = false
    private let labels: LabelFont
    /// The place line as the jump field, ⌘K's.
    package let jumpField: JumpField
    private var bandInTheWindow: [NSLayoutConstraint] = []
    private var bandWatch: (any NSObjectProtocol)?
    /// The left panels' frames watched: the place line stands over what they leave.
    private var panelWatches: [any NSObjectProtocol] = []
    /// The sheet's top under the rail's: lower by ``tabsRow`` in Sessions, under its tabs.
    private var sheetUnderTheRail: NSLayoutConstraint?
    /// The window buttons watched while hidden after full screen; empty otherwise.
    private var buttonsWatch: [NSKeyValueObservation] = []
    /// Whether the band waits for the window buttons to come back after full screen.
    package var waitsForTheButtons: Bool {
        !buttonsWatch.isEmpty
    }
    private var fitting = false
    /// What keeps a release of the app at its control plane's release; none for any other build.
    package private(set) var updates: AppUpdate?
    /// A release staged, said over Workspaces and Account as Sessions says it over its tabs: every
    /// launch opens on Workspaces, where the launch's check stages it.
    package let news: ToastStack
    /// How the app waits between checks of its control plane's release while it runs: what a test
    /// holds. Taken when the app starts to follow its control plane (``follow(_:)``).
    package var updateWait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// How long after one check of the control plane's release the next is asked.
    static let updateEvery = Duration.seconds(6 * 60 * 60)
    private var rechecking: Task<Void, Never>?
    /// The check Check for Updates asked, until it is answered: what a test awaits.
    package private(set) var askedForUpdates: Task<Void, Never>?
    /// The sheet `tell` showed last: what a test reads, AppKit's own views differing by release.
    package private(set) var told: NSAlert?
    /// Whether the quit under way was asked by Restart, so the app opens again once it has quit.
    package private(set) var restarting = false
    /// Opens the app again once it has quit: what a test watches.
    package var relaunch: @MainActor (URL) -> Void = { AppUpdate.relaunch($0) }
    /// The band's width when last fitted beside the window buttons: back in the title bar it keeps
    /// it until they show again, never 0 pt, at which it would be laid out with no control shown.
    private var fittedWidth = 0.0

    /// The app from its bundle: the fonts in `Contents/Resources/Fonts`, the host in
    /// `Contents/Helpers/sail`, the look the appearance names. `passkeys` makes the authenticator,
    /// given the window its sheets show on.
    public convenience init(
        bundle: Bundle, passkeys: (@escaping @MainActor @Sendable () -> NSWindow?) -> any PasskeyAuthenticator = { PlatformPasskeys(on: .mac, anchor: $0) },
        connect: @escaping @Sendable (ControlPlane) -> any Transport = { URLSessionTransport(base: $0.url) },
        longPoll: @escaping @Sendable (ControlPlane) -> any Transport = { URLSessionTransport.longPoll(base: $0.url) },
        vault: any TokenVault = KeychainVault()
    ) throws(ShellError) {
        guard let resources = bundle.resourceURL else { throw .resources("the app's bundle has no resources folder") }
        let helper = bundle.bundleURL.appending(path: "Contents/Helpers/sail").path
        Self.takeRememberedAppearance(from: .standard)
        try self.init(
            fonts: resources.appending(path: "Fonts"), helper: FileManager.default.isExecutableFile(atPath: helper) ? helper : nil,
            look: Look.of(NSApplication.shared.effectiveAppearance), passkeys: passkeys, connect: connect, longPoll: longPoll, vault: vault
        )
        follow(AppUpdate.of(bundle))
    }

    init(
        fonts: URL, helper: String?, look: Look, passkeys: (@escaping @MainActor @Sendable () -> NSWindow?) -> any PasskeyAuthenticator,
        connect: @escaping @Sendable (ControlPlane) -> any Transport = { URLSessionTransport(base: $0.url) },
        longPoll: @escaping @Sendable (ControlPlane) -> any Transport = { URLSessionTransport.longPoll(base: $0.url) },
        vault: any TokenVault = KeychainVault(), defaults: UserDefaults = .standard, home: String = NSHomeDirectory(), host: LocalHost? = nil
    ) throws(ShellError) {
        self.look = look
        let window = ShellWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        self.window = window
        let title: TitleFont
        let mono: TerminalFonts
        let labels: LabelFont
        do {
            title = try TitleFont(directory: fonts)
            mono = try TerminalFonts(directory: fonts)
            labels = try LabelFont(directory: fonts)
        } catch {
            throw .resources("the app's fonts cannot be read: \(error)")
        }
        TooltipChip.serif = title
        if let host {
            thisMac = try WorkbenchView(fonts: fonts, host: host, look: look, defaults: defaults, home: home)
        } else {
            thisMac = try WorkbenchView(fonts: fonts, helper: helper, look: look, defaults: defaults, home: home)
        }
        flow = AccountFlow(account: Account(authenticator: passkeys { [weak window] in window }, vault: vault, on: .mac, connect: connect, longPoll: longPoll), memory: SignInMemory(defaults))
        account = AccountPane(flow: flow, look: look, title: title, labels: labels)
        welcome = WelcomeView(flow: flow, look: look, title: title, mono: labels, version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        workspaces = WorkspacesView(look: look, title: title, mono: labels, locals: thisMac.locals)
        rail = Rail(look: look, items: Rail.Item.shown(channels: defaults.bool(forKey: Self.channelsKey)))
        channels = ChannelsView(look: look, mono: labels, titleFont: title)
        cardEdge = CardEdge(look: look)
        userMenu = UserMenu(look: look, mono: labels)
        band = WindowBand(look: look, mono: labels)
        jumpField = JumpField(line: band.line, look: look, mono: labels)
        self.labels = labels
        news = ToastStack(look: look)
        self.defaults = defaults
        super.init()
        compose()
        channels.pane.machine = ThreadMachine(
            signedIn: { [weak self] in
                guard let self, let reached = signedIn(), let api = client() else { return nil }
                return (reached.handle, api)
            }, host: thisMac.host, fonts: mono, onSignIn: { [weak self] in self?.signInAgain() },
            files: { [weak self] in self?.thisMac.filesSupply ?? .standard }
        )
        channels.environment.machine = channels.pane.machine
    }

    public func applicationDidFinishLaunching(_: Notification) {
        NSApp.mainMenu = menu()
        appearanceWatch = NSApp.observe(\.effectiveAppearance) { [weak self] application, _ in
            MainActor.assumeIsolated { self?.apply(Look.of(application.effectiveAppearance)) }
        }
        contrastWatch = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply(Look.of(NSApp.effectiveAppearance)) }
        }
        reach = Reach { [weak self] in self?.reached() }
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame { window.setFrame(Self.fitted(window.frame, in: visible), display: false) }
        window.center()
        window.makeKeyAndOrderFront(nil)
        placeTheBand()
        land()
        if Bundle.main.bundlePath.contains("/AppTranslocation/") { thisMac.tell(Self.translocated) }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Where the window opens at every launch: Workspaces, Sail's mark drawing itself while the
    /// session this Mac holds is checked, else the welcome. The check starts here, not at the
    /// app's activation, which a launch may never get.
    func land() {
        if flow.holdsASession(), let host = flow.memory.plane?.named {
            workspaces.waitForSignIn(at: host)
            askWhoIsSignedIn()
        }
        select(.workspaces)
    }

    /// The app came to the front, at launch too: who is signed in asked again, this Mac's name read
    /// again, and its workspaces looked at, gone ones said so and those come back found, in a task
    /// of its own, as a disk that does not answer holds that look alone.
    public func applicationDidBecomeActive(_: Notification) {
        askWhoIsSignedIn()
        workspaces.readMacName()
        Task { await thisMac.locals.refresh() }
    }

    /// This Mac may reach its runners and its control plane again: the terminals try at once, and so
    /// does the stream of the channels, whatever wait it was in.
    package func reached() {
        thisMac.reached()
        channels.pane.reached()
        channels.environment.edit.reached()
        sessions?.reconnectNow()
    }

    /// The check asked last of who is signed in: what a test awaits.
    package private(set) var checking: Task<Void, Never>?

    /// Asks the control plane who is signed in; the flow tells what it learnt, and asks nothing
    /// while a check or a person's action is under way.
    private func askWhoIsSignedIn() {
        checking = Task { await flow.refresh() }
    }

    /// Closing the window keeps the app and every tab, this Mac's and the runner's, as a Mac app
    /// that holds terminals does; the Dock icon brings the window back.
    public func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        false
    }

    public func windowShouldClose(_: NSWindow) -> Bool {
        _ = thisMac.endSignIn()
        buttonsWatch = []
        window.orderOut(nil)
        away(true)
        return false
    }

    public func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows visible: Bool) -> Bool {
        if !visible {
            bringForward(window)
            away(false)
        }
        return true
    }

    /// Hidden (⌘H), the window is not on screen, as from the Dock; shown again, it is while it
    /// shows.
    public func applicationDidHide(_: Notification) {
        away(true)
    }

    /// Unhidden, AppKit has shown the window again before it tells, where it was up: that it shows decides at once, never left to
    /// a change of its occlusion that may have come first, or not at all.
    public func applicationDidUnhide(_: Notification) {
        away(!shown(window))
    }

    /// The window shown on screen or no longer, by any way: closed (ordered out), in the Dock, the
    /// app hidden, wholly covered, or back. Showing is what counts, never being key: a window of an
    /// app in the background shows, and what it holds goes on.
    public func windowDidChangeOcclusionState(_: Notification) {
        away(!onScreen(window))
    }

    /// Whether the window shows on screen now, in part at least: what a test, which orders no
    /// window in, says in its place.
    package var onScreen: @MainActor (NSWindow) -> Bool = { $0.occlusionState.contains(.visible) }

    /// The window off screen or back: a workspace's files are followed, the sessions swept, a
    /// template being built read and its time ticking, and Channels' board, Environment and inbox
    /// held and its times said, only while it is on screen.
    private func away(_ away: Bool) {
        guard away != offScreen else { return }
        offScreen = away
        thisMac.away(away)
        workspaces.away = away
        channels.away(away)
    }

    /// The window is off screen (closed, which hides it; in the Dock; the app hidden; wholly covered).
    package private(set) var offScreen = false

    /// The window key is on screen, however it came back, should its showing be told after it is key: as every notice of it here,
    /// it reads whether the window shows now, so one told late says what is so, not what was.
    public func windowDidBecomeKey(_: Notification) {
        if offScreen, shown(window) { away(false) }
    }

    /// Brings the window forward, as the Dock's reopen does and a question about unsaved text asked while it is off screen must be
    /// seen: what a test, which orders no window in, does in its place.
    package var bringForward: @MainActor (NSWindow) -> Void = { window in
        NSApp.unhide(nil)
        window.makeKeyAndOrderFront(nil)
    }

    /// Answers AppKit's deferred terminate, and asks it again: what the quit question ends in.
    var answerTerminate: @MainActor (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }
    var terminateAgain: @MainActor () -> Void = { NSApp.terminate(nil) }

    /// Quitting asks about each file pane's unsaved text first, Save, Discard or Cancel, one at a
    /// time, the tabs' and then the open thread's Files', each shown; a Cancel, a conflict, a refusal
    /// or no connection keeps the app open (M52). Then a chat's sign-in up is ended, and the quit
    /// waits for its end. AppKit's deferred terminate is answered on every path, or it keeps its run
    /// loop in the modal mode.
    public func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard !asking else { return .terminateCancel }
        guard thisMac.unsavedFilePanes.isEmpty, channels.pane.unsavedFile == nil else {
            askAboutUnsaved(then: { [weak self] in
                self?.answerTerminate(false)
                self?.terminateAgain()
            }, otherwise: { [weak self] in
                self?.restarting = false
                self?.answerTerminate(false)
            })
            return .terminateLater
        }
        guard let ending = thisMac.endSignIn() else { return .terminateNow }
        Task { [weak self] in
            _ = await ending.value
            self?.answerTerminate(true)
        }
        return .terminateLater
    }

    /// A question about unsaved text is up (a quit's, a sign-out's, or a thread left in Channels): a second quit or sign-out asks
    /// nothing over it.
    private var asking: Bool {
        askingAboutUnsaved || channels.askingToLeave
    }

    private var askingAboutUnsaved = false

    /// Each file pane's unsaved text asked about in turn, over the window brought forward where it was off screen (a quit from the
    /// Dock with the window closed), Save, Discard or Cancel, the tabs' first, each shown, then the open
    /// thread's Files', shown in Channels' threads, the section shown before shown again on Cancel (one that cannot be saved now,
    /// Discard or Cancel, shown only to its owner); `then` once none is left, `otherwise` at the first kept or not saved. What
    /// quitting and signing out both ask. With unsaved text and a sheet asking over the window (a template's Save with its note),
    /// nothing is asked and `otherwise` is told at once: the question would wait behind the sheet, whose words the quit would lose.
    func askAboutUnsaved(then: @escaping @MainActor () -> Void, otherwise: @escaping @MainActor () -> Void) {
        let unsaved = !thisMac.unsavedFilePanes.isEmpty || channels.pane.unsavedFile != nil
        if unsaved, [window, channels.window].contains(where: { $0?.attachedSheet != nil }) { return otherwise() }
        if offScreen, unsaved {
            bringForward(window)
            away(false)
        }
        askingAboutUnsaved = true
        showTheBand()
        ask(then: { [weak self] in
            self?.askingAboutUnsaved = false
            self?.showTheBand()
            then()
        }, otherwise: { [weak self] in
            self?.askingAboutUnsaved = false
            self?.showTheBand()
            otherwise()
        })
    }

    private func ask(then: @escaping @MainActor () -> Void, otherwise: @escaping @MainActor () -> Void) {
        if let (tab, pane) = thisMac.unsavedFilePanes.first {
            thisMac.show(tab)
            return pane.askToLeave(then: { [weak self] in
                pane.finishClosing()
                self?.ask(then: then, otherwise: otherwise)
            }, otherwise: otherwise)
        }
        guard channels.pane.unsavedFile != nil else { return then() }
        let before = rail.selected
        if channels.pane.kept == nil || channels.pane.keptShows { select(channels.inboxChosen ? .inbox : .channels) }
        channels.askToLeave(then: then, otherwise: { [weak self] in
            if let self, let before, before.section != section { select(before) }
            otherwise()
        })
    }

    /// Quitting detaches every terminal, this Mac's and the runner's, and asks nothing: each
    /// session lives on at its host. Every tab's drops and downloads end, so a download under way
    /// or cut short leaves no temporary file on this Mac. A release staged takes the app's place,
    /// so Sail opens as it next time, and at once when Restart asked for the quit.
    public func applicationWillTerminate(_: Notification) {
        thisMac.detachAll()
        thisMac.endDrops()
        channels.pane.endFiles()
        guard let updates else { return }
        _ = updates.apply()
        if restarting { relaunch(updates.installed) }
    }

    /// Keeps this app at the release of the control plane it is signed in to, checked at each answer
    /// of who is signed in: at launch, at each activation, when a runner's terminal attaches again
    /// after a drop (its server restarted for an upgrade), and every ``updateEvery`` while the app
    /// runs. A release staged is said wherever the person is, and its Restart quits, asking first
    /// what any quit asks.
    package func follow(_ updates: AppUpdate?) {
        self.updates = updates
        updates?.onStaged = { [weak self] in self?.ready($0) }
        thisMac.onRestart = { [weak self] in
            self?.restarting = true
            self?.terminateAgain()
        }
        rechecking?.cancel()
        rechecking = nil
        thisMac.onReconnected = {}
        guard updates != nil else { return }
        thisMac.onReconnected = { [weak self] in self?.askWhoIsSignedIn() }
        rechecking = Task { [weak self, updateWait] in
            while (try? await updateWait(Self.updateEvery)) != nil {
                guard let self else { return }
                askWhoIsSignedIn()
            }
        }
    }

    /// Release `version` is staged: said over the tabs, and over whichever section is shown.
    private func ready(_ version: String) {
        thisMac.updateReady = version
        sayNews(atOnce: false)
    }

    /// The release staged, said over Workspaces and Account; in Sessions the tabs' stack says it,
    /// over the selected tab with its drops.
    private func sayNews(atOnce: Bool) {
        let ready = section == .sessions ? nil : thisMac.updateReady
        news.userInterfaceLayoutDirection = content.userInterfaceLayoutDirection
        news.show(ready.map { [ToastStack.Item(id: WorkbenchView.updateToast, says: WorkbenchView.ready($0))] } ?? [], atOnce: atOnce)
    }

    /// Check for Updates: who is signed in asked, then the release their control plane runs checked
    /// (or the check under way awaited); a release found is said by its toast, as every check's
    /// is, and up to date or not checked, why, in a sheet. One is asked at a time.
    @objc func checkForUpdates(_: Any?) {
        guard let updates, updatesOff == nil, askedForUpdates == nil else { return }
        askedForUpdates = Task { [weak self] in
            await self?.checking?.value
            await self?.flow.refresh()
            guard let self else { return }
            let outcome = await outcome(of: updates)
            askedForUpdates = nil
            say(outcome)
        }
    }

    /// Why Check for Updates is off now, nil while it is on: a build that is no release never
    /// updates itself, and signed out there is no control plane whose release to follow.
    var updatesOff: String? {
        if updates == nil { return AppUpdate.notARelease }
        if flow.standing == nil { return "Sail follows the release of the control plane you sign in to." }
        return nil
    }

    /// What a check of `updates` comes to now, as the control plane last answered who is signed in.
    private func outcome(of updates: AppUpdate) async -> AppUpdate.Outcome {
        guard let standing = flow.standing else { return .failed(SignIn.signedOut.lines.joined(separator: " ")) }
        switch standing.whoami {
        case let .success(whoami):
            return await updates.check(server: whoami.version).value
        case let .failure(refusal):
            let lines = refusal.reason == .unreachable ? AccountPage.unreachable(at: standing.controlPlane.named, on: .mac) : refusal.lines(on: .mac)
            return .failed(lines.joined(separator: " "))
        }
    }

    /// What a check the person asked for came to, said.
    private func say(_ outcome: AppUpdate.Outcome) {
        switch outcome {
        case let .ready(version): ready(version)
        case let .current(version): tell("Sail \(version) is up to date", "It is the release your control plane runs.")
        case let .failed(why): tell("Sail could not check for updates", why)
        }
    }

    /// `title` and `detail` in a sheet over the window, brought to the front, with OK.
    private func tell(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        told = alert
        window.makeKeyAndOrderFront(nil)
        alert.beginSheetModal(for: window)
    }

    /// About Sail: AppKit's panel, saying this build (``aboutVersion(_:)``) and, signed in, the
    /// release the control plane runs.
    @objc func showAbout(_: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: aboutOptions())
    }

    /// What About Sail's panel says beyond AppKit's own (the name, the icon, the copyright), for a
    /// bundle whose Info.plist is `info`.
    func aboutOptions(_ info: [String: Any] = Bundle.main.infoDictionary ?? [:]) -> [NSApplication.AboutPanelOptionKey: Any] {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
        if let about = Self.aboutVersion(info) {
            options[.applicationVersion] = about.version
            options[.version] = about.build
        }
        if let standing = flow.standing, let server = (try? standing.whoami.get())?.version {
            let centred = NSMutableParagraphStyle()
            centred.alignment = .center
            options[.credits] = NSAttributedString(
                string: "\(standing.controlPlane.named) runs Sail \(server).",
                attributes: [.font: NSFont.interface(.label), .foregroundColor: NSColor(look.textSecondary), .paragraphStyle: centred]
            )
        }
        return options
    }

    /// What About Sail says this build is: a release by its number, its build after it; any other
    /// build by the release it comes after (CHANGELOG.md's newest, as ci/bundle writes it), its
    /// build said to be no release; nil for a bundle that names no version, leaving AppKit's own.
    static func aboutVersion(_ info: [String: Any]) -> (version: String, build: String)? {
        guard let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty else { return nil }
        let build = info["CFBundleVersion"] as? String ?? "0", release = info[AppUpdate.releaseKey] as? String ?? ""
        return release.isEmpty ? (version, "\(build), not a release") : (release, build)
    }

    /// File ▸ Download reaches the app only where neither the tree nor an open file holds the
    /// keys: there is nothing to bring, and ``validateMenuItem(_:)`` dims it under its plain name.
    @objc func downloadFiles(_: Any?) {}

    /// Whether Workspaces shows the welcome: no one is signed in and no held session is being
    /// checked.
    var welcoming: Bool {
        flow.standing == nil && !workspaces.asking
    }

    /// The section shown: the rail's item, the Inbox being Channels'.
    package var section: Rail.Item? {
        rail.selected?.section
    }

    /// Shows `item`'s pane; the account, the channels and the inbox, with no one signed in, are the
    /// welcome on Workspaces. The Inbox shows Channels with the person's inbox in place of a channel,
    /// as View ▸ Show Inbox does; Channels, while the inbox shows there, the channel chosen in its
    /// place. Another item than the one shown shuts the jump field first, so the section shown takes
    /// the keys as it would.
    public func select(_ item: Rail.Item) {
        let item = [.account, .channels, .inbox].contains(item) && flow.standing == nil ? .workspaces : item
        if item != rail.selected { jumpField.shut() }
        let section = item.section
        thisMac.isHidden = section != .sessions
        channels.isHidden = section != .channels
        thisMac.strip.showsTabs = !thisMac.isHidden
        thisMac.strip.isHidden = thisMac.isHidden
        sheetUnderTheRail?.constant = thisMac.isHidden ? 0 : Self.tabsRow
        workspaces.isHidden = section != .workspaces || welcoming
        welcome.isHidden = section != .workspaces || !welcoming
        account.isHidden = section != .account
        rail.show(item)
        sayNews(atOnce: true)
        paintChrome()
        thisMac.connectFiles()
        switch section {
        case .sessions:
            thisMac.shown()
            thisMac.apply()
        case .workspaces:
            window.title = Self.title
            if welcoming { welcome.claimKeys() } else { workspaces.shown() }
        case .account:
            window.title = Self.title
            account.shown()
        case .channels, .inbox:
            window.title = Self.title
            channels.shown()
            if item == .inbox { channels.showInbox() } else { channels.showChannel() }
        }
        placeChanged()
    }

    /// What a section shows changed, or the inbox's count: the rail says at once which of Channels
    /// and the Inbox shows, and the Inbox's count; the history and the band, once settled.
    private func placeChanged() {
        rail.inboxOpen = channels.sidebar.inboxOpen
        if section == .channels { rail.show(channels.inboxChosen ? .inbox : .channels) }
        settleSoon()
    }

    /// Where the window is now: the section shown and what is chosen in it.
    package var currentPlace: WindowPlace? {
        switch section {
        case .channels?: channels.place
        case .workspaces?: .workspaces(welcoming ? nil : workspaces.chosenPlace)
        case .sessions?: .sessions(thisMac.model.selected)
        case .account?: .account
        case .inbox?, nil: nil
        }
    }

    /// The place shown read on the next turn, once the action that moved it is done: so a choice
    /// made in steps (the inbox left, then a thread opened) is visited once, where it ends.
    private func settleSoon() {
        guard !settling else { return }
        settling = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.settle() }
        }
    }

    /// The place shown visited (``History/visit(_:)``), its words kept, and the band told where the
    /// window is and where it can go. While a question about unsaved text is up over the window, what
    /// it shows to ask is no visit: its answer moves the window on, or puts back what showed; a save it
    /// began, still under way with the question gone, leaves the person moving the window as ever.
    package func settle() {
        settling = false
        if let place = currentPlace {
            if !(asking && (channels.window ?? window).attachedSheet != nil) { history.visit(place) }
            called[place] = Called(words: words(of: place), restricted: restricted(place))
        }
        called = called.filter { place, _ in history.entries.contains(place) && !gone(place) }
        showTheBand()
    }

    /// What the store says of a thread: gone (a read of it refused as not found or forbidden, or
    /// its channel's list read without it), held (a row of its channel's list, or the thread open),
    /// or not known (its channel not read this launch).
    package enum ThreadKnown: Equatable {
        case held(ChannelThread), gone, unknown
    }

    /// What the store says of thread `thread` of channel `id`.
    package func known(_ thread: String, in id: String) -> ThreadKnown {
        guard let store = channels.store else { return .unknown }
        if case let .refused(refusal)? = store.failed[.thread(thread)], [.known(.notFound), .known(.forbidden)].contains(refusal.code) { return .gone }
        if let row = store.threads[id]?.first(where: { $0.id == thread }) ?? store.thread.flatMap({ $0.id == thread ? $0 : nil }) { return .held(row) }
        return store.threads[id] == nil ? .unknown : .gone
    }

    /// The places whose words are remembered: what a test reads.
    package var remembered: Set<WindowPlace> {
        Set(called.keys)
    }

    /// Whether `place` is a thread the store knows gone.
    private func gone(_ place: WindowPlace) -> Bool {
        guard case let .channel(id, _, thread?) = place else { return false }
        return known(thread, in: id) == .gone
    }

    /// Whether `place` is a thread only some of its channel see, as the store holds it now.
    private func restricted(_ place: WindowPlace) -> Bool {
        guard case let .channel(id, _, thread?) = place, case let .held(row) = known(thread, in: id) else { return false }
        return row.visibility != .known(.channel)
    }

    /// The remembered title of thread place `place`, where it may still be said: not gone, and
    /// held by the store or, of a channel not read this launch, one every member of the channel sees,
    /// the person still among them.
    private func title(of place: WindowPlace) -> String? {
        guard case let .channel(id, _, thread?) = place else { return nil }
        switch known(thread, in: id) {
        case let .held(row): return row.title
        case .gone: return nil
        case .unknown:
            guard let remembered = called[place], !remembered.restricted, remembered.words.count == 2,
                  channels.store?.me?.channels.contains(where: { $0.id == id }) == true
            else { return nil }
            return remembered.words.last
        }
    }

    /// What of `place` the window can show now (``History/go(_:_:)``): a channel still the
    /// person's (a thread of it the store knows gone, the channel alone), their inbox, a project or folder still listed, a tab still open, the account while
    /// someone is signed in, and a section with nothing chosen only while nothing is (showing it
    /// would show what is chosen there); nil, nothing.
    package func restorable(_ place: WindowPlace) -> WindowPlace? {
        let signedIn = flow.standing != nil
        switch place {
        case let .channel(id, part, _):
            guard signedIn, rail.items.contains(.channels), channels.store?.me?.channels.contains(where: { $0.id == id }) == true else { return nil }
            return gone(place) ? .channel(id, part: part, thread: nil) : place
        case .inbox:
            return signedIn && rail.items.contains(.inbox) && channels.store?.me != nil ? place : nil
        case let .workspaces(name):
            guard let name else { return welcoming || workspaces.chosenPlace == nil ? place : nil }
            return workspaces.lists(name) ? place : nil
        case let .sessions(tab):
            guard let tab else { return thisMac.model.tabs.isEmpty ? place : nil }
            return thisMac.model.tabs.contains { $0.id == tab } ? place : nil
        case .account:
            return signedIn ? place : nil
        }
    }

    /// Shows `place` by the paths a click takes: the rail's, then the section's own (a channel's
    /// row, its switch and its thread's row; a project's or folder's row; a tab), with their guards.
    /// A guard's question answered by keeping what is shown moves nothing, the section shown before
    /// shown again, and tells `kept`.
    package func show(_ place: WindowPlace, otherwise kept: @escaping @MainActor () -> Void = {}) {
        switch place {
        case let .channel(id, part, thread):
            let before = rail.selected
            if section != .channels { select(channels.inboxChosen ? .inbox : .channels) }
            channels.go(to: id, part: part, thread: thread, otherwise: { [weak self] in
                if let self, let before, before.section != section { select(before) }
                kept()
            })
        case .inbox:
            select(.inbox)
        case let .workspaces(name):
            select(.workspaces)
            if let name { workspaces.go(to: name) }
        case let .sessions(tab):
            select(.sessions)
            if let tab, thisMac.model.selected != tab { thisMac.strip.onSelect(tab) }
        case .account:
            select(.account)
        }
    }

    /// Go ▸ Back (⌘[ but in Sessions, whose splits keep it) and the band's Back.
    @objc func goBack(_ sender: Any?) {
        step(-1, sender)
    }

    /// Go ▸ Forward (⌘] but in Sessions) and the band's Forward.
    @objc func goForward(_ sender: Any?) {
        step(1, sender)
    }

    /// Whether the event being handled is a key chord: a menu item it reaches stands for its key.
    package var byAKey: @MainActor () -> Bool = { NSApp.currentEvent?.type == .keyDown }

    /// Back or Forward, `step` away; but a chord of the Go menu's in Sessions, where ⌘[ and ⌘] are
    /// the splits', selects the split as Window's item would (on, as it is, only with two panes or
    /// more and no sheet), whichever of the two items AppKit matched the chord to.
    private func step(_ step: Int, _ sender: Any?) {
        guard section == .sessions, sender is NSMenuItem, byAKey() else { return go(step) }
        guard window.attachedSheet == nil, (thisMac.model.selectedTab?.layout.leaves.count ?? 0) > 1 else { return }
        if step < 0 { thisMac.selectPreviousSplit(sender) } else { thisMac.selectNextSplit(sender) }
    }

    /// The nearest place `step` away the window can show, shown, once what was shown last has
    /// settled; nothing while a sheet asks or a question about unsaved text is not yet answered (a
    /// save it began still under way). Kept by a guard's question, it is gone to no longer.
    private func go(_ step: Int) {
        if settling { settle() }
        guard window.attachedSheet == nil, !asking, let place = history.go(step, restorable) else { return }
        let going = history.pending
        show(place, otherwise: { [weak self] in self?.history.cancelPending(going) })
        settleSoon()
    }

    /// What `place` is called, outermost first, as the place line says it: "# app", "Fix the flaky
    /// upload test"; the names as they are now, else as last shown.
    package func words(of place: WindowPlace) -> [String] {
        let store = channels.store
        switch place {
        case let .channel(id, part, thread):
            guard let name = store?.me?.channels.first(where: { $0.id == id })?.name else { return Array(called[place]?.words.prefix(1) ?? []) }
            let channel = "# \(name)"
            if part != .threads { return [channel, part.said] }
            guard thread != nil else { return [channel] }
            return [channel] + (title(of: place).map { [$0] } ?? [])
        case .inbox:
            return [InboxWords.inbox]
        case let .workspaces(name):
            let title = name.flatMap { name in workspaces.places.first { $0.name == name }?.title } ?? (name == nil ? nil : called[place]?.words.last)
            return [Rail.Item.workspaces.title] + (title.map { [$0] } ?? [])
        case let .sessions(tab):
            return [Rail.Item.sessions.title] + (tab.flatMap { id in thisMac.model.tabs.contains { $0.id == id } ? thisMac.model.title(of: id) : nil }.map { [$0] } ?? [])
        case .account:
            return [Rail.Item.account.title]
        }
    }

    /// The band says where the window is, offers Back and Forward where they lead somewhere, and the
    /// sidebar toggle as ⌃⌘S would act; ⌘[ and ⌘] are named only where they go back and forward.
    private func showTheBand() {
        band.line.parts = currentPlace.map(words(of:)) ?? []
        band.back.isEnabled = !asking && history.can(-1, restorable)
        band.forward.isEnabled = !asking && history.can(1, restorable)
        let keys = section != .sessions
        band.back.says(menuKey: keys ? Self.backKey : nil, mono: labels)
        band.forward.says(menuKey: keys ? Self.forwardKey : nil, mono: labels)
        let sidebar = sidebarCommand
        band.sidebar.isEnabled = sidebar.enabled
        band.sidebar.title = sidebar.title
        band.sidebar.why = sidebar.reason
        band.sidebar.tip = sidebar.reason ?? sidebar.title
        band.needsLayout = true
    }

    /// Go ▸ Jump to Place (⌘K) and a click on the place line: the line turned into the jump field,
    /// or, open already, its words chosen to be typed over.
    @objc func jump(_: Any?) {
        guard window.attachedSheet == nil else { return }
        if settling { settle() }
        jumpField.open()
    }

    /// Every place the jump field can list, as the app holds them now: the person's channels and
    /// their inbox, the threads held of the open channel, then the threads visited, their
    /// workspaces and projects, and the open tabs. No search of the server: none exists yet.
    package func jumpTargets() -> [JumpTarget] {
        var targets: [JumpTarget] = []
        if rail.items.contains(.channels), flow.standing != nil, let store = channels.store, let me = store.me {
            targets += me.channels.map { JumpTarget(.channel, $0.name, place: .channel($0.id, part: channels.parts[$0.id] ?? .threads, thread: nil)) }
            targets.append(JumpTarget(.channel, InboxWords.inbox, place: .inbox))
            if let open = store.openChannel, let name = me.channels.first(where: { $0.id == open })?.name {
                targets += (store.threads[open] ?? []).filter { known($0.id, in: open) != .gone }.map { JumpTarget(.thread, $0.title, context: "# \(name)", place: .channel(open, part: .threads, thread: $0.id)) }
            }
        }
        for place in history.entries.reversed() {
            guard case .channel(_, _, _?) = place, restorable(place) == place, let title = title(of: place), let channel = words(of: place).first else { continue }
            targets.append(JumpTarget(.thread, title, context: channel, place: place))
        }
        if !welcoming {
            targets += workspaces.places.map { JumpTarget(.workspace, $0.title, place: .workspaces($0.name)) }
        }
        targets += thisMac.model.tabs.map { JumpTarget(.tab, thisMac.model.title(of: $0.id), place: .sessions($0.id)) }
        return targets
    }

    /// The places visited, newest first, that the window can still show, the one shown left out:
    /// what the jump field lists before anything is typed.
    package func recentTargets() -> [JumpTarget] {
        var seen: Set<WindowPlace> = currentPlace.map { [$0] } ?? []
        return history.recent(History.cap).compactMap { visited -> JumpTarget? in
            guard let place = restorable(visited), seen.insert(place).inserted else { return nil }
            let said = words(of: place)
            guard let title = said.last else { return nil }
            let context = said.count > 1 ? said.dropLast().joined(separator: " \(ShellWords.between) ") : nil
            return switch place {
            case let .channel(_, _, thread): JumpTarget(thread == nil ? .channel : .thread, title, context: context, place: place)
            case .inbox: JumpTarget(.channel, title, place: place)
            case .workspaces: JumpTarget(.workspace, title, context: context, place: place)
            case .sessions: JumpTarget(.tab, title, context: context, place: place)
            case .account: nil
            }
        }
    }

    /// A place the jump field listed, gone to: exactly that place, by the paths Back takes.
    package func jump(to target: JumpTarget) {
        show(target.place)
        settleSoon()
    }

    /// Whether the window can still show exactly `target`'s place: not a channel left, a thread
    /// gone or a tab closed since it was listed.
    package func shows(_ target: JumpTarget) -> Bool {
        restorable(target.place) == target.place
    }

    /// Back's and Forward's keys as their tooltips say them.
    static let backKey = "⌘[", forwardKey = "⌘]"

    /// Where the section's content stands across the window, in window x, past its left panel where
    /// one stands beside it: what the place line is centred over.
    package func contentSpan() -> ClosedRange<Double> {
        let card = content.convert(content.bounds, to: nil)
        let panel: NSView? = switch section {
        case .channels?: channels.tucked ? nil : channels.sidebar
        case .workspaces?: workspaces.panelBeside ? workspaces.panel : nil
        default: nil
        }
        guard let panel, !panel.isHiddenOrHasHiddenAncestor, panel.frame.width > 0 else { return Double(card.minX) ... Double(card.maxX) }
        let side = panel.convert(panel.bounds, to: nil)
        return side.minX <= card.minX + 1 ? Double(side.maxX) ... Double(card.maxX) : Double(card.minX) ... Double(side.minX)
    }

    /// Opens the user menu over the rail's user button, or closes it when it is open. Opened by
    /// anything but the pointer (the keys, VoiceOver), the keys go back to the button when it closes.
    @objc public func toggleUserMenu(_: Any?) {
        if userMenu.isOpen { return userMenu.close() }
        guard let button = rail.button(.account) else { return }
        rail.menuOpen = true
        userMenu.open(from: button, saying: flow.menuContent, appearance: Appearance.stored(in: defaults), withKeys: !rail.pressedByPointer)
    }

    private func updateMenu() {
        userMenu.update(flow.menuContent, appearance: Appearance.stored(in: defaults))
    }

    /// Where the keys rest in the pane shown: the focused terminal, the welcome's field.
    private var restingResponder: NSResponder? {
        switch section {
        case .sessions?: thisMac.focused?.terminal
        case .workspaces? where welcoming: welcome.field?.field
        default: nil
        }
    }

    /// Account (⌘,), from the app's menu or the user menu: the Account pane.
    @objc public func showAccount(_: Any?) {
        userMenu.close()
        select(.account)
    }

    /// File ▸ Add Workspace, as the + on this Mac's head: in Workspaces, while it shows this Mac's
    /// workspaces (signed in).
    @objc public func addWorkspace(_: Any?) {
        guard workspaces.addsWorkspaces else { return }
        select(.workspaces)
        workspaces.addWorkspace()
    }

    /// The Appearance chosen last, taken before the window shows, so it opens in that look.
    static func takeRememberedAppearance(
        from defaults: UserDefaults, into set: (NSAppearance?) -> Void = { NSApplication.shared.appearance = $0 }
    ) {
        set(Appearance.stored(in: defaults).appearance)
    }

    /// How an Appearance chosen reaches the app: its own appearance, the whole process's; a test
    /// records it instead, so no other test's window changes look under it.
    var setAppearance: @MainActor (NSAppearance?) -> Void = { NSApp.appearance = $0 }

    /// Appearance chosen: kept for the next launch, and the app's from now (Auto, the Mac's, which
    /// the app follows as it changes).
    func choose(_ appearance: Appearance) {
        appearance.store(in: defaults)
        setAppearance(appearance.appearance)
    }

    private func chose(_ item: UserMenuContent.Item) {
        switch item {
        case .account: select(.account)
        case .signIn: select(.workspaces)
        case .changeServer: changeServer(nil)
        case .signOut: signOut(nil)
        }
    }

    /// Sign In where a lapsed sign-in offers it (a terminal's banner, a thread's terminal, the
    /// channels): the passkey ceremony at once, as Account's Sign In Again while someone is signed
    /// in here, else as the welcome's Sign In with Passkey.
    /// While the launch's check is still out, the welcome's sign-in runs once it answers and leaves
    /// no one signed in.
    private func signInAgain() {
        guard flow.standing == nil else {
            select(.account)
            return account.signInAgainNow(nil)
        }
        select(.workspaces)
        if welcoming { welcome.signInWithPasskey(nil) } else { signInOnceChecked = true }
    }

    /// Sign In was pressed while the launch's check was out.
    private var signInOnceChecked = false

    /// Sign Out, from the menu bar, the user menu or a card: the open thread's unsaved file asks
    /// first (``ThreadPane/askToLeave(then:otherwise:)``), then the account forgets the session at
    /// once. A refusal is seen: in the Account pane where someone still stands, else in a sheet, as
    /// the check that lands would clear what the pane says.
    @objc func signOut(_: Any?) {
        signOut(then: {})
    }

    /// Signs out as Sign Out does, then `after` once the session is forgotten.
    private func signOut(then after: @escaping @MainActor () -> Void) {
        guard !asking else { return }
        askAboutUnsaved(then: { [weak self] in
            guard let self else { return }
            let lines = account.signOutRefusal()
            guard !lines.isEmpty else { return after() }
            if flow.standing != nil { select(.account) } else { tell("Sail could not sign out", lines.joined(separator: " ")) }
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

    /// Who is signed in, as the flow learnt it: Workspaces and the runner's tickets are theirs, and
    /// go with them. Signed out, the welcome shows this Mac's screen; a person's sign-in opens
    /// Workspaces, and has every terminal whose session ended for want of it attach again.
    private func standing(_ signedIn: SignedIn?, byAPerson: Bool) {
        let person = WorkspacesModel.Person(signedIn), whoami = signedIn.flatMap { try? $0.whoami.get() }
        let whose = "\(person.controlPlane) \(person.handle)"
        if whose != historyOf {
            jumpField.shut()
            historyOf = whose
            history.clear()
            called = [:]
        }
        if let whoami { updates?.check(server: whoami.version) }
        workspaces.client = flow.client()
        workspaces.person = person
        takePreference(defaults.string(forKey: Self.chosenKey(person, Self.preferenceKind)).flatMap(FormPreference.init(rawValue:)))
        readPreference(of: person)
        holdSessions(of: signedIn)
        thisMac.standingChanged()
        if signedIn != nil, terminalsSignIn != flow.signIns {
            terminalsSignIn = flow.signIns
            thisMac.signedInAgain()
            channels.pane.signedInAgain()
            channels.environment.edit.signedInAgain()
        }
        if signedIn == nil {
            workspaces.signedOut()
            welcome.reset()
        }
        if byAPerson {
            select(.workspaces)
        } else if let shown = rail.selected, shown.section != .sessions {
            select(shown)
        }
    }

    /// The channels of `signedIn` held while the rail offers them: theirs kept while they stay signed
    /// in, as each check finds them; stopped, nothing asked after, when they sign out; another
    /// person's, another control plane's, or a sign-in's again with its new session, started in
    /// their place. One the server signed out waits for that new sign-in: on its own session it
    /// would only be refused again.
    private func holdSessions(of signedIn: SignedIn?) {
        let holder = signedIn.map { Holder(plane: $0.controlPlane, fde: $0.fde, signIn: flow.signIns) }
        guard rail.items.contains(.channels), holder != sessionsOf else { return }
        sessions?.stop()
        sessions = nil
        sessionsOf = nil
        if let holder, let client = flow.client() {
            let store = makeSessions(client)
            sessions = store
            sessionsOf = holder
            store.start()
        }
        channels.store = sessions
    }

    /// How `person`, signed in now, works, as the server says it: where Sessions lands them and what
    /// ⌘T and the strip's + open, kept on this Mac as the last known; until it lands, and when it
    /// fails, the last known is used. A late answer for someone else is dropped.
    private func readPreference(of person: WorkspacesModel.Person) {
        guard let client = flow.client(), !person.handle.isEmpty else { return }
        readingPreference = Task { [weak self] in
            guard case let .known(form)? = try? await client.send(.preferences).sessionForm else { return }
            self?.known(form, for: person)
        }
    }

    /// How the person signed in now works, as last known on this Mac: Sessions' landing, ⌘T, the
    /// strip's + and what New session offers all go by it; nil, never known.
    private func takePreference(_ form: FormPreference?) {
        thisMac.preference = form
        workspaces.preference = form ?? .terminal
    }

    /// `person` works as `form`, as the server said it just now (a read, or a choice in Account):
    /// kept on this Mac as their last known and taken at once, unless someone else signed in since.
    private func known(_ form: FormPreference, for person: WorkspacesModel.Person) {
        guard workspaces.person == person else { return }
        defaults.set(form.rawValue, forKey: Self.chosenKey(person, Self.preferenceKind))
        takePreference(form)
    }

    static let preferenceKind = "sail.preference"
    /// The read of How you work under way, or the last.
    package private(set) var readingPreference: Task<Void, Never>?

    /// A check found no one, or could not say who: the wait at launch ends. A session it found
    /// ended takes the person to the welcome that says so, from whichever section they were in.
    private func checked(_ answer: Result<SignedIn?, AccountRefusal>, endedOn: Date?) {
        welcome.checked(answer, endedOn: endedOn)
        let waited = flow.standing == nil && workspaces.asking
        if waited { workspaces.signedOut() }
        if endedOn != nil || (waited && section == .workspaces) { select(.workspaces) }
        if signInOnceChecked {
            signInOnceChecked = false
            if welcoming { welcome.signInWithPasskey(nil) }
        }
    }

    /// What a person does on a workspace of this Mac's, done in Sessions: a row's Open shows its tab
    /// with that terminal focused, New Shell opens a shell in its folder, End Session ends it as
    /// Close does, and Remove from Sail, confirmed, ends its shells and lists it no more. The rest
    /// is the page's own.
    private func onLocal(_ act: LocalWorkspaceView.Act) {
        switch act {
        case let .open(pane):
            thisMac.focus(pane)
            select(.sessions)
        case let .newShell(path): thisMac.openShell(in: path)
        case let .end(pane): thisMac.endSession(pane)
        case let .remove(path):
            thisMac.remove(path) { [weak self] mayStillRun in
                guard let self else { return }
                if thisMac.isHiddenOrHasHiddenAncestor { workspaces.tell(.mayStillRun(mayStillRun)) } else { thisMac.tell(mayStillRun) }
            }
        case .listAgain: thisMac.listAgain()
        case .showInFinder, .copyPath, .chooseFolder, .openSettings: break
        }
    }

    /// Who is signed in now and the API as them, which every runner tab asks at each ticket.
    private func signedIn() -> (handle: String, tickets: any TicketSource)? {
        guard let standing = flow.standing, let api = client() else { return nil }
        return ((try? standing.whoami.get())?.fde ?? standing.fde, api)
    }

    /// The API as the person signed in now, nil when no one is or the vault holds no session.
    private func client() -> SailClient? {
        held(flow.signedInClient)
    }

    /// What reads a chat as the person signed in now, nil as for ``client()``.
    private func reader() -> SailClient? {
        held(flow.signedInReader)
    }

    /// The API `make` gives. A session the vault cannot give up signs no one out: every call fails
    /// in the vault's words, as not sent while the Keychain is locked (from a wake until the Mac is
    /// unlocked), which a terminal, a files panel or a chat tries again, and refused otherwise.
    private func held(_ make: () throws(AccountRefusal) -> SailClient?) -> SailClient? {
        do throws(AccountRefusal) {
            return try make()
        } catch {
            return SailClient(transport: Unsent(refusal: error), token: "")
        }
    }

    /// The API of a person signed in whose session the vault cannot give up: each call fails for
    /// `refusal`, as not sent while the Keychain is locked, else refused in its words.
    private struct Unsent: Transport {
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

    /// Draws the window in `look`: the chrome, the rail and the panes.
    func apply(_ look: Look) {
        self.look = look
        window.backgroundColor = NSColor(look.canvas)
        paintFieldEditor()
        cardEdge.look = look
        userMenu.look = look
        rail.look = look
        account.look = look
        welcome.look = look
        workspaces.look = look
        thisMac.look = look
        channels.look = look
        news.look = look
        band.look = look
        jumpField.look = look
        paintChrome()
    }

    /// Full screen has no window buttons to wait for.
    public func windowWillEnterFullScreen(_: Notification) {
        buttonsWatch = []
    }

    public func windowDidEnterFullScreen(_: Notification) {
        placeTheBand()
    }

    /// AppKit may give the window its buttons back only after this, the window's frame already
    /// back, so no resize follows: the band is fitted once more on the next turn. Still hidden
    /// then, they are waited for (``waitForTheButtons()``).
    public func windowDidExitFullScreen(_: Notification) {
        placeTheBand()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if Self.buttons(of: self.window) == nil, !self.window.styleMask.contains(.fullScreen) { self.waitForTheButtons() }
                self.fitTheBand(fullScreen: self.window.styleMask.contains(.fullScreen))
            }
        }
    }

    /// The window buttons still hidden a turn after full screen: showing them later moves nothing
    /// the band watches, so no frame change fits it again. Until they are shown its first control
    /// keeps its gap from the window's edge; once all are, AppKit places the title bar's accessory
    /// beside them as it lays the title bar out after that change, so the band is fitted on the next
    /// turn, as on leaving full screen.
    private func waitForTheButtons() {
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        buttonsWatch = buttons.map { button in
            button.observe(\.isHidden) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, buttons.allSatisfy({ !$0.isHidden }) else { return }
                    self.buttonsWatch = []
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            self.fitTheBand(fullScreen: self.window.styleMask.contains(.fullScreen))
                        }
                    }
                }
            }
        }
    }

    /// What follows the screen does so only while the window is on it: not from the Dock, nor once
    /// closing.
    public func windowDidMiniaturize(_: Notification) {
        away(true)
    }

    public func windowDidDeminiaturize(_: Notification) {
        away(false)
    }

    /// The band fitted to the window's new width, and the jump field's list hung under the line where it now stands.
    public func windowDidResize(_: Notification) {
        fitTheBand(fullScreen: window.styleMask.contains(.fullScreen))
        guard jumpField.isOpen else { return }
        band.layoutSubtreeIfNeeded()
        jumpField.place()
    }

    /// The row the window buttons and the band's controls are centred in: the compact unified title
    /// bar–toolbar area's height in a window (AppKit sets that one, and centres the buttons in it),
    /// and the band's in full screen; Sessions' tabs stand in a row as tall under it.
    package static let titleRow = NSWindow.titleRow
    /// The chrome over the sheet: the title row less its last line, which is the sheet's top edge.
    package static let bandHeight = titleRow - Look.hairline
    /// How much lower the sheet stands in Sessions, under its tabs' row: a title row less its last
    /// line, so the tabs stand on the sheet's top edge and the selected one, drawn over that line,
    /// opens into it.
    package static let tabsRow = titleRow - Look.hairline
    /// The least frame the window takes. AppKit keeps the compact toolbar's row out of `minSize` and
    /// adds it above: with `minSize` 600 a frame asked for at 100 pt is held at 610, the 38 pt band
    /// less a 28 pt title bar. So `minSize` is this less that row, and the drive and the tests read
    /// this alone. Its width leaves the sheet 416 pt beside the labelled rail.
    public static let leastFrame = NSSize(width: 488, height: 610)
    /// The least frame while the rail offers Channels: wide enough for the rail and the section's least
    /// (``ChannelsView/least``), the threads and the thread side by side.
    package static let channelsLeastFrame = NSSize(width: max(Double(leastFrame.width), Rail.width + ChannelsView.least), height: Double(leastFrame.height))
    /// The sheet's top leading corner, where it meets the band and the rail: a box's.
    package static let sheetCorner = Look.Corner.panel

    /// Where the top edge of a sheet at `sheet` (window x) is straight: past its rounded leading
    /// corner (on the right right to left), short of its other side by a point.
    package static func straightTop(of sheet: NSRect, rightToLeft: Bool) -> ClosedRange<Double> {
        rightToLeft ? (Double(sheet.minX) + Look.hairline) ... (Double(sheet.maxX) - sheetCorner - Look.hairline) : (Double(sheet.minX) + sheetCorner + Look.hairline) ... (Double(sheet.maxX) - Look.hairline)
    }
    /// The least frame this window takes.
    package var least: NSSize {
        rail.items.contains(.channels) ? Self.channelsLeastFrame : Self.leastFrame
    }
    /// The unified toolbar's row: the title row less a plain title bar.
    static var toolbarRow: Double {
        titleRow - Double(NSWindow.frameRect(forContentRect: .zero, styleMask: [.titled]).height)
    }
    /// The first tab's leading edge past the sheet's: the sheet's 10 pt corner, then the tab's 6 pt
    /// foot.
    package static let tabsIn = Look.Space.l

    /// Where AppKit put the window's buttons in the band, in window coordinates: the union of their
    /// frames, nil when it shows none.
    package static func buttons(of window: NSWindow) -> NSRect? {
        let frames = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { kind in
            window.standardWindowButton(kind).flatMap { button in button.isHidden ? nil : button.convert(button.bounds, to: nil) }
        }
        return frames.dropFirst().reduce(frames.first) { $0?.union($1) }
    }

    /// `frame` no larger than `visible` in either direction. AppKit constrains a window's frame to its
    /// screen only vertically (`constrainFrameRect(_:to:)`), so the window's designed 1180 pt is not
    /// left as its frame on a narrower screen.
    static func fitted(_ frame: NSRect, in visible: NSRect) -> NSRect {
        NSRect(origin: frame.origin, size: NSSize(width: min(frame.width, visible.width), height: min(frame.height, visible.height)))
    }

    /// The band in the title bar's accessory after the window's buttons; in full screen, where the
    /// title bar and its toolbar hide, across the window's top row. The jump field, open as the band
    /// moves, is left first, the keys given back. Its direction is AppKit's for
    /// the title bar (`windowTitlebarLayoutDirection`), the one answer both where the band is fitted
    /// and which way its controls run read.
    func placeTheBand(fullScreen: Bool? = nil) {
        let full = fullScreen ?? window.styleMask.contains(.fullScreen)
        jumpField.leave()
        if let index = window.titlebarAccessoryViewControllers.firstIndex(of: titleBarRow) { window.removeTitlebarAccessoryViewController(at: index) }
        band.removeFromSuperview()
        NSLayoutConstraint.deactivate(bandInTheWindow)
        band.userInterfaceLayoutDirection = window.windowTitlebarLayoutDirection
        toolbar.isVisible = !full
        if full {
            band.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(band)
            bandInTheWindow = [
                band.leadingAnchor.constraint(equalTo: root.leadingAnchor), band.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                band.topAnchor.constraint(equalTo: root.topAnchor), band.heightAnchor.constraint(equalToConstant: Self.titleRow),
            ]
            NSLayoutConstraint.activate(bandInTheWindow)
        } else {
            band.translatesAutoresizingMaskIntoConstraints = true
            band.setFrameSize(NSSize(width: fittedWidth, height: band.frame.height))
            titleBarRow.view = band
            window.addTitlebarAccessoryViewController(titleBarRow)
        }
        fitTheBand(fullScreen: full)
    }

    /// The band's first control stands ``WindowBand/gap`` after the window buttons
    /// (``bandFit(buttons:start:width:rightToLeft:)``), and the band reaches the window's far edge,
    /// so all the row beside the buttons is the title bar's (AppKit sets a `.left` accessory's
    /// height, its view's frame its width). Right to left (the band's direction, the title bar's)
    /// AppKit puts the buttons at the window's right and the accessory at its left: the band ends
    /// where the buttons start. In full screen the band spans the window. A window showing no
    /// buttons leaves the band as it is, but while they are waited for after full screen.
    func fitTheBand(fullScreen: Bool) {
        guard band.window != nil, !fitting else { return }
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        fit(fullScreen: fullScreen)
    }

    /// The band moved: AppKit places the title bar's accessory as it lays the title bar out, which
    /// can come after the band was placed (on the way out of full screen), so it is fitted where it
    /// now stands. Inside that layout, so it lays nothing out again; its controls, laid from where it
    /// stands in the window, are laid again at the next pass whatever the fit changed.
    private func bandMoved() {
        guard band.window != nil, !fitting else { return }
        fit(fullScreen: window.styleMask.contains(.fullScreen))
    }

    private func fit(fullScreen: Bool) {
        fitting = true
        defer {
            fitting = false
            band.needsLayout = true
        }
        guard !fullScreen else {
            band.leading = WindowBand.gap
            return
        }
        let buttons = Self.buttons(of: window)
        guard buttons != nil || !buttonsWatch.isEmpty else { return }
        let start = Double(band.convert(NSPoint.zero, to: nil).x)
        let wanted = Self.bandFit(buttons: buttons, start: start, width: Double(window.frame.width), rightToLeft: band.userInterfaceLayoutDirection == .rightToLeft)
        band.leading = wanted.leading
        fittedWidth = max(0, wanted.end - start)
        band.setFrameSize(NSSize(width: fittedWidth, height: band.frame.height))
    }

    /// The band's frame beside the window buttons, in window x, AppKit having started it at
    /// `start`: the room it leaves before its first control and where it ends. Left to right the
    /// first control stands ``WindowBand/gap`` after the buttons (or right at the band's start where
    /// AppKit starts it further on), and the band reaches the window's far edge; right to left the
    /// band ends where the buttons start, its first control the gap before them. With no `buttons`
    /// shown the gap is from the window's edge.
    package static func bandFit(buttons: NSRect?, start: Double, width: Double, rightToLeft: Bool) -> (leading: Double, end: Double) {
        let gap = WindowBand.gap
        guard rightToLeft else { return (max(0, (buttons.map { Double($0.maxX) } ?? 0) + gap - start), width) }
        return (gap, buttons.map { Double($0.minX) } ?? width)
    }

    /// The window's field editor, under every field and selectable label: AppKit sets it up in the
    /// system's selection colours each time a field takes the keys, so it is painted once it has.
    private func paintFieldEditor() {
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return }
        editor.paintSelection(look)
    }

    /// The band, the rail and the card's margin are one chrome surface: the grey ground the paper
    /// card stands on, outlined in dark.
    private func paintChrome() {
        root.layer?.backgroundColor = NSColor(look.chrome).cgColor
    }

    /// Runs the app, `configure` given it before it launches; a bundle missing its fonts or host
    /// says so in an alert and quits.
    public static func run(
        passkeys: (@escaping @MainActor @Sendable () -> NSWindow?) -> any PasskeyAuthenticator = { PlatformPasskeys(on: .mac, anchor: $0) },
        connect: @escaping @Sendable (ControlPlane) -> any Transport = { URLSessionTransport(base: $0.url) },
        longPoll: @escaping @Sendable (ControlPlane) -> any Transport = { URLSessionTransport.longPoll(base: $0.url) },
        vault: any TokenVault = KeychainVault(), configure: @MainActor (ShellApp) -> Void = { _ in }
    ) -> Never {
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        let shell: ShellApp
        do {
            shell = try ShellApp(bundle: .main, passkeys: passkeys, connect: connect, longPoll: longPoll, vault: vault)
        } catch {
            let alert = NSAlert()
            alert.messageText = "\(title) cannot start"
            alert.informativeText = Said.sentence(error.description)
            alert.runModal()
            exit(1)
        }
        configure(shell)
        application.delegate = shell
        application.run()
        exit(0)
    }

    private func compose() {
        window.title = Self.title
        window.minSize = NSSize(width: least.width, height: least.height - Self.toolbarRow)
        window.delegate = self
        window.isReleasedWhenClosed = false
        editorWatch.watch(window)
        apply(look)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        toolbar.allowsUserCustomization = false
        toolbar.allowsDisplayModeCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        root.wantsLayer = true
        paintChrome()
        titleBarRow.layoutAttribute = .left
        for view in [rail, content] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        for side in [thisMac, workspaces, welcome, account, channels] as [NSView] {
            side.frame = content.bounds
            side.autoresizingMask = [.width, .height]
            side.isHidden = true
            content.addSubview(side)
        }
        news.frame = content.bounds
        news.autoresizingMask = [.width, .height]
        content.addSubview(news)
        news.onAction = { [weak self] _ in self?.thisMac.onRestart() }
        news.onClose = { [weak self] _ in
            self?.thisMac.updateReady = nil
            self?.sayNews(atOnce: false)
        }
        let strip = thisMac.strip
        strip.showsTabs = false
        strip.isHidden = true
        strip.leading = Self.tabsIn
        strip.userInterfaceLayoutDirection = root.userInterfaceLayoutDirection
        strip.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(strip)
        window.contentView = root
        let belowTheTitleBar = (window.contentLayoutGuide as? NSLayoutGuide)?.topAnchor ?? root.topAnchor
        let underTheRow = rail.topAnchor.constraint(equalTo: belowTheTitleBar, constant: Self.bandHeight - Self.titleRow)
        underTheRow.priority = .defaultHigh
        let sheetUnderTheRail = content.topAnchor.constraint(equalTo: rail.topAnchor)
        self.sheetUnderTheRail = sheetUnderTheRail
        NSLayoutConstraint.activate([
            rail.leadingAnchor.constraint(equalTo: root.leadingAnchor), underTheRow, rail.topAnchor.constraint(greaterThanOrEqualTo: root.topAnchor, constant: Self.bandHeight),
            rail.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: rail.trailingAnchor), content.trailingAnchor.constraint(equalTo: root.trailingAnchor), sheetUnderTheRail,
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            strip.leadingAnchor.constraint(equalTo: content.leadingAnchor), strip.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            strip.bottomAnchor.constraint(equalTo: content.topAnchor, constant: Look.hairline), strip.heightAnchor.constraint(equalToConstant: Self.titleRow),
        ])
        cardEdge.place(around: content, in: root)
        band.postsFrameChangedNotifications = true
        bandWatch = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: band, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.bandMoved() }
        }
        placeTheBand()
        rail.onSelect = { [weak self] item in
            guard let self else { return }
            if item == .account { toggleUserMenu(nil) } else { select(item) }
        }
        userMenu.onChoose = { [weak self] item in self?.chose(item) }
        userMenu.onAppearance = { [weak self] appearance in self?.choose(appearance) }
        userMenu.onClose = { [weak self] in self?.rail.menuOpen = false }
        flow.onStanding = { [weak self] signedIn, byAPerson in self?.standing(signedIn, byAPerson: byAPerson) }
        flow.onChecked = { [weak self] answer, endedOn in self?.checked(answer, endedOn: endedOn) }
        flow.onChange = { [weak self] in
            self?.workspaces.canLeave = self?.flow.canSignOut ?? true
            self?.account.show()
            self?.updateMenu()
        }
        welcome.onTerminals = { [weak self] in self?.select(.sessions) }
        channels.onThisMac = { [weak self] in self?.select(.sessions) }
        channels.onSignInAgain = { [weak self] in self?.signInAgain() }
        channels.onPlace = { [weak self] in self?.placeChanged() }
        workspaces.onPlace = { [weak self] in
            guard self?.section == .workspaces else { return }
            self?.settleSoon()
        }
        band.sidebar.target = self
        band.sidebar.action = #selector(toggleSidebar(_:))
        band.back.target = self
        band.back.action = #selector(goBack(_:))
        band.forward.target = self
        band.forward.action = #selector(goForward(_:))
        band.over = { [weak self] in self?.contentSpan() }
        band.sidebar.says(menuKey: WorkbenchBar.filesKey, mono: labels)
        band.line.onPress = { [weak self] in self?.jump(nil) }
        jumpField.targets = { [weak self] in self?.jumpTargets() ?? [] }
        jumpField.recent = { [weak self] in self?.recentTargets() ?? [] }
        jumpField.age = { [weak self] place in self?.history.age(of: place) }
        jumpField.resting = { [weak self] in self?.restingResponder }
        jumpField.onGo = { [weak self] target in self?.jump(to: target) }
        jumpField.shows = { [weak self] target in self?.shows(target) == true }
        thisMac.keysElsewhere = { [weak self] in self?.jumpField.isOpen == true }
        for panel in [channels.sidebar, workspaces.panel] as [NSView] {
            panel.postsFrameChangedNotifications = true
            panelWatches.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: panel, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.band.needsLayout = true }
            })
        }
        userMenu.popover.fallback = { [weak self] in self?.restingResponder }
        thisMac.signedIn = { [weak self] in self?.signedIn() }
        thisMac.chatClient = { [weak self] in self?.client() }
        thisMac.chatReader = { [weak self] in self?.reader() }
        thisMac.controlPlane = { [weak self] in self?.workspaces.person.controlPlane ?? "" }
        thisMac.onSignIn = { [weak self] in self?.signInAgain() }
        thisMac.onWorkspaces = { [weak self] in self?.select(.workspaces) }
        thisMac.memory = { [weak self] in self?.workspaces.memory ?? ModeMemory() }
        thisMac.keepModels = { [weak self] models, harness in self?.workspaces.memory.remember(models, of: harness) }
        thisMac.onNewSession = { [weak self] place, anchor in
            guard let self else { return }
            workspaces.newSession(in: place, from: anchor, page: thisMac)
        }
        thisMac.startWorkspace = { [weak self] project, name in
            guard let client = self?.flow.client() else { return SignIn.signedOut.lines }
            do throws(SailError) {
                _ = try await client.send(.startWorkspace(name, project: project))
                return nil
            } catch let .refused(refusal) {
                return refusal.lines
            } catch {
                return [Said.sentence(error.description)]
            }
        }
        workspaces.onChangeServer = { [weak self] in self?.changeServer(nil) }
        workspaces.onSignOut = { [weak self] in self?.signOut(nil) }
        workspaces.onPreference = { [weak self] form in self.map { $0.known(form, for: $0.workspaces.person) } }
        account.onPreference = { [weak self] form in self.map { $0.known(form, for: $0.workspaces.person) } }
        account.beforeSignOut = { [weak self] signOut in
            guard let self else { return signOut() }
            guard !asking else { return }
            askAboutUnsaved(then: signOut, otherwise: {})
        }
        account.onSignedOut = { [weak self] leaving in
            self?.defaults.removeObject(forKey: Self.chosenKey(WorkspacesModel.Person(leaving), Self.preferenceKind))
        }
        thisMac.onRunnerTabs = { [weak self] project, name in self?.workspaces.recount(project: project, name: name) }
        thisMac.locals.onChange = { [weak self] in
            self?.thisMac.localsChanged()
            self?.workspaces.localsChanged()
        }
        thisMac.onSessions = { [weak self] in self?.workspaces.localsChanged() }
        workspaces.terminals = { [weak self] path in self?.thisMac.terminals(in: path) ?? .listing }
        workspaces.onLocalShown = { [weak self] in self?.thisMac.restoreOnce() }
        workspaces.whenListed = { [weak self] then in self?.thisMac.whenListed(then) ?? false }
        workspaces.beingRemoved = { [weak self] in self?.thisMac.removing ?? [] }
        workspaces.onLocal = { [weak self] act in self?.onLocal(act) }
        workspaces.onOpen = { [weak self] project, name in self?.thisMac.openWorkspace(project: project, name: name) }
        workspaces.remembered = { [defaults] person in ModeMemory.stored(in: defaults, for: person) }
        workspaces.memory = workspaces.remembered(workspaces.person)
        workspaces.keep = { [defaults] memory, person in memory.store(in: defaults, for: person) }
        account.useStored = { [weak self] stored, client in await self?.workspaces.useStored(stored, by: client) ?? false }
        workspaces.lastChosen = { [defaults] person in defaults.string(forKey: Self.chosenKey(person)) }
        workspaces.keepChosen = { [defaults] name, person in defaults.set(name, forKey: Self.chosenKey(person)) }
        workspaces.lastExpanded = { [defaults] person in OpenProjects(defaults).last(of: person) }
        workspaces.keepExpanded = { [defaults] names, person in OpenProjects(defaults).keep(names, of: person) }
        workspaces.onStart = { [weak self] start, project, name in
            self?.thisMac.startSession(start, project: project, name: name)
        }
        thisMac.onShow = { [weak self] in
            guard let self, section != .sessions else { return }
            select(.sessions)
        }
        thisMac.onTabsListed = { [weak self] in self?.listTabs() }
        thisMac.onTitle = { [weak self] title in
            guard let self, section == .sessions else { return }
            window.title = title
            settleSoon()
        }
    }

    /// Where a person's last project is kept, or another `kind` of theirs: one person on one control
    /// plane, as the kit keys them (the projects they have open are the kit's `OpenProjects`).
    static func chosenKey(_ person: WorkspacesModel.Person, _ kind: String = "sail.project") -> String {
        person.key(kind)
    }

    func menu() -> NSMenu {
        let submenu = SystemMenu.submenu, hidden = SystemMenu.hidden
        func item(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            SystemMenu.item(title, key: key, modifiers: modifiers, action: action, target: target)
        }
        func arrow(_ key: Int) -> String {
            UnicodeScalar(UInt16(key)).map { String(Character($0)) } ?? ""
        }
        let terminals = thisMac
        let app: [NSMenuItem] = [
            item("About \(Self.title)", #selector(ShellApp.showAbout(_:)), "", target: self),
            item("Check for Updates", #selector(ShellApp.checkForUpdates(_:)), "", target: self), .separator(),
            item("Account", #selector(ShellApp.showAccount(_:)), ",", target: self),
            item("Change Server", #selector(ShellApp.changeServer(_:)), "", target: self),
            item("Sign Out", #selector(ShellApp.signOut(_:)), "", target: self), .separator(),
            item("Quit \(Self.title)", #selector(NSApplication.terminate(_:)), "q"),
        ]
        let file: [NSMenuItem] = [
            Command.newTab.item(target: terminals), item(LocalWords.addWorkspace, #selector(ShellApp.addWorkspace(_:)), "", target: self), .separator(),
            Command.splitRight.item(target: terminals), Command.splitDown.item(target: terminals), .separator(),
            Command.close.item(target: terminals), Command.closeTab.item(target: terminals), Command.closeOtherTabs.item(target: terminals), .separator(),
            item("New File", #selector(FilesPanel.newFile(_:)), "n", [.option, .command]), item("New Folder", #selector(FilesPanel.newFolder(_:)), "N", [.command, .shift]),
            item("Rename", #selector(FilesPanel.renameFile(_:)), FilesPanel.renameKey, []), item("Reveal in Terminal", #selector(FilesPanel.revealInTerminal(_:)), ""),
            item(FilesPanel.download, #selector(FilesPanel.downloadFiles(_:)), "S", [.command, .shift]), item("Delete", #selector(FilesPanel.deleteFiles(_:)), FilesPanel.deleteKey), .separator(),
            item("Save", #selector(FilePane.saveDocument(_:)), "s"),
            item("Close Window", #selector(NSWindow.performClose(_:)), "W", [.command, .shift]),
        ]
        let edit: [NSMenuItem] = [
            item("Cut", #selector(NSText.cut(_:)), "x"), Command.copy.item(target: nil), Command.paste.item(target: nil), Command.selectAll.item(target: nil),
        ]
        let view: [NSMenuItem] = [
            item("Bigger", #selector(TerminalView.increaseFontSize(_:)), "+"), hidden(item("Bigger", #selector(TerminalView.increaseFontSize(_:)), "=")),
            item("Smaller", #selector(TerminalView.decreaseFontSize(_:)), "-"),
            item("Actual Size", #selector(TerminalView.resetFontSize(_:)), "0"), .separator(),
            Command.renameTab.item(target: terminals),
            item("Show Latency", #selector(WorkbenchView.toggleLatency(_:)), "l", [.command, .option], target: terminals), .separator(),
            item("Show Preview", #selector(FilePane.toggleMarkdown(_:)), "P", [.command, .shift]),
            item("Show Sidebar", #selector(ShellApp.toggleSidebar(_:)), WorkbenchBar.filesShortcut.key, WorkbenchBar.filesShortcut.modifiers, target: self), .separator(),
            item("Show \(InboxWords.inbox)", #selector(ShellApp.showInbox(_:)), "I", [.command, .shift], target: self),
        ] + ChannelPart.allCases.enumerated().map { index, part in
            let shows = item("Show \(part.said)", #selector(ShellApp.showChannelPart(_:)), "\(index + 1)", [.command, .option], target: self)
            shows.tag = index
            return shows
        } + ThreadPart.allCases.enumerated().compactMap { index, part in
            part.keys.map { keys in
                let shows = item("Show \(part.said)", #selector(ShellApp.showThreadPart(_:)), keys.key, keys.modifiers, target: self)
                shows.tag = index
                return shows
            }
        }
        func directed(_ title: String, _ action: Selector, _ direction: Direction, _ modifiers: NSEvent.ModifierFlags) -> NSMenuItem {
            let keys: [Direction: Int] = [.left: NSLeftArrowFunctionKey, .right: NSRightArrowFunctionKey, .up: NSUpArrowFunctionKey, .down: NSDownArrowFunctionKey]
            let made = item(title, action, arrow(keys[direction] ?? 0), modifiers, target: terminals)
            made.tag = Direction.allCases.firstIndex(of: direction) ?? 0
            return made
        }
        let select = #selector(WorkbenchView.selectSplit(_:)), move = #selector(WorkbenchView.moveDivider(_:))
        let selectSplit: [NSMenuItem] = [
            directed("Select Split Above", select, .up, [.command, .option]), directed("Select Split Below", select, .down, [.command, .option]),
            directed("Select Split Left", select, .left, [.command, .option]), directed("Select Split Right", select, .right, [.command, .option]),
        ]
        let resizeSplit: [NSMenuItem] = [
            item("Equalize Splits", #selector(WorkbenchView.equalizeSplits(_:)), "=", [.command, .control], target: terminals), .separator(),
            directed("Move Divider Up", move, .up, [.command, .control]), directed("Move Divider Down", move, .down, [.command, .control]),
            directed("Move Divider Left", move, .left, [.command, .control]), directed("Move Divider Right", move, .right, [.command, .control]),
        ]
        let go: [NSMenuItem] = [
            item(ShellWords.back, #selector(ShellApp.goBack(_:)), "[", target: self), item(ShellWords.forward, #selector(ShellApp.goForward(_:)), "]", target: self), .separator(),
            item(ShellWords.jump, #selector(ShellApp.jump(_:)), "k", target: self),
        ]
        var windows: [NSMenuItem] = [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), .separator(),
            Command.zoomSplit.item(target: terminals),
            item("Select Previous Split", #selector(WorkbenchView.selectPreviousSplit(_:)), "[", target: terminals),
            item("Select Next Split", #selector(WorkbenchView.selectNextSplit(_:)), "]", target: terminals),
            submenu("Select Split", selectSplit), submenu("Resize Split", resizeSplit), .separator(),
            item("Show Previous Tab", #selector(WorkbenchView.showPreviousTab(_:)), "{", [.command, .shift], target: terminals),
            item("Show Next Tab", #selector(WorkbenchView.showNextTab(_:)), "}", [.command, .shift], target: terminals),
        ]
        windowShipped = windows.count
        windows += listed()
        let windowItem = submenu("Window", windows)
        windowMenu = windowItem.submenu
        return SystemMenu.menu("", [submenu(Self.title, app), submenu("File", file), submenu("Edit", edit), submenu("View", view), submenu(ShellWords.go, go), windowItem])
    }

    /// The Window menu of the menu bar made last, and how many of its items come before the tabs.
    private weak var windowMenu: NSMenu?
    private var windowShipped = 0
    /// What marks the Window menu's items for the tabs, so a relisting removes only those.
    private static let listedTab = NSUserInterfaceItemIdentifier("sail.listedTab")

    /// The tabs as the Window menu lists them after its own items: a separator, then every tab, and
    /// with eight or fewer the hidden ⌘9 for the last.
    private func listed() -> [NSMenuItem] {
        let tabs = thisMac.tabItems()
        let items = tabs.isEmpty ? [] : [.separator()] + tabs + [thisMac.lastTabItem()].compactMap(\.self)
        items.forEach { $0.identifier = Self.listedTab }
        return items
    }

    /// The Window menu's tabs listed again where they were, as the strip now holds them; any other
    /// item stays as it is.
    private func listTabs() {
        guard let windowMenu else { return }
        let at = windowMenu.items.firstIndex { $0.identifier == Self.listedTab } ?? min(windowShipped, windowMenu.items.count)
        windowMenu.items.filter { $0.identifier == Self.listedTab }.forEach(windowMenu.removeItem)
        for (offset, item) in listed().enumerated() { windowMenu.insertItem(item, at: at + offset) }
    }

    /// ⌥⌘1 and ⌥⌘2 (a view a digit, in the switch's order), View ▸ Show Threads and Show Board: the channel shown switches to that view, as its header's switch does.
    @objc func showChannelPart(_ sender: Any?) {
        guard let part = Self.channelPart(of: sender as? NSMenuItem) else { return }
        if part != channels.part { jumpField.shut() }
        _ = channels.pick(part)
    }

    /// Whether the window is one the person sees: its View items for a thread's parts are off while it is not. A test, which orders
    /// no window in, says.
    package var shown: @MainActor (NSWindow) -> Bool = { $0.isVisible }

    /// ⌥⌘T and ⌥⌘F, View ▸ Show Terminal and Show Files: the open thread's part opened beside its conversation, or closed where it
    /// is open, as its header's button does.
    @objc func showThreadPart(_ sender: Any?) {
        guard let part = Self.threadPart(of: sender as? NSMenuItem) else { return }
        _ = channels.pane.toggle(part)
    }

    /// The thread's part a View item opens, by its place among them.
    private static func threadPart(of item: NSMenuItem?) -> ThreadPart? {
        item.flatMap { ThreadPart.allCases.indices.contains($0.tag) ? ThreadPart.allCases[$0.tag] : nil }
    }

    /// ⇧⌘I, View ▸ Show Inbox: Channels shows the person's inbox, as its row in the sidebar does, the jump field shut first.
    @objc func showInbox(_: Any?) {
        if !channels.inboxChosen { jumpField.shut() }
        channels.showInbox()
    }

    /// The channel view a View item shows, by its place among them.
    private static func channelPart(of item: NSMenuItem?) -> ChannelPart? {
        item.flatMap { ChannelPart.allCases.indices.contains($0.tag) ? ChannelPart.allCases[$0.tag] : nil }
    }

    /// ⌃⌘S, one View item for what is in front, and the band's sidebar toggle: a workspace's tab
    /// shows or hides its files; the Workspaces section, its projects sidebar; Channels, its sidebar.
    /// The jump field, whose line moves with the content beside the sidebar, is left first.
    @objc func toggleSidebar(_ sender: Any?) {
        jumpField.leave()
        switch section {
        case .sessions: thisMac.toggleFiles(sender)
        case .workspaces: workspaces.toggleSidebar(sender)
        case .channels: channels.toggleSidebar()
        default: break
        }
        showTheBand()
    }

    /// What ⌃⌘S says and does in front now: its title, and the true reason when it does nothing.
    var sidebarCommand: (title: String, enabled: Bool, reason: String?) {
        guard window.attachedSheet == nil else { return ("Show Sidebar", false, "A sheet is open.") }
        switch section {
        case .sessions: return thisMac.filesCommand
        case .workspaces: return welcoming ? ("Show Sidebar", false, "The sidebar lists projects once you sign in.") : workspaces.sidebarCommand
        case .channels: return (channels.tucked ? ShellWords.showSidebar : ShellWords.hideSidebar, true, nil)
        default: return ("Show Sidebar", false, "The account has no sidebar.")
        }
    }
}

extension ShellApp: NSMenuItemValidation {
    /// View ▸ ⌃⌘S says what it will do right now, and is off, with its reason, where it does nothing;
    /// View ▸ Show Threads and Show Board are on only while Channels shows a channel in the window shown and no sheet, the view
    /// shown ticked; View ▸ Show Inbox is on only while Channels shows in the window shown and its sidebar offers the Inbox (the
    /// person read), and no sheet, ticked while it shows;
    /// View ▸ Show Terminal and Show Files are on only for the owner of the thread shown in the window shown, and no sheet, while Sail
    /// asks the server (whatever the thread's computer, whose state the part says) or the part is open to close, each saying Hide
    /// while its part is open, and why it is off where Sail does not ask the server; off, each lets go of its key (⌥⌘T, ⌥⌘F), so the chord goes on
    /// to whatever holds the keys, a terminal in Sessions among them: AppKit asks the menu bar for its items' state before it matches
    /// a key, and an item that is off but keeps its key takes the chord and does nothing;
    /// File ▸ Add Workspace is off while Workspaces shows no workspace of this Mac's (signed out);
    /// Sail ▸ Check for Updates is off, with its reason, for a build that is no release or while
    /// no one is signed in; Sail ▸ Change Server and Sign Out are off where there is no session to
    /// forget or a person's action is under way.
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(addWorkspace(_:)) { return workspaces.addsWorkspaces }
        if item.action == #selector(changeServer(_:)) || item.action == #selector(signOut(_:)) { return flow.canSignOut }
        if item.action == #selector(checkForUpdates(_:)) {
            item.toolTip = updatesOff
            return updatesOff == nil
        }
        if item.action == #selector(downloadFiles(_:)) {
            item.title = FilesPanel.download
            return false
        }
        if item.action == #selector(showChannelPart(_:)) {
            let part = Self.channelPart(of: item)
            item.state = !channels.inboxChosen && channels.part == part ? .on : .off
            return section == .channels && window.isVisible && !channels.inboxChosen && channels.header?.parts != nil && window.attachedSheet == nil
        }
        if item.action == #selector(showThreadPart(_:)) {
            guard let part = Self.threadPart(of: item), let keys = part.keys else { return false }
            let offered = channels.pane.offers(part)
            let on = offered.enabled && shown(window) && !channels.pane.isHiddenOrHasHiddenAncestor && window.attachedSheet == nil
            item.title = "\(offered.open ? "Hide" : "Show") \(part.said)"
            item.toolTip = offered.why
            item.keyEquivalent = on ? keys.key : ""
            return on
        }
        if item.action == #selector(goBack(_:)) || item.action == #selector(goForward(_:)) {
            let back = item.action == #selector(goBack(_:))
            item.keyEquivalent = section == .sessions ? "" : back ? "[" : "]"
            return window.attachedSheet == nil && !asking && history.can(back ? -1 : 1, restorable)
        }
        if item.action == #selector(jump(_:)) {
            return shown(window) && window.attachedSheet == nil
        }
        if item.action == #selector(showInbox(_:)) {
            item.state = channels.inboxChosen ? .on : .off
            return section == .channels && window.isVisible && channels.sidebar.inboxOpen != nil && window.attachedSheet == nil
        }
        guard item.action == #selector(toggleSidebar(_:)) else { return true }
        let command = sidebarCommand
        item.title = command.title
        item.toolTip = command.reason
        return command.enabled
    }
}

public enum ShellError: Error, Equatable, CustomStringConvertible {
    /// This Mac's terminal host failed, and the command that ends it when the words say one.
    case host(String, command: String? = nil)
    case resources(String)

    public var description: String {
        switch self {
        case let .host(what, _), let .resources(what): what
        }
    }

    /// The command its words offer to copy; nil when they hold none.
    public var command: String? {
        if case let .host(_, command) = self { command } else { nil }
    }
}

/// The window, whose toolbar is the band and nothing else: it cannot be hidden (that would leave a
/// 28 pt title bar over a card laid out for the band), and offers no display modes.
final class ShellWindow: NSWindow {
    override func toggleToolbarShown(_: Any?) {}

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(toggleToolbarShown(_:)) ? false : super.validateMenuItem(item)
    }
}
