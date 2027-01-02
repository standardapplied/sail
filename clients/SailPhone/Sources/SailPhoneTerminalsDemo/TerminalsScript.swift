import Foundation
import SailAPI
import SailPhoneSessionDemo

/// The Terminals' part of the demo server: `GET /v1/terminals` as the server recorded it (WIRE.md 4t, 4zza), a ticket for each session, a
/// rename, a start and a keep of a sandbox and a new workspace answered, so the real store and client do as they do against a server.
/// What the launch asks:
///
///     -terminals-empty    the person has no sandbox (the recorded empty list)
///     -terminals-failed   the list is refused (the recorded refusal)
///     -terminals-loading  the list is never answered
///     -terminals-one      one sandbox, the recorded one with sessions that ask something
///
/// Else a sandbox in every state: the recorded kept one, its sessions asking something; a kept one stopped; one running, its sessions
/// renamed and asking otherwise; one starting; one stopped, which the server sends and the list leaves out. Each is a recorded one altered as a test alters a golden; nothing else is
/// typed here that the server did not send. What the person asks of one is held, so the list shows it; one asked to start, and a
/// workspace made, runs a moment later, as the stream then tells; one that failed to start is listed no more, as the server has it.
/// A start of a sandbox another part of the demo holds is that part's to answer.
public struct TerminalsScript: DemoScript {
    public enum Mode: Equatable, Sendable {
        case every, one, empty, failed, loading
    }

    /// How a start, a keep and a new workspace answer: taken, never, or refused in the recorded words of a person with too many
    /// sandboxes running; or taken, the sandbox then starting without end, or failing to start.
    public enum Write: String, Sendable {
        case ok, hangs, refused, starting, fails
    }

    public let mode: Mode
    let write: Write
    private let held = Held()
    private let now: @Sendable () -> Date

    public init(mode: Mode, write: Write = .ok, now: @escaping @Sendable () -> Date = { Date() }) {
        self.mode = mode
        self.write = write
        self.now = now
    }

