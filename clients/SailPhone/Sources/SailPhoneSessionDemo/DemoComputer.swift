import Foundation
import SailAPI
import Synchronization

/// The demo's thread computer (WIRE.md 4i, 4k, 4m), which no golden records whole: a thread of the first channel, "Northwind renewal",
/// whose computer stands in the state a launch asks (`-computer`), answered as the server answers it: its read, the person's start,
/// stop and delete, the look at what a delete would lose (the recorded look's shape), and its files' ticket, whose place the demo's
/// files answer (``SailPhoneComputerDemo``). A stop, start or delete is answered and never told done, so its busy state can be seen;
/// the demo's tickets are plainly fake and name no runner.
public struct DemoComputer: DemoScript {
    /// Where the computer stands: running with files changed; stopped; being made; failed; none yet; made from an older environment;
    /// Ada's, read by the person; holding nothing a delete would lose; running on a Mac runner of its own (`remote`); or there, with a
    /// stop that does nothing as an agent works in it, told so once asked (`ended`).
    public enum Mode: String, Sendable {
        case running, stopped, starting, failed, none, behind, other, clean, remote, ended
    }

    /// What the computer kept: points of the person's and of Sail's; none; a read never answered; the server's refusal of a Mac's own
    /// computer (`refusal-checkpoints-personal-mac`); or the points, then one more an agent's turn kept, told by the stream a moment
    /// after the first read (`live`).
    public enum Kept: String, Sendable {
        case loaded, empty, loading, refused, live
    }

    /// What changed since a point, as the server answers `documents?base=`: a few files; many; nothing; a list the server cut short;
    /// a read never answered; or a refusal.
    public enum Changes: String, Sendable {
        case few, many, none, truncated, reading, failed
    }

    /// How a restore answers: done; refused as an agent works; or never.
    public enum Restore: String, Sendable {
        case done, working, hangs
    }

    /// The demo thread the computer is of (`-place computer:ID`).
    public static let thread = "00000000-0000-7000-8000-000000000725"

    private let mode: Mode
    private let kept: Kept
    private let restore: Restore
    private let changes: Changes
    private let now: @Sendable () -> Date
    /// How many times the points were read: the live demo tells them changed after the first, and lists one more from the second.
    private let reads = Reads()

