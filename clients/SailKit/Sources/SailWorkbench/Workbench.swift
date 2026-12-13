#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import SailAPI

/// One of this Mac's terminals as its workspace's page lists it (``Workbench/localSessions(in:ended:)``).
public struct LocalSession: Hashable, Sendable {
    public let pane: PaneID
    public let title: String
    /// How its session ended ("Ended 11:02 · exit 3"), nil while it runs.
    public let ended: String?

    public init(pane: PaneID, title: String, ended: String?) {
        self.pane = pane
        self.title = title
        self.ended = ended
    }
}

/// What a new tab opens: a terminal in a place, an agent's or a shell; or a new chat.
public enum Opening: Hashable, Sendable {
    case terminal(Place, agent: AgentStart?)
    case newChat(Place, agent: AgentStart)
}

/// One tab; `history` holds its panes in the order last focused, the focused one last.
public struct Tab: Hashable, Sendable {
    public let id: TabID
    public internal(set) var layout: Layout
    public internal(set) var name: String?
    public internal(set) var focused: PaneID
    public internal(set) var history: [PaneID]
    public internal(set) var zoomed: PaneID?
}

/// The sessions of a window as a value: tabs in order, the selected one, and every pane, terminal
/// or chat. Each operation returns what it opened or closed and leaves the value whole (the spec's
/// W1).
public struct Workbench: Hashable, Sendable {
    /// What a tab is called when nobody named it and its program said nothing, which only a tab on
    /// this Mac can be: a workspace's is called by its place.
    public static let untitled = Device.mac.thisAtStart
    /// What a chat is called before it has a title.
    public static let newChat = "New chat"

    public private(set) var tabs: [Tab] = []
    /// This Mac's workspaces, Home first: a pane of this Mac's is in the one holding the folder its
    /// shell opened in (``LocalWorkspace/holder(of:in:)``), and its tab is called by it. Changed
    /// (a restore's tabs told them, a folder added or removed), each unnamed tab now called anew is
    /// numbered again among the tabs called so, in their order: "sail", "sail 2".
    public var localWorkspaces: [LocalWorkspace] = [] {
        didSet {
            if localWorkspaces != oldValue { renumber() }
        }
    }
    /// The runner's workspaces a person reads by another name than their own, by place: a thread's
    /// computer of theirs by its thread's title (ruling 15), as each project's workspaces were last listed
    /// (``titled(_:for:)``). Changed, its unnamed tabs are numbered again as ``localWorkspaces`` does.
    public private(set) var workspaceTitles: [Place: String] = [:]
    public private(set) var selected: TabID? {
        didSet { cameToFront() }
    }

    public internal(set) var panes: [PaneID: Pane] = [:]
    /// Who is signed in, whose runner panes these are: the last workspace is noted for them alone.
    public internal(set) var person: String?
    /// The place of the runner pane focused last and the person who focused it.
    var noted: Noted?

    struct Noted: Hashable, Sendable {
        let place: Place
        let person: String
    }
    /// Whether the window is key: a tab is shown only while it is in front of a key window.
    public internal(set) var windowKey = true
    private var made = 0
    /// How many times a pane came to front, which dates each pane's ``Pane/lastFocused``.
    private var broughtToFront = 0
    /// Each unnamed tab's number among the tabs called as it is, given as it opens or its name is
    /// cleared and kept until it is named or closed: closing or moving another renumbers none.
    private var numbers: [TabID: Numbered] = [:]

    private struct Numbered: Hashable, Sendable {
        let label: String
        let number: Int
    }

    public init() {}

    public var selectedTab: Tab? {
        selectedIndex.map { tabs[$0] }
    }

    public var focusedPane: Pane? {
        selectedTab.flatMap { panes[$0.focused] }
    }

    public func tab(holding pane: PaneID) -> Tab? {
        index(holding: pane).map { tabs[$0] }
    }

    private var selectedIndex: Int? {
        tabs.firstIndex { $0.id == selected }
    }