    /// The script the launch arguments ask for.
    public init(arguments: [String], now: @escaping @Sendable () -> Date = { Date() }) {
        let modes: [(String, Mode)] = [
            ("-terminals-empty", .empty), ("-terminals-failed", .failed), ("-terminals-loading", .loading), ("-terminals-one", .one),
        ]
        self.init(mode: modes.first { arguments.contains($0.0) }?.1 ?? .every, now: now)
    }

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let path = request.path
        if request.method == .get, path == "/v1/terminals" { return await terminals(goldens) }
        if request.method == .post, path.hasSuffix(":ticket") || path.hasSuffix("%3Aticket"), path.contains("/terminal") { return ticket(request, goldens) }
        if request.method == .patch, path.contains("/terminal/sessions/") { return titled(request, goldens) }
        if request.method == .get, let answer = try? computer(path, goldens) { return answer }
        guard let asked = Asked(request) else { return nil }
        if case let .start(thread) = asked, held.sandbox(thread) == nil { return nil }
        switch write {
        case .hangs:
            try? await Task.sleep(for: .seconds(3600))
            return nil
        case .refused: return try? goldens.exchange("refusal-computer-start-over-cap").response
        case .ok, .starting, .fails: return try? taken(asked, goldens)
        }
    }

    public func told(after request: HTTPRequest) -> [[UInt8]] {
        guard let state = Self.told[write], let thread = Asked(request)?.started, let channel = held.sandbox(thread)?["channel_id"], let seq = held.told else { return [] }
        held.alter(thread) { $0["computer"] = ["state": state] }
        let data: [String: Any] = [
            "type": "computer.changed", "thread_id": thread, "channel_id": channel, "schema_version": 1,
            "object": ["kind": "workspace", "since": Self.format.format(now()), "state": state],
        ]
        return [DemoServer.sse("change", id: seq, data)]
    }

    /// Where a sandbox started stands as the stream tells it, a moment later.
    private static let told: [Write: String] = [.ok: "running", .starting: "starting", .fails: "failed"]

    // MARK: What is asked of a sandbox

    /// A write the script takes: a sandbox started, one kept or kept no longer, a workspace made.
    enum Asked {
        case start(thread: String)
        case keep(thread: String, Bool)
        case create(channel: String, title: String, client: Any?, template: String?, runner: String?)

        init?(_ request: HTTPRequest) {
            let parts = request.path.replacingOccurrences(of: "%3A", with: ":").split(separator: "/").map(String.init)
            let body = (request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
            guard parts.count == 4 else { return nil }
            switch (request.method, parts[1], parts[3]) {
            case (.post, "threads", "computer:start"): self = .start(thread: parts[2])
            case (.patch, "threads", "computer"): self = .keep(thread: parts[2], body["keep_alive"] as? Bool == true)
            case (.post, "channels", "threads") where body["keep_alive"] as? Bool == true:
                self = .create(channel: parts[2], title: body["title"] as? String ?? "", client: body["client_id"], template: body["template"] as? String, runner: body["runner_id"] as? String)
            default: return nil
            }
        }

        /// The thread whose sandbox it starts, nil for none.
        var started: String? {
            switch self {
            case let .start(thread): thread
            case .create: TerminalsScript.made
            case .keep: nil
            }
        }
    }

    private func taken(_ asked: Asked, _ goldens: DemoGoldens) throws -> HTTPResponse {
        let seq = held.write()
        switch asked {
        case let .start(thread):
            let recorded = try goldens.exchange("thread-computer-start")
            var body = try recorded.object()
            body["thread_id"] = thread
            var computer = body["computer"] as? [String: Any] ?? [:]
            computer["keep_alive"] = held.sandbox(thread)?["keep_alive"]
            body["computer"] = computer
            held.alter(thread) { $0["computer"] = ["state": "starting"] }
            return try Self.answered(recorded, body, seq: seq)
        case let .keep(thread, kept):
            let recorded = try goldens.exchange("thread-computer-patched", in: "wire-next")
            var body = try recorded.object()
            held.alter(thread) { $0["keep_alive"] = kept ? true : nil }
            body["keep_alive"] = kept ? true : nil
            body["state"] = held.sandbox(thread).flatMap(Self.state)
            return try Self.answered(recorded, body, seq: seq)
        case let .create(channel, title, client, template, runner):
            let recorded = try goldens.exchange("thread-created")
            var body = try recorded.object(), listed = try stopped(goldens)
            (body["id"], body["channel_id"], body["title"], body["client_id"]) = (Self.made, channel, title, client)
            (body["channel"], body["visibility"]) = (["id": channel, "unread": false] as [String: Any], "restricted")
            body["computer"] = ["kind": "workspace", "since": Self.format.format(now()), "state": "starting"]
            (listed["thread_id"], listed["channel_id"], listed["title"], listed["keep_alive"]) = (Self.made, channel, title, true)
            listed["computer"] = ["state": "starting"]
            if let template { listed["template_name"] = template }
            if let machine = runner.flatMap(DemoConnectors.machine) {
                (listed["runner_id"], listed["runner_name"], listed["runner_kind"]) = (machine.id, machine.name, machine.kind.rawValue)
            }
            held.add(listed)
            return try Self.answered(recorded, body, seq: seq)
        }
    }

    /// The read of a listed sandbox, `GET /v1/threads/{thread}/computer`; nil for any other path.
    private func computer(_ path: String, _ goldens: DemoGoldens) throws -> HTTPResponse? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 4, parts[1] == "threads", parts[3] == "computer", let sandbox = held.sandbox(parts[2]), let state = Self.state(sandbox) else { return nil }
        let recorded = try goldens.exchange(state == "failed" ? "thread-computer-failed" : "thread-computer")
        var body = try recorded.object()
        (body["state"], body["keep_alive"]) = (state, sandbox["keep_alive"])
        return try Self.answered(recorded, body, seq: held.told ?? Int(recorded.headers["seq"] ?? "") ?? 0)
    }

    private static func state(_ sandbox: [String: Any]) -> String? {
        (sandbox["computer"] as? [String: Any])?["state"] as? String
    }

    private static func answered(_ recorded: DemoGoldens.Exchange, _ body: [String: Any], seq: Int) throws -> HTTPResponse {
        let answer = try recorded.with(body: body).response
        return HTTPResponse(status: answer.status, headers: answer.headers.merging(["seq": String(seq)]) { $1 }, body: answer.body)
    }

    /// The sandboxes as the person's writes leave them, and how many writes there were, which the cursors are counted from.
    private final class Held: @unchecked Sendable {
        private let lock = NSLock()
        private var listed: [[String: Any]]?
        private var writes = 0

        /// The cursor before the first write's, past every one the goldens hold.
        private static let first = 2_000

        /// One more write: the cursor it is answered at.
        func write() -> Int {
            lock.withLock {
                writes += 1
                return Self.first + 2 * writes
            }
        }

        /// The cursor of what the stream tells after the newest write, which a read is then true at; nil before any.
        var told: Int? {
            lock.withLock { writes == 0 ? nil : Self.first + 2 * writes + 1 }
        }

        /// The list, made by `make` as it is first read.
        func list(_ make: () throws -> [[String: Any]]) rethrows -> [[String: Any]] {
            try lock.withLock {
                let list = try listed ?? make()
                listed = list
                return list
            }
        }

        func sandbox(_ thread: String) -> [String: Any]? {
            lock.withLock { listed?.first { $0["thread_id"] as? String == thread } }
        }

        func alter(_ thread: String, _ change: (inout [String: Any]) -> Void) {
            lock.withLock {
                guard let index = listed?.firstIndex(where: { $0["thread_id"] as? String == thread }) else { return }
                if var sandbox = listed?[index] {
                    change(&sandbox)
                    listed?[index] = sandbox
                }
            }
        }

        func add(_ sandbox: [String: Any]) {
            lock.withLock { listed = [sandbox] + (listed ?? []) }
        }
    }

    // MARK: The list

    private func terminals(_ goldens: DemoGoldens) async -> HTTPResponse? {
        do {
            switch mode {
            case .loading:
                try? await Task.sleep(for: .seconds(3600))
                return nil
            case .failed:
                return try goldens.exchange("refusal-terminals-forbidden").response
            case .empty, .one, .every:
                let recorded = try goldens.exchange(mode == .empty ? "terminals-empty" : "terminals-attention", in: mode == .empty ? "wire" : "wire-next")
                var body = try recorded.object()
                body["terminals"] = try held.list { try sandboxes(goldens) }.filter { Self.state($0) != "failed" }
                return try Self.answered(recorded, body, seq: held.told ?? Int(recorded.headers["seq"] ?? "") ?? 0)
            }
        } catch {
            return nil
        }
    }

    /// The sandboxes the launch asks for, as the server lists them: those kept first, then by state.
    private func sandboxes(_ goldens: DemoGoldens) throws -> [[String: Any]] {
        func recorded(_ name: String) throws -> [String: Any] {
            var sandbox = (try goldens.exchange(name, in: "wire-next").object()["terminals"] as? [[String: Any]])?.first ?? [:]
            sandbox["channel_id"] = Self.app
            return fresh(sandbox)
        }
        switch mode {
        case .empty, .failed, .loading: return []
        case .one: return [try recorded("terminals-attention")]
        case .every:
            let stopped = try stopped(goldens)
            return [
                try recorded("terminals-keep-alive"),
                stopped.merging([
                    "thread_id": DemoThreads.Known.darkMode, "channel_id": Self.design, "title": "Dark mode tokens", "keep_alive": true, "template_name": "data",
                ]) { $1 },
                fresh(Self.another(try recorded("terminals-attention"))),
                stopped.merging(["thread_id": DemoThreads.Known.backups, "channel_id": Self.infra, "title": "Backups", "computer": ["state": "starting"]]) { $1 },
                stopped.merging(["thread_id": DemoThreads.Known.launchChecklist, "title": "Launch checklist"]) { $1 },
            ]
        }
    }

    /// The recorded stopped sandbox, in the demo's first channel.
    private func stopped(_ goldens: DemoGoldens) throws -> [String: Any] {
        var sandbox = (try goldens.exchange("terminals-stopped", in: "wire-next").object()["terminals"] as? [[String: Any]])?.first ?? [:]
        sandbox["channel_id"] = Self.app
        return sandbox
    }

    private static let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    /// The thread a new workspace is.
    static let made = "00000000-0000-7000-8000-000000000057"

    /// The sessions' times measured back from now, as the recorded ones are from the day the server recorded them: opened a few hours,
    /// minutes ago, and what they ask asked a little after.
    private func fresh(_ computer: [String: Any]) -> [String: Any] {
        var computer = computer
        let opened: [TimeInterval] = [3 * 3600, 52 * 60, 14 * 60, 5 * 60]
        var sessions = computer["sessions"] as? [[String: Any]] ?? []
        for index in sessions.indices {
            let at = now().addingTimeInterval(-opened[min(index, opened.count - 1)])
            sessions[index]["created_at"] = Self.format.format(at)
            if sessions[index]["attention"] != nil {
                var attention = sessions[index]["attention"] as? [String: Any] ?? [:]
                attention["at"] = Self.format.format(at.addingTimeInterval(opened[min(index, opened.count - 1)] * 0.8))
                sessions[index]["attention"] = attention
            }
        }
        computer["sessions"] = sessions
        return computer
    }

    /// Another running sandbox from the recorded one: its thread, title and machine, its sessions named and asking differently.
    private static func another(_ computer: [String: Any]) -> [String: Any] {
        var other = computer
        other["channel_id"] = Self.infra
        other["thread_id"] = "00000000-0000-7000-8000-000000000056"
        other["title"] = "Migrate the billing tables"
        other["thread_state"] = "working"
        (other["runner_id"], other["runner_kind"], other["runner_name"]) = ("run_demo_1", "cloud_incus", "cloud-eu-1")
        var sessions = computer["sessions"] as? [[String: Any]] ?? []
        sessions = sessions.prefix(2).enumerated().map { index, session in
            var session = session
            session["name"] = "bill-" + (session["name"] as? String ?? "")
            session["attention"] = index == 0
                ? ["kind": "done", "body": "Migration finished", "at": "2026-11-27T09:05:00.000Z"] as [String: Any]
                : nil
            if index == 0 { session["title"] = "Backfill" }
            return session
        }
        other["sessions"] = sessions
        return other
    }

    /// The demo company's channels the sandboxes' threads belong to: the recorded one, "app", and two of those added.
    private static let app = "00000000-0000-7000-8000-000000000001", infra = "00000000-0000-7000-8000-000000000900"
    private static let design = "00000000-0000-7000-8000-000000000901"

    // MARK: A session's ticket and title

    private func ticket(_ request: HTTPRequest, _ goldens: DemoGoldens) -> HTTPResponse? {
        let asked = (request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let opens = asked["open"] as? Bool == true
        guard let recorded = try? goldens.exchange(opens ? "thread-terminal-ticket-open" : "thread-terminal-ticket"),
              var body = try? recorded.object()
        else { return nil }
        if let session = asked["session"] as? String { body["session"] = session }
        return (try? recorded.with(body: body).response) ?? recorded.response
    }

    private func titled(_ request: HTTPRequest, _ goldens: DemoGoldens) -> HTTPResponse? {
        guard let recorded = try? goldens.exchange("thread-terminal-session-renamed"), var body = try? recorded.object() else { return nil }
        let asked = (request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        body["title"] = asked["title"]
        if let name = request.path.split(separator: "/").last { body["session"] = String(name) }
        return (try? recorded.with(body: body).response) ?? recorded.response
    }
}
