import AppKit
import SailControls
import SailDesign
import SailLook
import SailPanels
import SailSession
import SwiftUI

/// Settings' window, AppKit's part of it: one window, made once and shown again, never a second. Its content is SwiftUI's
/// (``SettingsView``) and what it shows ``SettingsModel``'s; this holds the window, whether it is open and seen, the sheets its
/// pages ask on, and the question a form with something to lose asks before the window closes, the person signs out or the app
/// quits. It follows the main window's sign-in: another company's pages are read in place of the last one's, and with no one signed
/// in it closes, whatever it asks, with nothing of the last person's left in it.
@MainActor
package final class SettingsWindow: NSObject, NSWindowDelegate {
    package let window: NSWindow
    package let model: SettingsModel
    package var configure: ConfigureModel {
        model.configure
    }

    package var pages: ConfigurePages {
        model.pages
    }

    /// What Configure asks first (``ConfigureAsk``), while it asks.
    package private(set) var question: Sheet?
    private var questioned: ConfigureAsk?
    /// The page's AppKit host, which holds a form's keys.
    private let host: ConfigureHost
    private let accountSheets: AccountSheets
    private let titleFont: TitleFont
    private lazy var editorWatch = HolderWatch { [weak self] in
        guard let self else { return }
        ShellWindow.paintFieldEditor(of: window, look)
    }
    /// It stands where the person left it, or where it first opened.
    private var stands = false

    /// The window brought to the front with the keys; put away. A test, which orders no window in, records them in their place.
    package var bringForward: @MainActor (NSWindow) -> Void
    package var putAway: @MainActor (NSWindow) -> Void = { $0.orderOut(nil) }
    /// Whether `window`, or the sheet over it, holds the keys: a menu's command then acts on Settings, or on nothing.
    package var isKey: @MainActor (NSWindow) -> Bool = { $0.isKeyWindow || $0.attachedSheet?.isKeyWindow == true }

    var look: Look {
        didSet {
            paint()
            question?.look = look
            accountSheets.look = look
            pages.templates.look = look
        }
    }

    package init(
        window: NSWindow, shell: ShellModel, company: CompanyServer, account: AccountModel, alerts: TerminalAlerts, defaults: UserDefaults, look: Look,
        labels: LabelFont, titleFont: TitleFont, bringForward: @escaping @MainActor (NSWindow) -> Void
    ) {
        self.window = window
        self.look = look
        self.titleFont = titleFont
        self.bringForward = bringForward
        let asks = ConfigureAsker(), mono = MonoFaces(labels)
        let pages = ConfigurePages(company: CompanyPageModel(server: company), asks: asks)
        pages.labels = labels
        pages.templates.labels = labels
        pages.templates.titleFont = titleFont
        pages.templates.look = look
        model = SettingsModel(configure: ConfigureModel(defaults: defaults, asks: asks), pages: pages)
        let surface = ConfigureSurface(
            shell: shell, configure: model.configure, pages: pages, mono: mono,
            account: AccountPageView(shell: shell, account: account, alerts: alerts), settings: model
        )
        host = ConfigureHost(rootView: surface)
        host.sizingOptions = []
        host.safeAreaRegions = []
        accountSheets = AccountSheets(model: account, look: look, titleFont: titleFont, labels: labels) { [weak window] in window }
        super.init()
        let content = NSHostingView(rootView: SettingsView(shell: shell, settings: model, mono: mono, headAbove: Self.headAbove(in: window)) { [host] in Hosted(view: host) })
        content.sizingOptions = []
        window.contentView = content
        window.delegate = self
        editorWatch.watch(window)
        paint()
        asks.shows = { [weak self] ask, answer in self?.ask(ask, answer) ?? false }
        asks.withdraws = { [weak self] ask in
            if self?.questioned == ask { self?.question?.withdraw() }
        }
        pages.connectors.presenter = MacWebSignIn { [weak window] in window }
        configure.onLeave = { [weak self] in self?.givePageKeys() }
        pages.templates.window = { [weak window] in window }
        model.onAccount = { [weak account] shows in
            account?.shows(shows)
            if shows { account?.shown() }
        }
        model.onPlace = { [weak self, weak shell] in self?.showTheTitle(company: shell?.company.name ?? "") }
    }

    /// The window as it is made: its title bar clear over its content, an empty toolbar giving it the band's height, under
    /// which its pages scroll clear of the title bar's blur, standing beside the main window in full screen and coming to the Space the person is on.
    package static func made() -> NSWindow {
        let window = ShellWindow(
            contentRect: NSRect(origin: .zero, size: standard), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.title = SettingsWords.settings
        window.contentMinSize = least
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.toolbar = NSToolbar(identifier: "sh.standardapplied.sail.settings")
        window.toolbarStyle = .unifiedCompact
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        return window
    }

    /// As it first opens: the sidebar and a page's column at its widest; and the least it takes: the sidebar and a form's column.
    package static let standard = NSSize(width: ShellMeasure.sidePanel + PageMeasure.widest + 2 * Look.Space.xxl, height: 700)
    package static let least = NSSize(width: ShellMeasure.sidePanel + FormMeasure.column + 2 * Look.Space.xxl, height: 480)

    /// How far down `window` a page's head stands so its middle is level with the window's buttons, which each macOS puts at a
    /// height of its own: over the window's top by the little a head is taller than the title bar, which cuts only its ground.
    package static func headAbove(in window: NSWindow) -> Double {
        guard let close = window.standardWindowButton(.closeButton) else { return 0 }
        window.layoutIfNeeded()
        let button = close.convert(close.bounds, to: nil)
        return Double(window.frame.height - button.midY) - HeaderMeasure.height / 2
    }

    // MARK: Open and closed

    /// Whether the keys are Settings' now.
    var holdsKeys: Bool {
        isKey(window)
    }

    /// Where the person leaves it and how large, kept on this Mac from now on, and taken now where it was kept.
    func remembersItsFrame() {
        stands = window.setFrameUsingName(Self.frameName)
        window.setFrameAutosaveName(Self.frameName)
    }

    private static let frameName = "sail.settings"

    /// Opened at `place`, else where it stood, over the other windows with the keys: its list takes them where no form nor field
    /// of the page's does. Open already and asked for no place, it comes forward and what holds its keys keeps them. `landed`, once
    /// `place` shows: at once, or once a form's question is answered by leaving it; never where the form is kept.
    package func show(_ place: ConfigurePlace? = nil, landed: @escaping @MainActor () -> Void = {}) {
        let arrives = !model.isOpen || place != nil
        if !stands {
            stands = true
            window.center()
        }
        bringForward(window)
        model.opened(at: place, landed: landed)
        if arrives, !pages.company.renaming, configure.formShown == nil { configure.takeKeys() }
    }

    /// Its close button, ⌘W and ⇧⌘W: a form with something to lose asks first. One whose write is under way is left standing, and
    /// says what came of it when Settings opens again.
    package func windowShouldClose(_: NSWindow) -> Bool {
        if configure.formShown?.busy == true {
            close()
        } else {
            configure.leave(then: { [weak self] in self?.close() })
        }
        return false
    }

    /// A name being typed is kept as a click away keeps it: the field lets the keys go first.
    private func close() {
        window.makeFirstResponder(nil)
        putAway(window)
        model.closed()
    }

    /// Something typed or shown once would be lost, were the form shown let go: the person signing out and the app quitting ask.
    var unsaved: Bool {
        configure.formShown?.leaving != nil
    }

    /// It asks something now: a question of a page's, a key being stored, a picker.
    var asks: Bool {
        window.attachedSheet != nil || question != nil
    }

    /// `go`, which ends what Settings holds, once a form with something to lose may be left, asked where the person sees it; kept,
    /// `kept` is told.
    func leave(then go: @escaping @MainActor () -> Void, otherwise kept: @escaping @MainActor () -> Void) {
        guard unsaved else { return go() }
        show()
        configure.leave(then: go, otherwise: kept)
    }

    /// The store of the person signed in, or none, and whose it is. What Settings asked the last one is withdrawn; with no one
    /// signed in it closes.
    package func use(_ store: SessionStore?, of whose: String?) {
        question?.withdraw()
        if store == nil {
            accountSheets.withdraw()
            window.attachedSheet.map(window.endSheet)
            if model.isOpen { close() }
        }
        model.use(store, of: whose)
    }

    /// Forward again: a template shown is read again, as nothing may have told of how it moved.
    package func windowDidBecomeKey(_: Notification) {
        if model.isSeen { pages.templates.refresh() }
    }

    package func windowDidMiniaturize(_: Notification) {
        model.seen(false)
    }

    package func windowDidDeminiaturize(_: Notification) {
        model.seen(true)
    }

    // MARK: What it says and asks

    /// Named for what it shows, as the main window is, where macOS lists windows.
    func showTheTitle(company: String) {
        let title = ShellApp.windowTitle(company: company, place: [SettingsWords.settings] + model.words)
        if window.title != title { window.title = title }
    }

    private func paint() {
        window.backgroundColor = NSColor(look.surface)
        (window as? ShellWindow)?.scrimInk = NSColor(look.scrim)
        ShellWindow.paintFieldEditor(of: window, look)
    }

    /// Escape in the sidebar's list: the keys given to the page shown.
    private func givePageKeys() {
        window.makeFirstResponder(host)
        configure.givePageKeys()
    }

    /// What Configure asks first, on a sheet over the window (``ConfigureAsk``): a write that costs or holds, its confirm the primary;
    /// leaving a form with something to lose, its confirm a destructive never filled; a thing destroyed, its confirm the destructive
    /// primary, Cancel taking Return. One at a time, none while another sheet is up.
    private func ask(_ ask: ConfigureAsk, _ answer: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard window.attachedSheet == nil, question == nil else { return false }
        let kind: ButtonKind = switch ask.weight {
        case .plain: .primary
        case .discards: .destructive
        case .destroys: .destructivePrimary
        }
        let sheet = Sheet(title: ask.title, body: ask.body, confirm: ask.confirm, cancel: ask.cancel, kind: kind, look: look, titleFont: titleFont)
        (question, questioned) = (sheet, ask)
        sheet.ask(on: window) { [weak self] confirmed in
            self?.question = nil
            self?.questioned = nil
            answer(confirmed)
        }
        return true
    }
}
