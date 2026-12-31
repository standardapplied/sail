import Foundation
import SailAPI

/// The threads of the demo company's channels, which the recorded wire is too thin to show: one recorded thread answers every
/// channel. These are built from the same shapes the server sends (the wire's own `Codable` types, encoded as the server encodes
/// them), so the real store reads them as it reads the server's. What they add to the recording, and say so:
///
/// - Per channel, a handful of threads in the states a drawer is worth seeing in: working, needing the person, unread, done, quiet;
///   in the first channel 60, read in two pages, for scrolling and for Show more; one channel with none.
/// - A thread with two sub-threads (one working, one done), two agents, a queued agent and an open turn.
/// - A thread with an open approval asked of the person, and a thread whose agent works on a page past the first, which only the
///   active filter (`filter=active`) finds at once.
/// - Folded work under an agent's words, whose steps open from a page of tool calls.
/// - A routine's desk thread (`thread.routine`) in the first channel, woken on schedule and asking to start sub-threads, or at
///   rest after a quiet run, its ask answered (`-desk-quiet`, `-desk-idle`), with its latest run and its next, at 14:00 (WIRE.md
///   4zf, N3); at rest, it may fold six quiet checks before its wake, from five days back, and two since (`-desk-folded`, 4zh, O1); and a thread woken by an event, asking to post in another channel's thread, with the standing grant offered.
/// - The step each working agent is on (`turn.doing`, N1), and what each ask of the person asks and who asks it (`ask.summary`,
///   `ask.by`, N2).
/// - The working thread's sandbox running with files changed, and the newest file its done sub-thread made.
/// - A channel's members with two agents and the company's own Chief of Staff, whose desk wakes it next at 14:00, and Revenue Counsel,
///   which Sail's own runtime runs; the agents' list with the person signed in to Claude Code and out of Codex; and a thread's
///   messages, its sub-threads' and its notes of their start.
/// - A thread of the person's whose turn found their sign-in of Codex ended, and one of Ada's whose turn found hers of Claude Code
///   ended, each closing on the server's note of it (WIRE.md 4u, K2c).
///
/// A route not named here is answered as before (the goldens). The messages the person posts and the threads they start are answered
/// as the server answers them, with the new message or thread; a thread the person renames is answered, and held from then on, with
/// the title asked (WIRE.md 4zi), and a launch may hold one untitled from the first (`-rename-untitled`).
public struct DemoThreads: Sendable {
    /// The signed-in person is the recorded `me`'s (its person, named from `whoami`); the other person is the recorded channel's other member.
    static let me = "fde_00000000000000000000000000000002"
    static let bob = "fde_00000000000000000000000000000001"
    static let claude = "claude-code"
    static let codex = "codex"

    /// The demo thread ids a launch argument can name (`-place thread:ID`).
    public enum Known {
        public static let shipHeader = id(701)
        public static let release = id(702)
        public static let driveSteps = id(711)
        public static let designSpec = id(712)
        public static let chiefOfStaff = id(707)
        public static let outreach = id(706)
        /// A thread of the person's whose agent's turn found their sign-in of Codex ended; and one of Ada's whose turn found hers of
        /// Claude Code ended, which only she can mend.
        public static let signedOut = id(716), signedOutElsewhere = id(703)
        /// A thread of the person's, quiet, with no agent: one a launch may hold untitled (`-rename-untitled`).
        public static let launchChecklist = id(704)
        /// Quiet threads whose sandboxes the Terminals list.
        public static let backups = id(733), darkMode = id(742)
    }

    static func id(_ number: Int) -> String {
        "00000000-0000-7000-8000-" + String(format: "%012d", number)
    }

    private let company: DemoCompany
    private let now: @Sendable () -> Date
    private let seq: String
    /// The threads the person started since the demo began: the server holds them as it holds its own.
    private let started: [ChannelThread]
    /// The asks the person answered since the demo began, by their message ids.
    private let answered: Set<String>
    /// How many lines the long thread holds, none for no such thread (`-chat-lines`).
    private let chatLines: Int
    /// How many of ``streamWords`` the open turn of the first thread has said so far.
    private let streamed: Int
    /// The routine's desk is at rest after a quiet run, its ask answered (`-desk-quiet`, `-desk-idle`).
    private let deskAtRest: Bool
    /// The desk at rest folds quiet checks before its wake and since (`-desk-folded`).
    private let quietFolds: Bool
    /// The titles the person gave threads since the demo began, by thread: `""` for untitled.
    private let titles: [String: String]
    /// The tasks on the board, by thread (``DemoBoard``): none unless the launch asks for a board.
    private let tasks: [String: ChannelThread.BoardTask]
    /// The threads the person marked done (true) or open again (false) since the demo began.
    private let dones: [String: Bool]

    init(
        company: DemoCompany, seq: String, now: @escaping @Sendable () -> Date, started: [ChannelThread] = [], answered: Set<String> = [], chatLines: Int = 0, streamed: Int = 0,
        deskAtRest: Bool = false, quietFolds: Bool = false, titles: [String: String] = [:], tasks: [String: ChannelThread.BoardTask] = [:],
        dones: [String: Bool] = [:]
    ) {
        self.dones = dones
        self.titles = titles
        self.tasks = tasks
        self.quietFolds = quietFolds
        self.streamed = streamed
        self.deskAtRest = deskAtRest
        self.company = company
        self.seq = seq
        self.now = now
        self.started = started
        self.answered = answered
        self.chatLines = chatLines
    }

    /// What the first thread's agent says in its open turn when the demo streams (`-fake-stream`), a word at a time.
    static let streamWords = "Split right passes, Split down passes, and Close is the last one left to check, so I am running it on its own before I write the summary. Then the proof, the spec and the notes are next, each its own sub-thread, and I will say here when every one of them is done.".split(separator: " ").map { $0 + " " }

    /// The long thread, in the first channel, when the demo is asked for one.
    static let long = id(999)

