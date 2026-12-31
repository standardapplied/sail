import Foundation
import Observation
import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailSession
import SailTerminal

/// Terminals' side panel's rows (DESIGN-SYSTEM.md section 4), in two sections the person folds, kept folded on this Mac: This Mac
/// and its terminals, fed from their change path (``TerminalsView``); then the Cloud, each thread sandbox of the person's under its
/// own quiet head and its sessions under it, which the kit's one list holds for both apps (``cloud``, ``CloudTerminalsModel``): what
/// is read, in what order, what may be asked of a sandbox and what came of it are its. This model adds what a side panel has: the one
/// row chosen, whose terminal the main surface shows, one of this Mac's or a Cloud session, which opens in place; the row renamed in
/// place, one of this Mac's by a name kept on this Mac, a Cloud session by its title on the server; what a row and a head offer; and
/// the way to a new workspace.
@Observable
@MainActor
package final class TerminalsPanelModel {
    /// What the main surface's header says of a Cloud session: its channel (`# app`, where known), its thread, its title and the
    /// mark of what it was launched as.
    package struct CloudWords: Equatable, Sendable {
        package let channel: String?
        package let thread: String
        package let session: String
        package let program: ProgramMark
    }

    /// What a row's right-click menu offers: Rename, and for one of this Mac's, Split Right, Split Down and Close.
    package enum RowItem: String, Sendable {
        case rename, splitRight, splitDown, close
    }

    /// What a Cloud sandbox's head offers in its right-click menu.
    package enum HeadItem: String, Sendable {
        case start = "head.start", newSession = "head.new-session", keep = "head.keep", stopKeeping = "head.stop-keeping", openThread = "head.open-thread"
    }

    /// What a Cloud sandbox's head shows at its end under the pointer, in place of how it stands: Start while it is stopped; `+`, a
    /// new session, while it runs.
    package enum HeadAction: Equatable, Sendable {
        case start, newSession
    }

    /// What This Mac's `+` offers in its menu: a terminal where the chosen one is (⌘T), or one in a folder the person chooses.
    package enum NewItem: String, CaseIterable, Sendable {
        case terminal = "panel.terminals.new", inFolder = "panel.terminals.new-in-folder"
    }

    /// The panel's two sections, each folded by its head.
    package enum Section: String, CaseIterable, Sendable {
        case mac, cloud
    }

    package private(set) var mac = ""
    package private(set) var rows: [LocalTerminals.Row] = []
    /// The row whose terminal the main surface shows: one of this Mac's, by its session, or a Cloud row, by its id.
    package private(set) var chosen: String?
    /// The sections folded, kept on this Mac.
    package private(set) var folded: Set<Section>
    /// How many times the list was given the keys (``takeKeys()``): each time its list takes them.
    package private(set) var keysAsked = 0
    /// The row whose title is being typed over, by its id: a terminal's session, or a Cloud row's id.
    package private(set) var renaming: String?
    /// Why the folder last chosen for a new terminal made none, said under This Mac's rows until a terminal is next asked for.
    package private(set) var macNote: String?

    /// What the person may do: a sandbox is started or kept, and a workspace made, only by who may write.
    package var standing = AgentsStanding(nil)
    /// Why no workspace can be made now, where the person may make one: the tooltip of the Cloud head's `+`, off then.
    package var newWorkspaceOff: String? = PanelWords.notReached

    /// The Cloud's sandboxes and their sessions, the kit's list.
    package let cloud = CloudTerminalsModel()

    /// Which terminals want the person (``TerminalAlerts``), which each row reads as it is drawn.
    @ObservationIgnored package var alerts: TerminalAlerts?

    /// Why the terminal of row `id` wants the person (a terminal's session, or a Cloud row's id); nil while it does not.
    package func wants(_ id: String) -> TerminalAttention? {
        alerts?.attentions[id]
    }

    /// A terminal's row chosen, and whether by the arrow keys, which leave the keys with the list.
    @ObservationIgnored var onChoose: @MainActor (String, _ byKeys: Bool) -> Void = { _, _ in }
    @ObservationIgnored var onClose: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var onNewTerminal: @MainActor () -> Void = {}
    /// New terminal in folder…: the system's folder chooser, then a terminal opened in the folder chosen.
    @ObservationIgnored var onNewTerminalInFolder: @MainActor () -> Void = {}
    /// New workspace, on the Cloud's head: the form asked for on its sheet.
    @ObservationIgnored var onNewWorkspace: @MainActor () -> Void = {}
    /// Open thread, on a Cloud sandbox's head: its thread opened in Home.
    @ObservationIgnored var onOpenThread: @MainActor (CloudTerminalsModel.Group) -> Void = { _ in }
    /// New terminal in a Cloud thread, on its sub-head: a new session opened in that thread's sandbox, shown in place.
    @ObservationIgnored var onNewSession: @MainActor (CloudTerminalsModel.Group) -> Void = { _ in }
    /// A row's terminal split, from its menu: that terminal chosen first, then the same command as ⌘D and ⇧⌘D.
    @ObservationIgnored var onSplit: @MainActor (String, SplitLayout.Axis) -> Void = { _, _ in }
    /// One of this Mac's terminals named by the person.
    @ObservationIgnored var onRename: @MainActor (String, String) -> Void = { _, _ in }
    /// A Cloud row chosen: its session opened in the main surface, and whether by the arrow keys, which leave the keys with the list.
    @ObservationIgnored var onOpen: @MainActor (CloudTerminalsModel.Row, _ byKeys: Bool) -> Void = { _, _ in }
    /// The row a run of clicks began on, which its second click renames.
    @ObservationIgnored private var pressed: String?

    /// Terminals entered by the person with no terminal to take them: its list takes the keys.
    package func takeKeys() {
        keysAsked += 1
    }

    /// Where the folded sections are kept on this Mac.
    package static let foldedKey = "terminals.folded"
    @ObservationIgnored private let defaults: UserDefaults

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        folded = Set((defaults.stringArray(forKey: Self.foldedKey) ?? []).compactMap(Section.init))
        cloud.standing = { [weak self] in self?.standing ?? AgentsStanding(nil) }
    }

    /// Section `section` folded or opened, as its head's disclosure says; kept on this Mac.
    package func fold(_ section: Section) {
        if folded.contains(section) { folded.remove(section) } else { folded.insert(section) }
        defaults.set(Section.allCases.filter(folded.contains).map(\.rawValue), forKey: Self.foldedKey)
    }

    /// Each row the keys walk by its words, which typing chooses by.
    package var titles: [String: String] {
        Dictionary(rows.map { ($0.session, $0.title) } + cloud.rows.map { ($0.id, $0.listedTitle) }, uniquingKeysWith: { first, _ in first })
    }

    /// Escape in the list: the keys given back to the terminal shown.
    @ObservationIgnored var onLeave: @MainActor () -> Void = {}

    /// The rows the arrow keys walk, in order: those of each section not folded.
    package var walked: [String] {
        (folded.contains(.mac) ? [] : rows.map(\.session)) + (folded.contains(.cloud) ? [] : cloud.rows.map(\.id))
    }

    /// Row `id` reached by the arrow keys: its terminal shown, the keys left with the list.
    package func walk(to id: String) {
        if rows.contains(where: { $0.session == id }) {
            onChoose(id, true)
        } else if let row = cloud.row(id) {
            onOpen(row, true)
        }
    }

    package func show(mac: String, _ rows: [LocalTerminals.Row], chosen: String?, note: String? = nil) {
        self.mac = mac
        self.rows = rows
        self.chosen = chosen
        macNote = note
    }

    /// The menu This Mac's `+` opens: New terminal, its key said, then New terminal in folder…, which has none.
    package var newMenu: [MenuItem] {
        [
            .row(MenuChoice(NewItem.terminal.rawValue, TerminalsWords.newTerminal, shortcut: Keys.said(.newTerminal))),
            .row(MenuChoice(NewItem.inFolder.rawValue, TerminalsWords.newTerminalInFolder)),
        ]
    }

    /// An item of This Mac's `+` menu chosen.
    package func new(_ item: NewItem) {
        switch item {
        case .terminal: onNewTerminal()
        case .inFolder: onNewTerminalInFolder()
        }
    }

    /// The Cloud's terminals read again (``CloudTerminalsModel/refresh()``); signed out, a rename under way goes with its row.
    @discardableResult
    package func refresh() -> Task<Void, Never>? {
        let read = cloud.refresh()
        letGoSignedOut()
        return read
    }

    /// What the store told while Terminals shows (``CloudTerminalsModel/told(_:)``); signed out, a rename under way goes with its row.
    @discardableResult
    package func told(_ changed: SessionStore.Changed) -> Task<Void, Never>? {
        let read = cloud.told(changed)
        if !changed.isDisjoint(with: CloudTerminalsModel.kinds) { letGoSignedOut() }
        return read
    }

    private func letGoSignedOut() {
        if cloud.state == .signedOut { renaming = nil }
    }

    /// What the main surface's header says of Cloud row `id`: its channel (`# app`, where known), its thread, its title and its
    /// program's mark; nil while it is not listed.
    package func words(of id: String) -> CloudWords? {
        guard let row = cloud.row(id), let group = cloud.group(row.thread) else { return nil }
        return CloudWords(channel: group.channelSaid, thread: group.title, session: row.listedTitle, program: row.program)
    }

    /// What the head of Cloud sandbox `group` shows at its end under the pointer; nil where nothing can be asked of it as it stands,
    /// or while something is: how it stands then stays, `Starting…` once it was started.
    package func action(of group: CloudTerminalsModel.Group) -> HeadAction? {
        if group.takesSession { return .newSession }
        return group.busy == nil && cloud.acts(of: group.id).contains(.start) ? .start : nil
    }

    /// The right-click menu of Cloud sandbox `group`'s head: Start while it is stopped, or New session while it runs; under a
    /// separator, Keep sandbox or Stop keeping, as the kit offers them, and Open thread. While one is asked of it every other waits.
    package func menu(of group: CloudTerminalsModel.Group) -> [MenuItem] {
        let acts = cloud.acts(of: group.id)
        let waits = group.busy.map { $0 == .start ? CloudTerminalsWords.starting : PanelWords.waitingForServer }
        let act = { (item: HeadItem, act: CloudTerminalsModel.Act) -> [MenuItem] in
            acts.contains(act) ? [.row(MenuChoice(item.rawValue, CloudTerminalsWords.said(act), offBecause: waits))] : []
        }
        let first = act(.start, .start) + (group.takesSession ? [.row(MenuChoice(HeadItem.newSession.rawValue, TerminalsWords.newSessionItem))] : [])
        return first + (first.isEmpty ? [] : [.separator]) + act(.keep, .keep) + act(.stopKeeping, .stopKeeping)
            + [.row(MenuChoice(HeadItem.openThread.rawValue, TerminalsWords.openThread))]
    }

    /// An item of Cloud sandbox `group`'s head chosen, by its menu, its action or VoiceOver.
    package func act(_ item: HeadItem, on group: CloudTerminalsModel.Group) {
        switch item {
        case .start: cloud.start(thread: group.id)
        case .newSession: onNewSession(group)
        case .keep: cloud.keep(thread: group.id)
        case .stopKeeping: cloud.stopKeeping(thread: group.id)
        case .openThread: onOpenThread(group)
        }
    }

    /// Whether the Cloud's head offers New workspace: to who may write.
    package var offersWorkspaces: Bool {
        standing.writes && standing.unread == nil
    }

    /// Row `id`'s right-click menu: Rename for every row; for one of this Mac's then, under a separator, Split Right and Split Down,
    /// and, under another, Close. A split chooses its row first, so its key is said whichever row it is; Rename (F2) and Close (⌘W) act on the
    /// chosen row, so theirs are said only on that row's menu.
    package func menu(_ id: String) -> [MenuItem] {
        let own = id == chosen
        let rename = MenuItem.row(MenuChoice(RowItem.rename.rawValue, TerminalsWords.rename, icon: .symbol(.pencil), shortcut: own ? Keys.said(.rename, in: [.list]) : nil))
        guard rows.contains(where: { $0.session == id }) else { return [rename] }
        return [
            rename, .separator,
            .row(MenuChoice(RowItem.splitRight.rawValue, TerminalsWords.splitRight, icon: .symbol(.splitRight), shortcut: Keys.said(.splitRight, in: [.terminals]))),
            .row(MenuChoice(RowItem.splitDown.rawValue, TerminalsWords.splitDown, icon: .symbol(.splitDown), shortcut: Keys.said(.splitDown, in: [.terminals]))),
            .separator,
            .row(MenuChoice(RowItem.close.rawValue, TerminalsWords.close, icon: .symbol(.close), shortcut: own ? Keys.said(.closeTab) : nil)),
        ]
    }

    /// An item of row `id`'s menu chosen.
    package func act(_ item: RowItem, on id: String) {
        switch item {
        case .rename: beginRename(id)
        case .splitRight, .splitDown:
            if rows.contains(where: { $0.session == id }) { onSplit(id, item == .splitRight ? .sideBySide : .stacked) }
        case .close: if rows.contains(where: { $0.session == id }) { onClose(id) }
        }
    }

    /// The row whose terminal shows, where its row can be renamed (one of this Mac's, or a Cloud session the listing holds): what
    /// File ▸ Rename Terminal and a double-click on the header's title rename.
    package var renamable: String? {
        chosen.flatMap { id in rows.contains { $0.session == id } || cloud.row(id) != nil ? id : nil }
    }

    /// Whether row `id` is drawn chosen: only the row whose terminal the main surface shows.
    package func isChosen(_ id: String) -> Bool {
        id == chosen
    }

    /// Row `id` clicked, the `count`th click of a run: the first acts at once, as every single click does (its terminal shown in
    /// the main surface, given the keys); a double-click renames only the row its first click was on.
    package func clicked(_ id: String, count: Int) {
        if count >= 2 {
            if id == pressed { beginRename(id) }
            return
        }
        if rows.contains(where: { $0.session == id }) {
            pressed = id
            onChoose(id, false)
        } else if let row = cloud.row(id) {
            pressed = id
            onOpen(row, false)
        }
    }

    /// Row `id`'s title turned into a field holding it: its row's menu, a double-click on it or on the header's title, File ▸ Rename Terminal, F2 on the chosen terminal.
    package func beginRename(_ id: String) {
        cloud.dismissRefusal()
        renaming = id
    }

    /// Row `id`'s rename ended: `typed` kept by Return or the keys going elsewhere, nil for Escape, which keeps the title. Kept,
    /// the spaces round it are left out and nothing clears the name given. One of this Mac's is named at once; a Cloud session's
    /// title shows at once and is sent, the read's taken back and the refusal said where the server refuses it. The title its row
    /// shows, kept as it stands (the keys went elsewhere with nothing typed), names nothing and sends nothing: the words a row is
    /// said by where it has no name (its folder and number, what it runs) never become its name.
    @discardableResult
    package func endRename(_ id: String, typed: String?) -> Task<Void, Never>? {
        guard renaming == id else { return nil }
        renaming = nil
        guard let typed else { return nil }
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let own = rows.first(where: { $0.session == id }) {
            if trimmed != own.title { onRename(id, typed) }
            return nil
        }
        guard trimmed != cloud.row(id)?.listedTitle else { return nil }
        return cloud.rename(id, to: typed)
    }
}

