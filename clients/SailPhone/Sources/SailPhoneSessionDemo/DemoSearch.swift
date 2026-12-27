import Foundation
import SailAPI
import Synchronization

/// The demo's search (WIRE.md 4x, `GET /v1/search`), which the recorded golden answers for one query only: a small fake index over
/// the demo's own threads (their titles, and each one's newest line as a message), four demo people and the demo's knowledge files
/// (their paths and words, WIRE.md 4zx), matched as the server
/// matches (each word of the query the start of a word, case and diacritics aside), ranked newest first, paged by offset, in the
/// state a launch asks (`-fake-search`): found, nothing found, a server that cannot search, one that refuses the query, long and
/// hostile words, one that never answers, or one that answers the first search and never a later one.
public struct DemoSearch: DemoScript {
    public enum Mode: String, Sendable {
        case found, none, failed, refused, long, hangs, later
    }

    private let mode: Mode
    private let now: @Sendable () -> Date
    private let asked = Asked()

    public init(mode: Mode = .found, now: @escaping @Sendable () -> Date = { Date() }) {
        self.mode = mode
        self.now = now
    }

    /// How many searches were asked, for ``Mode/later``.
    private final class Asked: Sendable {
        let count = Mutex(0)

        func next() -> Int {
            count.withLock { value in
                value += 1
                return value
            }
        }
    }

