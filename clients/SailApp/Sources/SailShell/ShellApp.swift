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

/// "Sail": one window, 1180 by 800 and no smaller than ``least`` (DESIGN-SYSTEM.md section 4): one band across the window's top on
/// the chrome (``WindowBand``), the window buttons' home and its drag surface, a hairline at its foot; under it the Company Rail
/// (``Rail``) at the leading side, and beside it the place shown: the side panel and the canvas (``ChannelsView``: a channel, the
/// Inbox, or Terminals), or the Account. Signed out, the side panel offers this Mac's terminals alone, which need no sign-in, and
/// the canvas shows the welcome while Terminals is not chosen. The panes meet edge to edge at single
/// hairlines; no sheet is drawn round them. The band's row is the title bar–toolbar area of a full-size-content window with an
/// empty toolbar in the compact unified style, so AppKit gives it its height and centres the window buttons in it; the band itself
/// is a title bar accessory (`.left`) after the buttons, whose empty part is inside the title bar's own view: a drag there moves the
/// window and a double-click does what System Settings says, as AppKit does it. In full screen, where macOS hides the title bar
/// and the buttons, the toolbar is hidden and the band is laid in the window's top row. The look follows the appearance while the
/// app runs. It opens, at launch and at a person's sign-in, on the channel the person last had open on this Mac, else their Inbox
/// (``landing(last:channels:)``), and asks the control plane who it is signed in as at launch and each time the app is activated.
@MainActor
public final class ShellApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    public static let title = "Sail"
    public let window: NSWindow
    public let rail: Rail
    /// Who is signed in, and every action that changes it.
    public let flow: AccountFlow
    public let account: AccountPane
    /// The signed-out welcome, enroll and sign in, in the canvas while Terminals is not chosen.
    public let welcome: WelcomeView
    /// The menu behind the rail's avatar: who is signed in and where, Account, Change Server and Sign Out.
    package let userMenu: UserMenu
    /// Where the app keeps what a person chose: the Appearance among it.
    package let defaults: UserDefaults
    /// The side panel and the place chosen in it: a channel, the Inbox, or this Mac's terminals.
    public let channels: ChannelsView
    /// This Mac's terminals, the Terminals place's.
    package let terminals: TerminalsView
    /// What the app holds of the channels of the person signed in: one at a time, started at their sign-in and stopped when they
    /// sign out or another signs in.
    package private(set) var sessions: SessionStore?
    /// Whose sessions are held: the control plane, the person and the sign-in whose session asks.
    private var sessionsOf: Holder?
    /// The person's sign-in the thread's terminals last stood on: one made since has each terminal whose session ended for want of
    /// it attach again.
    private var terminalsSignIn = 0
    private struct Holder: Equatable {
        let plane: ControlPlane, fde: String, signIn: Int
    }
    /// Makes the store of a person's channels over the API as them: a test's own waits in its place.
    package var makeSessions: @MainActor (SailClient) -> SessionStore = { SessionStore(client: $0) }
    /// What the app gives every files stage: the wall clock, Downloads, Finder; a test's or the drive's own.
    package var filesSupply = FilesSupply.standard
    public private(set) var look: Look

    /// What the window shows beside the rail: the side panel and its place, or the Account. Signed out, the welcome stands over
    /// both.
    package enum Section: Equatable, Sendable {
        case work, account
    }
    package private(set) var section = Section.work

    private let root = NSView()
    private let content = NSView()
    /// The band's foot: a hairline across the window under it.
    private let bandFoot = NSView()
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
    /// The side panel's frame watched: the place line stands over what it leaves.
    private var panelWatch: (any NSObjectProtocol)?
    /// The window buttons watched while hidden after full screen; empty otherwise.
    private var buttonsWatch: [NSKeyValueObservation] = []
    /// Whether the band waits for the window buttons to come back after full screen.
    package var waitsForTheButtons: Bool {
        !buttonsWatch.isEmpty
    }
    private var fitting = false
    /// What keeps a release of the app at its control plane's release; none for any other build.
    package private(set) var updates: AppUpdate?
    /// A release staged, and that the app runs from a copy macOS made, said over whichever place shows.
    package let news: ToastStack
    /// The release of Sail staged to open next, said until the person closes its toast.
    package var updateReady: String? {
        didSet { if updateReady != oldValue { sayNews(atOnce: false) } }
    }
    /// That the app runs from the copy macOS made of a download, said until the person closes it or its time is up.
    package var translocated = false {
        didSet { if translocated != oldValue { sayNews(atOnce: false) } }
    }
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
    /// The launch's check of the session this Mac holds is out: the welcome waits for its answer.
    package private(set) var waiting = false
    /// The window lands once the person's channels are read: at launch, and at a person's sign-in.
    package private(set) var landing = false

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
        let local: LocalHost
        if let host {
            local = host
        } else {
            do {
                local = try LocalHost(binary: helper)
            } catch {
                throw .host("this Mac's terminals have no place to listen: \(error)")
            }
        }
        flow = AccountFlow(account: Account(authenticator: passkeys { [weak window] in window }, vault: vault, on: .mac, connect: connect, longPoll: longPoll), memory: SignInMemory(defaults))
        account = AccountPane(flow: flow, look: look, title: title, labels: labels)
        welcome = WelcomeView(flow: flow, look: look, title: title, mono: labels, version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        rail = Rail(look: look)
        terminals = TerminalsView(host: local, fonts: mono, look: look, mono: labels, titleFont: title, defaults: defaults, home: home)
        channels = ChannelsView(look: look, mono: labels, titleFont: title, terminals: terminals, defaults: defaults)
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
            }, host: local, fonts: mono, onSignIn: { [weak self] in self?.signInAgain() },
            files: { [weak self] in self?.filesSupply ?? .standard }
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
        terminals.restore()
        translocated = Bundle.main.bundlePath.contains("/AppTranslocation/")
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Where the window opens at every launch: while this Mac holds a session, its check is asked here (not at the app's
    /// activation, which a launch may never get) and the window lands once the person's channels are read; else the welcome.
    func land() {
        if flow.holdsASession() {
            waiting = true
            landing = true
            channels.signedOut = false
            channels.showInbox(movingKeys: false)
            askWhoIsSignedIn()
        }
        showWork()
    }

    /// The app came to the front, at launch too: who is signed in asked again.
    public func applicationDidBecomeActive(_: Notification) {
        askWhoIsSignedIn()
    }

    /// This Mac may reach its terminal host and its control plane again: the terminals try at once, and so does the stream of the
    /// channels, whatever wait it was in.
    package func reached() {
        terminals.reached()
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

    /// Closing the window keeps the app and every terminal, as a Mac app that holds terminals does; the Dock icon brings the window
    /// back.
    public func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        false
    }

    public func windowShouldClose(_: NSWindow) -> Bool {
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

    /// The window off screen or back: the channels' board, Environment and inbox held and their times said only while it is on
    /// screen.
    private func away(_ away: Bool) {
        guard away != offScreen else { return }
        offScreen = away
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

    /// Quitting asks about the open thread's unsaved file first, Save, Discard or Cancel, shown; a Cancel, a conflict, a refusal
    /// or no connection keeps the app open (M52). AppKit's deferred terminate is answered on every path, or it keeps its run loop in
    /// the modal mode.
    public func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard !asking else {
            restarting = false
            return .terminateCancel
        }
        guard channels.pane.unsavedFile == nil else {
            askAboutUnsaved(then: { [weak self] in
                self?.answerTerminate(false)
                self?.terminateAgain()
            }, otherwise: { [weak self] in
                self?.restarting = false
                self?.answerTerminate(false)
            })
            return .terminateLater
        }
        return .terminateNow
    }

    /// A question about unsaved text is up (a quit's, a sign-out's, or a thread left): a second quit or sign-out asks nothing over
    /// it.
    private var asking: Bool {
        askingAboutUnsaved || channels.askingToLeave
    }

    private var askingAboutUnsaved = false

    /// The open thread's unsaved file asked about, over the window brought forward where it was off screen (a quit from the Dock
    /// with the window closed), Save, Discard or Cancel, shown in its channel's threads, what showed before shown again on Cancel
    /// (one that cannot be saved now, Discard or Cancel, shown only to its owner); `then` once it is saved or discarded, at once with
    /// none, `otherwise` when it is kept or not saved. What quitting, signing out and changing server ask. With unsaved text and a
    /// sheet asking over the window (a template's Save with its note), nothing is asked and `otherwise` is told at once: the
    /// question would wait behind the sheet, whose words the quit would lose.
    func askAboutUnsaved(then: @escaping @MainActor () -> Void, otherwise: @escaping @MainActor () -> Void) {
        let unsaved = channels.pane.unsavedFile != nil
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
        guard channels.pane.unsavedFile != nil else { return then() }
        let before = section
        if channels.pane.kept == nil || channels.pane.keptShows { showWork() }
        channels.askToLeave(then: then, otherwise: { [weak self] in
            if let self, before != section { show(before) }
            otherwise()
        })
    }

    /// Quitting detaches every terminal and asks nothing: each session lives on at its host. The open thread's drops and downloads
    /// end, so one under way or cut short leaves no temporary file on this Mac. A release staged takes the app's place, so Sail
    /// opens as it next time, and at once when Restart asked for the quit.
    public func applicationWillTerminate(_: Notification) {
        terminals.detachAll()
        channels.pane.endFiles()
        guard let updates else { return }
        _ = updates.apply()
        if restarting { relaunch(updates.installed) }
    }

    /// Keeps this app at the release of the control plane it is signed in to, checked at each answer of who is signed in: at
    /// launch, at each activation, and every ``updateEvery`` while the app runs. A release staged is said wherever the person is,
    /// and its Restart quits, asking first what any quit asks.
    package func follow(_ updates: AppUpdate?) {
        self.updates = updates
        updates?.onStaged = { [weak self] in self?.updateReady = $0 }
        rechecking?.cancel()
        rechecking = nil
        guard updates != nil else { return }
        rechecking = Task { [weak self, updateWait] in
            while (try? await updateWait(Self.updateEvery)) != nil {
                guard let self else { return }
                askWhoIsSignedIn()
            }
        }
    }

    /// Restart, on the toast that says a release is ready: the app quits, asking first what any quit asks, and opens again as the
    /// release staged.
    package func restart() {
        restarting = true
        terminateAgain()
    }

    /// The release staged, and the copy the app runs from, said over whichever place shows.
    private func sayNews(atOnce: Bool) {
        news.userInterfaceLayoutDirection = content.userInterfaceLayoutDirection
        news.show(UpdateNews.items(updateReady, translocated: translocated), atOnce: atOnce)
    }

    /// A toast of the news closed, or its time up: what it said is said no more.
    private func unsay(_ id: Int) {
        if id == UpdateNews.toast { updateReady = nil }
        if id == UpdateNews.copyToast { translocated = false }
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
        case let .ready(version): updateReady = version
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

    /// Whether no one is signed in and no held session is being checked: the side panel offers Terminals alone, and the welcome
    /// shows in the canvas while Terminals is not chosen.
    var welcoming: Bool {
        flow.standing == nil && !waiting
    }

    /// The side panel and its place shown, or the Account: the jump field shut first when that changes, so what shows takes the
    /// keys as it would. Signed out, the side panel and its place: the welcome takes the keys while it shows.
    package func show(_ section: Section) {
        let section = welcoming ? .work : section
        if section != self.section { jumpField.shut() }
        self.section = section
        channels.signedOut = welcoming
        channels.isHidden = section != .work
        account.isHidden = section != .account
        sayNews(atOnce: true)
        if channels.welcomes {
            welcome.claimKeys()
        } else if section == .account {
            account.shown()
        } else {
            channels.shown()
        }
        placeChanged()
    }

    /// The side panel and the place chosen in it shown.
    package func showWork() {
        show(.work)
    }

    /// What the place shows changed, or the terminals: the Window menu lists the terminals again, the window lands once the
    /// person's channels are read, and the history and the band follow once settled.
    private func placeChanged() {
        listTerminals()
        landWhenRead()
        settleSoon()
    }

    /// Where the window lands for `channels`, the person's channels' ids as read: the channel they last had open on this Mac
    /// (`last`) while it is still theirs, else their Inbox (rule 20).
    package static func landing(last: String?, channels: [String]) -> WindowPlace {
        guard let last, channels.contains(last) else { return .inbox }
        return .channel(last, part: .threads, thread: nil)
    }

    /// Landing, once the person's channels are read: the place ``landing(last:channels:)`` names, shown.
    private func landWhenRead() {
        guard landing, !welcoming, let me = sessions?.me else { return }
        landing = false
        guard section == .work, channels.inboxChosen else { return }
        show(Self.landing(last: lastChannel, channels: me.channels.map(\.id)))
    }

    /// Where the channel the person last had open is kept on this Mac: one person on one control plane.
    package static func lastChannelKey(plane: String, handle: String) -> String {
        "sail.lastChannel \(plane) \(handle)"
    }

    private var lastChannelKey: String? {
        guard let standing = flow.standing else { return nil }
        return Self.lastChannelKey(plane: standing.controlPlane.named, handle: standing.fde)
    }

    /// The channel the person last had open on this Mac, nil for none.
    private var lastChannel: String? {
        lastChannelKey.flatMap(defaults.string(forKey:))
    }

    /// Where the window is now: the Account, or the place the side panel chose; nil while the welcome shows.
    package var currentPlace: WindowPlace? {
        section == .account ? .account : channels.place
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

    /// The place shown visited (``History/visit(_:)``), its words kept, a channel kept as the last one open, and the band told
    /// where the window is and where it can go. While a question about unsaved text is up over the window, what it shows to ask
    /// is no visit: its answer moves the window on, or puts back what showed; a save it began, still under way with the question
    /// gone, leaves the person moving the window as ever.
    package func settle() {
        settling = false
        if let place = currentPlace {
            if !(asking && (channels.window ?? window).attachedSheet != nil) { history.visit(place) }
            called[place] = Called(words: words(of: place), restricted: restricted(place))
            if case let .channel(id, _, _) = place, let key = lastChannelKey { defaults.set(id, forKey: key) }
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

    /// What of `place` the window can show now (``History/go(_:_:)``): a terminal still open (Terminals with none only while none
    /// is), whoever is signed in; and only while someone is, a channel still the person's (a thread of it the store knows gone, the
    /// channel alone), their inbox, and the account.
    package func restorable(_ place: WindowPlace) -> WindowPlace? {
        if case .terminals = place {} else if flow.standing == nil { return nil }
        switch place {
        case let .channel(id, part, _):
            guard channels.store?.me?.channels.contains(where: { $0.id == id }) == true else { return nil }
            return gone(place) ? .channel(id, part: part, thread: nil) : place
        case .inbox:
            return channels.store?.me != nil ? place : nil
        case let .terminals(session):
            guard let session else { return terminals.model.terminals.isEmpty ? place : nil }
            return terminals.model.terminal(session) != nil ? place : nil
        case .account:
            return place
        }
    }

    /// Shows `place` by the paths a click takes: the side panel's, then the place's own (a channel's
    /// row, its switch and its thread's row; a terminal's row), with their guards. A guard's question answered by keeping what is
    /// shown moves nothing, what showed before shown again, and tells `kept`.
    package func show(_ place: WindowPlace, otherwise kept: @escaping @MainActor () -> Void = {}) {
        switch place {
        case let .channel(id, part, thread):
            let before = section
            showWork()
            channels.go(to: id, part: part, thread: thread, otherwise: { [weak self] in
                if let self, before != section { show(before) }
                kept()
            })
        case .inbox:
            showWork()
            channels.showInbox()
        case let .terminals(session):
            showWork()
            channels.showTerminals()
            if let session { terminals.choose(session) }
        case .account:
            show(.account)
        }
    }

    /// Go ▸ Back (⌘[) and the band's Back.
    @objc func goBack(_: Any?) {
        go(-1)
    }

    /// Go ▸ Forward (⌘]) and the band's Forward.
    @objc func goForward(_: Any?) {
        go(1)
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
    /// upload test"; "Terminals", "zsh"; the names as they are now, else as last shown.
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
        case let .terminals(session):
            return [TerminalsWords.terminals] + (session.flatMap { session in terminals.rows.first { $0.session == session }?.title }.map { [$0] } ?? [])
        case .account:
            return [Rail.Item.account.title]
        }
    }

    /// The band says where the window is, offers Back and Forward where they lead somewhere, and the
    /// sidebar toggle as ⌘\ would act.
    private func showTheBand() {
        band.line.parts = currentPlace.map(words(of:)) ?? []
        band.back.isEnabled = !asking && history.can(-1, restorable)
        band.forward.isEnabled = !asking && history.can(1, restorable)
        band.back.says(menuKey: Self.backKey, mono: labels)
        band.forward.says(menuKey: Self.forwardKey, mono: labels)
        let sidebar = sidebarCommand
        band.sidebar.isEnabled = sidebar.enabled
        let title = sidebar.hides ? ShellWords.hideSidebar : ShellWords.showSidebar
        band.sidebar.title = title
        band.sidebar.why = sidebar.reason
        band.sidebar.tip = sidebar.reason ?? title
        band.trailing = section == .work ? channels.bandButtons : []
        band.needsLayout = true
    }

    /// Go ▸ Jump to Place (⌘K) and a click on the place line: the line turned into the jump field,
    /// or, open already, its words chosen to be typed over.
    @objc func jump(_: Any?) {
        guard window.attachedSheet == nil else { return }
        if settling { settle() }
        jumpField.open()
    }

    /// Every place the jump field can list, as the app holds them now: the person's channels and their inbox, the threads held of
    /// the open channel, then the threads visited, and this Mac's terminals, which need no sign-in. No search of the server: none
    /// exists yet.
    package func jumpTargets() -> [JumpTarget] {
        var targets: [JumpTarget] = []
        if let store = channels.store, let me = store.me {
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
        targets += terminals.rows.map { JumpTarget(.terminal, $0.title, context: TerminalsWords.terminals, place: .terminals($0.session)) }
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
            case .terminals: JumpTarget(.terminal, title, context: context, place: place)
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
    /// gone or a terminal closed since it was listed.
    package func shows(_ target: JumpTarget) -> Bool {
        restorable(target.place) == target.place
    }

    /// Back's and Forward's keys as their tooltips say them.
    static let backKey = "⌘[", forwardKey = "⌘]"

    /// Where the place's content stands across the window, in window x, past the side panel while it stands beside it: what the
    /// place line is centred over.
    package func contentSpan() -> ClosedRange<Double> {
        let card = content.convert(content.bounds, to: nil)
        let panel: NSView? = section == .work && !channels.tucked ? channels.sidebar : nil
        guard let panel, !panel.isHiddenOrHasHiddenAncestor, panel.frame.width > 0 else { return Double(card.minX) ... Double(card.maxX) }
        let side = panel.convert(panel.bounds, to: nil)
        return side.minX <= card.minX + 1 ? Double(side.maxX) ... Double(card.maxX) : Double(card.minX) ... Double(side.minX)
    }

    /// Opens the user menu over the rail's avatar, or closes it when it is open. Opened by
    /// anything but the pointer (the keys, VoiceOver), the keys go back to the avatar when it closes.
    @objc public func toggleUserMenu(_: Any?) {
        if userMenu.isOpen { return userMenu.close() }
        rail.menuOpen = true
        userMenu.open(from: rail.account, saying: flow.menuContent, withKeys: !rail.pressedByPointer)
    }

    /// Who is signed in changed, or what the control plane said of them: the user menu while it is open, and the rail's company
    /// and avatar.
    private func updateMenu() {
        let content = flow.menuContent
        userMenu.update(content)
        rail.avatar = content.disc
        let company = flow.standing.map { Company.of($0.controlPlane) }
        rail.company = company
        channels.sidebar.company = company?.name
    }

    /// The rail's Configure: a menu of the foundations that work today: the chosen channel's Environment, off while no channel is
    /// chosen.
    private func configure(from button: NSView) {
        hang(configureMenu(), from: button)
    }

    /// The Configure menu: what a test reads.
    package func configureMenu() -> NSMenu {
        SystemMenu.menu("", [SystemMenu.item(ChannelPart.environment.said, action: #selector(showEnvironment(_:)), target: self)])
    }

    /// Configure ▸ Environment: the chosen channel's Environment shown.
    @objc func showEnvironment(_: Any?) {
        guard let chosen = channels.chosen else { return }
        show(.channel(chosen, part: .environment, thread: nil))
    }

    /// The rail's Theme: Light, Dark and System, the one chosen ticked.
    private func theme(from button: NSView) {
        hang(themeMenu(), from: button)
    }

    /// The Theme menu, the chosen one ticked: what a test reads.
    package func themeMenu() -> NSMenu {
        let chosen = Appearance.stored(in: defaults)
        let items = Appearance.allCases.map { appearance in
            let item = SystemMenu.item(appearance.said, action: #selector(chooseTheme(_:)), target: self)
            item.representedObject = appearance.rawValue
            item.state = appearance == chosen ? .on : .off
            return item
        }
        return SystemMenu.menu("", items)
    }

    /// `menu` hung under `button`'s leading corner, in its direction, as a pop-up hangs.
    private func hang(_ menu: NSMenu, from button: NSView) {
        menu.userInterfaceLayoutDirection = button.userInterfaceLayoutDirection
        menu.popUp(positioning: nil, at: MenuOpener.corner(under: button), in: button)
    }

    @objc private func chooseTheme(_ sender: NSMenuItem) {
        guard let appearance = (sender.representedObject as? String).flatMap(Appearance.init(rawValue:)) else { return }
        choose(appearance)
    }

    /// Where the keys rest in what shows: the chosen terminal in Terminals, the welcome's field.
    private var restingResponder: NSResponder? {
        guard section == .work else { return nil }
        if channels.welcomes { return welcome.field?.field }
        guard channels.terminalsChosen else { return nil }
        return terminals.chosen?.terminal
    }

    /// Account (⌘,), from the app's menu or the user menu: the Account pane.
    @objc public func showAccount(_: Any?) {
        userMenu.close()
        show(.account)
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

    /// Appearance chosen: kept for the next launch, and the app's from now (System, the Mac's, which
    /// the app follows as it changes).
    func choose(_ appearance: Appearance) {
        appearance.store(in: defaults)
        setAppearance(appearance.appearance)
    }

    private func chose(_ item: UserMenuContent.Item) {
        switch item {
        case .account: show(.account)
        case .signIn:
            show(.work)
            channels.showWelcome()
            welcome.claimKeys()
        case .changeServer: changeServer(nil)
        case .signOut: signOut(nil)
        }
    }

    /// Sign In where a lapsed sign-in offers it (a thread's terminal, the channels): the passkey ceremony at once, as Account's
    /// Sign In Again while someone is signed in here, else as the welcome's Sign In with Passkey. While the launch's check is still
    /// out, the welcome's sign-in runs once it answers and leaves no one signed in.
    private func signInAgain() {
        guard flow.standing == nil else {
            show(.account)
            return account.signInAgainNow(nil)
        }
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
            if flow.standing != nil { show(.account) } else { tell("Sail could not sign out", lines.joined(separator: " ")) }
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
    private func standing(_ signedIn: SignedIn?, byAPerson: Bool) {
        let whose = signedIn.map { "\($0.controlPlane.named) \($0.fde)" }
        if whose != historyOf {
            jumpField.shut()
            historyOf = whose
            history.clear()
            called = [:]
        }
        if let whoami = signedIn.flatMap({ try? $0.whoami.get() }) { updates?.check(server: whoami.version) }
        holdSessions(of: signedIn)
        updateMenu()
        if signedIn != nil, terminalsSignIn != flow.signIns {
            terminalsSignIn = flow.signIns
            channels.pane.signedInAgain()
            channels.environment.edit.signedInAgain()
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
        show(byAPerson ? .work : section)
    }

    /// The channels of `signedIn` held: theirs kept while they stay signed in, as each check finds them; stopped, nothing asked
    /// after, when they sign out; another person's, another control plane's, or a sign-in's again with its new session, started in
    /// their place. One the server signed out waits for that new sign-in: on its own session it would only be refused again.
    private func holdSessions(of signedIn: SignedIn?) {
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
        channels.store = sessions
    }

    /// A check found no one, or could not say who: the wait at launch ends, and the welcome shows. A session it found ended takes
    /// the person to the welcome that says so, from wherever they were.
    private func checked(_ answer: Result<SignedIn?, AccountRefusal>, endedOn: Date?) {
        welcome.checked(answer, endedOn: endedOn)
        let waited = waiting
        waiting = false
        if waited || endedOn != nil { show(section) }
        if signInOnceChecked {
            signInOnceChecked = false
            if welcoming { welcome.signInWithPasskey(nil) }
        }
    }

    /// Who is signed in now and the API as them, which a thread's terminal asks at each ticket.
    private func signedIn() -> (handle: String, tickets: any TicketSource)? {
        guard let standing = flow.standing, let api = client() else { return nil }
        return ((try? standing.whoami.get())?.fde ?? standing.fde, api)
    }

    /// The API as the person signed in now, nil when no one is or the vault holds no session.
    private func client() -> SailClient? {
        held(flow.signedInClient)
    }

    /// The API `make` gives. A session the vault cannot give up signs no one out: every call fails
    /// in the vault's words, as not sent while the Keychain is locked (from a wake until the Mac is
    /// unlocked), which a terminal or a files panel tries again, and refused otherwise.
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
        userMenu.look = look
        rail.look = look
        account.look = look
        welcome.look = look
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
    /// and the band's in full screen.
    package static let titleRow = NSWindow.titleRow
    /// The chrome over the rail and the content: the title row less its last line, the band's foot.
    package static let bandHeight = titleRow - Look.hairline
    /// The least frame the window takes: the rail and the content's least (``ChannelsView/least``), the threads and the thread
    /// side by side. AppKit keeps the compact toolbar's row out of `minSize` and adds it above, so `minSize` is this less that row,
    /// and the drive and the tests read this alone.
    package static let least = NSSize(width: Rail.width + ChannelsView.least, height: 610)
    /// The unified toolbar's row: the title row less a plain title bar.
    static var toolbarRow: Double {
        titleRow - Double(NSWindow.frameRect(forContentRect: .zero, styleMask: [.titled]).height)
    }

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

    /// The band and the rail are one chrome surface, the band's foot a hairline across the window.
    private func paintChrome() {
        root.layer?.backgroundColor = NSColor(look.chrome).cgColor
        bandFoot.layer?.backgroundColor = NSColor(look.separator).cgColor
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
        window.minSize = NSSize(width: Self.least.width, height: Self.least.height - Self.toolbarRow)
        window.delegate = self
        window.isReleasedWhenClosed = false
        editorWatch.watch(window)
        root.wantsLayer = true
        bandFoot.wantsLayer = true
        apply(look)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        toolbar.allowsUserCustomization = false
        toolbar.allowsDisplayModeCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        titleBarRow.layoutAttribute = .left
        for view in [rail, content, bandFoot] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        channels.welcome = welcome
        for side in [account, channels] as [NSView] {
            side.frame = content.bounds
            side.autoresizingMask = [.width, .height]
            side.isHidden = true
            content.addSubview(side)
        }
        news.frame = content.bounds
        news.autoresizingMask = [.width, .height]
        content.addSubview(news)
        news.onAction = { [weak self] id in if id == UpdateNews.toast { self?.restart() } }
        news.onClose = { [weak self] id in self?.unsay(id) }
        news.onLeft = { [weak self] id in if id == UpdateNews.copyToast { self?.unsay(id) } }
        welcome.onTerminals = { [weak self] in self?.showTerminals(nil) }
        window.contentView = root
        let belowTheTitleBar = (window.contentLayoutGuide as? NSLayoutGuide)?.topAnchor ?? root.topAnchor
        let underTheRow = rail.topAnchor.constraint(equalTo: belowTheTitleBar, constant: Self.bandHeight - Self.titleRow)
        underTheRow.priority = .defaultHigh
        NSLayoutConstraint.activate([
            rail.leadingAnchor.constraint(equalTo: root.leadingAnchor), underTheRow, rail.topAnchor.constraint(greaterThanOrEqualTo: root.topAnchor, constant: Self.bandHeight),
            rail.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: rail.trailingAnchor), content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: rail.topAnchor), content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            bandFoot.leadingAnchor.constraint(equalTo: root.leadingAnchor), bandFoot.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bandFoot.topAnchor.constraint(equalTo: rail.topAnchor), bandFoot.heightAnchor.constraint(equalToConstant: Look.hairline),
        ])
        band.postsFrameChangedNotifications = true
        bandWatch = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: band, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.bandMoved() }
        }
        placeTheBand()
        rail.onCompany = { [weak self] in self?.showWork() }
        rail.onConfigure = { [weak self] button in self?.configure(from: button) }
        rail.onTheme = { [weak self] button in self?.theme(from: button) }
        rail.onAccount = { [weak self] _ in self?.toggleUserMenu(nil) }
        userMenu.onChoose = { [weak self] item in self?.chose(item) }
        userMenu.onClose = { [weak self] in self?.rail.menuOpen = false }
        flow.onStanding = { [weak self] signedIn, byAPerson in self?.standing(signedIn, byAPerson: byAPerson) }
        flow.onChecked = { [weak self] answer, endedOn in self?.checked(answer, endedOn: endedOn) }
        flow.onChange = { [weak self] in
            self?.account.show()
            self?.updateMenu()
        }
        channels.onSignInAgain = { [weak self] in self?.signInAgain() }
        channels.onPlace = { [weak self] in self?.placeChanged() }
        terminals.keysElsewhere = { [weak self] in self?.jumpField.isOpen == true }
        band.sidebar.target = self
        band.sidebar.action = #selector(toggleSidebar(_:))
        band.back.target = self
        band.back.action = #selector(goBack(_:))
        band.forward.target = self
        band.forward.action = #selector(goForward(_:))
        band.over = { [weak self] in self?.contentSpan() }
        band.sidebar.says(menuKey: Self.sidebarKey, mono: labels)
        band.line.onPress = { [weak self] in self?.jump(nil) }
        jumpField.targets = { [weak self] in self?.jumpTargets() ?? [] }
        jumpField.recent = { [weak self] in self?.recentTargets() ?? [] }
        jumpField.age = { [weak self] place in self?.history.age(of: place) }
        jumpField.resting = { [weak self] in self?.restingResponder }
        jumpField.onGo = { [weak self] target in self?.jump(to: target) }
        jumpField.shows = { [weak self] target in self?.shows(target) == true }
        channels.sidebar.postsFrameChangedNotifications = true
        panelWatch = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: channels.sidebar, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.band.needsLayout = true }
        }
        userMenu.popover.fallback = { [weak self] in self?.restingResponder }
        account.beforeSignOut = { [weak self] signOut in
            guard let self else { return signOut() }
            guard !asking else { return }
            askAboutUnsaved(then: signOut, otherwise: {})
        }
        updateMenu()
    }

    /// View ▸ Show Sidebar's key, ⌘\ as DESIGN-SYSTEM.md section 4 gives it, declared once: the menu binds it and the band's toggle
    /// names it, so the two cannot part.
    static let sidebarShortcut = (key: "\\", modifiers: NSEvent.ModifierFlags.command)
    static let sidebarKey = Shortcut.said(sidebarShortcut.key, command: true) ?? ""

    func menu() -> NSMenu {
        let submenu = SystemMenu.submenu, hidden = SystemMenu.hidden
        func item(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            SystemMenu.item(title, key: key, modifiers: modifiers, action: action, target: target)
        }
        let app: [NSMenuItem] = [
            item("About \(Self.title)", #selector(ShellApp.showAbout(_:)), "", target: self),
            item("Check for Updates", #selector(ShellApp.checkForUpdates(_:)), "", target: self), .separator(),
            item("Account", #selector(ShellApp.showAccount(_:)), ",", target: self),
            item("Change Server", #selector(ShellApp.changeServer(_:)), "", target: self),
            item("Sign Out", #selector(ShellApp.signOut(_:)), "", target: self), .separator(),
            item("Quit \(Self.title)", #selector(NSApplication.terminate(_:)), "q"),
        ]
        let file: [NSMenuItem] = [
            Command.newTerminal.item(target: self), .separator(),
            item("New File", #selector(FilesPanel.newFile(_:)), "n", [.option, .command]), item("New Folder", #selector(FilesPanel.newFolder(_:)), "N", [.command, .shift]),
            item("Rename", #selector(FilesPanel.renameFile(_:)), FilesPanel.renameKey, []), item("Reveal in Terminal", #selector(FilesPanel.revealInTerminal(_:)), ""),
            item(FilesPanel.download, #selector(FilesPanel.downloadFiles(_:)), "S", [.command, .shift]), item("Delete", #selector(FilesPanel.deleteFiles(_:)), FilesPanel.deleteKey), .separator(),
            item("Save", #selector(FilePane.saveDocument(_:)), "s"),
            Command.closeTerminal.item(target: self),
            item("Close Window", #selector(NSWindow.performClose(_:)), "W", [.command, .shift]),
        ]
        let edit: [NSMenuItem] = [
            item("Cut", #selector(NSText.cut(_:)), "x"), Command.copy.item(target: nil), Command.paste.item(target: nil), Command.selectAll.item(target: nil),
        ]
        let view: [NSMenuItem] = [
            item("Bigger", #selector(TerminalView.increaseFontSize(_:)), "+"), hidden(item("Bigger", #selector(TerminalView.increaseFontSize(_:)), "=")),
            item("Smaller", #selector(TerminalView.decreaseFontSize(_:)), "-"),
            item("Actual Size", #selector(TerminalView.resetFontSize(_:)), "0"), .separator(),
            item("Show Latency", #selector(ShellApp.toggleLatency(_:)), "l", [.command, .option], target: self), .separator(),
            item("Show Preview", #selector(FilePane.toggleMarkdown(_:)), "P", [.command, .shift]),
            item(ShellWords.showSidebarItem, #selector(ShellApp.toggleSidebar(_:)), Self.sidebarShortcut.key, Self.sidebarShortcut.modifiers, target: self), .separator(),
            item("Show \(InboxWords.inbox)", #selector(ShellApp.showInbox(_:)), "I", [.command, .shift], target: self),
            item("Show \(TerminalsWords.terminals)", #selector(ShellApp.showTerminals(_:)), "T", [.command, .shift], target: self),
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
        } + [item("Expand Terminal", #selector(ShellApp.expandTerminal(_:)), "", target: self)]
        let go: [NSMenuItem] = [
            item(ShellWords.back, #selector(ShellApp.goBack(_:)), "[", target: self), item(ShellWords.forward, #selector(ShellApp.goForward(_:)), "]", target: self), .separator(),
            item(ShellWords.jumpItem, #selector(ShellApp.jump(_:)), "k", target: self),
        ]
        var windows: [NSMenuItem] = [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), .separator(),
            item("Show Previous Terminal", #selector(ShellApp.showPreviousTerminal(_:)), "{", [.command, .shift], target: self),
            item("Show Next Terminal", #selector(ShellApp.showNextTerminal(_:)), "}", [.command, .shift], target: self),
        ]
        windowShipped = windows.count
        windows += listed()
        let windowItem = submenu("Window", windows)
        windowMenu = windowItem.submenu
        return SystemMenu.menu("", [submenu(Self.title, app), submenu("File", file), submenu("Edit", edit), submenu("View", view), submenu(ShellWords.go, go), windowItem])
    }

    /// The Window menu of the menu bar made last, and how many of its items come before the terminals.
    private weak var windowMenu: NSMenu?
    private var windowShipped = 0
    /// What marks the Window menu's items for the terminals, so a relisting removes only those.
    private static let listedTerminal = NSUserInterfaceItemIdentifier("sail.listedTerminal")
    /// The terminals the Window menu lists now, by their rows, and the one chosen: it lists them again only when they change.
    private var listedRows: ([LocalTerminals.Row], String?)?

    /// The terminals as the Window menu lists them after its own items, signed in or not: a separator, then each, the first eight
    /// on ⌘1 to ⌘8, and the hidden ⌘9 for the last, the one chosen ticked.
    private func listed() -> [NSMenuItem] {
        let rows = terminals.rows
        guard let last = rows.last else { return [] }
        let made = rows.enumerated().map { index, row in
            let terminal = SystemMenu.item(row.title, key: index < 8 ? "\(index + 1)" : "", action: #selector(chooseTerminal(_:)), target: self)
            terminal.representedObject = row.session
            terminal.state = row.session == terminals.model.chosen ? .on : .off
            return terminal
        }
        let nine = SystemMenu.hidden(SystemMenu.item(last.title, key: "9", action: #selector(chooseTerminal(_:)), target: self))
        nine.representedObject = last.session
        let items = [.separator()] + made + [nine]
        items.forEach { $0.identifier = Self.listedTerminal }
        return items
    }

    /// The Window menu's terminals listed again where they were, as they are now; any other item stays as it is.
    private func listTerminals() {
        let now = (terminals.rows, terminals.model.chosen)
        guard let windowMenu, listedRows.map({ $0.0 != now.0 || $0.1 != now.1 }) ?? true else { return }
        listedRows = now
        let at = windowMenu.items.firstIndex { $0.identifier == Self.listedTerminal } ?? min(windowShipped, windowMenu.items.count)
        windowMenu.items.filter { $0.identifier == Self.listedTerminal }.forEach(windowMenu.removeItem)
        for (offset, item) in listed().enumerated() { windowMenu.insertItem(item, at: at + offset) }
    }

    /// A terminal of the Window menu's: Terminals shown with it chosen.
    @objc func chooseTerminal(_ sender: NSMenuItem) {
        guard let session = sender.representedObject as? String else { return }
        jumpField.shut()
        show(.terminals(session))
    }

    /// File ▸ New Terminal (⌘T): Terminals shown, a terminal opened in it, as the side panel's `+` there opens one.
    @objc func newTerminal(_: Any?) {
        jumpField.shut()
        showWork()
        channels.newTerminal()
    }

    /// File ▸ Close Terminal (⌘W): the chosen terminal closed, as its row's Close does.
    @objc func closeTerminal(_: Any?) {
        guard let session = terminals.model.chosen else { return }
        terminals.close(session)
    }

    /// View ▸ Show Terminals (⇧⌘T): Terminals shown, as its row in the side panel does.
    @objc func showTerminals(_: Any?) {
        jumpField.shut()
        showWork()
        channels.showTerminals()
    }

    /// Window ▸ Show Previous and Show Next Terminal: the terminal before or after the one chosen, shown, the jump field shut first.
    @objc func showPreviousTerminal(_: Any?) {
        jumpField.shut()
        showWork()
        channels.showTerminals()
        terminals.step(-1)
    }

    @objc func showNextTerminal(_: Any?) {
        jumpField.shut()
        showWork()
        channels.showTerminals()
        terminals.step(1)
    }

    /// View ▸ Show Latency: the chosen terminal's figures over it, or hidden.
    @objc func toggleLatency(_ sender: Any?) {
        terminals.toggleLatency(sender)
    }

    /// ⌥⌘1 to ⌥⌘3 (a view a digit, in the switch's order), View ▸ Show Threads, Board and Environment: the channel shown switches to
    /// that view, as its header's switch does.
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

    /// View ▸ Expand Terminal: the open thread's Terminal takes the whole canvas, or gives it back, as its drawer's Expand does.
    @objc func expandTerminal(_: Any?) {
        channels.pane.toggleExpanded()
    }

    /// The thread's part a View item opens, by its place among them.
    private static func threadPart(of item: NSMenuItem?) -> ThreadPart? {
        item.flatMap { ThreadPart.allCases.indices.contains($0.tag) ? ThreadPart.allCases[$0.tag] : nil }
    }

    /// ⇧⌘I, View ▸ Show Inbox: the person's inbox shown, as its row in the side panel does, the jump field shut first.
    @objc func showInbox(_: Any?) {
        if !channels.inboxChosen { jumpField.shut() }
        showWork()
        channels.showInbox()
    }

    /// The channel view a View item shows, by its place among them.
    private static func channelPart(of item: NSMenuItem?) -> ChannelPart? {
        item.flatMap { ChannelPart.allCases.indices.contains($0.tag) ? ChannelPart.allCases[$0.tag] : nil }
    }

    /// ⌘\, View ▸ Show Sidebar, and the band's sidebar toggle: the side panel hidden or shown again. The jump field, whose line
    /// moves with the content beside the side panel, is left first.
    @objc func toggleSidebar(_: Any?) {
        guard sidebarCommand.enabled else { return }
        jumpField.leave()
        channels.toggleSidebar()
        showTheBand()
    }

    /// What ⌘\ says and does now: whether it hides the sidebar, not shows it, and the true reason when it does nothing.
    var sidebarCommand: (hides: Bool, enabled: Bool, reason: String?) {
        guard window.attachedSheet == nil else { return (false, false, "A sheet is open.") }
        guard section == .work else { return (false, false, "The account has no sidebar.") }
        return (!channels.tucked, true, nil)
    }
}

extension ShellApp: NSMenuItemValidation {
    /// Every item says whether it acts now. View ▸ ⌘\ says what it will do, and is off, with its reason, where it does nothing;
    /// View ▸ Show Threads, Board and Environment are on only while a channel shows in the window shown and no sheet, the view shown
    /// ticked; View ▸ Show Inbox and Show Terminals while someone is signed in and the window shows with no sheet, ticked while each
    /// shows; View ▸ Show Terminal and Show Files are on only for the owner of the thread shown in the window shown, and no sheet,
    /// while Sail asks the server or the part is open to close, each saying Hide while its part is open, and why it is off where
    /// Sail does not ask the server; off, each lets go of its key (⌥⌘T, ⌥⌘F), so the chord goes on to whatever holds the keys, a
    /// terminal among them: AppKit asks the menu bar for its items' state before it matches a key, and an item that is off but
    /// keeps its key takes the chord and does nothing. View ▸ Expand Terminal is on while the thread shown offers its Terminal the whole canvas,
    /// saying Collapse while it fills it. This Mac's terminals need no sign-in: File ▸ New Terminal and View ▸ Show Terminals are
    /// on with no sheet, Show Terminals ticked while Terminals shows; Close Terminal and View ▸ Show Latency while Terminals shows a
    /// terminal; Window's terminals and Show Previous and Next Terminal while there are terminals to go to. Sail ▸ Check for Updates is off, with its reason, for a build that is no release or
    /// while no one is signed in; Sail ▸ Change Server and Sign Out are off where there is no session to forget or a person's
    /// action is under way; Configure ▸ Environment while a channel is chosen.
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let free = window.attachedSheet == nil, signedIn = !welcoming && flow.standing != nil
        let inTerminals = section == .work && channels.terminalsChosen && shown(window)
        switch item.action {
        case #selector(changeServer(_:)), #selector(signOut(_:)):
            return flow.canSignOut
        case #selector(checkForUpdates(_:)):
            item.toolTip = updatesOff
            return updatesOff == nil
        case #selector(downloadFiles(_:)):
            item.title = FilesPanel.download
            return false
        case #selector(showChannelPart(_:)):
            let part = Self.channelPart(of: item)
            item.state = !channels.inboxChosen && !channels.terminalsChosen && channels.part == part ? .on : .off
            return section == .work && signedIn && shown(window) && !channels.inboxChosen && !channels.terminalsChosen && channels.header?.parts != nil && free
        case #selector(showThreadPart(_:)):
            guard let part = Self.threadPart(of: item), let keys = part.keys else { return false }
            let offered = channels.pane.offers(part)
            let on = offered.enabled && shown(window) && !channels.pane.isHiddenOrHasHiddenAncestor && free
            item.title = "\(offered.open ? "Hide" : "Show") \(part.said)"
            item.toolTip = offered.why
            item.keyEquivalent = on ? keys.key : ""
            return on
        case #selector(expandTerminal(_:)):
            item.title = channels.pane.expands.expanded ? "Collapse Terminal" : "Expand Terminal"
            return channels.pane.expands.enabled && shown(window) && !channels.pane.isHiddenOrHasHiddenAncestor && free
        case #selector(goBack(_:)), #selector(goForward(_:)):
            return free && !asking && history.can(item.action == #selector(goBack(_:)) ? -1 : 1, restorable)
        case #selector(jump(_:)):
            return shown(window) && free
        case #selector(showInbox(_:)):
            item.state = section == .work && channels.inboxChosen ? .on : .off
            return signedIn && shown(window) && channels.sidebar.inboxOpen != nil && free
        case #selector(showTerminals(_:)):
            item.state = section == .work && channels.terminalsChosen ? .on : .off
            return shown(window) && free
        case #selector(newTerminal(_:)), #selector(chooseTerminal(_:)):
            return free
        case #selector(closeTerminal(_:)), #selector(toggleLatency(_:)):
            return inTerminals && terminals.chosen != nil && free
        case #selector(showPreviousTerminal(_:)), #selector(showNextTerminal(_:)):
            return free && terminals.model.terminals.count > 1
        case #selector(showEnvironment(_:)):
            item.toolTip = channels.chosen == nil ? "Choose a channel first." : nil
            return signedIn && channels.chosen != nil && free
        case #selector(toggleSidebar(_:)):
            let command = sidebarCommand
            item.title = command.hides ? ShellWords.hideSidebarItem : ShellWords.showSidebarItem
            item.toolTip = command.reason
            return command.enabled
        default:
            return true
        }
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
/// 28 pt title bar over content laid out for the band), and offers no display modes.
final class ShellWindow: NSWindow {
    override func toggleToolbarShown(_: Any?) {}

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(toggleToolbarShown(_:)) ? false : super.validateMenuItem(item)
    }
}