    /// The ask message `request` answers (`POST …/messages/ID:answer`), with the thread it is in and the decision.
    func answering(_ request: HTTPRequest) -> (ask: String, thread: String, decision: String)? {
        let parts = request.path.split(separator: "?").first.map { $0.split(separator: "/").map(String.init) } ?? []
        guard request.method == .post, parts.count == 5, parts[1] == "threads", parts[3] == "messages", parts[4].hasSuffix(":answer"),
              let body = request.body, let sent = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        else { return nil }
        return (String(parts[4].dropLast(7)), parts[2], sent["decision"] as? String ?? "allow")
    }

    /// The thread `request` renames (`PATCH /v1/threads/{t}`), if it renames one the demo holds, and the title it asks: `""` for
    /// untitled, as the server holds a cleared or blank one.
    func renaming(_ request: HTTPRequest) -> (thread: String, title: String)? {
        let parts = request.path.split(separator: "?").first.map { $0.split(separator: "/").map(String.init) } ?? []
        guard request.method == .patch, parts.count == 3, parts[0] == "v1", parts[1] == "threads", thread(parts[2]) != nil, let body = request.body,
              let sent = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        else { return nil }
        let title = sent["title"] as? String ?? ""
        return (parts[2], title.allSatisfy(\.isWhitespace) ? "" : title)
    }

    /// The thread `request` marks done or open again, if it does, and which way.
    func marking(_ request: HTTPRequest) -> (thread: String, done: Bool)? {
        let parts = request.path.split(separator: "?").first.map { $0.split(separator: "/").map(String.init) } ?? []
        guard request.method == .post, parts.count == 3, parts[0] == "v1", parts[1] == "threads" else { return nil }
        for (action, done) in [(":done", true), (":reopen", false)] where parts[2].hasSuffix(action) {
            let id = String(parts[2].dropLast(action.count))
            return thread(id) == nil ? nil : (id, done)
        }
        return nil
    }

