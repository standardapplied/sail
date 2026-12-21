import Foundation
import Observation
import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailSession
import SailTerminal

/// Terminals' side panel's rows (DESIGN-SYSTEM.md section 4), in two sections the person folds, kept folded on this Mac: This Mac
/// and its terminals, fed from their change path (``TerminalsView``); then the Cloud: each running thread computer of the person's
/// under its own quiet head and its sessions under it, read from
/// `GET /v1/terminals` on entering Terminals and again when the stream tells a computer or its terminal sessions changed (a session
/// opened, ended or titled, `terminal.sessions.changed`), never on a timer. The one row chosen is the one whose terminal the main
/// surface shows, one of this Mac's or a Cloud session, which opens in place. A row is renamed
/// in place: one of this Mac's by a name kept on this Mac, a Cloud session by its title on the server, shown at once and taken back,
/// the refusal said, where the server refuses it.
@Observable
@MainActor
package final class TerminalsPanelModel {
    /// A Cloud session's row: its thread and channel, its session, the title its owner gave it (nil for none), the words it is said
    /// by (its title, else what it runs), whether another client holds it, and the mark of what runs in it: the program its host
    /// reports in front, else what it was launched as (its harness's).
    package struct CloudRow: Equatable, Identifiable, Sendable {
        package let thread: String
        package let channel: String
        package let session: String
        package let given: String?
        package let title: String
        package let elsewhere: Bool
        package var program = ProgramMark.shell

        package var id: String {
            "\(thread)/\(session)"
        }

        /// What its row says after its title: Open elsewhere while another client holds it, else nothing. A renamed row does not
        /// add what it runs: its glyph is a terminal's, and its title is the one its owner chose to know it by.
        package var detail: String? {
            elsewhere ? ThreadWords.openElsewhere : nil
        }

        /// The session as the window's place holds it.
        package var place: CloudSession {
            CloudSession(thread: thread, channel: channel, session: session)
        }
    }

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

    /// What This Mac's `+` offers in its menu: a terminal where the chosen one is (⌘T), or one in a folder the person chooses.
    package enum NewItem: String, CaseIterable, Sendable {
        case terminal = "panel.terminals.new", inFolder = "panel.terminals.new-in-folder"
    }

    /// The panel's two sections, each folded by its head.
    package enum Section: String, CaseIterable, Sendable {
        case mac, cloud
    }

    /// One running Cloud thread computer: its thread, its title, its channel's name where the person's channels hold it, and its
    /// sessions.
    package struct CloudGroup: Equatable, Identifiable, Sendable {
        package let id: String
        package let title: String
        package let channel: String?
        /// Its channel's id.
        package let channelID: String
        package let rows: [CloudRow]
        /// The thread's state as its sub-head shows it, the kit's state glyph; nil while quiet or not known.
        package var status: Status? = nil

        /// Its channel as a person reads it, "# app"; nil where it is not known.
        package var channelSaid: String? {
            channel.map { "# \($0)" }
        }

        /// The whole of what it is, its head, tooltip and VoiceOver: "# app › Fix the flaky upload test".
        package var said: String {
            channelSaid.map { "\($0) \(ShellWords.between) \(title)" } ?? title
        }
    }

    /// How the Cloud's terminals stand: no one signed in, being read the first time, read, or why the read failed.
    package enum Cloud: Equatable, Sendable {
        case signedOut, loading, listed([CloudGroup]), failed(String)
    }

    /// A rename the server refused: the row, and why, in its words.
    package struct Refused: Equatable, Sendable {
        package let row: String
        package let why: String
    }

    package private(set) var mac = ""
    package private(set) var rows: [LocalTerminals.Row] = []
    /// The row whose terminal the main surface shows: one of this Mac's, by its session, or a Cloud row, by its ``CloudRow/id``.
    package private(set) var chosen: String?
    /// The sections folded, kept on this Mac.
    package private(set) var folded: Set<Section>
    /// How many times the list was given the keys (``takeKeys()``): each time its list takes them.
    package private(set) var keysAsked = 0
    package private(set) var cloud = Cloud.signedOut
    /// The row whose title is being typed over, by its id: a terminal's session, or a Cloud row's ``CloudRow/id``.
    package private(set) var renaming: String?
    package private(set) var refused: Refused?
    /// Why the folder last chosen for a new terminal made none, said under This Mac's rows until a terminal is next asked for.
    package private(set) var macNote: String?

    /// Which terminals want the person (``TerminalAlerts``), which each row reads as it is drawn.
    @ObservationIgnored package var alerts: TerminalAlerts?

    /// Why the terminal of row `id` wants the person (a terminal's session, or a Cloud row's ``CloudRow/id``); nil while it does not.
    package func wants(_ id: String) -> TerminalAttention? {
        alerts?.attentions[id]
    }

    /// A terminal's row chosen, and whether by the arrow keys, which leave the keys with the list.
    @ObservationIgnored var onChoose: @MainActor (String, _ byKeys: Bool) -> Void = { _, _ in }
    @ObservationIgnored var onClose: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var onNewTerminal: @MainActor () -> Void = {}
    /// New terminal in folder…: the system's folder chooser, then a terminal opened in the folder chosen.
    @ObservationIgnored var onNewTerminalInFolder: @MainActor () -> Void = {}
    /// New terminal in a Cloud thread, on its sub-head: a new session opened in that thread's computer, shown in place.
    @ObservationIgnored var onNewSession: @MainActor (CloudGroup) -> Void = { _ in }
    /// A row's terminal split, from its menu: that terminal chosen first, then the same command as ⌘D and ⇧⌘D.
    @ObservationIgnored var onSplit: @MainActor (String, SplitLayout.Axis) -> Void = { _, _ in }
    /// One of this Mac's terminals named by the person.
    @ObservationIgnored var onRename: @MainActor (String, String) -> Void = { _, _ in }
    /// A Cloud row chosen: its session opened in the main surface, and whether by the arrow keys, which leave the keys with the list.
    @ObservationIgnored var onOpen: @MainActor (CloudRow, _ byKeys: Bool) -> Void = { _, _ in }
    /// The Cloud's rows drawn again (read, or a title sent or answered): the main surface's Cloud session told its computer and its
    /// words as they are now.
    @ObservationIgnored var onCloudChanged: @MainActor () -> Void = {}
    /// The API as the person signed in now, nil while no one is or Sail does not ask the server.
    @ObservationIgnored package var reach: @MainActor () -> SailClient? = { nil }
    /// A channel's name, where the person's channels hold it.
    @ObservationIgnored package var channelName: @MainActor (String) -> String? = { _ in nil }

    /// The last read's computers and the read that answered them; by row, the title sent and not yet answered, and the title the
    /// server answered with the newest read asked when it did, which stands over every read asked before it. One count numbers
    /// every read and rename asked, and the newest rename of each row.
    @ObservationIgnored private var listed: (read: Int, computers: [ThreadTerminals])?
    @ObservationIgnored private var sent: [String: String?] = [:]
    @ObservationIgnored private var answered: [String: (title: String?, read: Int)] = [:]
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var renames: [String: Int] = [:]
    /// By row, the program an attached pane's host reported in front (nil: the shell) and the count when it did, which stands over
    /// every read asked before it.
    @ObservationIgnored private var running: [String: (program: ForegroundProgram?, read: Int)] = [:]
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
    }

    /// Section `section` folded or opened, as its head's disclosure says; kept on this Mac.
    package func fold(_ section: Section) {
        if folded.contains(section) { folded.remove(section) } else { folded.insert(section) }
        defaults.set(Section.allCases.filter(folded.contains).map(\.rawValue), forKey: Self.foldedKey)
    }

    /// Each row the keys walk by its words, which typing chooses by.
    package var titles: [String: String] {
        let cloudRows: [CloudRow] = if case let .listed(groups) = cloud { groups.flatMap(\.rows) } else { [] }
        return Dictionary(rows.map { ($0.session, $0.title) } + cloudRows.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }

    /// Escape in the list: the keys given back to the terminal shown.
    @ObservationIgnored var onLeave: @MainActor () -> Void = {}

    /// The rows the arrow keys walk, in order: those of each section not folded.
    package var walked: [String] {
        let cloudRows: [String] = if case let .listed(groups) = cloud { groups.flatMap(\.rows).map(\.id) } else { [] }
        return (folded.contains(.mac) ? [] : rows.map(\.session)) + (folded.contains(.cloud) ? [] : cloudRows)
    }

    /// Row `id` reached by the arrow keys: its terminal shown, the keys left with the list.
    package func walk(to id: String) {
        if rows.contains(where: { $0.session == id }) {
            onChoose(id, true)
        } else if let row = cloudRow(id) {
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

    /// The Cloud's terminals read again: signed out, none, and said so; the first read says it loads, a later one keeps the rows
    /// until it answers. Only the newest read's answer is taken.
    @discardableResult
    package func refresh() -> Task<Void, Never>? {
        asked += 1
        reads = asked
        guard let client = reach() else {
            (listed, sent, answered, renames, refused, renaming, cloud) = (nil, [:], [:], [:], nil, nil, .signedOut)
            running = [:]
            return nil
        }
        if listed == nil { cloud = .loading }
        let read = reads
        return Task { [weak self] in
            let answer: Result<Terminals, SailError>
            do throws(SailError) {
                answer = .success(try await client.send(.terminals))
            } catch {
                answer = .failure(error)
            }
            self?.take(answer, read: read)
        }
    }

    /// What the store told while Terminals shows: a computer changed (one that stops lists no sessions, whose ends no hook may
    /// tell), its terminal sessions, or the connection (signed in or out, or the stream back after a break, which may have missed a
    /// change), read again; the person's channels read, the heads said again.
    @discardableResult
    package func told(_ changed: SessionStore.Changed) -> Task<Void, Never>? {
        if !changed.isDisjoint(with: [.computers, .terminals, .connection]) { return refresh() }
        if changed.contains(.me) { draw() }
        return nil
    }

    private func take(_ answer: Result<Terminals, SailError>, read: Int) {
        guard read == reads else { return }
        switch answer {
        case let .success(terminals):
            listed = (read, terminals.terminals)
            answered = answered.filter { $0.value.read >= read }
            running = running.filter { $0.value.read >= read }
            draw()
        case let .failure(error):
            listed = nil
            cloud = ChatWords.refusal(error).map(Cloud.failed) ?? .signedOut
        }
    }

    /// The Cloud's rows as read, each title sent and not yet answered shown in place of the one read; a computer with no session
    /// lists nothing.
    private func draw() {
        guard let listed else { return }
        cloud = .listed(listed.computers.filter { !$0.sessions.isEmpty }.map { computer in
            CloudGroup(id: computer.threadID, title: ThreadWords.title(computer.title), channel: channelName(computer.channelID), channelID: computer.channelID, rows: computer.sessions.map { session in
                let id = "\(computer.threadID)/\(session.name)"
                let given = sent.keys.contains(id) ? sent[id] ?? nil : answered[id].map(\.title) ?? session.title
                return CloudRow(
                    thread: computer.threadID, channel: computer.channelID, session: session.name, given: given,
                    title: given ?? ThreadWords.runs(session), elsewhere: session.attached - (heldHere(computer.threadID, session.name) ? 1 : 0) > 0,
                    program: ProgramMark.of(program: running[id].map(\.program) ?? session.program, harness: session.agent?.harness)
                )
            }, status: Self.status(computer.threadState))
        })
        onCloudChanged()
    }

    /// An attached pane's host reported the program in front of Cloud session `session` of thread `thread` (SAILPT10 `Program`;
    /// two empty names, the shell): its row shows it at once, over every read asked before now.
    package func ran(_ argv0: String, _ argv1: String, thread: String, session: String) {
        running["\(thread)/\(session)"] = (argv0.isEmpty ? nil : ForegroundProgram(argv0: argv0, argv1: argv1), asked)
        draw()
    }

    /// This app's own hold on the Cloud's sessions changed (a pane attached, borrowed, let go): the rows drawn again where one would
    /// now say Open elsewhere differently, so a session only this app shows never says it is open elsewhere.
    package func heldChanged() {
        guard let listed, case let .listed(groups) = cloud else { return }
        let changed = listed.computers.contains { computer in
            computer.sessions.contains { session in
                let elsewhere = session.attached - (heldHere(computer.threadID, session.name) ? 1 : 0) > 0
                return groups.lazy.flatMap(\.rows).first { $0.thread == computer.threadID && $0.session == session.name }.map { $0.elsewhere != elsewhere } ?? false
            }
        }
        if changed { draw() }
    }

    /// A thread's state as `GET /v1/terminals` sends it (`thread_state`, I21), as its sub-head shows it: the state glyph a thread's
    /// row shows for the same state; none while quiet, or for a state this app does not know.
    package static func status(_ state: Open<ThreadTerminals.State>?) -> Status? {
        guard case let .known(state)? = state else { return nil }
        return switch state {
        case .working: Status(ThreadState.working, stage: nil)
        case .needsYou: Status(ThreadState.needsYou, stage: nil)
        case .paused: Status(ThreadState.paused, stage: nil)
        case .waiting: Status(.waiting, said: TerminalsWords.waiting)
        case .done: Status(TaskStage.done)
        case .quiet: nil
        }
    }

    /// What the main surface's header says of Cloud row `id`: its channel (`# app`, where known), its thread, its title and its
    /// program's mark; nil while it is not listed.
    package func words(of id: String) -> CloudWords? {
        guard case let .listed(groups) = cloud else { return nil }
        for group in groups {
            if let row = group.rows.first(where: { $0.id == id }) { return CloudWords(channel: group.channelSaid, thread: group.title, session: row.title, program: row.program) }
        }
        return nil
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
        chosen.flatMap { id in rows.contains { $0.session == id } || cloudRow(id) != nil ? id : nil }
    }

    /// Whether row `id` is drawn chosen: only the row whose terminal the main surface shows.
    package func isChosen(_ id: String) -> Bool {
        id == chosen
    }

    /// Whether this app shows Cloud session `session` of thread `thread` now, which the host counts attached: it is open elsewhere
    /// only where more than that holds it.
    @ObservationIgnored var heldHere: @MainActor (_ thread: String, _ session: String) -> Bool = { _, _ in false }

    /// The Cloud row `id`, as listed now.
    package func cloudRow(_ id: String) -> CloudRow? {
        guard case let .listed(groups) = cloud else { return nil }
        return groups.lazy.flatMap(\.rows).first { $0.id == id }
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
        } else if let row = cloudRow(id) {
            pressed = id
            onOpen(row, false)
        }
    }

    /// Row `id`'s title turned into a field holding it: its row's menu, a double-click on it or on the header's title, File ▸ Rename Terminal, F2 on the chosen terminal.
    package func beginRename(_ id: String) {
        refused = nil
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
        let title: String? = trimmed.isEmpty ? nil : trimmed
        guard let row = cloudRow(id), title != row.given, trimmed != row.title, let client = reach() else { return nil }
        sent[id] = .some(title)
        draw()
        asked += 1
        let rename = asked
        renames[id] = rename
        return Task { [weak self] in
            let answer: Result<SessionTitled, SailError>
            do throws(SailError) {
                answer = .success(try await client.send(try .titleSession(row.session, thread: row.thread, title: title)))
            } catch {
                answer = .failure(error)
            }
            self?.renamed(row, answer, rename: rename)
        }
    }

    /// Row `row`'s title answered: the server's taken as the session's over every read asked before now, or, refused, the one read
    /// shown again and why said. A rename the person made after it owns the row.
    private func renamed(_ row: CloudRow, _ answer: Result<SessionTitled, SailError>, rename: Int) {
        guard renames[row.id] == rename else { return }
        sent[row.id] = nil
        switch answer {
        case let .success(titled):
            answered[row.id] = (titled.title, asked)
        case let .failure(error):
            refused = Refused(row: row.id, why: ChatWords.refusal(error) ?? error.description)
        }
        draw()
    }
}

extension LocalTerminals.Row: Identifiable {
    package var id: String {
        session
    }
}
