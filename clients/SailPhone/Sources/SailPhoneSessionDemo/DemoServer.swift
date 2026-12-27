import Foundation
import SailAPI
import Synchronization

/// A screen's own part of the demo: it answers the routes it knows, from the server's recorded wire (`goldens`), before the table of
/// goldens does, and nil for every other. It is how a feature's screen has the demo play what the plain table cannot (a route its
/// golden answers only in one shape, a ticket for a terminal), with nothing in the server's own code.
public protocol DemoScript: Sendable {
    func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse?
    /// A streamed answer to `request` (an artifact's bytes), or nil for one the script does not know.
    func stream(_ request: HTTPRequest) async -> HTTPStream?
    /// The frames the server tells every stream a moment after the script answered `request`, as the server tells what an act did once
    /// it is done: none by default.
    func told(after request: HTTPRequest) -> [[UInt8]]
}

public extension DemoScript {
    func stream(_: HTTPRequest) async -> HTTPStream? {
        nil
    }

    func told(after _: HTTPRequest) -> [[UInt8]] {
        []
    }
}

/// The server as its recorded wire answers it: a ``Transport`` that plays `wire/` and `http/` of the server's goldens, so the real
/// `SessionStore`, `Account` and every feature screen run with no server. Nothing is typed here that the server did not send, but for
/// what a person sees and a live session needs altered the way a test alters a golden: the company's name and its channels' flags
/// (``DemoCompany``), the signed-in person's name from `whoami`, a sign-in that lasts a month from now, and the `client_id` a command
/// names, which the server answers back.
///
/// A route is answered by its golden; one the goldens never recorded with its query (the store asks `?limit=50`) by the golden of the
/// same path. Every demo channel is answered as the one recorded channel is. A route no golden answers fails as an unreachable
/// server, naming the route, so a screen that needs one more is told which.
///
/// The stream is opened as the server opens it (`hello`, `live`) and then stays open; ``emit(_:)`` writes frames to it.
public actor DemoServer: Transport {
    /// How `GET /v1/health` answers: well, never, not at all, or as a server that is not Sail's does.
    public enum Health: String, Sendable {
        case ok, hangs, down, notSail
    }

    /// How `GET /v1/me` answers: from its golden, never (the launch waits on), or not at all (the launch fails as the server out of
    /// reach does): frames of the launch's wait.
    public enum Launch: String, Sendable {
        case reads, hangs, down
    }

    public static let host = "harbor.sail.example"

    private let goldens: DemoGoldens
    private let company: DemoCompany
    private let health: Health
    private let launch: Launch
    private let inbox: DemoInbox
    private let scripts: [any DemoScript]
    private let now: @Sendable () -> Date
    private var table: Table?
    /// The threads the person started, which ``DemoThreads`` answers for as it does for its own.
    private var startedThreads: [ChannelThread] = []
    /// The titles the person gave threads, by thread, which ``DemoThreads`` holds them by from then on: `""` for untitled.
    private var titles: [String: String]
    /// The threads the person marked done or open again, by thread, which ``DemoThreads`` holds them by from then on.
    private var dones: [String: Bool] = [:]
    /// The asks the person answered, by their message ids: answered in their threads from then on.
    private var answeredAsks: Set<String> = []
    private let chatLines: Int
    private let streamsWords: Bool
    /// The routine's desk is at rest after a quiet run, its ask answered (`-desk-quiet`, `-desk-idle`).
    private let deskAtRest: Bool
    /// The routine's desk at rest folds quiet checks before its wake and since (`-desk-folded`).
    private let quietFolds: Bool
    /// The board as the launch asks for it (``DemoBoard``), and its tasks by thread as the person's writes leave them.
    private let board: DemoBoard.Mode?
    private var tasks: [String: ChannelThread.BoardTask]
    private var streams: [AsyncThrowingStream<[UInt8], any Error>.Continuation] = []
    public private(set) var asked: [HTTPRequest] = []

    public init(goldens: DemoGoldens, company: DemoCompany = DemoCompany(), health: Health = .ok, launch: Launch = .reads, inbox: DemoInbox = DemoInbox(), scripts: [any DemoScript] = [], chatLines: Int = 0, streamsWords: Bool = false, deskAtRest: Bool = false, quietFolds: Bool = false, titles: [String: String] = [:], board: DemoBoard.Mode? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.titles = titles
        self.board = board
        tasks = board.map { DemoBoard.seed($0, now: now()) } ?? [:]
        self.chatLines = chatLines
        self.deskAtRest = deskAtRest
        self.quietFolds = quietFolds
        self.streamsWords = streamsWords
        self.goldens = goldens
        self.scripts = scripts
        self.company = company
        self.health = health
        self.launch = launch
        self.inbox = inbox
        self.now = now
    }

    /// What a request is answered with, built once on the first request, off the main actor.
    private struct Table {
        var exact: [String: HTTPResponse] = [:]
        var byPath: [String: HTTPResponse] = [:]
        var meSeq = 0
        var serverID = ""
    }

    public func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        asked.append(request)
        if request.method == .get, request.path == "/v1/health" { return try await healthAnswer() }
        if request.method == .get, request.path == "/v1/me" { try await meWait() }
        for script in scripts {
            if let answer = await script.answer(request, goldens: goldens) {
                tell(script.told(after: request))
                return answer
            }
        }
        let table = try built()
        if let answer = try await boardAnswer(request, seq: table.meSeq) { return answer }
        let threads = threadsAnswering(table.meSeq)
        if let thread = threads.starting(request), !startedThreads.contains(where: { $0.clientID == thread.clientID }) { startedThreads.append(thread) }
        if let asked = threads.answering(request) { answeredAsks.insert(asked.ask) }
        if let renamed = threads.renaming(request) { titles[renamed.thread] = renamed.title }
        if let marked = threads.marking(request) { dones[marked.thread] = marked.done }
        if let answer = threadsAnswering(table.meSeq).answer(request) { return answer }
        if request.method == .get, request.path == "/v1/inbox" || request.path.hasPrefix("/v1/inbox?") { return try inboxAnswer(request) }
        let route = company.canonical(request.route)
        guard let found = table.exact[route] ?? table.exact[route.removingPercentEncoding ?? route] ?? table.byPath[Self.withoutQuery(route)] else {
            throw .unreachable("the demo's goldens do not answer \(request.route)")
        }
        return request.method == .post ? Self.named(found, as: request) : found
    }

    private func threadsAnswering(_ seq: Int) -> DemoThreads {
        DemoThreads(company: company, seq: String(seq), now: now, started: startedThreads, answered: answeredAsks, chatLines: chatLines, streamed: streamedWords, deskAtRest: deskAtRest, quietFolds: quietFolds, titles: titles, tasks: tasks, dones: dones)
    }

    /// A read of a channel's board, or a write of a task, as ``DemoBoard`` answers it while the launch asks for a board; nil for any other
    /// request, or with no board asked for, where the goldens answer.
    private func boardAnswer(_ request: HTTPRequest, seq: Int) async throws(SailError) -> HTTPResponse? {
        guard let board else { return nil }
        let parts = request.path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let route = parts[0].split(separator: "/").map(String.init)
        if request.method == .get, route.count == 4, route[1] == "channels", route[3] == "board" {
            switch board {
            case .loading:
                try? await Task.sleep(for: .seconds(3600))
                throw .unreachable("the demo server did not answer")
            case .failed: throw .unreachable("The demo server cannot read the board.")
            default:
                let page = DemoBoard.page(of: route[2], threads: threadsAnswering(seq).all, query: parts.count > 1 ? parts[1] : "")
                return Self.encoded(page, seq: seq)
            }
        }
        guard let (thread, write) = DemoBoard.write(request) else { return nil }
        if board == .raced, case .claim = write { return DemoBoard.response(DemoBoard.raced) }
        switch DemoBoard.apply(write, to: thread, in: tasks, now: now()) {
        case let .failure(refusal): return DemoBoard.response(refusal)
        case let .success(next):
            tasks = next
            guard let answered = threadsAnswering(seq).all.first(where: { $0.id == thread }) else { return nil }
            let made: Bool = if case .claim = write { true } else { false }
            return Self.encoded(answered, status: made ? 201 : 200, seq: seq + 1_000)
        }
    }

    /// `value` as the server answers it, at cursor `seq`.
    private static func encoded(_ value: some Encodable, status: Int = 200, seq: Int) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        var object = ((try? encoder.encode(value)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
        object["schema_version"] = 1
        let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return HTTPResponse(status: status, headers: ["content-type": "application/json", "seq": String(seq)], body: body)
    }

    /// The agent of the first thread's open turn saying words, a few every tenth of a second, as the server streams them: from the
    /// first stream opened, once, and again from the start when it has said them all (`-fake-stream`).
    private func streamWords() {
        guard streamsWords, !streaming else { return }
        streaming = true
        let thread = DemoThreads.Known.shipHeader, turn = thread + ".turn"
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, await self.streamedWords < DemoThreads.streamWords.count else { return }
                await self.say(thread: thread, turn: turn)
            }
        }
    }

    /// The next word of the turn, said to every stream; the thread read says as many.
    private func say(thread: String, turn: String) {
        let word = DemoThreads.streamWords[streamedWords]
        streamedWords += 1
        emit(Self.sse("words", ["agent": "claude-code", "index": streamedWords, "schema_version": 1, "text": String(word), "thread_id": thread, "turn_id": turn]))
    }

    private var streamedWords = 0
    private var streaming = false

    public func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        asked.append(request)
        for script in scripts { if let streamed = await script.stream(request) { return streamed } }
        guard request.path.hasPrefix("/v1/stream") else { throw .unreachable("the demo's goldens hold no stream at \(request.route)") }
        let table = try built()
        let (body, writer) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        streams.append(writer)
        writer.yield(Self.sse("hello", ["server_id": table.serverID, "cursor": 0, "heartbeat_seconds": 15, "schema_version": 1]))
        writer.yield(Self.sse("live", ["cursor": table.meSeq, "schema_version": 1]))
        streamWords()
        return HTTPStream(status: 200, headers: ["content-type": "text/event-stream"], body: body)
    }

    /// `frames` written to every stream open now, as the server writes them: a screen's demo of an event arriving. False when none is
    /// open.
    @discardableResult
    public func emit(_ frames: [UInt8]...) -> Bool {
        guard !streams.isEmpty else { return false }
        for stream in streams { for frame in frames { stream.yield(frame) } }
        return true
    }

    /// `frames` told every stream a moment from now, after the answer they follow has reached the app.
    private func tell(_ frames: [[UInt8]]) {
        guard !frames.isEmpty else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            for frame in frames { await self?.emit(frame) }
        }
    }

    /// Ends every open stream, as the network dropping it does; the store reconnects.
    public func dropStreams() {
        for stream in streams { stream.finish() }
        streams = []
    }

    /// `event` as a stream frame: `event:`, optionally `id:`, `data:` as sorted JSON, a blank line.
    public static func sse(_ event: String, id: Int? = nil, _ data: [String: Any]) -> [UInt8] {
        let json = (try? JSONSerialization.data(withJSONObject: data, options: .sortedKeys)) ?? Data()
        return Array(("event: \(event)\n" + (id.map { "id: \($0)\n" } ?? "") + "data: " + String(decoding: json, as: UTF8.self) + "\n\n").utf8)
    }

    // MARK: Answers

    /// The person's read as ``Launch`` has it: on to its golden, held, or failed.
    private func meWait() async throws(SailError) {
        switch launch {
        case .reads: return
        case .hangs:
            try? await Task.sleep(for: .seconds(3600))
            throw .unreachable("the demo server did not answer")
        case .down: throw .unreachable("The demo server is turned off.")
        }
    }

    private func healthAnswer() async throws(SailError) -> HTTPResponse {
        switch health {
        case .ok:
            let exchange = try recorded("health", in: "http")
            return exchange.response
        case .hangs:
            try? await Task.sleep(for: .seconds(3600))
            throw .unreachable("the demo server did not answer")
        case .down:
            throw .unreachable("The demo server is turned off.")
        case .notSail:
            let body = (try? JSONSerialization.data(withJSONObject: ["status": "starting", "schema_version": 1])) ?? Data()
            return HTTPResponse(status: 200, body: body)
        }
    }

    /// The inbox as the demo's ``DemoInbox`` holds it: the done list for `?state=done`, else the active one.
    private func inboxAnswer(_ request: HTTPRequest) throws(SailError) -> HTTPResponse {
        let held = try recorded("inbox", in: "wire")
        do {
            guard let answer = try inbox.answer(recorded: held, company: company, done: request.path.contains("state=done"), now: now()) else {
                throw SailError.unreachable("The demo server cannot read the inbox.")
            }
            return answer.response
        } catch let error as SailError {
            throw error
        } catch {
            throw .unreachable("\(error)")
        }
    }

    private func recorded(_ name: String, in folder: String) throws(SailError) -> DemoGoldens.Exchange {
        do {
            return try goldens.exchange(name, in: folder)
        } catch {
            throw .unreachable("\(error)")
        }
    }

    private func built() throws(SailError) -> Table {
        if let table { return table }
        var made = Table()
        do {
            var kept: [(rank: Int, exchange: DemoGoldens.Exchange)] = []
            for exchange in goldens.successes() { kept.append((exchange.name.count, try altered(exchange))) }
            for (_, exchange) in kept.sorted(by: { ($0.rank, $0.exchange.name) < ($1.rank, $1.exchange.name) }) {
                let key = "\(exchange.method) \(exchange.path)"
                if made.exact[key] == nil { made.exact[key] = exchange.response }
                let loose = "\(exchange.method) \(Self.withoutQuery(exchange.path))"
                if made.byPath[loose] == nil { made.byPath[loose] = exchange.response }
            }
            let me = try recorded("me", in: "wire")
            made.meSeq = Int(try altered(me).headers["seq"] ?? "") ?? 0
            made.serverID = ((try me.object()["server"]) as? [String: Any])?["id"] as? String ?? ""
        } catch let error as SailError {
            throw error
        } catch {
            throw .unreachable("\(error)")
        }
        table = made
        return made
    }

    /// The recorded answer as the demo plays it.
    private func altered(_ exchange: DemoGoldens.Exchange) throws -> DemoGoldens.Exchange {
        switch (exchange.method, exchange.path, exchange.name) {
        case ("GET", "/v1/me", "me"):
            let whoami = try? goldens.exchange("whoami", in: "http").object()
            return try company.me(exchange, personName: (whoami?["display_name"] as? String) ?? (whoami?["name"] as? String))
        case ("POST", "/v1/auth/login/finish", "passkey-login-finish"):
            var body = try exchange.object()
            body["expires_at"] = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(now().addingTimeInterval(30 * 86_400))
            return try exchange.with(body: body)
        case ("GET", "/v1/passkeys", "passkeys"):
            var body = try exchange.object()
            let rows = (body["passkeys"] as? [[String: Any]] ?? []).map { row -> [String: Any] in
                var row = row
                row["label"] = row["current"] as? Bool == true ? "Sail for iPhone" : "Sail for Mac"
                return row
            }
            body["passkeys"] = rows
            return try exchange.with(body: body)
        default:
            return exchange
        }
    }

    private static func withoutQuery(_ route: String) -> String {
        route.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? route
    }

    /// `response` under the `client_id` `request` named, where both name one: a command's answer is the object under its own name.
    private static func named(_ response: HTTPResponse, as request: HTTPRequest) -> HTTPResponse {
        guard let body = request.body, let asked = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["client_id"],
              var answered = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any], answered["client_id"] != nil
        else { return response }
        answered["client_id"] = asked
        return HTTPResponse(status: response.status, headers: response.headers, body: (try? JSONSerialization.data(withJSONObject: answered)) ?? response.body)
    }
}