    /// The thread `request` starts, if it starts one: what the server would make of it. Answered by ``answer(_:)`` once the demo holds it.
    func starting(_ request: HTTPRequest) -> ChannelThread? {
        let parts = request.path.split(separator: "?").first.map { $0.split(separator: "/").map(String.init) } ?? []
        guard request.method == .post, parts.count == 4, parts[0] == "v1", parts[1] == "channels", parts[3] == "threads", let body = request.body,
              let sent = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], let text = sent["text"] as? String
        else { return nil }
        let number = 900 + started.count
        let title = (sent["title"] as? String) ?? String(text.prefix(40))
        let agents = (sent["mentions"] as? [String] ?? []).map { ChannelThread.Agent(id: $0, forPerson: Self.me, direct: .known(.owner), directEffective: .known(.owner)) }
        return ChannelThread(
            id: Self.id(number), clientID: (sent["client_id"] as? String).map(ClientID.init(rawValue:)), channelID: parts[2], title: title, visibility: .known(.channel),
            owner: Self.me, participants: [Self.me], last: .init(seq: 1, author: Self.me, text: text, at: now()), activity: 2_000 + started.count, lastReadSeq: 1,
            computer: .init(kind: .known(.none), state: .known(.none)), createdAt: now(), direct: .known(.owner), agent: agents.first, agents: agents.isEmpty ? nil : agents
        )
    }

    // MARK: Routing

    /// The answer to `request`, or nil where the goldens answer it.
    func answer(_ request: HTTPRequest) -> HTTPResponse? {
        if let asked = starting(request), let thread = started.first(where: { $0.clientID == asked.clientID }) ?? Optional(asked), let response = try? ok(thread.withChannel(unread: false), status: 201, later: true) { return response }
        let path = request.path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let parts = path[0].split(separator: "/").map(String.init)
        let query = path.count > 1 ? path[1] : ""
        if request.method == .get, parts == ["v1", "running"] { return try? ok(running(query: query)) }
        if request.method == .get, parts == ["v1", "threads"], query.contains("filter=unread") { return try? ok(unread(query: query)) }
        guard parts.count >= 3, parts[0] == "v1" else { return nil }
        do {
            switch (request.method, parts[1], parts.count) {
            case (.get, "channels", 4) where parts[3] == "threads": return try ok(channelThreads(parts[2], query: query))
            case (.get, "channels", 4) where parts[3] == "members": return try ok(MemberList(members: members(of: parts[2])))
            case (.get, "company", 3) where parts[2] == "agents": return try ok(companyAgents())
            case (.get, "channels", 4) where parts[3] == "candidates":
                return try ok(CandidateList(candidates: Self.candidates))
            case (.post, "channels", 4) where parts[3] == "members":
                guard let body = request.body, let sent = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], let id = sent["id"] as? String,
                      let person = Self.candidates.first(where: { $0.id == id })
                else { return nil }
                let member = Member(channelID: parts[2], kind: .known(.person), id: person.id, name: person.name, handle: person.handle, left: false)
                return try ok(member, status: 201, later: true)
            case (.get, "threads", 3):
                guard let thread = thread(parts[2]) else { return nil }
                return try ok(thread)
            case (.patch, "threads", 3):
                guard let thread = thread(parts[2]) else { return nil }
                return try ok(thread, later: true)
            case (.get, "threads", 4) where parts[3] == "messages":
                guard thread(parts[2]) != nil else { return nil }
                return try ok(MessagePage(messages: messages(of: parts[2]), lastReadSeq: thread(parts[2])?.lastReadSeq ?? 0))
            case (.get, "threads", 5) where parts[3] == "steps":
                guard thread(parts[2]) != nil else { return nil }
                return try page(Self.steps(of: parts[4]))
            case (.get, "threads", 4) where parts[3] == "children":
                let kids = all.filter { $0.parentThreadID == parts[2] }
                return try ok(ThreadPage(threads: kids))
            case (.post, "threads", 3) where parts[2].hasSuffix(":done") || parts[2].hasSuffix(":reopen"):
                guard let marked = marking(request), let thread = thread(marked.thread) else { return nil }
                return try ok(thread, later: true)
            case (.post, "threads", 3) where parts[2].hasSuffix(":read"):
                guard var thread = thread(String(parts[2].dropLast(5))) else { return nil }
                thread = thread.withRead(thread.last.seq)
                return try ok(thread, later: true)
            case (.post, "threads", 4) where parts[3] == "messages":
                return try post(request, thread: parts[2])
            case (.post, "threads", 5) where parts[4].hasSuffix(":answer"):
                return try answer(ask: String(parts[4].dropLast(7)), in: parts[2], request)
            default: return nil
            }
        } catch {
            return nil
        }
    }

    // MARK: Answers

    /// `value` as the server answers: its cursor is the one the store reads, or, for what a command made, later than any it holds.
    private func ok(_ value: some Encodable, status: Int = 200, later: Bool = false) throws -> HTTPResponse {
        let data = try Self.encoder.encode(value)
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CocoaError(.coderInvalidValue) }
        object["schema_version"] = 1
        return HTTPResponse(status: status, headers: ["content-type": "application/json", "seq": later ? String((Int(seq) ?? 0) + 1_000) : seq], body: try JSONSerialization.data(withJSONObject: object))
    }

    /// A page that is JSON already (`items` of the chat's own shapes), as the server answers it.
    private func page(_ object: [String: Any]) throws -> HTTPResponse {
        var object = object
        object["schema_version"] = 1
        return HTTPResponse(status: 200, headers: ["content-type": "application/json", "seq": seq], body: try JSONSerialization.data(withJSONObject: object))
    }

    /// The tool calls a `steps` message stands for, as its detail's page says them: a few reads and a command, one of them failed.
    static func steps(of message: String) -> [String: Any] {
        let reads = ["TerminalHeader.swift", "TerminalHeaderTests.swift", "SplitCommands.swift", "DESIGN-SYSTEM.md", "Symbols.swift"]
        var items: [[String: Any]] = []
        func tool(_ kind: String, _ words: String, _ detail: [String: Any], failed: Bool = false) {
            let id = "toolu-\(message)-\(items.count)"
            items.append(["type": "tool", "id": id, "kind": kind, "words": words, "detail": detail, "clipped": false, "seq": items.count + 1, "at": "2026-11-27T09:00:00.000Z"])
            items.append(["type": "tool_done", "id": id, "failed": failed, "clipped": false, "output": failed ? "1 failure" : "", "seq": items.count + 1, "at": "2026-11-27T09:00:00.000Z"])
        }
        for path in reads { tool("read", "Read", ["type": "read", "path": path, "clipped": false]) }
        tool("command", "Ran the terminal suites", ["type": "command", "line": "swift test --filter Terminal", "background": false, "clipped": false], failed: true)
        tool("command", "Ran them again", ["type": "command", "line": "swift test --filter Terminal", "background": false, "clipped": false])
        return ["items": items]
    }

    /// A page of `channel`'s threads, or with `filter=active` of those active for the person, as the server pages both (WIRE.md 4x).
    private func channelThreads(_ channel: String, query: String) throws -> ThreadPage {
        let active = query.split(separator: "&").contains("filter=active")
        let threads = all.filter { $0.channelID == channel && $0.parentThreadID == nil }.filter { thread in
            !active || thread.isUnread || thread.ask?.to == Self.me || thread.task?.waitsOn == Self.me || thread.turn != nil
        }
        let pageSize = 50
        let from = query.split(separator: "&").first { $0.hasPrefix("before=") }.flatMap { Int($0.dropFirst("before=".count)) } ?? 0
        let page = Array(threads.dropFirst(from).prefix(pageSize))
        return ThreadPage(threads: page, next: from + pageSize < threads.count ? String(from + pageSize) : nil)
    }

    /// A page of the threads at work across every channel (`GET /v1/running`, WIRE.md 4x): each whose agent's turn is open, the newest
    /// activity first, paged as a channel's threads are.
    private func running(query: String) -> ThreadPage {
        Self.page(all.filter { $0.turn != nil }, query: query)
    }

    /// The person's unread root threads across every channel (`GET /v1/threads?filter=unread`, WIRE.md 4zl): each with a message past
    /// their read mark, the newest activity first, paged as a channel's threads are.
    private func unread(query: String) -> ThreadPage {
        Self.page(all.filter { $0.parentThreadID == nil && $0.last.seq > ($0.lastReadSeq ?? 0) }, query: query)
    }

    /// `threads` the newest activity first, then by id, and the page of them after `before` in `query` (an offset, as the demo's
    /// tokens are), 50 a page.
    static func page(_ threads: [ChannelThread], query: String) -> ThreadPage {
        let sorted = threads.sorted { ($0.activity ?? 0, $1.id) > ($1.activity ?? 0, $0.id) }
        let pageSize = 50
        let from = query.split(separator: "&").first { $0.hasPrefix("before=") }.flatMap { Int($0.dropFirst("before=".count)) } ?? 0
        let page = Array(sorted.dropFirst(from).prefix(pageSize))
        return ThreadPage(threads: page, next: from + pageSize < sorted.count ? String(from + pageSize) : nil)
    }

    private func thread(_ id: String) -> ChannelThread? {
        all.first { $0.id == id }
    }

    /// The answer to an ask, as the server gives it: the answer's message in the thread, the ask now answered.
    private func answer(ask: String, in id: String, _ request: HTTPRequest) throws -> HTTPResponse? {
        guard let thread = thread(id) else { return nil }
        let sent = request.body.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        let decision = sent?["decision"] as? String ?? "allow"
        let message = ChannelMessage(
            id: "\(id).\(thread.last.seq + 1)", clientID: (sent?["client_id"] as? String).map(ClientID.init(rawValue:)), threadID: id, seq: thread.last.seq + 1, author: Self.me, at: now(), kind: .known(.answer),
            answer: .init(ask: ask, decision: .init(rawValue: decision)), event: 9_100
        )
        return try ok(Posted(message: message, channel: .init(id: thread.channelID, unread: false)), status: 201, later: true)
    }

    private func post(_ request: HTTPRequest, thread id: String) throws -> HTTPResponse? {
        guard let thread = thread(id), let body = request.body, let sent = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let text = sent["text"] as? String
        else { return nil }
        let message = ChannelMessage(
            id: "\(id).\(thread.last.seq + 1)", clientID: (sent["client_id"] as? String).map(ClientID.init(rawValue:)), threadID: id,
            seq: thread.last.seq + 1, author: Self.me, at: now(), kind: .known(.text), text: text, event: 9_000
        )
        return try ok(Posted(message: message, channel: .init(id: thread.channelID, unread: false)), status: 201, later: true)
    }

    // MARK: The company

    struct Posted: Encodable {
        let message: ChannelMessage
        let channel: ChannelThread.ChannelUnread
        func encode(to encoder: any Encoder) throws {
            try message.encode(to: encoder)
            var keys = encoder.container(keyedBy: Key.self)
            try keys.encode(channel, forKey: Key("channel"))
        }
        struct Key: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(_ name: String) { stringValue = name }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue _: Int) { nil }
        }
    }


    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        return encoder
    }()

    /// The people the first channels could still take: not among its members.
    static let candidates = [
        Candidate(id: "fde_00000000000000000000000000000003", name: "Grace Hopper", handle: "grace"),
        Candidate(id: "fde_00000000000000000000000000000004", name: "Linus Pauling", handle: "linus"),
    ]

    /// A channel's members as People and agents shows them (WIRE.md 4zh): Ada active eight minutes ago, Claude Code working in two
    /// threads, the Chief of Staff idle until its next check with its desk, and Eng Lead paused after its runs failed.
    func members(of channel: String) -> [Member] {
        let base = now()
        return [
            Member(channelID: channel, kind: .known(.person), id: Self.me, name: "Uday", handle: "uday", left: false, lastActiveAt: base),
            Member(channelID: channel, kind: .known(.person), id: Self.bob, name: "Ada Lovelace", handle: "ada", left: false, lastActiveAt: base.addingTimeInterval(-8 * 60)),
            Member(
                channelID: channel, kind: .known(.agent), id: Self.claude, name: "Claude Code", handle: "claude-code", left: false, forPerson: Self.me, harness: .known(.claudeCode),
                asksFirst: false, workingThreads: 2
            ),
            Member(channelID: channel, kind: .known(.agent), id: Self.codex, name: "Codex", handle: "codex", left: false, forPerson: Self.me, harness: .known(.codex), asksFirst: false),
            Member(
                channelID: channel, kind: .known(.companyAgent), id: Self.chief, name: "Chief of Staff", handle: "chief-of-staff", left: false, harness: .known(.claudeCode),
                asksFirst: true, status: .known(.idle), threadID: Known.chiefOfStaff, nextRunAt: Self.nextCheck(after: base)
            ),
            Member(
                channelID: channel, kind: .known(.companyAgent), id: Self.engLead, name: "Eng Lead", handle: "eng-lead", left: false, harness: .known(.claudeCode),
                asksFirst: true, status: .known(.paused), pausedReason: Self.engLeadPaused, consecutiveFailures: 3
            ),
            Member(channelID: channel, kind: .known(.companyAgent), id: Self.counsel, name: "Revenue Counsel", handle: "revenue-counsel", left: false, asksFirst: true, status: .known(.idle)),
        ]
    }

    /// The company's own agent the first channel keeps a desk for: its routine's id.
    static let chief = id(708)
    /// The company's own agent the server paused after its runs failed, which the Inbox asks to resume too; and why.
    static let engLead = "00000000-0000-7000-8000-000000000082", engLeadPaused = "It could not reach GitHub."
    /// The company's own agent Sail's runtime runs (`runtime_kind: "helios"`, no harness): it needs no one's sign-in.
    static let counsel = "00000000-0000-7000-8000-000000000083"

    /// The agents' list: the person signed in to Claude Code and out of Codex, and the Chief of Staff idle between its runs.
    func companyAgents() -> CompanyAgents {
        let channel = DemoCompany.recordedChannel
        return CompanyAgents(
            agents: [
                CompanyAgent(id: Self.claude, name: "Claude Code", harness: Self.claude, asksFirst: false, channels: [channel], signedIn: true, authSource: .known(.subscription)),
                CompanyAgent(id: Self.codex, name: "Codex", harness: Self.codex, asksFirst: false, channels: [channel], signedIn: false),
            ],
            companyAgents: [
                CompanyRoutineAgent(id: Self.chief, slug: "chief-of-staff", name: "Chief of Staff", channelID: channel, harness: Self.claude, status: .known(.idle), lastRunAt: now().addingTimeInterval(-60)),
                CompanyRoutineAgent(
                    id: Self.engLead, slug: "eng-lead", name: "Eng Lead", channelID: channel, harness: Self.claude, enabled: false, status: .known(.paused),
                    pausedReason: Self.engLeadPaused, consecutiveFailures: 3
                ),
                CompanyRoutineAgent(id: Self.counsel, slug: "revenue-counsel", name: "Revenue Counsel", channelID: channel, runtimeKind: "helios", status: .known(.idle)),
            ]
        )
    }

    /// Every thread of the company, newest activity first inside its channel.
    var all: [ChannelThread] {
        let me = Self.me, bob = Self.bob, claude = Self.claude, codex = Self.codex
        func id(_ number: Int) -> String { Self.id(number) }
        let app = DemoCompany.recordedChannel
        let infra = DemoCompany.id(0), design = DemoCompany.id(1), notes = DemoCompany.id(2), lab = DemoCompany.id(4)
        let base = now()
        var rows: [ChannelThread] = []
        var activity = 1_000
        func add(_ id: String, _ channel: String, _ title: String, minutes: Double, text: String, author: String = bob, read: Bool = true, extra: Spec = Spec()) {
            activity -= 1
            let at = base.addingTimeInterval(-minutes * 60)
            let agent = extra.agents.first.map { ChannelThread.Agent(id: $0, forPerson: me, direct: .known(.owner), directEffective: .known(.owner)) }
            rows.append(ChannelThread(
                id: id, channelID: channel, title: title, visibility: .known(.channel), owner: extra.owner ?? me, participants: [me, bob], last: .init(seq: extra.seq, author: author, text: text, at: at),
                activity: activity, lastReadSeq: read ? extra.seq : extra.seq - 1, computer: extra.computer, createdAt: at.addingTimeInterval(-3600),
                direct: .known(.owner), agent: agent, agents: extra.agents.isEmpty ? nil : extra.agents.map { ChannelThread.Agent(id: $0, forPerson: me, direct: .known(.owner), directEffective: .known(.owner)) },
                turn: extra.working.map { .init(turnID: "\(id).turn", agent: $0, since: at, doing: extra.doing, words: extra.words, nextIndex: streamed + 1) },
                ask: extra.ask.map { .init(message: "\(id).\(extra.seq)", to: $0, by: extra.agents.first, summary: extra.asks) }, done: extra.done ? true : nil,
                queue: extra.queue.map { [.init(agent: $0, message: "\(id).2", author: me, textPreview: "review the change", at: at)] },
                parentThreadID: extra.parent, spawnDepth: extra.parent == nil ? nil : 1, childrenCount: extra.children, childrenRunning: extra.running,
                routine: extra.desk, latestArtifact: extra.made
            ))
        }
        add(Known.shipHeader, app, "Ship terminal header", minutes: 2, text: "The header has the three icons now. I split the proof and the spec into two sub-threads.", author: claude,
            extra: Spec(
                seq: 5, agents: [claude, codex], working: claude, doing: "Running the terminal suites", words: "Running the terminal suites now. " + Self.streamWords.prefix(streamed).joined(),
                queue: codex, children: 2, running: 1, computer: .init(kind: .known(.workspace), state: .known(.running), since: base.addingTimeInterval(-3600), changedFiles: 3)
            ))
        add(Known.release, app, "Release 0.84.18", minutes: 9, text: "Release notes are ready. I need your approval to tag and publish.", author: claude, read: false,
            extra: Spec(seq: 3, agents: [claude], ask: me, asks: "Tag and publish 0.84.18"))
        add(Known.signedOut, app, "Flaky resize test", minutes: 55, text: Self.signedOut(Self.codex, in: "Uday"), author: codex, read: false, extra: Spec(agents: [codex]))
        let checked = base.addingTimeInterval(-25 * 60), next = Self.nextCheck(after: base)
        if deskAtRest {
            // Folded, its newest quiet checks came after its wake, three minutes ago: the latest half a minute ago.
            let quiet = quietFolds ? ChannelThread.Desk.QuietBefore(count: 2, since: base.addingTimeInterval(-60)) : nil
            add(Known.chiefOfStaff, app, "Chief of Staff", minutes: 1, text: "Not now", author: me, extra: Spec(
                seq: 5, agents: [claude],
                desk: .init(
                    id: Self.chief, slug: "chief-of-staff", name: "Chief of Staff", lastRun: .init(status: .known(.noop), at: quietFolds ? base.addingTimeInterval(-30) : checked),
                    nextRunAt: next, quietBefore: quiet
                )
            ))
        } else {
            add(Known.chiefOfStaff, app, "Chief of Staff", minutes: 1, text: "Start 3 sub-threads?", author: claude, read: false, extra: Spec(
                seq: 4, agents: [claude], ask: me, asks: "Start 3 sub-threads",
                desk: .init(id: Self.chief, slug: "chief-of-staff", name: "Chief of Staff", lastRun: .init(status: .known(.waitingApproval), at: checked), nextRunAt: next)
            ))
        }
        add(Known.signedOutElsewhere, app, "ZFS pool resize", minutes: 95, text: Self.signedOut(claude, in: "Ada Lovelace"), author: claude, extra: Spec(agents: [claude], owner: bob))
        add(Known.launchChecklist, app, "Launch checklist", minutes: 190, text: "Tests are green.", author: me)
        for number in 0 ..< 56 {
            add(id(800 + number), app, "Weekly sync notes, week \(56 - number)", minutes: 300 + Double(number) * 720, text: "Notes added to the doc.")
        }
        add(id(715), app, "Nightly perf sweep", minutes: 40, text: "Starting the sweep on the three boxes.", author: codex,
            extra: Spec(agents: [codex], working: codex, doing: "Comparing the sweep with last night's", words: "Comparing the sweep with last night's"))
        add(Known.driveSteps, app, "Drive steps", minutes: 6, text: "Running the terminal suites.", author: claude,
            extra: Spec(seq: 2, agents: [claude], working: claude, words: "Driving the steps", parent: Known.shipHeader))
        add(Known.designSpec, app, "Update the design spec", minutes: 30, text: "The spec now lists the three header icons.", author: codex,
            extra: Spec(seq: 2, agents: [codex], done: true, parent: Known.shipHeader, made: "spec.md"))
        add(id(731), infra, "Disk alerts on node 4", minutes: 4, text: "Looking at the smart data.", author: codex, extra: Spec(seq: 3, agents: [codex], working: codex, doing: "Reading the drive's health data", words: "Reading smart data"))
        add(id(732), infra, "Rotate the API keys", minutes: 55, text: "Keys rotated in staging.", read: false)
        add(Known.backups, infra, "Backups", minutes: 600, text: "Last night’s backup verified.")
        add(id(741), design, "Icon set review", minutes: 140, text: "Stroke weights match now.")
        add(Known.darkMode, design, "Dark mode tokens", minutes: 45, text: "Contrast checked on the panel.", read: false)
        add(id(751), notes, "0.84.18 notes", minutes: 300, text: "Draft is in the doc.")
        add(Known.outreach, notes, "Icon set sign-off", minutes: 3, text: "Reply in Icon set review?", author: claude, read: false, extra: Spec(seq: 3, agents: [claude], ask: me, asks: "Reply in Icon set review"))
        add(id(761), lab, "Paused experiment", minutes: 1500, text: "Waiting on the new rig.")
        // Each inbox item's thread, which says what its row says; an ask the person answered is answered in it.
        let channels = [DemoCompany.recordedChannel] + company.channels.indices.map { DemoCompany.id($0) }
        for (index, seed) in DemoInbox.threads.enumerated() {
            let asking = seed.options != nil && !seed.done && !answered.contains("\(seed.id).2")
            let closed = seed.options != nil && (seed.done || answered.contains("\(seed.id).2"))
            let last = closed ? 3 : 2
            let at = base.addingTimeInterval(-seed.minutesAgo * 60)
            let author = seed.kind == "mention" ? bob : claude
            rows.append(ChannelThread(
                id: seed.id, channelID: channels[min(seed.channel, channels.count - 1)], title: seed.title, visibility: .known(.channel), owner: me, participants: [me, bob],
                last: .init(seq: last, author: closed ? me : author, text: seed.text, at: at), activity: 500 - index, lastReadSeq: seed.unread ? last - 1 : last,
                computer: .init(kind: .known(.none), state: .known(.none)), createdAt: at.addingTimeInterval(-1800), direct: .known(.owner),
                agent: seed.kind == "mention" ? nil : ChannelThread.Agent(id: claude, forPerson: me, direct: .known(.owner), directEffective: .known(.owner)),
                agents: seed.kind == "mention" ? nil : [ChannelThread.Agent(id: claude, forPerson: me, direct: .known(.owner), directEffective: .known(.owner))],
                ask: asking ? .init(message: "\(seed.id).2", to: me) : nil, done: seed.done ? true : nil
            ))
        }
        if chatLines > 0 {
            let at = base.addingTimeInterval(-60)
            rows.insert(ChannelThread(
                id: Self.long, channelID: app, title: "Long conversation", visibility: .known(.channel), owner: me, participants: [me, bob], last: .init(seq: chatLines, author: bob, text: "Line \(chatLines).", at: at),
                activity: 2_500, lastReadSeq: chatLines, computer: .init(kind: .known(.none), state: .known(.none)), createdAt: at.addingTimeInterval(-86_400), direct: .known(.owner)
            ), at: 0)
        }
        let titled = (started.reversed() + rows).map { thread in (titles[thread.id].map(thread.titled) ?? thread).marked(dones[thread.id]) }
        return tasks.isEmpty ? titled : titled.map { thread in tasks[thread.id].map(thread.tasked) ?? thread }
    }

    /// The facts of a demo thread that vary.
    struct Spec {
        var seq = 2
        var agents: [String] = []
        var working: String?
        /// The step its agent's open turn is on.
        var doing: String?
        var words: String?
        var ask: String?
        /// What its ask of the person asks.
        var asks: String?
        var queue: String?
        var done = false
        var parent: String?
        var children: Int?
        var running: Int?
        /// The routine whose desk it is.
        var desk: ChannelThread.Desk?
        var computer = ChannelThread.Computer(kind: .known(.none), state: .known(.none))
        /// The newest file it made.
        var made: String?
        /// Whose thread it is, where it is not the person's.
        var owner: String?
    }

    /// The note a turn writes when it closed on its owner's sign-in of `harness` having ended, in the server's words for a person named
    /// `owner` (WIRE.md 4u, K2c; `wire-next/stream-message-added-signed-out`).
    static func signedOut(_ harness: String, in owner: String) -> String {
        "\(EnvironmentWords.agent(harness)) is not signed in in \(owner)'s sandbox. \(owner) signs in there in a terminal, and the next message here starts it."
    }

    /// When the routine's desk next checks: 14:00, today's while it is ahead, else tomorrow's.
    static func nextCheck(after now: Date, calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: now, matching: DateComponents(hour: 14, minute: 0), matchingPolicy: .nextTime)
    }

    /// A line of the long thread: of the kinds a conversation has, a heading, a list, code and a long paragraph among the plain ones.
    static func longLine(_ number: Int) -> String {
        switch number % 7 {
        case 0: "**Step \(number)**\n\n- read the log\n- compare it with the last run\n- say what changed"
        case 3: "It ran clean the second time, `\(number)` steps, no flakes; the first run failed on a stale cache, so I cleared it and ran everything again."
        case 5: "```\nswift test --filter Line\(number)\n```"
        default: "Line \(number)."
        }
    }

    /// The messages of an inbox item's thread: what was asked of the agent, then what the item says, which for an ask is its card.
    private func inbox(_ seed: DemoInbox.ThreadSeed, text: (Int, String, String, Double) -> ChannelMessage, at: (Double) -> Date) -> [ChannelMessage] {
        let first = text(1, Self.me, "\(MentionTokensDemo.token(Self.claude)) please look into: \(seed.title).", seed.minutesAgo + 30)
        guard seed.options != nil else {
            return [first, text(2, seed.kind == "mention" ? Self.bob : Self.claude, seed.text, seed.minutesAgo)]
        }
        let ask = "\(seed.id).2", settled = seed.done || answered.contains(ask)
        let request: JSONValue = .object([
            "type": .string("permission"), "kind": .string("command"), "id": .string("req-\(seed.id)"), "call": .string("toolu-\(seed.id)"),
            "words": .string(seed.text), "always": .array([]), "clipped": .bool(false),
            "detail": .object(["type": .string("command"), "line": .string(seed.text), "background": .bool(false), "clipped": .bool(false)]),
        ])
        let options = (seed.options ?? []).map { Open<ChatDecision>(rawValue: $0) }
        let answered = ChannelMessage.Ask.Answered(by: Self.me, decision: .known(.allow), answer: "\(seed.id).3")
        let card = ChannelMessage(
            id: ask, threadID: seed.id, seq: 2, author: Self.claude, at: at(seed.minutesAgo), kind: .known(.ask),
            ask: .init(to: Self.me, requestID: "req-\(seed.id)", question: seed.text, options: options, request: request, answered: settled ? answered : nil, approval: seed.approval),
            event: 2
        )
        guard settled else { return [first, card] }
        let reply = ChannelMessage(id: "\(seed.id).3", threadID: seed.id, seq: 3, author: Self.me, at: at(seed.minutesAgo - 1), kind: .known(.answer), answer: .init(ask: ask, decision: .known(.allow)), event: 3)
        return [first, card, reply]
    }

    func messages(of thread: String) -> [ChannelMessage] {
        let at = { (minutes: Double) in now().addingTimeInterval(-minutes * 60) }
        func text(_ seq: Int, _ author: String, _ words: String, _ minutes: Double, mentions: [String]? = nil) -> ChannelMessage {
            ChannelMessage(id: "\(thread).\(seq)", threadID: thread, seq: seq, author: author, at: at(minutes), kind: .known(.text), text: words, mentions: mentions, event: seq)
        }
        func spawned(_ seq: Int, _ child: String, _ title: String, _ agent: String, _ minutes: Double) -> ChannelMessage {
            ChannelMessage(
                id: "\(thread).\(seq)", threadID: thread, seq: seq, author: Self.claude, at: at(minutes), kind: .known(.note), text: "Started a sub-thread: \(title)",
                event: seq, spawned: .init(thread: child, title: title, agent: agent)
            )
        }
        func steps(_ seq: Int, count: Int, seconds: Int, _ minutes: Double) -> ChannelMessage {
            ChannelMessage(
                id: "\(thread).\(seq)", threadID: thread, seq: seq, author: Self.claude, at: at(minutes), kind: .known(.steps), steps: .init(count: count, seconds: seconds),
                billingSource: .known(.subscription), event: seq
            )
        }
        func woke(_ seq: Int, _ trigger: ChannelMessage.Woke.Trigger, _ label: String, _ minutes: Double, quiet: ChannelThread.Desk.QuietBefore? = nil) -> ChannelMessage {
            ChannelMessage(
                id: "\(thread).\(seq)", threadID: thread, seq: seq, author: Self.claude, at: at(minutes), kind: .known(.note), text: "Woke on \(trigger.rawValue), \(label)",
                event: seq, woke: .init(trigger: .known(trigger), label: label, quietBefore: quiet)
            )
        }
        func approval(_ seq: Int, _ approval: Approval, options: [ChatDecision], _ minutes: Double, answered: ChannelMessage.Ask.Answered? = nil) -> ChannelMessage {
            let words = approval.spawnPlan.map { "Approve spawning \($0.count) child threads?" } ?? "Approve outbound post: \(approval.text ?? "")"
            let request: JSONValue = .object([
                "type": .string("permission"), "kind": .string("other"), "id": .string("approval-\(thread)"), "call": .string(""), "words": .string(words),
                "always": .array([]), "clipped": .bool(false), "detail": .object(["type": .string("other"), "name": .string(approval.action.rawValue), "clipped": .bool(false)]),
            ])
            return ChannelMessage(
                id: "\(thread).\(seq)", threadID: thread, seq: seq, author: Self.claude, at: at(minutes), kind: .known(.ask),
                ask: .init(to: Self.me, requestID: "approval-\(thread)", question: words, options: options.map(Open.known), request: request, answered: answered, approval: approval),
                event: seq
            )
        }
        let notes = DemoCompany.id(2), design = DemoCompany.id(1)
        switch thread {
        case Known.shipHeader:
            return [
                text(1, Self.me, "\(MentionTokensDemo.token(Self.claude)) add Split right, Split down and Close to the terminal header.", 14, mentions: [Self.claude]),
                text(2, Self.claude, "The header has the three icons now. I split the proof and the spec into two sub-threads.", 12),
                steps(3, count: 7, seconds: 190, 12),
                spawned(4, Known.driveSteps, "Drive steps", Self.claude, 11),
                spawned(5, Known.designSpec, "Update the design spec", Self.codex, 10),
            ]
        case Known.chiefOfStaff:
            let plan = Approval(action: .known(.spawnPlan), agent: Self.claude, routineName: "Chief of Staff", spawnPlan: [
                .init(channelID: notes, channelName: "release-notes", title: "Answer the CTO questions", agent: Self.claude),
                .init(channelID: DemoCompany.recordedChannel, channelName: "app", title: "Test the insurance checks", agent: Self.codex),
                .init(channelID: design, channelName: "design", title: "Chase the October invoice", agent: Self.claude),
            ])
            let opened: [ChannelMessage] = [
                woke(1, .schedule, "weekdays 08:30", 3, quiet: deskAtRest && quietFolds ? .init(count: 6, since: at(5 * 24 * 60)) : nil),
                text(2, Self.claude, "Morning. The release notes have most of the fixes in. Two things could use you today, and one I can chase on my own.", 2),
                steps(3, count: 12, seconds: 40, 2),
            ]
            guard deskAtRest else { return opened + [approval(4, plan, options: [.allow, .deny], 1)] }
            let ask = "\(thread).4", reply = "\(thread).5"
            return opened + [
                approval(4, plan, options: [.allow, .deny], 1, answered: .init(by: Self.me, decision: .known(.deny), answer: reply)),
                ChannelMessage(id: reply, threadID: thread, seq: 5, author: Self.me, at: at(1), kind: .known(.answer), answer: .init(ask: ask, decision: .known(.deny)), event: 5),
            ]
        case Known.outreach:
            return [
                woke(1, .event, "a new reply in # design", 5),
                text(2, Self.claude, "Ada asked for a sign-off on the icon set. I drafted a reply for her thread.", 4),
                approval(3, Approval(
                    action: .known(.postMessage), agent: Self.claude, routineName: "Chief of Staff", targetChannelID: design, targetChannelName: "design",
                    targetThreadID: Self.id(741), targetThreadTitle: "Icon set review",
                    text: "Stroke weights match the spec now, and the dark set is in. Could you sign off on the icons before Friday’s build? I will tag the release once you do.",
                    alwaysAllowScope: .init(kind: "channel_outbound_post", channelID: design, channelName: "design")
                ), options: [.allow, .allowAlways, .deny], 3),
            ]
        case Known.release:
            let request: JSONValue = .object([
                "type": .string("permission"), "kind": .string("command"), "id": .string("req-demo-1"), "call": .string("toolu-demo-1"),
                "words": .string("Tag and publish 0.84.18"), "always": .array([]), "clipped": .bool(false),
                "detail": .object(["type": .string("command"), "line": .string("git tag v0.84.18 && git push origin v0.84.18"), "background": .bool(false), "clipped": .bool(false)]),
            ])
            return [
                text(1, Self.me, "\(MentionTokensDemo.token(Self.claude)) draft the release notes and get 0.84.18 ready to tag.", 40, mentions: [Self.claude]),
                text(2, Self.claude, "Release notes are ready. I need your approval to tag and publish.", 12),
                ChannelMessage(
                    id: "\(thread).3", threadID: thread, seq: 3, author: Self.claude, at: at(9), kind: .known(.ask),
                    ask: .init(to: Self.me, requestID: "req-demo-1", question: "Tag and publish 0.84.18", options: [.known(.allow), .known(.deny)], request: request), event: 3
                ),
            ]
        case Known.signedOut, Known.signedOutElsewhere:
            guard let held = all.first(where: { $0.id == thread }), let harness = held.agent?.id else { return [] }
            let asked = text(1, held.owner, "\(MentionTokensDemo.token(harness)) the resize test fails on the new runner: find out why.", 70, mentions: [harness])
            let note = ChannelMessage(
                id: "\(thread).2", threadID: thread, seq: 2, author: harness, at: held.last.at, kind: .known(.note), text: held.last.text, turnID: "\(thread).1", event: 2,
                signedOut: .init(agent: harness)
            )
            return [asked, note]
        case Known.driveSteps:
            return [text(1, Self.claude, "Driving the terminal steps one by one.", 8), text(2, Self.claude, "Running the terminal suites.", 6)]
        case Known.designSpec:
            return [text(1, Self.codex, "Reading the current spec.", 40), text(2, Self.codex, "The spec now lists the three header icons.", 30)]
        case Self.long where chatLines > 0:
            return (1 ... chatLines).map { number in
                text(number, number % 3 == 0 ? Self.me : (number % 3 == 1 ? Self.bob : Self.claude), Self.longLine(number), Double(chatLines - number) * 2)
            }
        case let id where DemoInbox.threads.contains { $0.id == id }:
            guard let seed = DemoInbox.threads.first(where: { $0.id == id }) else { return [] }
            return inbox(seed, text: { text($0, $1, $2, $3) }, at: at)
        default:
            guard let held = all.first(where: { $0.id == thread }) else { return [] }
            if held.last.seq == 1 { return [text(1, held.last.author, held.last.text, 0)] }
            // An untitled thread's first line says what it is about without its title.
            let opening = held.title.isEmpty ? "Starting this thread." : held.title + "."
            return [text(1, Self.me, opening, 400), text(held.last.seq, held.last.author, held.last.text, 200)]
        }
    }
}