    private func index(holding pane: PaneID) -> Int? {
        tabs.firstIndex { $0.layout.contains(pane) }
    }

    private mutating func mint() -> Int {
        made += 1
        return made
    }

    mutating func makePane(session: String, place: Place, agent: AgentStart? = nil, form: Pane.Form = .terminal) -> PaneID {
        precondition(!panes.values.contains { $0.session == session }, "the session \(session) has a pane already, and a session has one pane")
        precondition(Pane.whole(form, place: place, agent: agent), "an agent runs in a workspace on the runner, and a chat is an agent's")
        let id = PaneID(mint())
        panes[id] = Pane(id: id, session: session, place: place, agent: agent, form: form)
        return id
    }

    private mutating func focus(_ pane: PaneID, at index: Int) {
        tabs[index].focused = pane
        tabs[index].history.removeAll { $0 == pane }
        tabs[index].history.append(pane)
        cameToFront()
    }

    /// The pane in front is seen and dated, and, on the runner, the last workspace.
    private mutating func cameToFront() {
        guard let pane = focusedPane else { return }
        broughtToFront += 1
        panes[pane.id]?.lastFocused = broughtToFront
        note(pane.place)
        seeFront()
    }

    private mutating func note(_ place: Place) {
        guard place.onRunner, let person else { return }
        noted = Noted(place: place, person: person)
    }

    /// Where a new chat with no tab opens for `person`: the place of the runner pane they focused
    /// last; nil for anyone else, or for no one.
    public func lastWorkspace(for person: String?) -> Place? {
        guard let person, let noted, noted.person == person else { return nil }
        return noted.place
    }

    /// `person` is signed in now, or no one is: the last workspace is noted for them from now on,
    /// the runner pane in front first, and another person's is never theirs.
    public mutating func setPerson(_ person: String?) {
        self.person = person
        cameToFront()
    }

    /// The last workspace forgotten, as a sign-out forgets it.
    public mutating func forgetLastWorkspace() {
        noted = nil
    }

    /// The kept `node` with a new pane for each session `unheld` still names, taken from it; a
    /// split losing a side collapses to the other, and a ratio not strictly inside (0, 1) is halved.
    mutating func adopt(_ node: Arrangement.Node, from unheld: inout Set<String>) -> Layout? {
        switch node {
        case let .pane(session, place, agent, form, draft):
            guard Pane.whole(form, place: place, agent: agent), unheld.remove(session) != nil else { return nil }
            let pane = makePane(session: session, place: place, agent: agent, form: form)
            panes[pane]?.draft = draft
            return .pane(pane)
        case let .split(axis, ratio, first, second):
            let (one, other) = (adopt(first, from: &unheld), adopt(second, from: &unheld))
            guard let one, let other else { return one ?? other }
            return .split(axis, ratio: ratio > 0 && ratio < 1 ? ratio : 0.5, one, other)
        }
    }

    mutating func adoptTab(_ layout: Layout, focused: PaneID) -> TabID {
        let id = TabID(mint())
        tabs.append(Tab(id: id, layout: layout, name: nil, focused: focused, history: layout.leaves.filter { $0 != focused } + [focused], zoomed: nil))
        number(id, focused: focused)
        return id
    }

    @discardableResult
    public mutating func newTab(session: String, place: Place, agent: AgentStart? = nil) -> PaneID {
        openSelected(makePane(session: session, place: place, agent: agent))
    }

    /// A new chat in workspace `place` with `agent`, opening as a chat, as a last tab, selected: it
    /// holds no chat until its first message opens one (``bind(_:to:)``).
    @discardableResult
    public mutating func newChat(in place: Place, agent: AgentStart) -> PaneID {
        precondition(place.onRunner, "a chat is in a workspace on the runner")
        return openSelected(makePane(session: Pane.newChats + UUID().uuidString.lowercased(), place: place, agent: agent.opened(as: .chat), form: .newChat))
    }