    public func answer(_ request: HTTPRequest, goldens _: DemoGoldens) async -> HTTPResponse? {
        guard request.method == .get, request.path == "/v1/search" || request.path.hasPrefix("/v1/search?") else { return nil }
        let items = URLComponents(string: "https://demo" + request.path)?.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }
        let query = (value("q") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let number = asked.next()
        switch mode {
        case .hangs: await Self.never()
        case .later where number > 1: await Self.never()
        case .failed: return Self.refusal(503, "internal", "Search is not available while the server rebuilds its index. Try again in a minute.")
        case .refused: return Self.refusal(422, "invalid_request", "Search query must be between 2 and 200 characters.")
        default: break
        }
        guard (2 ... 200).contains(query.unicodeScalars.count) else { return Self.refusal(422, "invalid_request", "Search query must be between 2 and 200 characters.") }
        let scope = value("scope") ?? "all"
        let limit = value("limit").flatMap(Int.init) ?? 20
        let from = value("before").flatMap { Int($0.dropFirst("o".count)) } ?? 0
        let index = mode == .none ? Index() : mode == .long ? Self.hostile(now()) : Index(now: now(), channel: value("channel_id"))
        let words = Self.words(query)
        func page<Row>(_ rows: [Row], text: (Row) -> String) -> ([Row], String?) {
            let matching = rows.filter { Self.matches(text($0), words) }
            let shown = Array(matching.dropFirst(from).prefix(limit))
            return (shown, ["threads", "messages"].contains(scope) && from + limit < matching.count ? "o\(from + limit)" : nil)
        }
        let (threads, threadsNext) = scope == "all" || scope == "threads" ? page(index.threads) { $0.title } : ([], nil)
        let (messages, messagesNext) = scope == "all" || scope == "messages" ? page(index.messages) { $0.text } : ([], nil)
        let people = scope == "all" || scope == "people"
            ? Array(index.people.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.handle.localizedCaseInsensitiveContains(query) }.prefix(limit)) : []
        let artifacts = scope == "all" || scope == "artifacts" ? Array(index.artifacts.filter { Self.matches($0.title, words) }.prefix(limit)) : []
        let knowledge = scope == "all" || scope == "knowledge" ? Array(index.knowledge.filter { Self.matches($0.path + " " + $0.snippet, words) }.prefix(limit)) : []
        let found = knowledge.map { Self.snipped($0, words) }
        let results = SearchResults(query: query, messages: messages, threads: threads, people: people, artifacts: artifacts, knowledge: found, next: threadsNext ?? messagesNext)
        return Self.ok(results)
    }

    // MARK: The index

    private struct Index {
        var threads: [SearchThread] = []
        var messages: [SearchMessage] = []
        var people: [SearchPerson] = []
        var artifacts: [SearchArtifact] = []
        var knowledge: [SearchKnowledge] = []

        init() {}

        init(threads: [SearchThread], messages: [SearchMessage], people: [SearchPerson]) {
            self.threads = threads
            self.messages = messages
            self.people = people
        }

        /// The demo's threads and their newest lines, in channel `channel` alone where one is named.
        init(now: Date, channel: String?) {
            let company = DemoCompany()
            let names = [DemoCompany.recordedChannel: company.first.name].merging(company.channels.enumerated().map { (DemoCompany.id($0), $1.name) }) { one, _ in one }
            let all = DemoThreads(company: company, seq: "1", now: { now }).all.filter { channel == nil || $0.channelID == channel }
                .sorted { $0.last.at > $1.last.at }
            threads = all.map { thread in
                SearchThread(
                    id: thread.id, channelID: thread.channelID, channelName: names[thread.channelID] ?? "app", title: thread.title, snippet: thread.title,
                    activity: thread.activity ?? 0, lastAt: thread.last.at, visibility: thread.visibility
                )
            }
            messages = all.map { thread in
                SearchMessage(
                    id: "\(thread.id).\(thread.last.seq)", threadID: thread.id, channelID: thread.channelID, channelName: names[thread.channelID] ?? "app",
                    threadTitle: thread.title, seq: thread.last.seq, author: thread.last.author, text: thread.last.text, snippet: thread.last.text, at: thread.last.at
                )
            }
            artifacts = DemoSearch.artifacts(now: now).filter { channel == nil || $0.channelID == channel }
            knowledge = DemoSearch.knowledge(now: now, names: names).filter { channel == nil || $0.channelID == channel }
            people = [
                SearchPerson(id: DemoThreads.bob, handle: "ada", name: "Ada Lovelace"),
                SearchPerson(id: DemoThreads.me, handle: "uday", name: "Uday Demo"),
                SearchPerson(id: "fde_demo_grace", handle: "grace", name: "Grace Hopper"),
                SearchPerson(id: "fde_demo_alan", handle: "alan", name: "Alan Turing"),
            ]
        }
    }

    /// The artifacts of the demo's other threads that a search finds beside the threads (WIRE.md 4zp, T2): a composer's `@` list
    /// offers them.
    private static func artifacts(now: Date) -> [SearchArtifact] {
        let app = DemoCompany.recordedChannel, at = now.addingTimeInterval(-7200)
        func made(_ id: String, _ title: String, _ kind: Artifact.Kind, _ file: String) -> SearchArtifact {
            SearchArtifact(
                id: id, title: title, kind: .known(kind), mimeType: "application/octet-stream", filename: file, contentHash: "demo", sizeBytes: 2048,
                scope: .known(.channel), channelID: app, channelName: "app", ownerID: DemoThreads.bob, createdBy: DemoThreads.claude, snippet: title,
                createdAt: at, updatedAt: at
            )
        }
        return [
            made("art_demo_release_checklist", "Release checklist", .doc, "release-checklist.md"),
            made("art_demo_revenue_forecast", "Revenue forecast, next year", .sheet, "revenue-forecast.csv"),
        ]
    }

    /// The demo's knowledge files as a search finds them, newest change first, each with all its words as its snippet until a query
    /// cuts it (``snipped(_:_:)``).
    private static func knowledge(now: Date, names: [String: String]) -> [SearchKnowledge] {
        DemoKnowledge.files.sorted { $0.hours < $1.hours }.map { file in
            let channel = file.scope == "channel" ? DemoKnowledge.channel : nil
            return SearchKnowledge(
                id: file.id, scope: Open(rawValue: file.scope), channelID: channel,
                channelName: channel.flatMap { names[$0] }, path: file.path, sizeBytes: file.text.utf8.count, lineCount: file.text.split(separator: "\n").count,
                revision: file.revision, protected: file.protected, updatedBy: DemoThreads.bob, updatedByName: file.by,
                updatedAt: now.addingTimeInterval(-file.hours * 3600), snippet: file.text
            )
        }
    }

    /// A file found cut, as the server's snippet is, to the first line of its words that holds the query, else its first line.
    private static func snipped(_ found: SearchKnowledge, _ words: [String]) -> SearchKnowledge {
        let lines = found.snippet.split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let line = lines.first { matches($0, words) } ?? lines.first ?? ""
        return SearchKnowledge(
            id: found.id, scope: found.scope, channelID: found.channelID, channelName: found.channelName, path: found.path, sizeBytes: found.sizeBytes,
            lineCount: found.lineCount, revision: found.revision, protected: found.protected, updatedBy: found.updatedBy, updatedByName: found.updatedByName,
            updatedAt: found.updatedAt, snippet: line
        )
    }

    /// Long words, and words that try to reorder or hide themselves, for a frame of how rows hold them (`-fake-search long`).
    private static func hostile(_ now: Date) -> Index {
        let app = DemoCompany.recordedChannel
        let long = "Northwind renewal: every clause the legal team asked about, the pricing table for all three regions, the SLA credits and the "
            + "termination terms, gathered in one place before Friday's call"
        let snippet = "…the customer asked whether the Northwind credits roll over when the plan changes mid-quarter, and whether the pricing "
            + "holds for the regions added after signing, which the contract does not say plainly…"
        let at = now.addingTimeInterval(-3600)
        return Index(
            threads: [
                SearchThread(id: DemoThreads.Known.release, channelID: app, channelName: "support-triage-with-a-very-long-name-indeed", title: long, snippet: long, lastAt: at),
                SearchThread(
                    id: DemoThreads.Known.launchChecklist, channelID: app, channelName: "app", title: "Northwind \u{202E}lacitirc\u{202C} rollout\u{200B}\n\tplan",
                    snippet: "Northwind \u{202E}lacitirc\u{202C} rollout plan", lastAt: at, visibility: .known(.restricted)
                ),
            ],
            messages: [
                SearchMessage(
                    id: "\(DemoThreads.Known.release).3", threadID: DemoThreads.Known.release, channelID: app, channelName: "app", threadTitle: long, seq: 3,
                    author: DemoThreads.bob, text: snippet, snippet: snippet, at: at
                ),
                SearchMessage(
                    id: "\(DemoThreads.Known.shipHeader).5", threadID: DemoThreads.Known.shipHeader, channelID: app, channelName: "app", threadTitle: nil, seq: 5,
                    author: "fde_demo_gone", text: "Northwind\u{2066} \u{0007}totals\u{2069}\r\nare in", snippet: "Northwind\u{2066} \u{0007}totals\u{2069}\r\nare in", at: at
                ),
            ],
            people: [SearchPerson(id: "fde_demo_long", handle: "northwind-procurement-desk", name: "Northwind procurement desk for the EMEA renewals")]
        )
    }

    // MARK: Matching, as the server matches

    private static func words(_ query: String) -> [String] {
        query.split { !($0.isLetter || $0.isNumber || $0 == "_") }.prefix(12).map { fold(String($0)) }
    }

    private static func matches(_ text: String, _ words: [String]) -> Bool {
        let own = text.split { !($0.isLetter || $0.isNumber || $0 == "_") }.map { fold(String($0)) }
        return !words.isEmpty && words.allSatisfy { word in own.contains { $0.hasPrefix(word) } }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    // MARK: Answers

    private static func never() async {
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
    }

    private static func refusal(_ status: Int, _ code: String, _ message: String) -> HTTPResponse {
        let body: [String: Any] = ["error": ["code": code, "message": message, "schema_version": 1], "schema_version": 1]
        return HTTPResponse(status: status, headers: ["content-type": "application/json"], body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }

    private static func ok(_ value: some Encodable) -> HTTPResponse? {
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