extension ChannelThread {
    /// The thread as the server answers its start: with its channel's unread mark.
    func withChannel(unread: Bool) -> ChannelThread {
        ChannelThread(
            id: id, clientID: clientID, channelID: channelID, title: title, visibility: visibility, owner: owner, participants: participants, last: last,
            activity: activity, lastReadSeq: lastReadSeq, computer: computer, createdAt: createdAt, direct: direct, agent: agent, agents: agents,
            channel: .init(id: channelID, unread: unread), turn: turn, ask: ask, task: task, done: done, queue: queue, parentThreadID: parentThreadID,
            spawnDepth: spawnDepth, childrenCount: childrenCount, childrenRunning: childrenRunning, routine: routine, latestArtifact: latestArtifact
        )
    }

    /// The thread titled `title`, as the person's rename leaves it.
    func titled(_ title: String) -> ChannelThread {
        ChannelThread(
            id: id, clientID: clientID, channelID: channelID, title: title, visibility: visibility, owner: owner, participants: participants, last: last,
            activity: activity, lastReadSeq: lastReadSeq, computer: computer, createdAt: createdAt, direct: direct, agent: agent, agents: agents,
            channel: channel, turn: turn, ask: ask, task: task, done: done, queue: queue, parentThreadID: parentThreadID,
            spawnDepth: spawnDepth, childrenCount: childrenCount, childrenRunning: childrenRunning, routine: routine, latestArtifact: latestArtifact
        )
    }

