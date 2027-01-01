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
import SwiftUI

/// "Sail": its window, 1180 by 800 and no smaller than ``least`` (DESIGN-SYSTEM.md section 4). AppKit owns the application and the
/// window: its title bar, the band in it (``Band``, the window's toolbar), full screen, the main menu and its validation, and the
/// keys. Its content is the SwiftUI shell (``ShellView``): the rail and one card on the chrome, the destination's side panel in the
/// card, and beside it the AppKit panes, hosted: the place chosen (``ChannelsView``: Home's channels, the Inbox, or Terminals) and
/// the news over it. The company's settings and the person's stand in a window of their own (``SettingsWindow``). One model (``ShellModel``) is the window's state; the SwiftUI views read it and the panes are
/// driven from it. Signed out, the rail offers this Mac's terminals alone, which need no sign-in, and the card shows the welcome
/// while Terminals is not chosen. The look follows the appearance while the app runs. It opens, at launch and at a person's sign-in,
/// on the channel the person last had open on this Mac, else their Inbox (``landing(last:channels:)``), and asks the control plane
/// who it is signed in as at launch and each time the app is activated.
@MainActor
public final class ShellApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    public static let title = "Sail"
    public let window: NSWindow
    /// The window's state, which the SwiftUI shell reads.
    package let model: ShellModel
    /// Who is signed in, and every action that changes it.
    public let flow: AccountFlow
    /// The Account page's state, which Settings shows.
    package let account: AccountModel
    /// Settings, the window ⌘, opens: the company's pages and the person's.
    package let settings: SettingsWindow
    /// The signed-out welcome, enroll and sign in, in the canvas while Terminals is not chosen.
    public let welcome: WelcomeView
    /// Where the app keeps what a person chose: the Appearance among it.
    package let defaults: UserDefaults
    /// The place chosen for the destination, and its side panel's rows.
    public let channels: ChannelsView
    /// This Mac's terminals, the Terminals place's.
    package let terminals: TerminalsView
    /// What the app holds of the channels of the person signed in: one at a time, started at their sign-in and stopped when they
    /// sign out or another signs in.
    package internal(set) var sessions: SessionStore?
    /// Whose sessions are held: the control plane, the person and the sign-in whose session asks.
    var sessionsOf: Holder?
    /// The person's sign-in the thread's terminals last stood on: one made since has each terminal whose session ended for want of
    /// it attach again.
    var terminalsSignIn = 0
    struct Holder: Equatable {
        let plane: ControlPlane, fde: String, signIn: Int
    }
    /// Makes the store of a person's channels over the API as them: a test's own waits in its place.
    package var makeSessions: @MainActor (SailClient) -> SessionStore = { SessionStore(client: $0) }
    /// What the app gives every files stage: the wall clock, Downloads, Finder; a test's or the drive's own.
    package var filesSupply = FilesSupply.standard
    public private(set) var look: Look

    /// The company signed in to, and every write of it.
    package let companies: CompanyServer
    /// The company's logo on the rail's tile.
    package let logo = CompanyLogo()
    private var appearanceWatch: NSKeyValueObservation?
    private lazy var editorWatch = HolderWatch { [weak self] in self?.paintFieldEditor() }
    private var contrastWatch: (any NSObjectProtocol)?
    private var reach: Reach?
    /// The band across the window's top, its toolbar.
    private var band: Band?
    /// The AppKit panes the card's main surface hosts.
    let panes: HostedPanes
    /// The places the window showed, for Back, Forward and the jump field.
    package var history: History {
        model.history
    }
    /// Whose places the history holds, by their control plane and handle: another person signing in, or signing out, starts it
    /// afresh; a check that finds them again keeps it.
    var historyOf: String?
    /// What each place was called when last shown, for the jump field to say places it no longer holds the names of (a thread of a
    /// channel not open).
    var called: [WindowPlace: Called] = [:]

    /// A place's words as last shown, and whether it was a thread only some of its channel see: such a thread's title is said only
    /// while the store holds the thread.
    struct Called {
        let words: [String]
        let restricted: Bool
    }
    /// A settle asked for the next turn, once.
    var settling = false
    let labels: LabelFont
    /// The search line, which ⌘K turns into the jump field.
    package let line: SearchLine
    package let jumpField: JumpField
    /// What every terminal the app holds asks of the person, heard in one place (``TerminalAlerts``).
    package let alerts: TerminalAlerts
    /// What keeps a release of the app at its control plane's release; none for any other build.
    package internal(set) var updates: AppUpdate?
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
    var rechecking: Task<Void, Never>?
    /// The check Check for Updates asked, until it is answered: what a test awaits.
    package internal(set) var askedForUpdates: Task<Void, Never>?
    /// The sheet `tell` showed last: what a test reads, AppKit's own views differing by release.
    package internal(set) var told: NSAlert?
    /// Whether the quit under way was asked by Restart, so the app opens again once it has quit.
    package internal(set) var restarting = false
    /// Opens the app again once it has quit: what a test watches.
    package var relaunch: @MainActor (URL) -> Void = { AppUpdate.relaunch($0) }
    /// The launch's check of the session this Mac holds is out: the welcome waits for its answer.
    package internal(set) var waiting = false
    /// The window lands once the person's channels are read: at launch, and at a person's sign-in.
    package internal(set) var landing = false
    /// The check asked last of who is signed in: what a test awaits.
    package internal(set) var checking: Task<Void, Never>?
    /// Sign In was pressed while the launch's check was out.
    var signInOnceChecked = false
    var askingAboutUnsaved = false
    /// How an Appearance chosen reaches the app: its own appearance, the whole process's; a test
    /// records it instead, so no other test's window changes look under it.
    var setAppearance: @MainActor (NSAppearance?) -> Void = { NSApp.appearance = $0 }
    /// What the Dock tile says now, and how it is set; a test records it instead.
    var badged = 0
    var setBadge: @MainActor (String?) -> Void = { NSApp?.dockTile.badgeLabel = $0 }
    /// The Window menu of the menu bar made last, and how many of its items come before the terminals.
    weak var windowMenu: NSMenu?
    var windowShipped = 0
    /// The terminals the Window menu lists now, and the one shown: it lists them again only when they change.
    var listedRows: [ListedTerminal]?
    /// Whether the window is one the person sees: its View items for a thread's parts are off while it is not. A test, which orders
    /// no window in, says.
    package var shown: @MainActor (NSWindow) -> Bool = { $0.isVisible }
    /// The window is off screen (closed, which hides it; in the Dock; the app hidden; wholly covered).
    package private(set) var offScreen = false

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
        alerts.notices = SystemNotices(bundle: bundle) { [weak self] terminal in self?.openFromNotice(terminal) }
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
        let settingsWindow = SettingsWindow.made(), anchor = PasskeyAnchor(window)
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
        TooltipChip.mono = labels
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
        model = ShellModel(defaults: defaults)
        model.look = look
        model.theme = Appearance.stored(in: defaults)
        flow = AccountFlow(account: Account(authenticator: passkeys { anchor.window }, vault: vault, on: .mac, connect: connect, longPoll: longPoll), memory: SignInMemory(defaults))
        account = AccountModel(flow: flow)
        alerts = TerminalAlerts(defaults: defaults)
        welcome = WelcomeView(flow: flow, look: look, title: title, mono: labels, version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        terminals = TerminalsView(host: local, fonts: mono, look: look, mono: labels, titleFont: title, defaults: defaults, home: home)
        companies = CompanyServer()
        settings = SettingsWindow(
            window: settingsWindow, shell: model, company: companies, account: account, alerts: alerts, defaults: defaults, look: look, labels: labels, titleFont: title,
            bringForward: Self.bringForward
        )
        anchor.settings = settings
        channels = ChannelsView(shell: model, look: look, mono: labels, titleFont: title, terminals: terminals, defaults: defaults)
        line = SearchLine(look: look)
        jumpField = JumpField(line: line, look: look, mono: labels)
        self.labels = labels
        news = ToastStack(look: look)
        self.defaults = defaults
        panes = HostedPanes([channels, news])
        super.init()
        compose()
        channels.pane.machine = ThreadMachine(
            signedIn: { [weak self] in
                guard let self, let reached = signedIn(), let api = client() else { return nil }
                return (reached.handle, api)
            }, host: local, fonts: mono, onSignIn: { [weak self] in self?.signInAgain() },
            files: { [weak self] in self?.filesSupply ?? .standard }, alerts: alerts
        )
        terminals.alerts = alerts
        channels.terminalsPanel.alerts = alerts
        alerts.onChange = { [weak self] in
            guard let self else { return }
            model.terminalsWanting = alerts.count
        }
        alerts.title = { [weak self] terminal in self?.title(ofTerminal: terminal) }
        channels.environment.machine = channels.pane.machine
        settings.pages.templates.machine = channels.pane.machine
        terminals.machine = channels.pane.machine
        channels.pane.machine.map { $0.panes.hearPressure(alsoRelieving: $0.keptFiles) }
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
        settings.remembersItsFrame()
        window.makeKeyAndOrderFront(nil)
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
        settings.pages.templates.reached()
        sessions?.reconnectNow()
    }

    /// Asks the control plane who is signed in; the flow tells what it learnt, and asks nothing
    /// while a check or a person's action is under way.
    func askWhoIsSignedIn() {
        checking = Task { await flow.refresh() }
    }

    /// Closing the window keeps the app and every terminal, as a Mac app that holds terminals does; the Dock icon brings the window
    /// back.
    public func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        false
    }

    public func windowShouldClose(_: NSWindow) -> Bool {
        window.orderOut(nil)
        away(true)
        return false
    }

    /// The Dock's icon brings the window back where it is not on screen, Settings standing alone or not.
    public func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows visible: Bool) -> Bool {
        if !visible || !shown(window) {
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
    func away(_ away: Bool) {
        guard away != offScreen else { return }
        offScreen = away
        channels.away(away)
        reportViewedThread()
    }

    /// The window key is on screen, however it came back, should its showing be told after it is key: as every notice of it here,
    /// it reads whether the window shows now, so one told late says what is so, not what was.
    /// A sheet asks over the window, or no longer: ⌘\ and the band's toggle do nothing while one does.
    public func windowWillBeginSheet(_: Notification) {
        model.sheetUp = true
    }

    public func windowDidEndSheet(_: Notification) {
        model.sheetUp = window.attachedSheet != nil
    }

    public func windowDidBecomeKey(_: Notification) {
        if offScreen, shown(window) { away(false) }
    }

    /// Brings the window forward, as the Dock's reopen does and a question about unsaved text asked while it is off screen must be
    /// seen: what a test, which orders no window in, does in its place.
    package var bringForward: @MainActor (NSWindow) -> Void = ShellApp.bringForward

    static func bringForward(_ window: NSWindow) {
        NSApp.unhide(nil)
        window.makeKeyAndOrderFront(nil)
    }

    /// Answers AppKit's deferred terminate, and asks it again: what the quit question ends in.
    var answerTerminate: @MainActor (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }
    var terminateAgain: @MainActor () -> Void = { NSApp.terminate(nil) }

    /// Quitting asks about a form of Settings with something to lose, then the open thread's unsaved file, Save, Discard or Cancel, each shown; a Cancel, a conflict, a refusal
    /// or no connection keeps the app open (M52). AppKit's deferred terminate is answered on every path, or it keeps its run loop in
    /// the modal mode.
    public func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        let main = Quit.Window(unsaved: channels.unsavedFile != nil, asks: [window, channels.window].contains { $0?.attachedSheet != nil })
        switch Quit.of(asking: asking, settings: Quit.Window(unsaved: settings.unsaved, asks: settings.asks), main: main) {
        case .now: return .terminateNow
        case let .refused(front):
            restarting = false
            if front == .settings { settings.show() } else { bringForward(window) }
            return .terminateCancel
        case .ask: return askToQuit()
        }
    }

    /// What would be lost asked about before the app quits. AppKit is answered only once it was told to wait for one: an answer that
    /// comes while it is still being told is the reply itself.
    private func askToQuit() -> NSApplication.TerminateReply {
        var told = false, atOnce: NSApplication.TerminateReply?
        askAboutUnsaved(then: { [weak self] in
            guard told else { return atOnce = .terminateNow }
            self?.answerTerminate(false)
            self?.terminateAgain()
        }, otherwise: { [weak self] in
            self?.restarting = false
            guard told else { return atOnce = .terminateCancel }
            self?.answerTerminate(false)
        })
        told = true
        return atOnce ?? .terminateLater
    }

    /// A question about unsaved text is up (a quit's, a sign-out's, or a thread left): a second quit or sign-out asks nothing over
    /// it.
    var asking: Bool {
        askingAboutUnsaved || channels.askingToLeave
    }

    /// What the person would lose asked about, one at a time: a form of Settings with something to lose, over its window, then the
    /// open thread's unsaved file; `then` once each is let go, at once with none, `otherwise` when either is kept. What quitting,
    /// signing out and changing server ask.
    func askAboutUnsaved(then: @escaping @MainActor () -> Void, otherwise: @escaping @MainActor () -> Void) {
        let ended = { [weak self] in
            self?.askingAboutUnsaved = false
            self?.showTheBand()
        }
        let kept: @MainActor () -> Void = {
            ended()
            otherwise()
        }
        askingAboutUnsaved = true
        showTheBand()
        settings.leave(then: { [weak self] in
            self?.askAboutTheFile(then: {
                ended()
                then()
            }, otherwise: kept)
        }, otherwise: kept)
    }

    /// The open thread's unsaved file asked about, over the window brought forward where it was off screen (a quit from the Dock
    /// with the window closed), Save, Discard or Cancel, shown in its channel's threads, what showed before shown again on Cancel
    /// (one that cannot be saved now, Discard or Cancel, shown only to its owner); `then` once it is saved or discarded, at once with
    /// none, `otherwise` when it is kept or not saved. With a sheet asking over the window (a template's Save with its note),
    /// nothing is asked and `otherwise` is told at once: the question would wait behind the sheet, whose words the quit would lose.
    private func askAboutTheFile(then: @escaping @MainActor () -> Void, otherwise: @escaping @MainActor () -> Void) {
        guard channels.unsavedFile != nil else { return then() }
        if [window, channels.window].contains(where: { $0?.attachedSheet != nil }) { return otherwise() }
        if offScreen || settings.holdsKeys {
            bringForward(window)
            away(false)
        }
        if channels.pane.kept == nil || channels.pane.keptShows { showWork() }
        channels.askToLeave(then: then, otherwise: otherwise)
    }

    /// Quitting detaches every terminal and asks nothing: each session lives on at its host. The open thread's drops and downloads
    /// end, so one under way or cut short leaves no temporary file on this Mac. A release staged takes the app's place, so Sail
    /// opens as it next time, and at once when Restart asked for the quit.
    public func applicationWillTerminate(_: Notification) {
        terminals.detachAll()
        channels.pane.detachTerminal()
        channels.pane.machine?.panes.endAll()
        channels.pane.machine?.keptFiles.endAll()
        channels.pane.endFiles()
        guard let updates else { return }
        _ = updates.apply()
        if restarting { relaunch(updates.installed) }
    }


    /// The look the window is drawn in: the shell's, and every pane's.
    func apply(_ look: Look) {
        self.look = look
        model.look = look
        window.backgroundColor = NSColor(look.chrome)
        (window as? ShellWindow)?.scrimInk = NSColor(look.scrim)
        paintFieldEditor()
        settings.look = look
        welcome.look = look
        channels.look = look
        news.look = look
        line.look = look
        jumpField.look = look
    }

    /// What follows the screen does so only while the window is on it: not from the Dock, nor once closing.
    public func windowDidMiniaturize(_: Notification) {
        away(true)
    }

    public func windowDidDeminiaturize(_: Notification) {
        away(false)
    }

    /// The jump field's list hung under the line where it now stands.
    public func windowDidResize(_: Notification) {
        jumpField.place()
    }

    /// The least frame the window takes: the rail, the side panel's least and the main surface's least (``ChannelsView/least``),
    /// the threads and the thread side by side; the drive and the tests read this alone.
    package static let least = NSSize(width: ShellMeasure.rail + ShellModel.sidePanelSpan.least + ChannelsView.least, height: 610)

    /// `frame` no larger than `visible` in either direction. AppKit constrains a window's frame to its screen only vertically
    /// (`constrainFrameRect(_:to:)`), so the window's designed 1180 pt is not left as its frame on a narrower screen.
    static func fitted(_ frame: NSRect, in visible: NSRect) -> NSRect {
        NSRect(origin: frame.origin, size: NSSize(width: min(frame.width, visible.width), height: min(frame.height, visible.height)))
    }

    /// The window's field editor, under every field and selectable label: AppKit sets it up in the
    /// system's selection colours each time a field takes the keys, so it is painted once it has.
    private func paintFieldEditor() {
        ShellWindow.paintFieldEditor(of: window, look)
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
        window.contentMinSize = Self.least
        window.delegate = self
        window.isReleasedWhenClosed = false
        editorWatch.watch(window)
        apply(look)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        let actions = WeakActions(self)
        let band = Band(shell: model, actions: actions, line: line)
        self.band = band
        window.toolbar = band.toolbar
        window.toolbarStyle = .unifiedCompact
        channels.welcome = welcome
        channels.isHidden = true
        let content = NSHostingView(rootView: ShellView(
            shell: model, channels: channels.channelsPanel, terminals: channels.terminalsPanel, inbox: channels.inboxPanel, actions: actions,
            mono: MonoFaces(labels)
        ) { Hosted(view: panes) })
        content.sizingOptions = []
        window.contentView = content
        news.onAction = { [weak self] id in if id == UpdateNews.toast { self?.restart() } }
        news.onClose = { [weak self] id in self?.unsay(id) }
        news.onLeft = { [weak self] id in if id == UpdateNews.copyToast { self?.unsay(id) } }
        welcome.onTerminals = { [weak self] in self?.showTerminals(nil) }
        companies.reach = { [weak self] in self?.client() }
        settings.pages.reach = { [weak self] in self?.client() }
        settings.pages.standing = { [weak self] in self?.agentsStanding() ?? AgentsStanding(nil) }
        settings.pages.agents.refreshStanding = { [weak self] in await self?.flow.refresh() }
        settings.pages.agents.editing.server = { [weak self] in self?.flow.standing?.controlPlane.url }
        settings.pages.templates.address = { [weak self] in self?.flow.standing?.controlPlane.url.absoluteString ?? "" }
        settings.pages.onEnvironment = { [weak self] id in self?.show(fromSettings: .channel(id, part: .environment, thread: nil)) }
        settings.pages.agents.onThread = { [weak self] channel, thread in self?.show(fromSettings: .channel(channel, part: .threads, thread: thread)) }
        channels.setup.standing = { [weak self] in self?.agentsStanding() ?? AgentsStanding(nil) }
        channels.setup.onPlace = { [weak self] place in self?.settings.show(place) }
        channels.setup.onNew = { [weak self] page, channel in self?.showNew(page, in: channel) }
        channels.onTold = { [weak self] changed in self?.settings.model.told(changed) }
        companies.onChange = { [weak self] in self?.showTheCompany() }
        logo.send = { [weak self] endpoint throws(SailError) in
            guard let client = self?.client() else { throw .signIn(.signedOut) }
            return try await client.send(endpoint)
        }
        logo.onChange = { [weak self] image in self?.model.logo = image }
        flow.onStanding = { [weak self] signedIn, byAPerson in self?.standing(signedIn, byAPerson: byAPerson) }
        flow.onChecked = { [weak self] answer, endedOn in self?.checked(answer, endedOn: endedOn) }
        flow.onChange = { [weak self] in
            self?.account.update()
            self?.updateMenu()
        }
        channels.onSignInAgain = { [weak self] in self?.signInAgain() }
        channels.onPlace = { [weak self] in self?.placeChanged() }
        channels.onViewed = { [weak self] in self?.reportViewedThread() }
        channels.terminals.onRenameShown = { [weak self] in self?.renameTerminal(nil) }
        channels.onCloudListed = { [weak self] in self?.listTerminals() }
        channels.onWords = { [weak self] in self?.showTheTitle() }
        terminals.keysElsewhere = { [weak self] in self?.jumpField.isOpen == true }
        line.onEditing = { [weak self] editing in self?.model.searching = editing }
        jumpField.targets = { [weak self] in self?.jumpTargets() ?? [] }
        jumpField.recent = { [weak self] in self?.recentTargets() ?? [] }
        jumpField.age = { [weak self] place in self?.history.age(of: place) }
        jumpField.resting = { [weak self] in self?.restingResponder }
        jumpField.onGo = { [weak self] target in self?.jump(to: target) }
        jumpField.shows = { [weak self] target in self?.shows(target) == true }
        account.onTheme = { [weak self] appearance in self?.choose(appearance) }
        account.beforeSignOut = { [weak self] signOut in
            guard let self else { return signOut() }
            guard !asking else { return }
            askAboutUnsaved(then: signOut, otherwise: {})
        }
        updateMenu()
    }
}

