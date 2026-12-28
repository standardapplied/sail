import Foundation
import SailAPI
import Synchronization

/// The demo's knowledge (WIRE.md 4zu, 4zw), which the goldens record one file of: the company's, the first channel's and the person's
/// own, answered in the recorded shapes (`knowledge-list` and `knowledge-list-depth1`, `knowledge-counts`, `knowledge-file-read` and
/// `knowledge-file-read-raw`, `knowledge-grep`, `knowledge-diff` (`knowledge-diff-first`), `knowledge-revisions` (`knowledge-revisions-with-agent`), a write's `knowledge-file-created`, its
/// `knowledge-file-conflict` and `refusal-knowledge-protected`, a restore's `knowledge-file-restored-revision` or its
/// `refusal-knowledge-restore-conflict`, rows added as `knowledge-file-appended-by-id` or refused as
/// `refusal-knowledge-append-bad-columns` (recorded by path, its words the same), a rename's `knowledge-file-renamed`, `refusal-knowledge-rename-stale-revision` or
/// `refusal-knowledge-rename-conflict`, a delete's `knowledge-file-deleted`). The files and their words are plainly made up and never change. How the lists answer
/// (`-knowledge`), how a save, a restore, a row added and a rename do (`-knowledge-save`), how a history does (`-knowledge-history`) and
/// how an exact read does (`-knowledge-read`) are the launch's.
public struct DemoKnowledge: DemoScript {
    /// The lists: every scope's files; none; never answered; refused.
    public enum Mode: String, Sendable {
        case full, empty, loading, failed
    }

    /// A save, a restore of a version and a rename: taken; never answered; refused for someone else's write between; refused as
    /// protected; refused for someone else's move between, the file then read at `archive/` with its words unchanged.
    public enum Save: String, Sendable {
        case ok, hangs, conflict, refused, moved
    }

    /// An exact read: as the server sends it; without `raw` (an older server's windowed answer); of files past the phone's editing
    /// ceiling.
    public enum Reading: String, Sendable {
        case exact, windowed, large
    }

    /// A file's history: every version since its first; only its first; never answered; refused.
    public enum History: String, Sendable {
        case many, one, loading, failed
    }

    struct File {
        let id: String
        let scope: String
        let path: String
        let by: String
        let hours: Double
        let protected: Bool
        let text: String
        let revision: Int
    }

    /// The ids of files a frame opens (`-place knowledge-file:ID`).
    public enum Known {
        public static let pricing = "knw_demo_pricing", accounts = "knw_demo_accounts", agents = "knw_demo_agents", decisions = "knw_demo_decisions", launch = "knw_demo_launch"
    }

    private let mode: Mode
    private let save: Save
    private let history: History
    private let reading: Reading
    /// Every window of a file past its first is refused, for a frame of a next window that failed.
    private let moreFails: Bool
    /// The files someone else moved to `archive/` once a write over them was refused (`moved`).
    private let moves = Moves()
    private let now: @Sendable () -> Date

