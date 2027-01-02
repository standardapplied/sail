import Foundation
import Observation
import SailAPI
import SailChat
import SailDesign
import SailSession
import SailVT

/// The person's Cloud terminals as a list shows them: each thread sandbox of theirs that is live or theirs to come back to
/// (``sandboxes``), and its sessions under it, read from `GET /v1/terminals` on first showing and again when the store says a sandbox or its terminal sessions changed
/// (`terminal.sessions.changed`, `computer.changed`, the stream back after a break), never on a timer. It names a session as every place
/// does (its title, else what it runs), carries what the host says the session asks of the person (WIRE.md 4t), and holds the person's
/// own writes over the read: a rename shows at once and is taken back, the refusal said, where the server refuses it; a session just
/// shown is not still asking.
///
/// A stopped sandbox that is listed is started from here, and any is kept or kept no longer (WIRE.md 4zza), one ask at a time each. What the server
/// answers is placed at the answer's cursor: a read from before it is not taken but asked again, so it takes nothing back, and a read
/// as late as it stands. Where a sandbox stands is only ever the server's word, never a guess of the time a start takes.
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

    /// What the person asks of a sandbox: started, kept (not stopped for being idle, nor deleted once its thread is done), or kept no
    /// longer.
    public enum Act: Equatable, Sendable {
        case start, keep, stopKeeping
    }

    /// An ask of a sandbox that did not take: which, and why, in the server's words with what to do where it says.
    public struct ActRefusal: Equatable, Sendable {
        public let act: Act
        public let problem: FieldProblem
    }

    /// The machine a sandbox is on: its name, and what it is.
    public struct Host: Equatable, Sendable {
        public let id: String
        public let name: String
        public let kind: Open<CompanyRunner.Kind>?
    }

    /// One thread sandbox: its thread, its title, its channel's name where the person's channels hold it, where it stands, whether it
    /// is kept, what it was made from and where it is, and its sessions (none while it does not run, or where it runs with no terminal
    /// open).
    public struct Group: Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let channel: String?
        public let channelID: String
        public var rows: [Row]
        /// The thread's state as a sub-head shows it; nil while quiet or not known.
        public let status: Status?
        /// Where the sandbox stands; one of a word this app does not know is listed all the same.
        public let sandbox: Open<ChannelThread.Computer.State>
        public let kept: Bool
        /// The name of the template it was made from.
        public let template: String?
        public let host: Host?
        /// The ask of it on its way: every other waits.
        public let busy: Act?
        /// The person's last ask of it that did not take, until they ask another, let it go, or it is seen done after all.
        public let refusal: ActRefusal?

        /// Where it stands, in words, while it does not run: "Stopped", "Starting…".
        public var standing: String? {
            CloudTerminalsWords.standing(sandbox, starting: busy == .start)
        }

        /// What it was made from and where it is, "acme · This server", a part not known left out; nil where neither is.
        public var place: String? {
            CloudTerminalsWords.place(template: template, host: host?.name)
        }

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
    /// What the person may do: nothing is offered of a sandbox until it says they may write, as the server refuses who may not.
    @ObservationIgnored public var standing: @MainActor () -> AgentsStanding = { AgentsStanding(nil) }
    /// The list was drawn again (read, or a title or an ask sent or answered).
    @ObservationIgnored public var onChange: @MainActor () -> Void = {}

    /// The last read's sandboxes and the cursor it was read at, nil where the stream broke since, as the server may count from anew;
    /// by row, the title sent and not yet answered, and the title the
    /// server answered with the newest read asked when it did, which stands over every read asked before it. One count numbers
    /// every read, rename and ask, and the newest rename of each row.
    @ObservationIgnored private var listed: (at: SailAPI.Cursor?, computers: [ThreadTerminals])?
    @ObservationIgnored private var sent: [String: String?] = [:]
    @ObservationIgnored private var answered: [String: (title: String?, read: Int)] = [:]
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var renames: [String: Int] = [:]
    /// By thread, the ask of its sandbox on its way, and the last that did not take.
    @ObservationIgnored private var asks: [String: (act: Act, number: Int)] = [:]
    @ObservationIgnored private var refusals: [String: ActRefusal] = [:]
    /// The latest cursor an ask was answered at: a read from before it does not show what that ask did.
    @ObservationIgnored private var answeredAt: SailAPI.Cursor?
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

    /// The list's sections: every sandbox that runs or is on its way to (starting, or standing by a word this app does not know), that
    /// is kept, that has a session, or that the person asks something of now or was last refused. One that does not run (stopped,
    /// failed, none) and is none of those is not listed: every thread an agent ran leaves one, and nothing is to be done with it
    /// here. Those kept come first, then those with a session open, then the rest; each in the server's own order (running,
    /// starting, then stopped, the latest to change first).
    public var sandboxes: [Group] {
        guard case let .listed(groups) = state else { return [] }
        return groups
    }

    /// The sandboxes that list a session.
    public var groups: [Group] {
        sandboxes.filter { !$0.rows.isEmpty }
    }

    /// Every running sandbox, with or without a session: where a new one may be started.
    public var computers: [Group] {
        sandboxes.filter { $0.sandbox == .known(.running) || !$0.rows.isEmpty }
    }

    /// Every row, in the list's order.
    public var rows: [Row] {
        groups.flatMap(\.rows)
    }

    /// Row `id`, as listed now.
    public func row(_ id: String) -> Row? {
        sandboxes.lazy.flatMap(\.rows).first { $0.id == id }
    }

    /// The group of thread `thread`, as listed now.
    public func group(_ thread: String) -> Group? {
        sandboxes.first { $0.id == thread }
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
            (asks, refusals, answeredAt) = ([:], [:], nil)
            state = .signedOut
            return nil
        }
        if listed == nil { state = .loading }
        let read = reads
        return Task { [weak self] in
            let answer: Result<(Terminals, SailAPI.Cursor), SailError>
            do throws(SailError) {
                answer = .success(try await client.read(.terminals))
            } catch {
                answer = .failure(error)
            }
            await self?.take(answer, read: read)?.value
        }
    }

    /// What the store told: a sandbox changed (started, stopped or kept, from any device), its terminal sessions, or the connection (signed in
    /// or out, or the stream back after a break, which may have missed a change), read again; the person's channels read, the heads
    /// said again.
    @discardableResult
    public func told(_ changed: SessionStore.Changed) -> Task<Void, Never>? {
        if changed.contains(.connection) {
            listed?.at = nil
            answeredAt = nil
        }
        if !changed.isDisjoint(with: Self.kinds) { return refresh() }
        if changed.contains(.me) { draw() }
        return nil
    }

    /// The kinds of change that list the Cloud's terminals again, and the one that says their heads.
    public static let kinds: SessionStore.Changed = [.computers, .terminals, .connection]

    /// Read `read`'s answer taken; or, where an ask was answered at a later cursor, let go and the read asked in its place, which goes
    /// after that answer and so shows it.
    private func take(_ answer: Result<(Terminals, SailAPI.Cursor), SailError>, read: Int) -> Task<Void, Never>? {
        guard read == reads else { return nil }
        switch answer {
        case let .success((terminals, at)):
            let overtaken = answeredAt.map { at < $0 } ?? false
            answeredAt = nil
            if overtaken { return refresh() }
            listed = (at, terminals.terminals)
            answered = answered.filter { $0.value.read >= read }
            running = running.filter { $0.value.read >= read }
            draw()
        case let .failure(error):
            listed = nil
            state = ChatWords.refusal(error).map(State.failed) ?? .signedOut
        }
        return nil
    }

    private func draw() {
        guard let listed else { return }
        let held = Dictionary(listed.computers.map { ($0.threadID, $0) }, uniquingKeysWith: { first, _ in first })
        refusals = refusals.filter { thread, refusal in held[thread].map { !Self.isDone(refusal.act, $0) } ?? false }
        let shown = listed.computers.filter(lists)
        let kept = shown.filter(\.kept), others = shown.filter { !$0.kept }
        state = .listed((kept + others.filter { !$0.sessions.isEmpty } + others.filter(\.sessions.isEmpty)).map(group))
        onChange()
    }

    /// Whether `computer` is listed (``sandboxes``).
    private func lists(_ computer: ThreadTerminals) -> Bool {
        switch computer.computer.state {
        case .known(.running), .known(.starting), .unknown: true
        case .known(.stopped), .known(.failed), .known(.none):
            computer.kept || !computer.sessions.isEmpty || asks[computer.threadID] != nil || refusals[computer.threadID] != nil
        }
    }

    private func group(_ computer: ThreadTerminals) -> Group {
        Group(
            id: computer.threadID, title: ThreadWords.title(computer.title), channel: channelName(computer.channelID),
            channelID: computer.channelID, rows: Self.numbered(computer.sessions.map { row($0, of: computer) }),
            status: Self.status(computer.threadState), sandbox: computer.computer.state, kept: computer.kept, template: computer.templateName,
            host: computer.runnerID.flatMap { id in computer.runnerName.map { Host(id: id, name: $0, kind: computer.runnerKind) } },
            busy: asks[computer.threadID]?.act, refusal: refusals[computer.threadID]
        )
    }

    /// The Mac's naming of terminals nobody named (`LocalTerminals.rows`): each by its folder's name where its shell reported one, else
    /// by what it runs, and numbered after the first of the same words in its sandbox ("Shell", "Shell 2"). The first is the oldest, so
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
    /// or the words it is said by) names nothing and sends nothing: `shown`, where the list says it by other words than its
    /// ``Row/title`` (the Mac numbers no two alike).
    @discardableResult
    public func rename(_ id: String, to typed: String, shown: String? = nil) -> Task<Void, Never>? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String? = trimmed.isEmpty ? nil : trimmed
        guard let row = row(id), title != row.given, trimmed != shown ?? row.title, let client = reach() else { return nil }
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

    // MARK: Starting and keeping

    /// What the person may ask of thread `thread`'s sandbox as it stands: Start while it is stopped, and Keep sandbox, or Stop keeping
    /// where it is kept. Each is its thread's owner's, whose sandboxes alone are listed, while they may write at all; none is offered
    /// otherwise.
    public func acts(of thread: String) -> [Act] {
        let standing = standing()
        guard standing.writes, standing.unread == nil, let group = group(thread) else { return [] }
        return (group.sandbox == .known(.stopped) ? [.start] : []) + [group.kept ? .stopKeeping : .keep]
    }

    /// Starts thread `thread`'s stopped sandbox; `runner` names the machine it is on, as the server never moves one.
    @discardableResult
    public func start(thread: String, on runner: String? = nil) -> Task<Void, Never>? {
        ask(.start, of: thread) { client async throws(SailError) in
            let (started, at) = try await client.read(try .startComputer(thread, on: runner))
            return Answered(state: started.computer.state, kept: started.computer.keepAlive == true, at: at)
        }
    }

    /// Keeps thread `thread`'s sandbox: it is not stopped for being idle, nor deleted once its thread is done.
    @discardableResult
    public func keep(thread: String) -> Task<Void, Never>? {
        ask(.keep, of: thread) { client async throws(SailError) in try await Self.keeps(thread, true, client) }
    }

    /// Keeps thread `thread`'s sandbox no longer.
    @discardableResult
    public func stopKeeping(thread: String) -> Task<Void, Never>? {
        ask(.stopKeeping, of: thread) { client async throws(SailError) in try await Self.keeps(thread, false, client) }
    }

    /// Lets go of what is said of the ask of thread `thread`'s sandbox that did not take.
    public func dismissRefusal(thread: String) {
        guard refusals.removeValue(forKey: thread) != nil else { return }
        draw()
    }

    /// A sandbox as an ask's answer says it is, and the cursor that is true at.
    private struct Answered {
        let state: Open<ChannelThread.Computer.State>
        let kept: Bool
        let at: SailAPI.Cursor
    }

    private static func keeps(_ thread: String, _ kept: Bool, _ client: SailClient) async throws(SailError) -> Answered {
        let (computer, at) = try await client.read(try .keepComputer(thread, kept))
        return Answered(state: computer.state, kept: computer.keepAlive == true, at: at)
    }

    /// `act` asked of thread `thread`'s sandbox by `send`, where it is offered and no other ask of it is on its way.
    private func ask(_ act: Act, of thread: String, _ send: @escaping @MainActor (SailClient) async throws(SailError) -> Answered) -> Task<Void, Never>? {
        guard asks[thread] == nil, acts(of: thread).contains(act), let client = reach() else { return nil }
        asked += 1
        let number = asked
        asks[thread] = (act, number)
        refusals[thread] = nil
        draw()
        return Task { [weak self] in
            let answer: Result<Answered, SailError>
            do throws(SailError) {
                answer = .success(try await send(client))
            } catch {
                answer = .failure(error)
            }
            self?.land(answer, of: thread, number: number)
        }
    }

    /// Ask `number` of thread `thread`'s sandbox answered: what it says of the sandbox placed, unless the list was read as late, or why
    /// it did not take kept. One whose asker signed out since says nothing.
    private func land(_ answer: Result<Answered, SailError>, of thread: String, number: Int) {
        guard let ask = asks[thread], ask.number == number else { return }
        asks[thread] = nil
        switch answer {
        case let .success(said):
            answeredAt = max(answeredAt ?? said.at, said.at)
            if listed?.at.map({ said.at > $0 }) ?? true { place(said, of: thread) }
        case let .failure(error):
            if let words = ChatWords.refusal(error) { refusals[thread] = ActRefusal(act: ask.act, problem: FieldProblem(words, of: error)) }
        }
        draw()
    }

    /// Thread `thread`'s sandbox listed as `said`, where the server lists it as it stands now: ahead of every other of its rank, being
    /// the last to change as far as the list says, which carries no time of a change. One that stands as it did stays where it is.
    private func place(_ said: Answered, of thread: String) {
        guard let index = listed?.computers.firstIndex(where: { $0.threadID == thread }), var computer = listed?.computers[index],
              computer.computer.state != said.state || computer.kept != said.kept else { return }
        listed?.computers.remove(at: index)
        computer.computer = ThreadSessions.Computer(state: said.state)
        computer.kept = said.kept
        let rank = Self.rank(computer), others = listed?.computers ?? []
        listed?.computers.insert(computer, at: others.firstIndex { rank <= Self.rank($0) } ?? others.count)
    }

    /// Where the server lists a sandbox, before when it last changed (`TerminalListings`): the kept first, then by how it stands.
    private static func rank(_ computer: ThreadTerminals) -> (Int, Int) {
        let stands = switch computer.computer.state {
        case .known(.running): 0
        case .known(.starting): 1
        default: 2
        }
        return (computer.kept ? 0 : 1, stands)
    }

    /// Whether `computer` stands as `act` asked: an ask whose answer was lost may have been taken.
    private static func isDone(_ act: Act, _ computer: ThreadTerminals) -> Bool {
        switch act {
        case .start: [.known(.starting), .known(.running)].contains(computer.computer.state)
        case .keep: computer.kept
        case .stopKeeping: !computer.kept
        }
    }

    // MARK: Closing

    /// Row `id` ended by this client: gone from the list now, and read again to be sure.
    public func ended(_ id: String) {
        let (thread, session) = Self.split(id)
        if let index = listed?.computers.firstIndex(where: { $0.threadID == thread }) {
            listed?.computers[index].sessions.removeAll { $0.name == session }
        }
        draw()
        refresh()
    }

    private static func split(_ id: String) -> (thread: String, session: String) {
        let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
        return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
    }
}