    private mutating func openSelected(_ pane: PaneID) -> PaneID {
        let id = adoptTab(.pane(pane), focused: pane)
        selected = id
        return pane
    }

    /// New chat `pane` in `place` with `agent`, opening as a chat, from now on, as long as it is
    /// unbound; a pane that is gone moves nothing.
    public mutating func move(newChat pane: PaneID, to place: Place, agent: AgentStart) {
        guard let was = panes[pane] else { return }
        precondition(was.form == .newChat, "\(pane) is not a new chat, and only a new chat changes its place")
        precondition(place.onRunner, "a chat is in a workspace on the runner")
        panes[pane]?.place = place
        panes[pane]?.agent = agent.opened(as: .chat)
        if focusedPane?.id == pane { note(place) }
    }

    /// Binds new chat `pane`, once, to `chat`, the chat its first message opened: it is that
    /// chat's from now on, in its place for good. A pane holding `chat` already (a listing adopted
    /// it first) is closed and answered, its state and title the bound pane's. A pane that is gone
    /// (its tab closed, or signed out, before the answer came) binds nothing, and the chat is left
    /// for a listing to adopt.
    @discardableResult
    public mutating func bind(_ pane: PaneID, to chat: String) -> Pane? {
        guard let was = panes[pane] else { return nil }
        precondition(was.form == .newChat, "\(pane) is not a new chat, and a new chat is bound once")
        let closed = panes.values.first { $0.session == chat }.flatMap { close($0.id) }
        panes[pane]?.session = chat
        panes[pane]?.form = .chat
        if let tab = tab(holding: pane)?.id { numbers[tab] = nil }
        panes[pane]?.chatState = closed?.chatState
        panes[pane]?.chatTitle = closed?.chatTitle
        return closed
    }

    /// `title` as chat `pane`'s, as given (the first line its first message sent); a listing that
    /// names none leaves it.
    public mutating func setChatTitle(_ title: String, of pane: PaneID) {
        guard panes[pane]?.form == .chat else { return }
        panes[pane]?.chatTitle = title
    }

    /// `text` as the unsent draft of chat or new chat `pane`; a terminal keeps none.
    public mutating func setDraft(_ text: String, of pane: PaneID) {
        guard panes[pane]?.converses == true else { return }
        panes[pane]?.draft = text
    }

    /// Halves the focused pane of the selected tab along `axis`, the new pane a terminal on
    /// `session` second and focused, a chat's too; nil, and nothing changed, when either half would
    /// be under `minimum`.
    public mutating func split(_ axis: Axis, session: String, place: Place, in size: CGSize, minimum: CGSize, scale: Double) -> PaneID? {
        guard let index = selectedIndex else { return nil }
        let tab = tabs[index]
        let halved = tab.layout.replacing(tab.focused, with: .split(axis, ratio: 0.5, .pane(tab.focused), .pane(PaneID(0))))
        guard halved.fits(in: size, minimum: minimum, scale: scale) else { return nil }
        let pane = makePane(session: session, place: place)
        tabs[index].layout = tab.layout.replacing(tab.focused, with: .split(axis, ratio: 0.5, .pane(tab.focused), .pane(pane)))
        tabs[index].zoomed = nil
        focus(pane, at: index)
        return pane
    }

    /// Closes `pane`: its sibling takes the split's room, the most recently focused pane the focus;
    /// an emptied tab goes and the tab before it is selected.
    @discardableResult
    public mutating func close(_ pane: PaneID) -> Pane? {
        guard let index = index(holding: pane), let closed = panes.removeValue(forKey: pane) else { return nil }
        guard let rest = tabs[index].layout.removing(pane) else {
            removeTab(at: index)
            return closed
        }
        tabs[index].layout = rest
        tabs[index].history.removeAll { $0 == pane }
        tabs[index].zoomed = nil
        if tabs[index].focused == pane, let last = tabs[index].history.last { focus(last, at: index) }
        return closed
    }

