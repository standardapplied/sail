import Foundation
import Observation
import SailAPI
import SailChat
import SailDesign
import SailSession
import SailVT

/// The person's Cloud terminals as a list shows them: each running thread computer of theirs, and its sessions under it, read from
/// `GET /v1/terminals` on first showing and again when the store says a computer or its terminal sessions changed (`terminal.sessions.changed`,
/// `computer.changed`, the stream back after a break), never on a timer. It names a session as every place does (its title, else what it
/// runs), carries what the host says the session asks of the person (WIRE.md 4t), and holds the person's own writes over the read: a
/// rename shows at once and is taken back, the refusal said, where the server refuses it; a session just shown is not still asking.
///
/// It lists only the Cloud: a platform with a terminal of its own beside (the Mac's This Mac) keeps those rows itself. It holds no
/// terminal and opens none; what attaches a row is the screen's.
@MainActor @Observable
public final class CloudTerminalsModel {
    /// What a session asks of its person, the strongest first by how a row draws it.
    public struct Wants: Equatable, Sendable {
        /// How a row marks it: a program blocked or a notification asks something (the one strong mark), a failure is danger, done is
        /// a quiet mark, and a bell is the faintest.
        public enum Mark: Equatable, Sendable {
            case needsYou, failed, done, bell
        }

        public let reason: TerminalAttention.Reason
        public let at: Date

        public init(reason: TerminalAttention.Reason, at: Date) {
            self.reason = reason
            self.at = at
        }

        /// What its row says, as the Mac says it: what the program needs, that it finished or failed, a notification's own title.
        public var said: String {
            TerminalAttention(reason, since: .now).said
        }

        public var mark: Mark {
            switch reason {
            case .bell: .bell
            case .notification, .blocked: .needsYou
            case .done: .done
            case .failed: .failed
            }
        }

        /// Whether it wants the person: a bell, a notification, a program blocked or one that failed; not one that only finished.
        public var wantsYou: Bool {
            mark != .done
        }

        /// The host's `attention`, its words made plain; nil for a kind this app does not know.
        init?(_ wire: SessionAttention) {
            let line = { (text: String?) in TerminalAttention.plain(text ?? "", most: TerminalAttention.noticeWords) }
            guard case let .known(kind) = wire.kind else { return nil }
            switch kind {
            case .bell: reason = .bell
            case .notification: reason = .notification(title: line(wire.title), body: line(wire.body))
            case .done: reason = .done(line(wire.body))
            case .error: reason = .failed(line(wire.body))
            case .blocked:
                let need: ProgramState.Need? = switch wire.why {
                case .known(.permission)?: .permission
                case .known(.question)?: .question
                case .known(.auth)?: .auth
                default: nil
                }
                reason = .blocked(need, line(wire.body))
            }
            at = wire.at
        }
    }

    /// A session's row: its thread and channel, its session, the title its owner gave it (nil for none), the words it is said by (its
    /// title, else what it runs), whether another client holds it, the mark of what runs in it, what it asks of the person, and the
    /// folder its shell last reported.
    public struct Row: Equatable, Identifiable, Sendable {
        public let thread: String
        public let channel: String
        public let session: String
        public let given: String?
        public internal(set) var title: String
        public let runs: String
        public let elsewhere: Bool
        public let createdAt: Date
        public var program = ProgramMark.shell
        public var wants: Wants?
        public var folder: String?

        public var id: String {
            CloudTerminalsModel.id(thread: thread, session: session)
        }

        /// The words an unnamed row is said by before it is numbered: its folder's name, else what it runs.
        var named: String {
            folder.flatMap { $0.isEmpty ? nil : $0 } ?? runs
        }

        /// What a row says after its title: Open elsewhere while another client holds it; else, for one its owner named, the folder
        /// it is in, else what runs; for an unnamed one, what runs where its title is its folder's name.
        public var detail: String? {
            if elsewhere { return ThreadWords.openElsewhere }
            if given != nil { return folder.flatMap { $0.isEmpty ? nil : $0 } ?? runs }
            return folder.flatMap { $0.isEmpty ? nil : runs }
        }
    }

