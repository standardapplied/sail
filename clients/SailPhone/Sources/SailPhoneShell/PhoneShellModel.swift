import Foundation
import Observation
import SailAPI
import SailTouchLook

/// A page holding words the person has not saved (the knowledge editor): the shell asks it before any change of place takes its page off
/// its path, and makes the change only once the person lets the words go.
@MainActor
public protocol UnsavedWork: AnyObject {
    /// The page it guards.
    var page: PhoneDestination { get }
    /// Whether it holds words not saved now.
    var holdsUnsaved: Bool { get }
    /// Asks the person whether to let the words go; calls `leave` if they do, nothing if they keep editing.
    func askToLeave(_ leave: @escaping @MainActor () -> Void)
}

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
    /// What is presented over the app: Settings (on Account, where that was asked).
    public private(set) var presented: PhoneDestination?
    /// Whether the drawer is drawn over the page, as a phone's compact width draws it. A regular width has its side column always.
    public private(set) var isDrawerOpen = false {
        didSet { if !isDrawerOpen { recentsUnfolded = false } }
    }
    /// Whether the drawer's Recents shows every place kept (its Show more taken): for as long as the drawer is out, folded again as it
    /// is put away.
    public private(set) var recentsUnfolded = false
    /// How many terminals want the person (a bell, a program blocked, one that failed): the count on the Terminals tab, told by the
    /// Terminals destination, which holds the list.
    public private(set) var terminalsNeedYou = 0
    /// The address the person is signed in at, as the drawer's header says it under the company's name.
    public private(set) var serverAddress: String?
    /// The places last opened, newest first.
    public var recents: [Recent] { kept.items }
    /// What the person searched for last, newest first (``SearchRecents``).
    public var searches: [String] { searched.items }
    /// How many times a place asked the Inbox to show its open list (Home's Show all under Needs you): the Inbox chooses it each time.
    public private(set) var inboxOpenListAsked = 0
    /// The app's one toast, hosted by the shell over every screen (``Toasts``).
    @ObservationIgnored public let toasts = Toasts()

    // One stored path for each tab, so a page pushed in one tab is seen only by what reads that tab's path.
    private var homePath: [PhoneDestination] = []
    private var inboxPath: [PhoneDestination] = []
    private var terminalsPath: [PhoneDestination] = []
    private var searchPath: [PhoneDestination] = []
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var scope: String?
    /// The scope of a person whose session ended without them signing out: kept for their return, forgotten if another comes.
    @ObservationIgnored private var leftScope: String?
    /// The tab a regular width gave way from (Home with nothing opened has no page there), so a compact width gets it back.
    @ObservationIgnored private var settledFrom: PhoneTab?
    private var kept = Recents()
    private var searched = SearchRecents()
    /// The page holding words not saved, which is asked before it is taken off its path.
    @ObservationIgnored private weak var unsaved: (any UnsavedWork)?

    /// A shell signed out or, given `phase`, signed in and at `selection`. What is kept for a person (the places last opened, the tab
    /// shown) is kept in `defaults`, none where it is nil.
    public init(phase: Phase = .signedOut, selection: PhoneDestination = .home, defaults: UserDefaults? = nil) {
        self.phase = phase
        self.defaults = defaults
        if case .signedIn = phase { select(selection) }
    }

    /// Where what is kept for the person on this device is kept; nil keeps nothing. A screen keeps its own choices there too (Home's
    /// folds).
    public var keeping: UserDefaults? {
        defaults
    }

    /// Who is signed in, nil while nobody is.
    public var me: Me? {
        if case let .signedIn(me) = phase { me } else { nil }
    }

    // MARK: Where the person is

    /// The pages pushed over `tab`'s root, bottom first.
    public func path(of tab: PhoneTab) -> [PhoneDestination] {
        switch tab {
        case .home: homePath
        case .inbox: inboxPath
        case .terminals: terminalsPath
        case .search: searchPath
        }
    }

    /// The path of `tab` as the stack that shows it reports it (a Back, an edge swipe, a push the stack made), and every change of
    /// place: where it takes off a page holding words not saved, that page is asked first and the change waits for its answer.
    public func setPath(_ path: [PhoneDestination], of tab: PhoneTab) {
        if let work = unsaved, work.holdsUnsaved, self.path(of: tab).contains(work.page), !path.contains(work.page) {
            work.askToLeave { [weak self, weak work] in
                guard let self else { return }
                if let work { self.releaseUnsaved(work) }
                self.write(path, of: tab)
            }
            return
        }
        write(path, of: tab)
    }

    /// `work` is asked before its page is taken off its path, in place of any page that was.
    public func guardUnsaved(_ work: any UnsavedWork) {
        unsaved = work
    }

    /// `work` no longer guards its page.
    public func releaseUnsaved(_ work: any UnsavedWork) {
        if unsaved === work { unsaved = nil }
    }

    private func write(_ path: [PhoneDestination], of tab: PhoneTab) {
        switch tab {
        case .home: homePath = path
        case .inbox: inboxPath = path
        case .terminals: terminalsPath = path
        case .search: searchPath = path
        }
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
    /// so the shell is the one place that says which screen owns it. A drawer or Settings over the app does not change it; a new thread
    /// being written is a page on top like any other, so the page beneath it is not.
    public func isOnTop(_ destination: PhoneDestination, in tab: PhoneTab) -> Bool {
        tab == self.tab && path(of: tab).last == destination
    }

    /// The thread whose page is drawn and uncovered: the page on top, while Settings is not presented over the app. The drawer does not
    /// cover the page's words.
    /// Whether the app is in front is not the shell's to say.
    public var visibleThread: String? {
        presented == nil ? selection.thread : nil
    }

    /// Whether the drawer may be drawn out: on a tab's root only, where there is no Back for the same swipe to mean.
    public var canOpenDrawer: Bool {
        me != nil && path(of: tab).isEmpty
    }

    /// Signs in, or takes a fresher `me` of one already signed in: a channel that is no longer there (left) takes with it the pages
    /// shown over its tab.
    public func signedIn(_ me: Me) {
        phase = .signedIn(me)
        for tab in PhoneTab.allCases where !path(of: tab).allSatisfy(exists) { setPath([], of: tab) }
    }

    public func setTerminalsNeedYou(_ count: Int) {
        terminalsNeedYou = max(0, count)
    }

    public func setServerAddress(_ address: String?) {
        serverAddress = address
    }

    /// Signs out. `forgetting`, the person did it (or another signs in): what was kept for them goes off the device; else (their
    /// session ended, or they signed in again) it waits, for them, and goes if another person comes instead.
    public func signOut(forgetting: Bool = true) {
        toasts.dismiss()
        terminalsNeedYou = 0
        phase = .signedOut
        unsaved = nil
        for tab in PhoneTab.allCases { write([], of: tab) }
        settledFrom = nil
        tab = .home
        presented = nil
        isDrawerOpen = false
        serverAddress = nil
        if let scope, let defaults, forgetting { Self.forget(scope: scope, in: defaults) }
        leftScope = forgetting ? nil : scope
        scope = nil
        kept = Recents()
        searched = SearchRecents()
    }

    // MARK: Going somewhere

    /// Goes to `destination`, which puts the drawer away: a place chosen is a place to look at. A tab's root shows that tab at its
    /// root; a thread, a channel, a new thread, a new workspace or a terminal is the only page over its tab (a page pushed over another one is
    /// ``push(_:)``'s); Settings is presented. Nothing happens for a place that is not there (a channel the person is not in) or
    /// while signed out.
    public func select(_ destination: PhoneDestination) {
        guard exists(destination) else { return }
        isDrawerOpen = false
        if destination.isPresented {
            presented = destination
            return
        }
        // A page chosen is a page to look at: whatever was presented over the app goes.
        presented = nil
        settledFrom = nil
        switch destination {
        case .home, .inbox, .terminals, .search(channel: nil):
            // A root chosen that is not the tab shown shows that tab as it was, as a tab chosen does; the tab shown comes back to its root.
            if destination.tab == tab { setPath([], of: tab) } else { selectTab(destination.tab) }
        case .channel, .thread, .subthread, .newThread, .search, .working, .artifacts, .artifact, .agents, .agent, .configure, .channelSetup, .environment: show(.home, over: [destination])
        case .sandbox, .threadFiles, .threadFile: show(.home, over: [destination])
        case .kept, .threadDiff, .keptChanges: show(.home, over: [destination])
        case .agentEdit, .newAgent: show(.home, over: [destination])
        case .knowledge: show(.home, over: [destination])
        case .unread, .recent: show(.home, over: [destination])
        case .terminal, .newWorkspace: show(.terminals, over: [destination])
        case .settings, .account: break
        }
    }

    /// The Inbox, on its open list whatever list it showed last: where Home's Needs you continues.
    public func showInboxOpenList() {
        inboxOpenListAsked += 1
        select(.inbox)
    }

    /// The person chose a tab: it is shown; the tab already shown comes back to its root, as the system does for a tap on its icon.
    public func selectTab(_ tab: PhoneTab) {
        settledFrom = nil
        if tab == self.tab {
            setPath([], of: tab)
        } else {
            self.tab = tab
            keepTab()
        }
    }

    /// Pushes `destination` over the page on top of `tab` (the tab shown, where none is named). A page is in a path once: pushing one
    /// that is already there goes back to it, as Back would, so a page's place in the path is its value.
    public func push(_ destination: PhoneDestination, on tab: PhoneTab? = nil) {
        guard exists(destination) else { return }
        if destination.isPresented { return select(destination) }
        let tab = tab ?? self.tab
        var path = path(of: tab)
        if let at = path.firstIndex(of: destination) {
            path.removeSubrange((at + 1)...)
        } else {
            path.append(destination)
        }
        setPath(path, of: tab)
    }

    /// Shows `destination` as the only page of `tab`'s path: beside the Inbox's or Terminals' list in a regular width, over it in a
    /// compact one; the same path either way.
    public func show(_ destination: PhoneDestination, on tab: PhoneTab) {
        guard exists(destination) else { return }
        setPath([destination], of: tab)
    }

    /// Puts `new` in the place of `old` where `old` is the page on top of a tab's path, the tab shown first: a new thread becomes the
    /// thread it started, so Back from the thread goes where Back from the new thread would have. Nothing happens where no path has
    /// `old` on top (the person went back meanwhile) or `new` is not there.
    public func replace(_ old: PhoneDestination, with new: PhoneDestination) {
        guard exists(new), !new.isPresented else { return }
        let tabs = [tab] + PhoneTab.allCases.filter { $0 != tab }
        guard let holder = tabs.first(where: { path(of: $0).last == old }) else { return }
        // Named apart from `path(of:)`: the older compiler reads a local of that name, used after a closure that calls it, as circular.
        var pages = path(of: holder)
        pages.removeLast()
        pages.removeAll { $0 == new }
        pages.append(new)
        setPath(pages, of: holder)
    }

    /// Takes `destination` off whichever tab holds it on top, the tab shown first: a page done with goes back though the person
    /// moved to another tab meanwhile. Whether it went.
    @discardableResult
    public func removeFromTop(_ destination: PhoneDestination) -> Bool {
        let tabs = [tab] + PhoneTab.allCases.filter { $0 != tab }
        guard let holder = tabs.first(where: { path(of: $0).last == destination }) else { return false }
        var pages = path(of: holder)
        pages.removeLast()
        setPath(pages, of: holder)
        return path(of: holder) == pages
    }

    /// Whether any tab's path holds `destination`: a page drawn again (the width changed) is still in it; one gone back from is not.
    public func holds(_ destination: PhoneDestination) -> Bool {
        PhoneTab.allCases.contains { path(of: $0).contains(destination) }
    }

    /// Takes `destination` off the tab shown if it is the page on top: a page whose subject is gone goes back by itself.
    public func pop(_ destination: PhoneDestination) {
        var path = path(of: tab)
        guard path.last == destination else { return }
        path.removeLast()
        setPath(path, of: tab)
    }

    public func dismissPresented() {
        presented = nil
    }

    public func openDrawer() {
        guard me != nil else { return }
        isDrawerOpen = true
    }

    /// Settings, from the person at the foot of the drawer or of the side column: presented over the app.
    public func openSettings() {
        select(.settings)
    }

    public func closeDrawer() {
        isDrawerOpen = false
    }

    /// The drawer's Show more: Recents shows every place kept until the drawer is put away.
    public func unfoldRecents() {
        recentsUnfolded = true
    }

    public func setDrawer(open: Bool) {
        open ? openDrawer() : closeDrawer()
    }

    private func show(_ tab: PhoneTab, over path: [PhoneDestination]) {
        if self.tab != tab {
            self.tab = tab
            keepTab()
        }
        setPath(path, of: tab)
    }

    // MARK: A regular width

    /// The first page of the tab shown. A regular width draws it as the detail (beside the Inbox's or Terminals' list, or beside the
    /// side column for Home); a compact width draws it pushed over the tab's root. It is the same page of the same path either way,
    /// so a change of width carries what is open across with nothing to reconcile.
    public var firstPage: PhoneDestination? {
        path(of: tab).first
    }

    /// The pages over the first, as a regular width's detail stack reports them: a sub-thread opened from the thread beside the list
    /// is drawn in the detail with Back to the first page, the list staying where it is.
    public var pushedOverFirst: [PhoneDestination] {
        Array(path(of: tab).dropFirst())
    }

    public func setPushedOverFirst(_ pushed: [PhoneDestination]) {
        guard let first = firstPage else { return }
        setPath([first] + pushed, of: tab)
    }

    /// Whether the side column's row of `destination` stands chosen: a tab's root while that tab is shown; the Agents page while it is
    /// the first page of Home, with an agent's page over it or not.
    public func isListed(_ destination: PhoneDestination) -> Bool {
        destination == .agents || destination == .configure(.home) ? tab == .home && firstPage == destination : tab.root == destination
    }

    /// What decides whether a regular width keeps the side column beside the page: Home's first page, else the tab's list.
    public var pinning: PhoneDestination {
        tab == .home ? firstPage ?? .home : tab.root
    }

    /// The page the channels section stands chosen at: the one on top of Home while Home is the tab shown, else Home's root. Read
    /// from Home's path and the tab alone, so a page pushed in another tab does not redraw the channels.
    public var homeSelection: PhoneDestination {
        tab == .home ? path(of: .home).last ?? .home : .home
    }

    /// A regular width has no Home page (the channels are beside the work), so Home with nothing opened shows the Inbox: the tab is the
    /// Inbox while the width stays, but is not kept as the person's last, and ``settleForCompact()`` gives Home back.
    public func settleForRegular() {
        guard tab == .home, path(of: .home).isEmpty else { return }
        settledFrom = .home
        tab = .inbox
    }

    /// A compact width again: the tab a regular width gave way from is the tab shown, if the person chose no other meanwhile.
    public func settleForCompact() {
        guard let from = settledFrom else { return }
        settledFrom = nil
        if tab == .inbox, path(of: .inbox).isEmpty { tab = from }
    }

    // MARK: What is kept for the person

    /// Whose the places kept are, from the session's scope (the server and the person): theirs are read and the tab they last had is
    /// shown. A scope already held changes nothing.
    public func keep(scope: String?) {
        guard scope != self.scope else { return }
        toasts.dismiss()
        if let scope, let left = leftScope, left != scope, let defaults { Self.forget(scope: left, in: defaults) }
        if scope != nil { leftScope = nil }
        self.scope = scope
        guard let scope, let defaults else { return }
        kept = Recents.read(scope: scope, from: defaults)
        searched = SearchRecents.read(scope: scope, from: defaults)
        tab = defaults.string(forKey: Self.tabKey(scope: scope)).flatMap(PhoneTab.init(rawValue:)) ?? .home
    }

    /// `recent` was opened: it is the newest of the places kept.
    public func remember(_ recent: Recent) {
        kept.remember(recent)
        if let scope, let defaults { kept.write(scope: scope, to: defaults) }
    }

    /// `query` was searched for: it is the newest of the searches kept.
    public func remember(search query: String) {
        searched.remember(query)
        if let scope, let defaults { searched.write(scope: scope, to: defaults) }
    }

    /// The person cleared the searches kept.
    public func forgetSearches() {
        searched = SearchRecents()
        if let scope, let defaults { defaults.removeObject(forKey: SearchRecents.key(scope: scope)) }
    }

    /// Takes what was kept for `scope` off the device: its Recent, its searches and its tab.
    private static func forget(scope: String, in defaults: UserDefaults) {
        defaults.removeObject(forKey: Recents.key(scope: scope))
        defaults.removeObject(forKey: SearchRecents.key(scope: scope))
        defaults.removeObject(forKey: tabKey(scope: scope))
    }

    private func keepTab() {
        guard let scope, let defaults else { return }
        defaults.set(tab.rawValue, forKey: Self.tabKey(scope: scope))
    }

    static func tabKey(scope: String) -> String {
        "phone.shell.tab\u{1F}" + scope
    }

    private func exists(_ destination: PhoneDestination) -> Bool {
        guard let me else { return false }
        switch destination {
        case let .channel(id), let .newThread(channel: id?), let .search(channel: id?), let .channelSetup(id), let .environment(id),
             let .newAgent(channel: id): return me.channels.contains { $0.id == id }
        default: return true
        }
    }
}

extension PhoneDestination {
    /// The tab a root destination is.
    var tab: PhoneTab {
        switch self {
        case .inbox: .inbox
        case .terminals, .terminal, .newWorkspace: .terminals
        case .search(channel: nil): .search
        default: .home
        }
    }
}