    @discardableResult
    public mutating func closeTab(_ tab: TabID) -> [Pane] {
        guard let index = tabs.firstIndex(where: { $0.id == tab }) else { return [] }
        let closed = tabs[index].layout.leaves.compactMap { panes.removeValue(forKey: $0) }
        removeTab(at: index)
        return closed
    }

    private mutating func removeTab(at index: Int) {
        let wasSelected = tabs[index].id == selected
        numbers[tabs[index].id] = nil
        tabs.remove(at: index)
        if wasSelected { selected = tabs.isEmpty ? nil : tabs[max(0, index - 1)].id }
    }

    /// Focuses `pane` and selects its tab, as a click on it does; focusing another pane ends a zoom.
    /// The tab's focus moves first, so only `pane` comes to front, never the pane its tab held.
    public mutating func focus(_ pane: PaneID) {
        guard let index = index(holding: pane) else { return }
        if tabs[index].focused != pane { tabs[index].zoomed = nil }
        tabs[index].focused = pane
        selected = tabs[index].id
        focus(pane, at: index)
    }

    /// Focuses the pane nearest past the focused one's edge toward `direction`, ending a zoom; at
    /// an edge nothing changes and false is answered.
    @discardableResult
    public mutating func moveFocus(_ direction: Direction, in size: CGSize, scale: Double) -> Bool {
        guard let index = selectedIndex else { return false }
        let tab = tabs[index]
        let frames = tab.layout.frames(in: CGRect(origin: .zero, size: size), scale: scale).panes
        guard let from = frames[tab.focused], let to = Layout.neighbour(of: from, toward: direction, among: frames, history: tab.history)
        else { return false }
        tabs[index].zoomed = nil
        focus(to, at: index)
        return true
    }

    /// Focuses the next pane in reading order, or the previous, wrapping, ending a zoom.
    public mutating func focusNeighbour(next: Bool) {
        guard let index = selectedIndex else { return }
        let leaves = tabs[index].layout.leaves
        guard leaves.count > 1, let at = leaves.firstIndex(of: tabs[index].focused) else { return }
        tabs[index].zoomed = nil
        focus(leaves[(at + (next ? 1 : leaves.count - 1)) % leaves.count], at: index)
    }

    /// Moves the divider of the focused pane's nearest split along `direction`'s axis by `points`
    /// that way, stopping where a pane would go under `minimum`; false when there is none to move.
    @discardableResult
    public mutating func moveDivider(_ direction: Direction, by points: Double, in size: CGSize, minimum: CGSize, scale: Double) -> Bool {
        guard let tab = selectedTab, let path = tab.layout.path(to: tab.focused) else { return false }
        let dividers = tab.layout.frames(in: CGRect(origin: .zero, size: size), scale: scale).dividers
        for depth in stride(from: path.count - 1, through: 0, by: -1) {
            guard let divider = dividers.first(where: { $0.path == Array(path.prefix(depth)) }), divider.axis == direction.axis else { continue }
            let position = divider.axis == .sideBySide ? divider.line.minX : divider.line.minY
            return drag(divider.path, to: position + (direction.towardStart ? -points : points), in: size, minimum: minimum, scale: scale)
        }
        return false
    }

    /// Puts the divider of the split at `path` in the selected tab at `position` along its axis, in
    /// points from the tab's top left, or as near to it as leaves every pane of the tab at least
    /// `minimum`, or no smaller than it was when it was already under it; false when nothing moved.
    @discardableResult
    public mutating func drag(_ path: [Side], to position: Double, in size: CGSize, minimum: CGSize, scale: Double) -> Bool {
        guard let index = selectedIndex, case let .split(axis, ratio, _, _)? = tabs[index].layout.node(at: path),
              let divider = tabs[index].layout.frames(in: CGRect(origin: .zero, size: size), scale: scale).dividers.first(where: { $0.path == path })
        else { return false }
        let layout = tabs[index].layout
        let room = Layout.extent(of: divider.split, along: axis) - Layout.dividerWidth
        let start = axis == .sideBySide ? divider.split.minX : divider.split.minY
        guard room > 0 else { return false }
        func fits(_ candidate: Double) -> Bool {
            layout.settingRatio(candidate, at: path).fits(in: size, minimum: minimum, scale: scale, against: layout)
        }
        var (held, wanted) = (ratio, min(max((position - start) / room, Self.leastRatio), 1 - Self.leastRatio))
        if !fits(wanted) {
            for _ in 0 ..< 40 {
                let middle = (held + wanted) / 2
                if fits(middle) { held = middle } else { wanted = middle }
            }
            wanted = held
        }
        let moved = layout.settingRatio(wanted, at: path)
        let rect = CGRect(origin: .zero, size: size)
        guard moved.frames(in: rect, scale: scale).panes != layout.frames(in: rect, scale: scale).panes else { return false }
        tabs[index].layout = moved
        return true
    }