extension CloudTerminalsModel.Row {
    /// The session as the window's place holds it.
    package var place: CloudSession {
        CloudSession(thread: thread, channel: channel, session: session)
    }

    /// Its title as this Mac lists it: the one its owner gave it, else what it runs, two of the same words not numbered.
    package var listedTitle: String {
        given ?? runs
    }

    /// What its row says after its title: Open elsewhere while another client holds it, else nothing. A renamed row does not add
    /// what it runs: its glyph is a terminal's, and its title is the one its owner chose to know it by.
    package var listedDetail: String? {
        elsewhere ? ThreadWords.openElsewhere : nil
    }
}

extension CloudTerminalsModel.Group {
    /// What its head says at its end: that it is kept, where it is, and how it stands while it does not run ("Kept · Stopped");
    /// nil for one that only runs.
    package var stands: String? {
        let said = [kept ? CloudTerminalsWords.kept : nil, standing].compactMap(\.self)
        return said.isEmpty ? nil : said.joined(separator: FoundationWords.between)
    }

    /// Whether a new session opens in it now: it runs, or it lists one.
    package var takesSession: Bool {
        sandbox == .known(.running) || !rows.isEmpty
    }
}

extension LocalTerminals.Row: Identifiable {
    package var id: String {
        session
    }
}