/// What quitting does now, from what each window would lose and whether it already asks something.
enum Quit: Equatable {
    enum Front: Equatable {
        case settings, main
    }

    struct Window: Equatable {
        /// Something typed in it would be lost.
        let unsaved: Bool
        /// A sheet is up over it, which a question about that would wait behind.
        let asks: Bool
    }

    case now, ask
    /// The app stays, the window whose sheet must be answered first brought forward.
    case refused(Front)

    /// `asking`: a question about unsaved text is up already. Where nothing would be lost, a sheet holds no quit back.
    static func of(asking: Bool, settings: Window, main: Window) -> Quit {
        if asking { return .refused(settings.asks ? .settings : .main) }
        if settings.unsaved, settings.asks { return .refused(.settings) }
        if main.unsaved, main.asks { return .refused(.main) }
        return settings.unsaved || main.unsaved ? .ask : .now
    }
}

/// The window a passkey's own sheet stands over: Settings while it, or a sheet of it, holds the keys, else the main window. Made
/// before Settings, whose Account asks by it.
@MainActor
final class PasskeyAnchor {
    private weak var main: NSWindow?
    weak var settings: SettingsWindow?

    init(_ main: NSWindow) {
        self.main = main
    }

    var window: NSWindow? {
        settings?.holdsKeys == true ? settings?.window : main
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

/// A window of the app's, the main one or Settings, whose toolbar is its own and nothing else: it cannot be hidden, and offers no display modes. A sheet over it lays the
/// look's scrim over its content (DESIGN-SYSTEM.md section 3.6): fading in over `sheetIn` on the mechanical curve as the sheet
/// begins, and out over `sheetOut`, linear, as it ends; where the person asked for less motion the same fades, which move nothing.
final class ShellWindow: NSWindow {
    /// The ink of the scrim: the look's.
    var scrimInk = NSColor(Look.light.scrim) {
        didSet { scrim.layer?.backgroundColor = scrimInk.cgColor }
    }

    /// The scrim over the content while a sheet is up; hidden while none is.
    let scrim = Scrim()
    private var watching: [any NSObjectProtocol] = []

    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        scrim.wantsLayer = true
        scrim.layer?.backgroundColor = scrimInk.cgColor
        scrim.isHidden = true
        let center = NotificationCenter.default
        watching = [
            center.addObserver(forName: NSWindow.willBeginSheetNotification, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrimmed(true) }
            },
            center.addObserver(forName: NSWindow.didEndSheetNotification, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrimmed(self?.attachedSheet != nil) }
            },
        ]
    }

    /// The field editor of `window`, under every field and selectable label, painted in `look`'s selection, where it is the one
    /// that holds the keys.
    static func paintFieldEditor(of window: NSWindow, _ look: Look) {
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return }
        editor.paintSelection(look)
    }

    override func toggleToolbarShown(_: Any?) {}

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(toggleToolbarShown(_:)) ? false : super.validateMenuItem(item)
    }

    override func endSheet(_ sheetWindow: NSWindow) {
        if sheetWindow === attachedSheet { scrimmed(false) }
        super.endSheet(sheetWindow)
    }

    override func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) {
        if sheetWindow === attachedSheet { scrimmed(false) }
        super.endSheet(sheetWindow, returnCode: returnCode)
    }

    /// The scrim laid over the content, over everything in it, or taken off: by its fade where the person sees the window.
    private func scrimmed(_ on: Bool) {
        let leg = Motion.shared.sees(self) ? Leg.of(.sheet, .pane, entering: on, width: 0, reduced: Motion.shared.reduced) : nil
        guard on else { return Motion.show(scrim, false, leaving: leg) }
        guard let content = contentView else { return }
        if content.subviews.last !== scrim {
            scrim.frame = content.bounds
            scrim.autoresizingMask = [.width, .height]
            content.addSubview(scrim, positioned: .above, relativeTo: nil)
        }
        let arriving = scrim.isHidden
        Motion.show(scrim, true)
        if arriving, let leg, let layer = scrim.layer { Motion.play(leg, on: layer) }
    }
}