    /// Gives the selected tab's panes equal shares, by weight (see ``Layout/weight(along:)``), unless
    /// that would leave a pane under `minimum`.
    public mutating func equalize(in size: CGSize, minimum: CGSize, scale: Double) {
        guard let index = selectedIndex else { return }
        let equal = tabs[index].layout.equalized()
        if equal.fits(in: size, minimum: minimum, scale: scale) { tabs[index].layout = equal }
    }

    /// Each tab too small at `size` for every pane to have `minimum` takes equal shares when they
    /// fit; else it keeps its ratios, each pane given at least a divider's grip of room (a window
    /// made too small). Focus leaves a pane with no room.
    public mutating func fit(in size: CGSize, minimum: CGSize, scale: Double) {
        for index in tabs.indices where !tabs[index].layout.fits(in: size, minimum: minimum, scale: scale) {
            let equal = tabs[index].layout.equalized()
            tabs[index].layout = equal.fits(in: size, minimum: minimum, scale: scale)
                ? equal : tabs[index].layout.withSlivers(in: CGRect(origin: .zero, size: size), sliver: Layout.dividerHitWidth)
            let panes = tabs[index].layout.frames(in: CGRect(origin: .zero, size: size), scale: scale).panes
            let area = { (pane: PaneID) in panes[pane].map { $0.width * $0.height } ?? 0 }
            if area(tabs[index].focused) < 1, let roomiest = tabs[index].layout.leaves.max(by: { area($0) < area($1) }) { focus(roomiest, at: index) }
        }
    }

    static let leastRatio = 1e-6

    /// Zooms the focused pane to fill its tab, or ends the zoom; a tab of one pane has none.
    public mutating func toggleZoom() {
        guard let index = selectedIndex, tabs[index].layout.leaves.count > 1 else { return }
        tabs[index].zoomed = tabs[index].zoomed == nil ? tabs[index].focused : nil
    }

    public mutating func select(_ tab: TabID) {
        guard tabs.contains(where: { $0.id == tab }) else { return }
        selected = tab
    }