    public init(
        mode: Mode = .running, kept: Kept = .loaded, restore: Restore = .done, changes: Changes = .few, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.mode = mode
        self.kept = kept
        self.restore = restore
        self.changes = changes
        self.now = now
    }

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let path = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path
        let thread = "/v1/threads/\(Self.thread)"
        guard path.hasPrefix(thread) else { return nil }
        switch (request.method, String(path.dropFirst(thread.count))) {
        case (.get, ""): return encoded(row())
        case (.get, "/messages"): return encoded(MessagePage(messages: messages(), lastReadSeq: 2))
        case (.get, "/computer"): return object(computerRead())
        case (.post, "/computer:start"): return object(["thread_id": Self.thread, "computer": computer(state: "starting")], status: 202)
        case (.post, "/computer:stop"): return object(["thread_id": Self.thread, "computer": computer(state: "running")], status: 202)
        case (.post, "/computer:delete"): return object(["thread_id": Self.thread, "computer": computer(state: "stopped")], status: 202)
        case (.get, "/computer/holdings"): return object(holdings())
        case (.get, "/computer/checkpoints"): return await checkpoints(goldens)
        case (.get, "/documents") where request.path.contains("base="): return await changedSince(goldens)
        case (.post, "/computer/checkpoints"): return object(["checkpoint": point("cp_demo_new", "manual", label(request.body), minutes: 0)], status: 201)
        case (.get, "/documents/diff"): return DemoDiffs.answer(request.path)
        case (.post, "/files:ticket"):
            let expires = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(now().addingTimeInterval(60))
            return object(["ticket": "demo-files-ticket", "address": "demo.invalid:0", "expires_at": expires, "place": ["project": "deals", "workspace": "t-00000725"]], status: 201)
        default: return await pointAnswer(request, String(path.dropFirst(thread.count)))
        }
    }

    /// A restore or a delete of one point, `rest` its path under the thread.
    private func pointAnswer(_ request: HTTPRequest, _ rest: String) async -> HTTPResponse? {
        let points = "/computer/checkpoints/"
        guard rest.hasPrefix(points) else { return nil }
        let id = String(rest.dropFirst(points.count))
        switch request.method {
        case .post where id.hasSuffix(":restore"): return await restored(String(id.dropLast(":restore".count)))
        case .delete: return object(["id": id])
        default: return nil
        }
    }

    // MARK: The thread

    private var state: String {
        switch mode {
        case .running, .behind, .other, .remote, .ended: "running"
        case .stopped, .clean: "stopped"
        case .starting: "starting"
        case .failed: "failed"
        case .none: "none"
        }
    }

    private func computer(state: String? = nil) -> [String: Any] {
        let state = state ?? self.state
        guard state != "none" else { return ["kind": "none", "state": "none"] }
        var computer: [String: Any] = ["kind": "workspace", "state": state, "since": stamp(now().addingTimeInterval(-Self.up))]
        if state != "starting", state != "failed" { computer["template_version"] = mode == .behind ? "v4" : "v5" }
        if mode == .behind { computer["template_current"] = "v5" }
        if state == "running" { computer["changed_files"] = 12 }
        if mode == .remote || mode == .ended { (computer["runner_id"], computer["runner_name"], computer["runner_kind"]) = ("run_demo_1", "studio-mini", "personal_mac") }
        return computer
    }

    /// The computer as the thread says it: ``computer(state:)``'s, in the wire's own type.
    private func computerTold() -> ChannelThread.Computer {
        let fields = computer()
        let state = (fields["state"] as? String).flatMap(ChannelThread.Computer.State.init(rawValue:)) ?? .none
        guard state != .none else { return ChannelThread.Computer(kind: .known(.none), state: .known(.none)) }
        return ChannelThread.Computer(
            kind: .known(.workspace), state: .known(state), templateVersion: fields["template_version"] as? String, templateCurrent: fields["template_current"] as? String,
            since: now().addingTimeInterval(-Self.up), changedFiles: fields["changed_files"] as? Int, runnerID: fields["runner_id"] as? String,
            runnerName: fields["runner_name"] as? String, runnerKind: fields["runner_kind"] as? String
        )
    }

    /// How long the computer has stood in its state: 2 h 14 min.
    private static let up = 2.0 * 3600 + 14 * 60

    private func computerRead() -> [String: Any] {
        var read = computer()
        guard read["kind"] as? String != "none" else {
            return ["error": ["code": "conflict", "message": "This thread has no computer yet: Start Computer creates one."]]
        }
        read["project"] = "deals"
        read["workspace"] = "t-00000725"
        if mode == .failed { read["reason"] = "Incus could not clone the channel's template: the storage pool is full." }
        if mode == .ended { read["ended"] = ["verb": "stop", "reason": "An agent is working in this thread's computer: stop its turn first."] }
        return read
    }

    private func row() -> ChannelThread? {
        let me = DemoThreads.me, owner = mode == .other ? DemoThreads.bob : me
        let told = computerTold()
        let claude = ChannelThread.Agent(id: DemoThreads.claude, forPerson: owner, direct: .known(.owner), directEffective: .known(.owner))
        return ChannelThread(
            id: Self.thread, channelID: DemoCompany.recordedChannel, title: "Northwind renewal", visibility: .known(.channel), owner: owner, participants: [me, DemoThreads.bob],
            last: .init(seq: 2, author: DemoThreads.claude, text: "The pricing file and the renewal note are updated.", at: now().addingTimeInterval(-8 * 60)),
            activity: 2_900, lastReadSeq: 2, computer: told, createdAt: now().addingTimeInterval(-3 * 3600), direct: .known(.owner), agent: claude, agents: [claude]
        )
    }

    private func messages() -> [ChannelMessage] {
        let thread = Self.thread
        func said(_ seq: Int, _ author: String, _ words: String, _ minutes: Double) -> ChannelMessage {
            ChannelMessage(id: "\(thread).\(seq)", threadID: thread, seq: seq, author: author, at: now().addingTimeInterval(-minutes * 60), kind: .known(.text), text: words, event: seq)
        }
        return [
            said(1, DemoThreads.me, "Update the Northwind pricing for the renewal and draft the note.", 40),
            said(2, DemoThreads.claude, "The pricing file and the renewal note are updated.", 8),
        ]
    }

    /// The look at what a delete would lose: the recorded look's shape, or nothing.
    private func holdings() -> [String: Any] {
        var look: [String: Any] = [
            "thread_id": Self.thread, "computer": computer(state: "stopped"), "shared": false, "confirm": "demo-look-0725",
        ]
        guard mode != .clean else {
            look["repositories"] = []
            return look
        }
        look["repositories"] = [
            [
                "path": "workspace/deals",
                "uncommitted": ["count": 2, "shown": ["docs/northwind/pricing.md", "app/src/billing/quote.ts"]],
                "untracked": ["count": 1, "shown": ["docs/northwind/renewal-note.md"]],
                "unpushed": ["count": 1, "shown": ["4f2a9c1 Renewal pricing for Northwind"]],
            ],
            ["path": "workspace/handbook", "missing": true],
        ]
        return look
    }

    // MARK: Kept points

    /// After a stop that does nothing (`ended`), the computer told as it was, as the server tells it once the stop's job is done; after
    /// the live demo's first read of the points, that they changed (`checkpoints.changed`, told to their owner alone).
    public func told(after request: HTTPRequest) -> [[UInt8]] {
        if kept == .live, request.method == .get, request.path.hasSuffix("/computer/checkpoints"), reads.count == 1 {
            let data: [String: Any] = ["type": "checkpoints.changed", "channel_id": "", "object": ["thread_id": Self.thread], "schema_version": 1]
            return [DemoServer.sse("change", id: 7, data)]
        }
        guard mode == .ended, request.method == .post, request.path.hasSuffix("/computer:stop") else { return [] }
        let data: [String: Any] = [
            "type": "computer.changed", "thread_id": Self.thread, "channel_id": DemoCompany.recordedChannel, "object": computer(), "schema_version": 1,
        ]
        return [DemoServer.sse("change", id: 6, data)]
    }

    private func checkpoints(_ goldens: DemoGoldens) async -> HTTPResponse {
        let read = reads.next()
        switch kept {
        case .loading:
            try? await Task.sleep(for: .seconds(3600))
            return object(["checkpoints": []])
        case .refused:
            return (try? goldens.exchange("refusal-checkpoints-personal-mac", in: "wire").response) ?? HTTPResponse(status: 409, body: Data())
        case .empty: return object(["checkpoints": []])
        case .loaded: return object(["checkpoints": Self.points.map { point($0.id, $0.kind, $0.label, minutes: $0.minutes) }])
        case .live:
            var listed = Self.points.map { point($0.id, $0.kind, $0.label, minutes: $0.minutes) }
            if read > 1 { listed.insert(point("cp_demo_live", "auto_pre_turn", nil, minutes: 0.5), at: 0) }
            return object(["checkpoints": listed])
        }
    }

    /// What changed since a point (`documents?base=`, WIRE.md 4zt Y1), as ``changes`` asks.
    private func changedSince(_ goldens: DemoGoldens) async -> HTTPResponse {
        switch changes {
        case .reading:
            try? await Task.sleep(for: .seconds(3600))
            return object(["documents": []])
        case .failed: return (try? goldens.exchange("refusal-checkpoint-not-found", in: "wire").response) ?? HTTPResponse(status: 404, body: Data())
        case .none: return object(["documents": [], "changed_count": 0])
        case .few: return listed(Array(Self.changedFiles.prefix(3)), count: 3)
        case .many: return listed(Self.changedFiles, count: Self.changedFiles.count)
        case .truncated: return listed(Array(Self.changedFiles.prefix(8)), count: 8, truncated: true)
        }
    }

    private func listed(_ files: [(path: String, status: String)], count: Int, truncated: Bool = false) -> HTTPResponse {
        let modified = stamp(now().addingTimeInterval(-8 * 60))
        let documents = files.map { (file: (path: String, status: String)) -> [String: Any] in
            let name = String(file.path.split(separator: "/").last ?? "")
            let kind = name.hasSuffix(".md") ? "markdown" : "code"
            return ["path": file.path, "name": name, "kind": kind, "size_bytes": file.status == "deleted" ? 0 : 1_240, "modified_at": modified, "changed": true, "status": file.status]
        }
        var body: [String: Any] = ["base": "cp_demo_1", "changed_count": count, "documents": documents]
        if truncated { body["truncated"] = true }
        return object(body)
    }

    /// The demo's files changed since a point: the board's three first, then a workspace's worth.
    private static let changedFiles: [(path: String, status: String)] = {
        var files: [(path: String, status: String)] = [
            ("docs/northwind/pricing.md", "modified"), ("docs/northwind/renewal-note.md", "added"), ("docs/handbook.md", "deleted"),
            ("app/src/billing/quote.ts", "modified"), ("app/src/billing/tiers.ts", "added"), ("app/src/billing/discounts.ts", "modified"),
            ("app/src/billing/legacy-rates.ts", "deleted"), ("app/test/billing/quote.test.ts", "modified"), ("scripts/export-quotes.sh", "modified"),
        ]
        for index in 1 ... 37 { files.append(("app/src/regions/region-\(index).ts", index % 5 == 0 ? "added" : "modified")) }
        return files
    }()

    private func restored(_ id: String) async -> HTTPResponse {
        switch restore {
        case .hangs:
            try? await Task.sleep(for: .seconds(3600))
            return object([:])
        case .working:
            return object(["error": ["code": "turn_open", "message": "An agent turn is currently running in this thread."]])
        case .done:
            let point = Self.points.first { $0.id == id }
            let label = "Before restoring " + (point?.label ?? "a point")
            return object(["checkpoint": self.point(id, point?.kind ?? "manual", point?.label, minutes: point?.minutes ?? 0), "safety_checkpoint": self.point("cp_demo_safety", "pre_restore", label, minutes: 0)])
        }
    }

    /// The demo's points: two of the person's, then Sail's, the last of them days old.
    private static let points: [(id: String, kind: String, label: String?, minutes: Double)] = {
        var points: [(id: String, kind: String, label: String?, minutes: Double)] = [
            ("cp_demo_1", "manual", "Before the pricing change", 40), ("cp_demo_2", "manual", "Quote engine passing", 26 * 60),
            ("cp_demo_3", "auto_pre_turn", nil, 12), ("cp_demo_4", "auto_pre_turn", nil, 60), ("cp_demo_5", "pre_restore", "Before restoring Quote engine passing", 25 * 60),
        ]
        for day in 2 ... 15 { points.append(("cp_demo_old_\(day)", "auto_pre_turn", nil, Double(day) * 24 * 60)) }
        return points
    }()

    private func point(_ id: String, _ kind: String, _ label: String?, minutes: Double) -> [String: Any] {
        var point: [String: Any] = [
            "id": id, "snapshot_name": "cp-demo-" + id, "kind": kind, "created_at": stamp(now().addingTimeInterval(-minutes * 60)), "thread_id": Self.thread,
        ]
        if let label { point["label"] = label }
        if kind == "auto_pre_turn" { (point["agent"], point["agent_name"]) = ("claude-code", "Claude Code") }
        return point
    }

    private func label(_ body: Data?) -> String? {
        guard let body, let asked = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        return asked["label"] as? String
    }

    // MARK: Answers

    private func stamp(_ date: Date) -> String {
        Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date)
    }

    private func object(_ body: [String: Any], status: Int = 200) -> HTTPResponse {
        var body = body
        body["schema_version"] = 1
        let failed = body["error"] != nil
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        return HTTPResponse(status: failed ? 409 : status, headers: ["content-type": "application/json", "seq": "5"], body: data)
    }

    private func encoded(_ value: (some Encodable)?) -> HTTPResponse? {
        guard let value else { return nil }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var text = encoder.singleValueContainer()
            try text.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        guard let data = try? encoder.encode(value), var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        object["schema_version"] = 1
        return HTTPResponse(status: 200, headers: ["content-type": "application/json", "seq": "1"], body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }
}

/// How many times the demo's points were read, across the demo server's answers.
private final class Reads: Sendable {
    private let held = Mutex(0)

    var count: Int {
        held.withLock { $0 }
    }

    /// One more read: how many there have been, this one counted.
    func next() -> Int {
        held.withLock { (value: inout Int) -> Int in
            value += 1
            return value
        }
    }
}