/// The ink laid over the window's content while a sheet asks over it: it takes no pointer, the sheet holding the window meanwhile.
final class Scrim: NSView {
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

/// The AppKit panes the card's main surface holds, each filling it: the place chosen, and the news over it. Hosted
/// in the SwiftUI shell as one view, so each keeps its own layout, drawing and keys.
///
/// As ⌘\ moves the side panel (DESIGN-SYSTEM.md section 3.6, "Panels: lay out once, then move"), the main surface is laid out once at
/// its new place, so a terminal in it takes its new grid once, at the start; then its body, and its headers' leading groups, are drawn
/// back where they stood and glide to their place on the panel's curve, while the headers' trailing controls stand.
final class HostedPanes: NSView {
    /// Where it stood in the window as ⌘\ was pressed, whether that shows the side panel, and the motion it follows: its next move
    /// glides by the distance it moved.
    private var gliding: (x: Double, opening: Bool, motion: Motion, turn: Int)?
    private var turns = 0

    init(_ panes: [NSView]) {
        super.init(frame: .zero)
        for pane in panes {
            pane.autoresizingMask = [.width, .height]
            addSubview(pane)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// ⌘\ is about to show the side panel (`opening`) or put it away: where the person sees the window, the next move of the main
    /// surface glides, if it comes within the panel's time; else nothing glides.
    func glideNext(opening: Bool, motion: Motion = .shared) {
        turns += 1
        guard motion.sees(window) else { return gliding = nil }
        let turn = turns
        gliding = (leadingEdge, opening, motion, turn)
        DispatchQueue.main.asyncAfter(deadline: .now() + Look.Timing.panel) { [weak self] in
            if self?.gliding?.turn == turn { self?.gliding = nil }
        }
    }

    /// Where its leading edge stands in the window, the side the side panel stands on: the left, the right right to left.
    private var leadingEdge: Double {
        let frame = convert(bounds, to: nil)
        return Double(userInterfaceLayoutDirection == .rightToLeft ? frame.maxX : frame.minX)
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        glide()
    }

    /// The move ⌘\ asked for, once laid out at the new place: every block of the main surface drawn back by the distance it moved
    /// and gliding to its place (``Look/Pane/sidePanel``, a block beside it); at once where the person asked for less motion.
    private func glide() {
        guard let stood = gliding else { return }
        let distance = stood.x - leadingEdge
        guard distance != 0 else { return }
        gliding = nil
        Self.glide(self, Leg.of(.sidePanel, .beside, entering: stood.opening, width: distance, reduced: stood.motion.reduced), motion: stood.motion, depth: 0)
    }

    /// `leg` played on each block shown in `view` but the places' headers, whose leading groups glide instead (``GlidesItsLead``):
    /// a view that holds a header is walked into, its own ground standing, every other block moved whole; the news over the panes
    /// stands.
    private static func glide(_ view: NSView, _ leg: Leg?, motion: Motion, depth: Int) {
        for block in view.subviews where !block.isHidden && !(block is ToastStack) && !Motion.isLeaving(block) {
            if let header = block as? GlidesItsLead {
                header.leadGlide.play(leg)
            } else if depth < placesDeep, holdsHeader(block, depth: depth + 1) {
                glide(block, leg, motion: motion, depth: depth + 1)
            } else {
                block.wantsLayer = true
                block.layer.map { Motion.play(leg, on: $0, carry: true, motion: motion) }
            }
        }
    }

    /// How deep under the panes a place's header stands at most: a place, a pane of it, its header.
    private static let placesDeep = 3

    private static func holdsHeader(_ view: NSView, depth: Int) -> Bool {
        view is GlidesItsLead || depth < placesDeep && view.subviews.contains { !$0.isHidden && holdsHeader($0, depth: depth + 1) }
    }
}
