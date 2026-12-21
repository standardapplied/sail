import Foundation
import Observation
import SailAPI

/// What the shell shows and where the person is: signed out, or signed in as `Me` on a tab with a stack of pages over it, the places
/// last opened, and a page presented over the app. The path of each tab is the one truth about what is on screen: a screen is shown
/// because its destination is in a path, and goes when it is taken out. A model of the shell alone: what a destination holds is the
/// destination's.
@MainActor @Observable
public final class PhoneShellModel {
    public enum Phase: Equatable, Sendable {
        case signedOut
        case signedIn(Me)
    }

    public private(set) var phase: Phase
    public private(set) var tab = PhoneTab.home
    /// What is presented over the app: Settings, or a new thread.
    public private(set) var presented: PhoneDestination?
    /// Whether the drawer is drawn over the page, as a phone's compact width draws it. A regular width has its side column always.
    public private(set) var isDrawerOpen = false
    /// How many terminals want the person (a bell, a program blocked, one that failed): the count on the Terminals tab, told by the
    /// Terminals destination, which holds the list.
    public private(set) var terminalsNeedYou = 0
    /// The address the person is signed in at, as the drawer's header says it under the company's name.
    public private(set) var serverAddress: String?
    /// The places last opened, newest first.
    public var recents: [Recent] { kept.items }

    private var paths: [PhoneTab: [PhoneDestination]] = [:]
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var scope: String?
    private var kept = Recents()

    /// A shell signed out or, given `phase`, signed in and at `selection`. What is kept for a person (the places last opened, the tab
    /// shown) is kept in `defaults`, none where it is nil.
    public init(phase: Phase = .signedOut, selection: PhoneDestination = .home, defaults: UserDefaults? = nil) {
        self.phase = phase
        self.defaults = defaults
        if case .signedIn = phase { select(selection) }
    }

    /// Who is signed in, nil while nobody is.
    public var me: Me? {
        if case let .signedIn(me) = phase { me } else { nil }
    }

    // MARK: Where the person is

    /// The pages pushed over `tab`'s root, bottom first.
    public func path(of tab: PhoneTab) -> [PhoneDestination] {
        paths[tab] ?? []
    }

    /// The path of `tab` as the stack that shows it reports it (a Back, an edge swipe, a push the stack made).
    public func setPath(_ path: [PhoneDestination], of tab: PhoneTab) {
        paths[tab] = path
    }

    /// The page on screen in the tab shown: the last one pushed, else the tab's root.
    public var selection: PhoneDestination {
        path(of: tab).last ?? tab.root
    }

    /// The channel the page is, nil where it is not one.
    public var channel: Channel? {
        channel(of: selection)
    }

    private func channel(of destination: PhoneDestination) -> Channel? {
        guard case let .channel(id) = destination else { return nil }
        return me?.channels.first { $0.id == id }
    }

    /// What names the page in its bar: a channel by its name, any other page by its own words.
    public var title: String {
        title(of: selection)
    }

    func title(of destination: PhoneDestination) -> String {
        channel(of: destination).map { "# " + $0.name } ?? destination.title
    }

    /// Whether `destination`, a page of `tab`'s path, is the one on top: the last page of the tab shown. The store holds one open thread,
    /// so the shell is the one place that says which screen owns it; a drawer or a sheet over the app does not change it.
    public func isOnTop(_ destination: PhoneDestination, in tab: PhoneTab) -> Bool {
        tab == self.tab && path(of: tab).last == destination
    }

    /// Whether the drawer may be drawn out: on a tab's root only, where there is no Back for the same swipe to mean.
    public var canOpenDrawer: Bool {
        me != nil && path(of: tab).isEmpty
    }

    /// Signs in, or takes a fresher `me` of one already signed in: a channel that is no longer there (left) takes with it the pages
    /// shown over its tab.
    public func signedIn(_ me: Me) {
        phase = .signedIn(me)
        for (tab, path) in paths where !path.allSatisfy(exists) { paths[tab] = [] }
    }

    public func setTerminalsNeedYou(_ count: Int) {
        terminalsNeedYou = max(0, count)
    }

    public func setServerAddress(_ address: String?) {
        serverAddress = address
    }

    public func signOut() {
        terminalsNeedYou = 0
        phase = .signedOut
        paths = [:]
        tab = .home
        presented = nil
        isDrawerOpen = false
        serverAddress = nil
        scope = nil
        kept = Recents()
    }

    // MARK: Going somewhere