    /// One running thread computer: its thread, its title, its channel's name where the person's channels hold it, and its sessions
    /// (none, for a computer that runs with no terminal open: where a new session may be started).
    public struct Group: Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let channel: String?
        public let channelID: String
        public var rows: [Row]
        /// The thread's state as a sub-head shows it; nil while quiet or not known.
        public let status: Status?

        /// Its channel as a person reads it, "# app"; nil where it is not known.
        public var channelSaid: String? {
            channel.map { "# \($0)" }
        }

        /// The whole of what it is, for VoiceOver: "# app › Fix the flaky upload test".
        public var said: String {
            channelSaid.map { "\($0) › \(title)" } ?? title
        }
    }

    /// How the Cloud's terminals stand: no one signed in, being read the first time, read, or why the read failed.
    public enum State: Equatable, Sendable {
        case signedOut, loading, listed([Group]), failed(String)
    }

    /// A rename the server refused: the row, and why, in its words.
    public struct Refused: Equatable, Sendable {
        public let row: String
        public let why: String
    }

    public private(set) var state = State.signedOut
    public private(set) var refused: Refused?

    /// The API as the person signed in now, nil while no one is.
    @ObservationIgnored public var reach: @MainActor () -> SailClient? = { nil }
    /// A channel's name, where the person's channels hold it.
    @ObservationIgnored public var channelName: @MainActor (String) -> String? = { _ in nil }
    /// Whether this client holds session `session` of thread `thread` attached now, which the host counts: it is open elsewhere only
    /// where more than that holds it.
    @ObservationIgnored public var heldHere: @MainActor (_ thread: String, _ session: String) -> Bool = { _, _ in false }
    /// The list was drawn again (read, or a title sent or answered).
    @ObservationIgnored public var onChange: @MainActor () -> Void = {}

    /// The last read's computers and the read that answered them; by row, the title sent and not yet answered, and the title the
    /// server answered with the newest read asked when it did, which stands over every read asked before it. One count numbers
    /// every read and rename asked, and the newest rename of each row.
    @ObservationIgnored private var listed: (read: Int, computers: [ThreadTerminals])?
    @ObservationIgnored private var sent: [String: String?] = [:]
    @ObservationIgnored private var answered: [String: (title: String?, read: Int)] = [:]
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var renames: [String: Int] = [:]
    /// By row, the program an attached session's host reported in front (nil: the shell) and the count when it did.
    @ObservationIgnored private var running: [String: (program: ForegroundProgram?, read: Int)] = [:]
    /// By row, the folder an attached session's shell reported.
    @ObservationIgnored private var folders: [String: String] = [:]
    /// By row, when the person last saw it: what it asked before then it asks no longer, until it asks again.
    @ObservationIgnored private var seen: [String: Date] = [:]  // the host's time of what was seen

    public init() {}

    /// The id of session `session` of thread `thread`, as a list names a row.
    public nonisolated static func id(thread: String, session: String) -> String {
        CloudSessionID.make(thread: thread, session: session)
    }

    // MARK: What is listed

    /// The computers that list a session: the list's sections.
    public var groups: [Group] {
        guard case let .listed(groups) = state else { return [] }
        return groups.filter { !$0.rows.isEmpty }
    }

    /// Every running computer, with or without a session: where a new one may be started.
    public var computers: [Group] {
        guard case let .listed(groups) = state else { return [] }
        return groups
    }

    /// Every row, in the list's order.
    public var rows: [Row] {
        groups.flatMap(\.rows)
    }

    /// Row `id`, as listed now.
    public func row(_ id: String) -> Row? {
        guard case let .listed(groups) = state else { return nil }
        return groups.lazy.flatMap(\.rows).first { $0.id == id }
    }

    /// The group of thread `thread`, as listed now.
    public func group(_ thread: String) -> Group? {
        computers.first { $0.id == thread }
    }

    /// How many sessions want the person (a bell, a notification, a program blocked or failed): a drawer's count.
    public var wanting: Int {
        rows.filter { $0.wants?.wantsYou == true }.count
    }

    // MARK: Reading

    /// The Cloud's terminals read again: signed out, none, and said so; the first read says it loads, a later one keeps the rows until
    /// it answers. Only the newest read's answer is taken.
    @discardableResult
    public func refresh() -> Task<Void, Never>? {
        asked += 1
        reads = asked
        guard let client = reach() else {
            (listed, sent, answered, renames, refused, running, folders, seen) = (nil, [:], [:], [:], nil, [:], [:], [:])
            state = .signedOut
            return nil
        }
        if listed == nil { state = .loading }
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

    /// What the store told: a computer changed (one that stops lists no sessions), its terminal sessions, or the connection (signed in
    /// or out, or the stream back after a break, which may have missed a change), read again; the person's channels read, the heads
    /// said again.
    @discardableResult
    public func told(_ changed: SessionStore.Changed) -> Task<Void, Never>? {
        if !changed.isDisjoint(with: Self.kinds) { return refresh() }
        if changed.contains(.me) { draw() }
        return nil
    }

    /// The kinds of change that list the Cloud's terminals again, and the one that says their heads.
    public static let kinds: SessionStore.Changed = [.computers, .terminals, .connection]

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
            state = ChatWords.refusal(error).map(State.failed) ?? .signedOut
        }
    }

    private func draw() {
        guard let listed else { return }
        state = .listed(listed.computers.filter { Self.runs($0) }.map { computer in
            Group(
                id: computer.threadID, title: ThreadWords.title(computer.title), channel: channelName(computer.channelID),
                channelID: computer.channelID, rows: Self.numbered(computer.sessions.map { row($0, of: computer) }),
                status: Self.status(computer.threadState)
            )
        })
        onChange()
    }

    /// The Mac's naming of terminals nobody named (`LocalTerminals.rows`): each by its folder's name where its shell reported one, else
    /// by what it runs, and numbered after the first of the same words in its computer ("Shell", "Shell 2"). The first is the oldest, so
    /// a session opened later never renumbers those before it.
    static func numbered(_ rows: [Row]) -> [Row] {
        var rows = rows
        var seen: [String: Int] = [:]
        for index in rows.indices.sorted(by: { (rows[$0].createdAt, rows[$0].session) < (rows[$1].createdAt, rows[$1].session) }) where rows[index].given == nil {
            let base = rows[index].named
            seen[base, default: 0] += 1
            rows[index].title = seen[base] == 1 ? base : "\(base) \(seen[base] ?? 0)"
        }
        return rows
    }

    /// Whether a computer is a place for terminals: the host lists only running ones, and one it lists as anything else holds none.
    private static func runs(_ computer: ThreadTerminals) -> Bool {
        computer.computer.state == .known(.running) || !computer.sessions.isEmpty
    }

    private func row(_ session: ThreadSession, of computer: ThreadTerminals) -> Row {
        let id = Self.id(thread: computer.threadID, session: session.name)
        let given = sent.keys.contains(id) ? sent[id] ?? nil : answered[id].map(\.title) ?? session.title
        var wants = session.attention.flatMap(Wants.init)
        if let held = wants, let saw = seen[id], held.at <= saw { wants = nil }
        return Row(
            thread: computer.threadID, channel: computer.channelID, session: session.name, given: given, title: given ?? ThreadWords.runs(session),
            runs: ThreadWords.runs(session), elsewhere: session.attached - (heldHere(computer.threadID, session.name) ? 1 : 0) > 0,
            createdAt: session.createdAt, program: ProgramMark.of(program: running[id].map(\.program) ?? session.program, harness: session.agent?.harness),
            wants: wants, folder: folders[id]
        )
    }

    // MARK: What this client knows first

    /// Row `id` was shown to the person: what it asks now it asks no longer (the host clears it as the session is attached shown, and
    /// says so when the next read comes), until it asks again. What was seen is kept as the host's own time of it (`at`), so the
    /// host's clock is only ever compared with the host's, never with this device's.
    public func markSeen(_ id: String) {
        guard let held = row(id)?.wants else { return }
        seen[id] = held.at
        draw()
    }

    /// An attached session's host reported the program in front of session `session` of thread `thread` (two empty names, the shell):
    /// its row shows it at once, over every read asked before now.
    public func ran(_ argv0: String, _ argv1: String, thread: String, session: String) {
        running[Self.id(thread: thread, session: session)] = (argv0.isEmpty ? nil : ForegroundProgram(argv0: argv0, argv1: argv1), asked)
        draw()
    }

    /// An attached session's shell reported its folder, a path: its row says the folder's name.
    public func cwd(_ path: String, thread: String, session: String) {
        let name = path.split(separator: "/").last.map(String.init) ?? "/"
        let id = Self.id(thread: thread, session: session)
        guard folders[id] != name else { return }
        folders[id] = name
        draw()
    }

    /// This client's own hold on the sessions changed (one attached, borrowed, let go): the rows drawn again where one would now say
    /// Open elsewhere differently, so a session only this client shows never says it is open elsewhere.
    public func heldChanged() {
        guard let listed, case let .listed(groups) = state else { return }
        let changed = listed.computers.contains { computer in
            computer.sessions.contains { session in
                let elsewhere = session.attached - (heldHere(computer.threadID, session.name) ? 1 : 0) > 0
                return groups.lazy.flatMap(\.rows).first { $0.thread == computer.threadID && $0.session == session.name }.map { $0.elsewhere != elsewhere } ?? false
            }
        }
        if changed { draw() }
    }

    /// A thread's state as `GET /v1/terminals` sends it, as its head shows it; none while quiet, or for a state this app does not know.
    public static func status(_ state: Open<ThreadTerminals.State>?) -> Status? {
        guard case let .known(state)? = state else { return nil }
        return switch state {
        case .working: Status(ThreadState.working, stage: nil)
        case .needsYou: Status(ThreadState.needsYou, stage: nil)
        case .paused: Status(ThreadState.paused, stage: nil)
        case .waiting: Status(.waiting, said: "Waiting")
        case .done: Status(TaskStage.done)
        case .quiet: nil
        }
    }

    // MARK: Naming

    /// Row `id` titled `typed`, the spaces round it left out and none clearing the name given; nil sends nothing. The title shows at
    /// once and is sent; the read's is taken back, and why said, where the server refuses it. A title the row already shows (given,
    /// or the words it is said by) names nothing and sends nothing.
    @discardableResult
    public func rename(_ id: String, to typed: String) -> Task<Void, Never>? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String? = trimmed.isEmpty ? nil : trimmed
        guard let row = row(id), title != row.given, trimmed != row.title, let client = reach() else { return nil }
        refused = nil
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
    private func renamed(_ row: Row, _ answer: Result<SessionTitled, SailError>, rename: Int) {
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

    /// The refusal said, taken in.
    public func dismissRefusal() {
        refused = nil
    }

    // MARK: Closing

    /// Row `id` ended by this client: gone from the list now, and read again to be sure.
    public func ended(_ id: String) {
        guard let listed else { return }
        let (thread, session) = Self.split(id)
        self.listed = (listed.read, listed.computers.map { computer in
            guard computer.threadID == thread else { return computer }
            return ThreadTerminals(
                threadID: computer.threadID, channelID: computer.channelID, title: computer.title, threadState: computer.threadState,
                computer: computer.computer, sessions: computer.sessions.filter { $0.name != session }
            )
        })
        draw()
        refresh()
    }

    private static func split(_ id: String) -> (thread: String, session: String) {
        let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
        return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
    }
}