    public mutating func selectTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        selected = tabs[index].id
    }

    public mutating func selectLastTab() {
        selected = tabs.last?.id ?? selected
    }

    public mutating func selectNeighbourTab(next: Bool) {
        guard let index = selectedIndex else { return }
        selected = tabs[(index + (next ? 1 : tabs.count - 1)) % tabs.count].id
    }

    public mutating func moveTab(_ tab: TabID, to index: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == tab }) else { return }
        let moved = tabs.remove(at: from)
        tabs.insert(moved, at: min(max(0, index), tabs.count))
    }

    /// Names `tab` `name`, which stands over its program's title until cleared: an empty name, or
    /// one of spaces only, clears it.
    public mutating func rename(_ tab: TabID, to name: String) {
        guard let index = tabs.firstIndex(where: { $0.id == tab }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleared = tabs[index].name != nil && trimmed.isEmpty
        tabs[index].name = trimmed.isEmpty ? nil : trimmed
        if cleared { number(tab, focused: tabs[index].focused) } else if !trimmed.isEmpty { numbers[tab] = nil }
    }

    public mutating func setTitle(_ title: String, of pane: PaneID) {
        panes[pane]?.programTitle = title
    }

    public mutating func setFolder(_ reported: String, of pane: PaneID) {
        panes[pane]?.reportedFolder = reported
        if panes[pane]?.firstHost == nil { panes[pane]?.firstHost = ReportedFolder.host(reported) ?? "" }
    }

    /// The person's name for the tab, else where its focused pane is when that is a workspace, on the
    /// runner or on this Mac, else that pane's program title, else ``untitled``; an unnamed tab of a
    /// workspace, or untitled, is numbered as it opens (the second "acme · try 2", "Home 2"), so two
    /// are told apart, and keeps that number, under a program's title too, until the person names
    /// it: closing or moving another tab changes no title.
    public func title(of tab: TabID) -> String {
        guard let tab = tabs.first(where: { $0.id == tab }) else { return Self.untitled }
        if let name = tab.name { return name }
        guard let label = label(tab) else { return panes[tab.focused]?.programTitle ?? Self.untitled }
        guard let numbered = numbers[tab.id], numbered.label == label, numbered.number > 1 else { return label }
        return "\(label) \(numbered.number)"
    }

    /// What an unnamed tab is called before its number: its focused pane's workspace, or
    /// ``untitled`` while its program has said no title; nil for a named tab or a program's title.
    private func label(_ tab: Tab) -> String? {
        guard tab.name == nil, let pane = panes[tab.focused] else { return nil }
        return named(pane) ?? (pane.programTitle.isEmpty ? Self.untitled : nil)
    }

    /// What `pane` is called by where it is: this Mac's workspace it is in, else its own label, a
    /// thread's computer by its thread's title.
    public func named(_ pane: Pane) -> String? {
        localWorkspace(of: pane)?.name ?? pane.label(titled: workspaceTitles[pane.place])
    }

    /// Where `pane` is as a person reads it: this Mac's workspace it is in, else its place's label,
    /// a thread's computer by its thread's title; ``untitled`` for neither.
    public func whereIs(_ pane: Pane) -> String {
        localWorkspace(of: pane)?.name ?? pane.place.label(titled: workspaceTitles[pane.place]) ?? Self.untitled
    }

    /// `list`'s project's workspaces as listed now for `person`: those of theirs with a title (a
    /// thread's computer) are called by it, and that project's others by their names again, someone
    /// else's whatever title it carries (``WorkspaceRow/title(for:)``). True when a title changed,
    /// which the window then draws.
    public mutating func titled(_ list: WorkspaceList, for person: String) -> Bool {
        var titles = workspaceTitles.filter { place, _ in
            guard case let .workspace(project, _) = place else { return true }
            return project != list.project
        }
        for row in list.workspaces {
            if let title = row.title(for: person) { titles[.workspace(project: list.project, name: row.name)] = title }
        }
        guard titles != workspaceTitles else { return false }
        workspaceTitles = titles
        renumber()
        return true
    }

    /// Each unnamed tab now called anew numbered again among the tabs called so, in their order.
    private mutating func renumber() {
        for tab in tabs where tab.name == nil && numbers[tab.id]?.label != panes[tab.focused].flatMap(named) ?? Self.untitled {
            numbers[tab.id] = nil
            number(tab.id, focused: tab.focused)
        }
    }

    /// This Mac's workspace `pane` is in; nil for a pane on the runner, or with none listed.
    public func localWorkspace(of pane: Pane) -> LocalWorkspace? {
        pane.place.onRunner ? nil : LocalWorkspace.holder(of: pane.place.folder, in: localWorkspaces)
    }

    /// Numbers `tab` by its `focused` pane's workspace, or as ``untitled``: the least number no
    /// other tab called so holds.
    private mutating func number(_ tab: TabID, focused: PaneID) {
        let label = panes[focused].flatMap(named) ?? Self.untitled
        let taken = Set(numbers.values.filter { $0.label == label }.map(\.number))
        var number = 1
        while taken.contains(number) { number += 1 }
        numbers[tab] = Numbered(label: label, number: number)
    }

    /// The terminals of this Mac's workspace at folder `workspace` as its page lists them: a row per
    /// pane in it, in the order of their tabs and, in a tab, reading order, each called as
    /// ``title(of:in:)`` calls it and ended as `ended` says (nil while its session runs).
    public func localSessions(in workspace: String, ended: [PaneID: String]) -> [LocalSession] {
        tabs.flatMap { tab in
            tab.layout.leaves.compactMap { id -> LocalSession? in
                guard let pane = panes[id], localWorkspace(of: pane)?.path == workspace else { return nil }
                return LocalSession(pane: id, title: title(of: id, in: tab), ended: ended[id])
            }
        }
    }

    /// What pane `id` of `tab` is called: the tab's title, but in an unnamed tab called by another
    /// workspace of this Mac's (a split whose shell went elsewhere), its own workspace's name.
    public func title(of id: PaneID, in tab: Tab) -> String {
        let own = panes[id].flatMap(localWorkspace(of:))
        guard tab.name == nil, let own, own != panes[tab.focused].flatMap(localWorkspace(of:)) else { return title(of: tab.id) }
        return own.name
    }

    /// Where a new tab or split opens: the selected tab's focused pane's reported folder when it is
    /// on this Mac (see ``ReportedFolder``) and `isFolder` says it is a folder, else the folder that
    /// pane opened in; nil with no tab, or when that pane is in a workspace, which has no folder here.
    public func folderForNewPane(hostNames: Set<String>, isFolder: (String) -> Bool) -> String? {
        guard let pane = focusedPane, !pane.place.onRunner else { return nil }
        return ReportedFolder.path(pane.reportedFolder, hostNames: hostNames).flatMap { isFolder($0) ? $0 : nil } ?? pane.place.folder
    }

    /// What a split of the pane in front opens a terminal in: a runner pane's workspace, a chat's
    /// too, else this Mac in ``folderForNewPane(hostNames:isFolder:)``, else `home`.
    public func placeForSplit(hostNames: Set<String>, isFolder: (String) -> Bool, home: String) -> Place {
        guard let pane = focusedPane, pane.place.onRunner else {
            return .thisMac(folder: folderForNewPane(hostNames: hostNames, isFolder: isFolder) ?? home)
        }
        return pane.place
    }

    /// What ⌘T opens, a tab like the one in front: from a chat or a new chat, a new chat in its
    /// workspace with its harness, mode and way in; from a terminal, a terminal where a split of it
    /// opens one, running the agent it runs. With no tab, for a person who starts in Chat
    /// (`chatFirst`), a new chat with `agent` in their last workspace; for anyone else, or with no
    /// last workspace of the person signed in or no agent, a shell on this Mac in `home`.
    public func likeFront(chatFirst: Bool, agent: AgentStart?, hostNames: Set<String>, isFolder: (String) -> Bool, home: String) -> Opening {
        guard let pane = focusedPane else {
            guard chatFirst, let place = lastWorkspace(for: person), let agent else { return .terminal(.thisMac(folder: home), agent: nil) }
            return .newChat(place, agent: agent)
        }
        if pane.converses, let agent = pane.agent { return .newChat(pane.place, agent: agent) }
        return .terminal(placeForSplit(hostNames: hostNames, isFolder: isFolder, home: home), agent: pane.agent)
    }

    /// The panes and dividers of `tab` (the selected one unless named) in `size`, rounded to
    /// `scale`'s pixels; a zoomed pane alone, filling the tab.
    public func frames(of tab: TabID? = nil, in size: CGSize, scale: Double) -> Frames {
        guard let tab = tabs.first(where: { $0.id == tab ?? selected }) else { return Frames() }
        let room = CGRect(origin: .zero, size: size)
        if let zoomed = tab.zoomed { return Frames(panes: [zoomed: room], dividers: []) }
        return tab.layout.frames(in: room, scale: scale)
    }
}