    /// The thread marked done or open again where `done` says so; as it is where it says nothing.
    func marked(_ done: Bool?) -> ChannelThread {
        guard let done else { return self }
        return ChannelThread(
            id: id, clientID: clientID, channelID: channelID, title: title, visibility: visibility, owner: owner, participants: participants, last: last,
            activity: activity, lastReadSeq: lastReadSeq, computer: computer, createdAt: createdAt, direct: direct, agent: agent, agents: agents,
            channel: channel, turn: turn, ask: ask, task: task, done: done ? true : nil, queue: queue, parentThreadID: parentThreadID,
            spawnDepth: spawnDepth, childrenCount: childrenCount, childrenRunning: childrenRunning, routine: routine, latestArtifact: latestArtifact
        )
    }

    /// The thread with its task on the board.
    func tasked(_ task: BoardTask) -> ChannelThread {
        ChannelThread(
            id: id, clientID: clientID, channelID: channelID, title: title, visibility: visibility, owner: owner, participants: participants, last: last,
            activity: activity, lastReadSeq: lastReadSeq, computer: computer, createdAt: createdAt, direct: direct, agent: agent, agents: agents,
            channel: channel, turn: turn, ask: ask, task: task, done: done, queue: queue, parentThreadID: parentThreadID,
            spawnDepth: spawnDepth, childrenCount: childrenCount, childrenRunning: childrenRunning, routine: routine, latestArtifact: latestArtifact
        )
    }

    /// The thread as the person's read of it leaves it.
    func withRead(_ seq: Int) -> ChannelThread {
        ChannelThread(
            id: id, clientID: clientID, channelID: channelID, title: title, visibility: visibility, owner: owner, participants: participants, last: last,
            activity: activity, lastReadSeq: seq, computer: computer, createdAt: createdAt, direct: direct, agent: agent, agents: agents,
            channel: .init(id: channelID, unread: false), turn: turn, ask: ask, task: task, done: done, queue: queue, parentThreadID: parentThreadID,
            spawnDepth: spawnDepth, childrenCount: childrenCount, childrenRunning: childrenRunning, routine: routine, latestArtifact: latestArtifact
        )
    }
}

enum MentionTokensDemo {
    static func token(_ id: String) -> String {
        "<@" + id + ">"
    }
}