    public init(
        mode: Mode = .full, save: Save = .ok, history: History = .many, reading: Reading = .exact, moreFails: Bool = false,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.mode = mode
        self.save = save
        self.history = history
        self.reading = reading
        self.moreFails = moreFails
        self.now = now
    }

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let parts = request.path.split(separator: "?", maxSplits: 1).map(String.init)
        let path = parts.first ?? ""
        guard path.hasPrefix("/v1/knowledge") else { return nil }
        let query = Self.query(parts.count > 1 ? parts[1] : "")
        switch (request.method, path) {
        case (.get, "/v1/knowledge"): return await list(query)
        case (.get, "/v1/knowledge/grep"): return grep(query)
        case (.get, "/v1/knowledge/counts"): return counts()
        case (.put, "/v1/knowledge/file"): return await write(request, goldens)
        default: break
        }
        let rest = path.dropFirst("/v1/knowledge/".count).split(separator: "/").map(String.init)
        guard let id = rest.first else { return nil }
        if request.method == .post, rest.count == 1, id.hasSuffix(":restore") { return await restore(String(id.dropLast(":restore".count)), goldens) }
        if request.method == .post, rest.count == 1, id.hasSuffix(":append") { return await append(String(id.dropLast(":append".count)), request, goldens) }
        switch (request.method, rest.count) {
        case (.get, 1): return read(id, query)
        case (.get, 2) where rest[1] == "diff" && !Self.files.contains { $0.id == id }: return missing()
        case (.get, 2) where rest[1] == "diff" && moves.holds(id) && query["from"] != "0": return object(unchanged(id))
        case (.get, 2) where rest[1] == "diff" && query["from"] == "0": return try? goldens.exchange("knowledge-diff-first").with(body: first(id)).response
        case (.get, 2) where rest[1] == "diff": return try? goldens.exchange("knowledge-diff").with(body: diff(id)).response
        case (.get, 2) where rest[1] == "revisions": return await revisions(id)
        case (.delete, 1): return object(["id": id, "deleted_at": stamp(now())])
        case (.patch, 1): return await rename(id, request, goldens)
        default: return nil
        }
    }

    private func list(_ query: [String: String]) async -> HTTPResponse? {
        switch mode {
        case .loading:
            try? await Task.sleep(for: .seconds(3600))
            return nil
        case .failed:
            return object(["error": ["code": "unavailable", "message": "The server could not read knowledge just now.", "field_errors": []]], status: 503)
        case .empty:
            return object(query["depth"] == "1" ? ["folders": [], "files": []] : ["files": []])
        case .full:
            let scope = Self.scope(query)
            let prefix = query["prefix"] ?? ""
            let words = query["q"]?.lowercased()
            let held = Self.files.filter { $0.scope == scope && $0.path.hasPrefix(prefix) }
            if query["depth"] == "1" { return level(held, under: prefix) }
            let found = words.map { (typed: String) -> [File] in held.filter { $0.path.lowercased().contains(typed) || $0.text.lowercased().contains(typed) } } ?? held
            return object(["files": found.sorted { $0.path < $1.path }.map(row)])
        }
    }

    /// How many files each scope holds (WIRE.md 4zw, AA5): the demo's channel files are the first channel's.
    private func counts() -> HTTPResponse {
        let held = mode == .full ? Self.files : []
        let count = { (scope: String) -> Int in held.filter { $0.scope == scope }.count }
        let channels = count("channel") > 0 ? [Self.channel: count("channel")] : [:]
        return object(["company": count("company"), "person": count("person"), "channels": channels])
    }

    /// One level under `prefix` (WIRE.md 4zw, AA3): the folders right under it, each counted at any depth and protected where every
    /// file of it is, then the files right under it.
    private func level(_ held: [File], under prefix: String) -> HTTPResponse {
        var counts: [String: (count: Int, protected: Bool)] = [:]
        var files: [File] = []
        for file in held {
            let rest = file.path.dropFirst(prefix.count)
            guard let slash = rest.firstIndex(of: "/") else {
                files.append(file)
                continue
            }
            let path = prefix + rest[..<slash]
            let was = counts[path] ?? (0, true)
            counts[path] = (was.count + 1, was.protected && file.protected)
        }
        let folders = counts.keys.sorted().map { (path: String) -> [String: Any] in
            var folder: [String: Any] = ["path": path, "file_count": counts[path]?.count ?? 0]
            if counts[path]?.protected == true { folder["protected"] = true }
            return folder
        }
        return object(["folders": folders, "files": files.sorted { $0.path < $1.path }.map(row)])
    }

    private func grep(_ query: [String: String]) -> HTTPResponse? {
        let words = (query["pattern"] ?? "").lowercased()
        let scope = query["scope"].map { _ in Self.scope(query) }
        var matches: [[String: Any]] = []
        for file in Self.files where scope == nil || file.scope == scope {
            for (index, line) in file.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where line.lowercased().contains(words) {
                var match: [String: Any] = ["file_id": file.id, "scope": file.scope, "path": file.path, "revision": file.revision, "line": index + 1]
                match["text"] = String(line)
                (match["before"], match["after"]) = ([String](), [String]())
                if file.scope == "channel" { match["channel_id"] = Self.channel }
                matches.append(match)
            }
        }
        return object(["matches": Array(matches.prefix(20))])
    }

    private func read(_ id: String, _ query: [String: String]) -> HTTPResponse? {
        guard let held = Self.files.first(where: { $0.id == id }) else { return missing() }
        let file = moves.holds(id) ? Self.archived(held) : held
        let lines = file.text.split(separator: "\n", omittingEmptySubsequences: false)
        if query["raw"] == "true" {
            var exact: [String: Any] = [
                "file": row(file), "content": file.text, "start_line": 1, "end_line": lines.count, "total_lines": lines.count, "truncated": false,
            ]
            if reading != .windowed { exact["raw"] = true }
            return object(exact)
        }
        let start = max(1, Int(query["start_line"] ?? "") ?? 1)
        if moreFails, start > 1 {
            return object(["error": ["code": "unavailable", "message": "The server is busy; try again in a moment.", "field_errors": []]], status: 503)
        }
        let count = Int(query["line_count"] ?? "") ?? lines.count
        let end = min(lines.count, start + count - 1)
        let content = start <= end ? lines[(start - 1) ... (end - 1)].joined(separator: "\n") : ""
        return object([
            "file": row(file), "content": content, "start_line": start, "end_line": end, "total_lines": lines.count, "truncated": end < lines.count,
        ])
    }

    private func missing() -> HTTPResponse {
        object(["error": ["code": "not_found", "message": "Knowledge file not found.", "field_errors": []]], status: 404)
    }

    /// `file` as someone else's move left it: in `archive/`, a revision on, its words the same.
    private static func archived(_ file: File) -> File {
        let name = file.path.split(separator: "/").last.map(String.init) ?? file.path
        return File(id: file.id, scope: file.scope, path: "archive/" + name, by: "Chief of Staff", hours: 0, protected: file.protected, text: file.text, revision: file.revision + 1)
    }

    /// A move's diff: no line of the words changed.
    private func unchanged(_ id: String) -> [String: Any] {
        let path = Self.files.first { $0.id == id }.map { (file: File) -> String in Self.archived(file).path } ?? ""
        return ["file_id": id, "path": path, "from": 4, "to": 5, "changed": false, "additions": 0, "deletions": 0, "hunks": [Any](), "unified": ""]
    }

    private func diff(_ id: String) -> [String: Any] {
        let file = Self.files.first { $0.id == id }
        let line: (Int?, Int?, String, String) -> [String: Any] = { old, new, op, text in
            var made: [String: Any] = ["op": op, "text": text]
            if let old { made["old_line"] = old }
            if let new { made["new_line"] = new }
            return made
        }
        let lines: [[String: Any]] = [
            line(7, 7, "context", "## Renewal tiers"), line(8, 8, "context", ""), line(9, 9, "context", "- Team: $20 per seat"),
            line(10, 10, "context", "- Scale: $34 per seat"), line(11, nil, "delete", "- Scale annual: $32 per seat"), line(nil, 11, "add", "- Scale annual: $30 per seat"),
            line(12, 12, "context", ""),
        ]
        let hunk: [String: Any] = ["old_start": 7, "old_count": 6, "new_start": 7, "new_count": 6, "lines": lines]
        return [
            "file_id": id, "path": file?.path ?? "pricing.md", "from": 4, "to": 5, "changed": true, "additions": 1, "deletions": 1, "hunks": [hunk],
            "unified": "", "schema_version": 1,
        ]
    }

    /// The first version of file `id` against nothing (WIRE.md 4zy, AC3): every line of its words added.
    private func first(_ id: String) -> [String: Any] {
        let file = Self.files.first { $0.id == id }
        let words = (file?.text ?? "").split(separator: "\n", omittingEmptySubsequences: false)
        let lines = words.enumerated().map { (at: Int, text: Substring) -> [String: Any] in ["op": "add", "new_line": at + 1, "text": String(text)] }
        let hunk: [String: Any] = ["old_start": 0, "old_count": 0, "new_start": 1, "new_count": lines.count, "lines": lines]
        return [
            "file_id": id, "path": file?.path ?? "pricing.md", "from": 0, "to": 1, "changed": true, "additions": lines.count, "deletions": 0, "hunks": [hunk],
            "unified": "", "schema_version": 1,
        ]
    }

    /// Who wrote the demo's versions, newest first, over and over: the company's Chief of Staff, Ada, Codex, Mira, then Ada with no
    /// summary; each a person or an agent, as the server says.
    private static let authors: [(id: String, kind: String, name: String, summary: String)] = [
        (DemoThreads.chief, "agent", "Chief of Staff", "Added the annual Scale tier"), (DemoThreads.bob, "person", "Ada Lovelace", "Raised Team to $20"),
        (DemoThreads.codex, "agent", "Codex", "Priced against Q3 actuals"), ("fde_demo_mira", "person", "Mira Kim", "Discount rule"),
        (DemoThreads.bob, "person", "Ada Lovelace", ""),
    ]

    private func revisions(_ id: String) async -> HTTPResponse? {
        guard let file = Self.files.first(where: { $0.id == id }) else { return nil }
        switch history {
        case .loading:
            try? await Task.sleep(for: .seconds(3600))
            return nil
        case .failed:
            return object(["error": ["code": "unavailable", "message": "The server could not read this file's history just now.", "field_errors": []]], status: 503)
        case .one, .many:
            let oldest = history == .one ? file.revision : 1
            let versions = (oldest ... file.revision).reversed().map { (number: Int) -> [String: Any] in
                let author = Self.authors[(file.revision - number) % Self.authors.count]
                let at = now().addingTimeInterval(-(file.hours + Double(file.revision - number) * 30) * 3600)
                return [
                    "revision": number, "size_bytes": file.text.utf8.count, "line_count": 9, "author_id": author.id, "author_kind": author.kind, "author_name": author.name,
                    "summary": number == 1 ? "Created" : author.summary, "created_at": stamp(at),
                ]
            }
            return object(["file_id": id, "revisions": versions])
        }
    }

    /// Rows added to table `id` (WIRE.md 4zw AA8, 4zy AC7): the file a line longer at its next revision; refused as the recorded wrong
    /// width is.
    private func append(_ id: String, _ request: HTTPRequest, _ goldens: DemoGoldens) async -> HTTPResponse? {
        let sent = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any] ?? [:]
        guard let file = Self.files.first(where: { $0.id == id }) else { return nil }
        switch save {
        case .hangs:
            try? await Task.sleep(for: .seconds(3600))
            return nil
        case .conflict, .refused, .moved:
            return try? goldens.exchange("refusal-knowledge-append-bad-columns", in: "wire-next").response
        case .ok:
            let rows = sent["rows"] as? [[String]] ?? []
            let lines = rows.map { $0.joined(separator: ",") }
            let made = File(
                id: file.id, scope: file.scope, path: file.path, by: "Bob", hours: 0, protected: file.protected,
                text: ([file.text] + lines).joined(separator: "\n"), revision: file.revision + 1
            )
            return object(["file": row(made), "appended_lines": rows.count])
        }
    }

    /// A file moved to a new path (WIRE.md 4zw, AA2): the file there at its next revision; refused as changed since (4zy, AC6), or where
    /// the path is taken, in the recorded shapes.
    private func rename(_ id: String, _ request: HTTPRequest, _ goldens: DemoGoldens) async -> HTTPResponse? {
        let sent = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any] ?? [:]
        guard let file = Self.files.first(where: { $0.id == id }), let path = sent["path"] as? String else { return nil }
        switch save {
        case .hangs:
            try? await Task.sleep(for: .seconds(3600))
            return nil
        case .conflict, .moved:
            if save == .moved { moves.add(id) }
            return try? goldens.exchange("refusal-knowledge-rename-stale-revision").with(body: conflict(file)).response
        case .refused:
            let taken: [String: Any] = ["error": ["code": "conflict", "message": "A knowledge file already exists at '\(path)'.", "field_errors": []], "schema_version": 1]
            return try? goldens.exchange("refusal-knowledge-rename-conflict").with(body: taken).response
        case .ok:
            let made = File(id: id, scope: file.scope, path: path, by: "Bob", hours: 0, protected: file.protected, text: file.text, revision: file.revision + 1)
            return object(["file": row(made)])
        }
    }

    private func restore(_ id: String, _ goldens: DemoGoldens) async -> HTTPResponse? {
        guard let file = Self.files.first(where: { $0.id == id }) else { return nil }
        switch save {
        case .hangs:
            try? await Task.sleep(for: .seconds(3600))
            return nil
        case .conflict, .moved:
            if save == .moved { moves.add(id) }
            return try? goldens.exchange("refusal-knowledge-restore-conflict").with(body: conflict(file)).response
        case .refused:
            return try? goldens.exchange("refusal-knowledge-protected").response
        case .ok:
            let made = File(id: id, scope: file.scope, path: file.path, by: "Bob", hours: 0, protected: file.protected, text: file.text, revision: file.revision + 1)
            return object(["file": row(made)])
        }
    }

    private func write(_ request: HTTPRequest, _ goldens: DemoGoldens) async -> HTTPResponse? {
        switch save {
        case .hangs:
            try? await Task.sleep(for: .seconds(3600))
            return nil
        case .conflict, .moved:
            let sent = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any] ?? [:]
            let held = Self.files.first { $0.path == sent["path"] as? String } ?? Self.pricing
            if save == .moved { moves.add(held.id) }
            return try? goldens.exchange("knowledge-file-conflict").with(body: conflict(held)).response
        case .refused:
            return try? goldens.exchange("refusal-knowledge-protected").response
        case .ok:
            let sent = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any] ?? [:]
            let path = sent["path"] as? String ?? "untitled.md"
            let held = Self.files.first { $0.path == path }
            let revision = (sent["expected_revision"] as? Int ?? 0) + 1
            let text = sent["content"] as? String ?? ""
            let made = File(
                id: held?.id ?? "knw_demo_new", scope: sent["scope"] as? String ?? "company", path: path, by: "Bob", hours: 0, protected: false,
                text: text, revision: revision
            )
            return object(["file": row(made)], status: held == nil ? 201 : 200)
        }
    }

    /// Someone else's write between, as the server refuses a write, a restore or a rename over it: `file` one revision on, by the company's Chief
    /// of Staff a minute ago.
    private func conflict(_ file: File) -> [String: Any] {
        let current = file.revision + 1
        return [
            "current_revision": current, "error": ["code": "conflict", "field_errors": [], "message": "Knowledge file '\(file.path)' is at revision \(current)."],
            "schema_version": 1, "updated_at": stamp(now().addingTimeInterval(-60)), "updated_by": DemoThreads.chief, "updated_by_name": "Chief of Staff",
        ]
    }

    private func row(_ file: File) -> [String: Any] {
        let at = stamp(now().addingTimeInterval(-file.hours * 3600))
        var row: [String: Any] = [
            "id": file.id, "scope": file.scope, "path": file.path, "size_bytes": reading == .large ? 600_000 : file.text.utf8.count,
            "line_count": file.text.split(separator: "\n", omittingEmptySubsequences: false).count, "revision": file.revision, "protected": file.protected,
            "created_by": "fde_demo", "created_by_name": file.by, "created_at": at, "updated_by": "fde_demo", "updated_by_name": file.by, "updated_at": at,
        ]
        if file.scope == "channel" { row["channel_id"] = Self.channel }
        if file.scope == "person" { row["owner_id"] = "fde_00000000000000000000000000000002" }
        return row
    }

    private func stamp(_ date: Date) -> String {
        Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date)
    }

    private func object(_ body: [String: Any], status: Int = 200) -> HTTPResponse {
        var body = body
        body["schema_version"] = 1
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        return HTTPResponse(status: status, headers: ["content-type": "application/json", "seq": "5"], body: data)
    }

    static func query(_ text: String) -> [String: String] {
        var made: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            made[parts[0]] = parts[1].removingPercentEncoding ?? parts[1]
        }
        return made
    }

    static func scope(_ query: [String: String]) -> String {
        query["scope"] ?? "company"
    }

    /// The demo's first channel, whose knowledge the channel's files are.
    static let channel = DemoCompany.recordedChannel

    static let files: [File] = company + channelFiles + mine

    /// The file a save the demo cannot place is refused as written over.
    private static let pricing = company[1]

    private static let company: [File] = [
        File(id: Known.agents, scope: "company", path: "AGENTS.md", by: "Ada Lovelace", hours: 74, protected: true, text: agentsText, revision: 6),
        File(id: Known.pricing, scope: "company", path: "pricing.md", by: "Chief of Staff", hours: 2, protected: false, text: pricingText, revision: 4),
        File(id: Known.accounts, scope: "company", path: "accounts.csv", by: "Codex", hours: 26, protected: false, text: accountsText, revision: 12),
        File(id: "knw_demo_glossary", scope: "company", path: "glossary.md", by: "Mira Kim", hours: 340, protected: false, text: "# Glossary\n\n- **Seat**: one person who signs in.", revision: 2),
        File(id: "knw_demo_refunds", scope: "company", path: "policies/refunds.md", by: "Ada Lovelace", hours: 90, protected: true, text: "# Refunds\n\nWithin 30 days, in full.", revision: 3),
        File(id: "knw_demo_discounts", scope: "company", path: "policies/discounts.md", by: "Ada Lovelace", hours: 120, protected: true, text: "# Discounts\n\nAt 50 seats.", revision: 2),
        File(id: "knw_demo_security", scope: "company", path: "policies/security.md", by: "Ada Lovelace", hours: 400, protected: true, text: "# Security\n\nSSO on Scale.", revision: 1),
        File(id: "knw_demo_travel", scope: "company", path: "policies/travel.md", by: "Ada Lovelace", hours: 500, protected: true, text: "# Travel\n\nBook a week ahead.", revision: 1),
        File(id: "knw_demo_northwind", scope: "company", path: "customers/northwind.md", by: "Codex", hours: 5, protected: false, text: "# Northwind\n\n120 seats, annual.", revision: 7),
        File(id: "knw_demo_contoso", scope: "company", path: "customers/contoso.md", by: "Mira Kim", hours: 30, protected: false, text: "# Contoso\n\n64 seats.", revision: 3),
        File(id: "knw_demo_fabrikam", scope: "company", path: "customers/fabrikam.md", by: "Codex", hours: 52, protected: false, text: "# Fabrikam\n\n48 seats.", revision: 2),
        File(id: Known.launch, scope: "company", path: "playbooks/launch.md", by: "Mira Kim", hours: 6, protected: false, text: launchText, revision: 3),
        File(id: "knw_demo_renewal", scope: "company", path: "playbooks/renewal.md", by: "Chief of Staff", hours: 8, protected: false, text: "# Renewal\n\nStart 60 days out.", revision: 5),
        File(id: "knw_demo_onboarding", scope: "company", path: "playbooks/onboarding.md", by: "Ada Lovelace", hours: 200, protected: false, text: "# Onboarding\n\nA call in week one.", revision: 2),
    ]

    private static let channelFiles: [File] = [
        File(id: Known.decisions, scope: "channel", path: "decisions.md", by: "Bob", hours: 1, protected: false, text: "# Decisions\n\n- Offer annual billing on Team.\n- Ship SSO before Q2 rollout.", revision: 2),
        File(id: "knw_demo_pipeline", scope: "channel", path: "pipeline.csv", by: "Codex", hours: 3, protected: false, text: "account,stage,seats\nNorthwind,Renewal,120\nContoso,Proposal,64", revision: 9),
        File(id: "knw_demo_acme", scope: "channel", path: "call-notes/acme.md", by: "Mira Kim", hours: 28, protected: false, text: "# Acme call\n\nThey want SSO.", revision: 1),
    ]

    private static let mine: [File] = [
        File(id: "knw_demo_prefs", scope: "person", path: "preferences.md", by: "Bob", hours: 50, protected: false, text: "# Preferences\n\nShort answers.", revision: 3),
        File(id: "knw_demo_style", scope: "person", path: "writing-style.md", by: "Bob", hours: 300, protected: false, text: "# Writing style\n\nPlain words.", revision: 1),
    ]

    private static let pricingText = """
    # Pricing

    What we charge and why. Agents read this before quoting.

    ## Renewal tiers

    - Team: $20 per seat
    - Scale: $34 per seat
    - Scale annual: $30 per seat

    ## Discounts

    Discounts apply at 50 seats. Anything above 15% needs Ada.
    """

    private static let launchText = """
    # Launch checklist

    Before a plan goes live, _every_ box below is ticked.

    - [x] Price agreed with **Ada**
    - [ ] Terms sent to the account
    - [ ] Billing set up in [the portal](https://billing.example.com)

    | Plan  | Seats | Price |
    |-------|------:|------:|
    | Team  |    20 |   $20 |
    | Scale |    50 |   $34 |

    > Ask Ada before any discount above 15%.

    Run `sail company knowledge read pricing.md` to check, and read [the terms][terms].

    [terms]: https://terms.example.com
    """

    private static let agentsText = """
    # Agents

    How every agent in Harbor Works works.

    ## Before quoting

    1. Read `pricing.md`.
    2. Check the account in `accounts.csv`.
    3. Ask Ada for anything above 15%.

    ## Never

    - Promise a date for SSO.
    - Share another customer's numbers.
    """

    private static let accountsText: String = {
        let named = ["Northwind", "Contoso", "Fabrikam", "Tailspin", "Wingtip", "Litware", "Adatum", "Proseware", "Lucerne", "Woodgrove"]
        let owners = ["Ada", "Mira"]
        var lines = ["account,owner,seats,plan,renews"]
        for index in 0 ..< 412 {
            let name = named[index % named.count] + (index < named.count ? "" : " \(index / named.count + 1)")
            let plan = index % 3 == 0 ? "Scale" : "Team"
            lines.append("\(name),\(owners[index % 2]),\(120 - index % 100),\(plan),2027-0\(index % 9 + 1)-15")
        }
        return lines.joined(separator: "\n")
    }()
}

/// The demo files someone else moved since the person read them, by id.
private final class Moves: Sendable {
    private let held = Mutex<Set<String>>([])

    func add(_ id: String) {
        held.withLock { (ids: inout Set<String>) -> Void in _ = ids.insert(id) }
    }

    func holds(_ id: String) -> Bool {
        held.withLock { (ids: inout Set<String>) -> Bool in ids.contains(id) }
    }
}