    /// Goes to `destination`, which puts the drawer away: a place chosen is a place to look at. A tab's root shows that tab at its
    /// root; a thread, a channel or a terminal is the only page over its tab (a page pushed over another one is ``push(_:)``'s);
    /// Settings and a new thread are presented. Nothing happens for a place that is not there (a channel the person is not in) or
    /// while signed out.
    public func select(_ destination: PhoneDestination) {
        guard exists(destination) else { return }
        isDrawerOpen = false
        if destination.isPresented {
            presented = destination
            return
        }
        switch destination {
        case .home, .inbox, .terminals: show(destination.tab, over: [])
        case .channel, .thread, .subthread: show(.home, over: [destination])
        case .terminal: show(.terminals, over: [destination])
        case .account, .newThread: break
        }
    }

    /// The person chose a tab: it is shown; the tab already shown comes back to its root, as the system does for a tap on its icon.
    public func selectTab(_ tab: PhoneTab) {
        if tab == self.tab {
            paths[tab] = []
        } else {
            self.tab = tab
            keepTab()
        }
    }

    /// Pushes `destination` over the page on top of `tab` (the tab shown, where none is named). One already on top is not pushed again.
    public func push(_ destination: PhoneDestination, on tab: PhoneTab? = nil) {
        guard exists(destination) else { return }
        if destination.isPresented { return select(destination) }
        let tab = tab ?? self.tab
        guard path(of: tab).last != destination else { return }
        paths[tab, default: []].append(destination)
    }

    /// Takes `destination` off the tab shown if it is the page on top: a page whose subject is gone goes back by itself.
    public func pop(_ destination: PhoneDestination) {
        guard path(of: tab).last == destination else { return }
        paths[tab]?.removeLast()
    }

    public func dismissPresented() {
        presented = nil
    }

    public func openDrawer() {
        guard me != nil else { return }
        isDrawerOpen = true
    }

    public func closeDrawer() {
        isDrawerOpen = false
    }

    public func setDrawer(open: Bool) {
        open ? openDrawer() : closeDrawer()
    }

    private func show(_ tab: PhoneTab, over path: [PhoneDestination]) {
        if self.tab != tab {
            self.tab = tab
            keepTab()
        }
        paths[tab] = path
    }

    // MARK: A regular width

    /// What a regular width's detail shows: the page chosen in the side column or the tab's root, and what is pushed over it. The
    /// Home tab has no root of its own there (its channels are the side column), so its first page is the detail's.
    public var detail: (root: PhoneDestination, pushed: [PhoneDestination]) {
        let path = path(of: tab)
        guard tab == .home, let first = path.first else { return (tab.root, path) }
        return (first, Array(path.dropFirst()))
    }

    /// The pages pushed over a regular width's detail, as its stack reports them.
    public func setPushed(_ pushed: [PhoneDestination]) {
        guard tab == .home, let first = path(of: tab).first else { return setPath(pushed, of: tab) }
        setPath([first] + pushed, of: tab)
    }

    /// A regular width has no Home page (the channels are beside the work), so Home with nothing opened gives way to the Inbox.
    public func settleForRegular() {
        guard tab == .home, path(of: tab).isEmpty else { return }
        tab = .inbox
        keepTab()
    }

    // MARK: What is kept for the person

    /// Whose the places kept are, from the session's scope (the server and the person): theirs are read and the tab they last had is
    /// shown. A scope already held changes nothing.
    public func keep(scope: String?) {
        guard scope != self.scope else { return }
        self.scope = scope
        guard let scope, let defaults else { return }
        kept = Recents.read(scope: scope, from: defaults)
        tab = defaults.string(forKey: Self.tabKey(scope: scope)).flatMap(PhoneTab.init(rawValue:)) ?? .home
    }

    /// `recent` was opened: it is the newest of the places kept.
    public func remember(_ recent: Recent) {
        kept.remember(recent)
        if let scope, let defaults { kept.write(scope: scope, to: defaults) }
    }

    private func keepTab() {
        guard let scope, let defaults else { return }
        defaults.set(tab.rawValue, forKey: Self.tabKey(scope: scope))
    }

    private static func tabKey(scope: String) -> String {
        "phone.shell.tab\u{1F}" + scope
    }

    private func exists(_ destination: PhoneDestination) -> Bool {
        guard let me else { return false }
        switch destination {
        case let .channel(id), let .newThread(channel: id?): return me.channels.contains { $0.id == id }
        default: return true
        }
    }
}

extension PhoneDestination {
    /// The tab a root destination is.
    var tab: PhoneTab {
        switch self {
        case .inbox: .inbox
        case .terminals, .terminal: .terminals
        default: .home
        }
    }
}
