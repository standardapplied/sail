import CryptoKit
import Foundation
import SailAPI
import SailSession
import SailTouchLook
import SwiftUI
import UIKit

/// The demo's artifacts (WIRE.md section 4za, R2 section 4zg), which no golden records: a thread of the first channel, "Q1 board
/// pack", whose agent published one artifact of every kind and whose messages refer to them, to a thread, to a file and to a skill;
/// its artifacts' list in the state a launch asks; and each artifact's bytes, made here, small and plainly a demo's: a PDF of one
/// page, a picture of bars, a few lines of code, words, a page with a script and a picture from elsewhere, neither of which the app
/// lets run or load. Shaped as the server's `ArtifactStore.Artifact.toWire()` writes them.
public struct DemoArtifacts: DemoScript {
    /// What the thread's list holds.
    public enum Mode: String, Sendable {
        case kinds, none, failed, many
    }

    /// How an artifact's bytes arrive: at once, half of them then nothing more, or refused as gone.
    public enum Bytes: String, Sendable {
        case arrive, hang, gone
    }

    /// The thread the demo's artifacts are of (`-place thread:ID`).
    public static let thread = "00000000-0000-7000-8000-000000000720"
    /// The ids of the artifacts a launch may open (`-place artifact:ID`).
    public enum Known {
        public static let pdf = "art_demo_pack", sheet = "art_demo_model", slides = "art_demo_deck", doc = "art_demo_memo", html = "art_demo_page"
        public static let code = "art_demo_retry", image = "art_demo_chart", data = "art_demo_accounts", file = "art_demo_logs", large = "art_demo_recording"
        /// An SVG with a script and a picture from elsewhere; a page published as a PDF; bytes no viewer reads; words past the text
        /// view's cap.
        public static let svg = "art_demo_logo", lying = "art_demo_summary", binary = "art_demo_export", long = "art_demo_server_log"
        /// A configuration profile, which the app never opens and shares only once the person confirms.
        public static let profile = "art_demo_profile"
    }

    private let mode: Mode
    private let bytes: Bytes
    private let now: @Sendable () -> Date
    /// Every artifact's bytes, made once: its size and hash are theirs, as the server's are.
    private let contents: [String: Data]

    @MainActor
    public init(mode: Mode = .kinds, bytes: Bytes = .arrive, now: @escaping @Sendable () -> Date = { Date() }) {
        contents = Self.contents(many: mode == .many)
        self.mode = mode
        self.bytes = bytes
        self.now = now
    }

    public func answer(_ request: HTTPRequest, goldens _: DemoGoldens) async -> HTTPResponse? {
        let path = request.path.split(separator: "?", maxSplits: 1).map(String.init)
        let query = path.count > 1 ? path[1] : ""
        let thread = "/v1/threads/\(Self.thread)"
        guard request.method == .get else { return nil }
        switch path.first ?? "" {
        case thread: return ok(threadRow())
        case thread + "/messages": return ok(MessagePage(messages: messages(), lastReadSeq: 3))
        case thread + "/artifacts": return list(query: query)
        case "/v1/artifacts": return found(query: query)
        case let route where route.hasPrefix("/v1/artifacts/") && !route.hasSuffix("/content"):
            let id = String(route.dropFirst("/v1/artifacts/".count))
            guard let artifact = all.first(where: { $0.id == id }) else { return gone() }
            return ok(ArtifactAnswer(artifact: artifact))
        default: return nil
        }
    }

    public func stream(_ request: HTTPRequest) async -> HTTPStream? {
        let path = request.path
        guard request.method == .get, path.hasPrefix("/v1/artifacts/"), path.hasSuffix("/content") else { return nil }
        let id = String(path.dropFirst("/v1/artifacts/".count).dropLast("/content".count))
        guard bytes != .gone, let artifact = all.first(where: { $0.id == id }) else {
            let body = gone().body
            return HTTPStream(status: 404, body: AsyncThrowingStream { $0.yield(Array(body)); $0.finish() })
        }
        let content = contents[artifact.id] ?? Data()
        let hangs = bytes == .hang
        let shown = hangs ? content.prefix(max(content.count * 2 / 5, 1)) : content[...]
        let body = AsyncThrowingStream<[UInt8], any Error> { body in
            Task {
                for start in stride(from: shown.startIndex, to: shown.endIndex, by: 4096) {
                    body.yield(Array(shown[start ..< min(start + 4096, shown.endIndex)]))
                }
                if hangs { try? await Task.sleep(for: .seconds(3600)) }
                body.finish()
            }
        }
        return HTTPStream(status: 200, headers: ["content-length": String(content.count), "etag": "\"\(artifact.contentHash)\""], body: body)
    }

    // MARK: The thread

    private func threadRow() -> ChannelThread {
        let me = DemoThreads.me, at = now().addingTimeInterval(-40 * 60)
        let claude = ChannelThread.Agent(id: DemoThreads.claude, forPerson: me, direct: .known(.owner), directEffective: .known(.owner))
        return ChannelThread(
            id: Self.thread, channelID: DemoCompany.recordedChannel, title: "Q1 board pack", visibility: .known(.channel), owner: me, participants: [me],
            last: .init(seq: 3, author: DemoThreads.claude, text: "The page and the helper are up too.", at: now().addingTimeInterval(-6 * 60)), activity: 3_000,
            lastReadSeq: 3, computer: .init(kind: .known(.none), state: .known(.none)), createdAt: at, direct: .known(.owner), agent: claude, agents: [claude]
        )
    }

    private func messages() -> [ChannelMessage] {
        let at = { (minutes: Double) in now().addingTimeInterval(-minutes * 60) }
        let thread = Self.thread
        func said(_ seq: Int, _ author: String, _ words: String, _ minutes: Double, refs: [MessageRef]? = nil, mentions: [String]? = nil) -> ChannelMessage {
            ChannelMessage(
                id: "\(thread).\(seq)", threadID: thread, seq: seq, author: author, at: at(minutes), kind: .known(.text), text: words, mentions: mentions, event: seq, refs: refs
            )
        }
        func artifact(_ id: String) -> MessageRef {
            MessageRef(kind: .known(.artifact), id: id, label: all.first { $0.id == id }?.filename)
        }
        return [
            said(1, DemoThreads.me, "<@\(DemoThreads.claude)> put the Q1 board pack together: the deck, the model and a memo.", 40, mentions: [DemoThreads.claude]),
            said(2, DemoThreads.claude, "Done. The pack and the model are below; I followed the header thread's layout and the office skill.", 12, refs: [
                artifact(Known.pdf), artifact(Known.sheet), artifact(Known.slides), artifact(Known.doc),
                MessageRef(kind: .known(.thread), id: DemoThreads.Known.shipHeader, label: "Ship the terminal header"),
                MessageRef(kind: .known(.file), id: "reports/q1/notes.md", label: "notes.md"),
                MessageRef(kind: .known(.skill), id: "sail-office", label: "Office tools"),
            ]),
            said(3, DemoThreads.claude, "The page and the helper are up too.", 6, refs: [
                artifact(Known.html), artifact(Known.code), artifact(Known.image), artifact(Known.data), artifact(Known.file),
            ]),
        ]
    }

    // MARK: The artifacts

    private var all: [Artifact] {
        let base = now()
        func made(_ id: String, _ title: String, _ kind: Artifact.Kind, _ mime: String, _ file: String, minutes: Double) -> Artifact {
            let at = base.addingTimeInterval(-minutes * 60)
            return Artifact(
                id: id, title: title, kind: .known(kind), mimeType: mime, filename: file, contentHash: Self.hash(contents[id] ?? Data()), sizeBytes: (contents[id] ?? Data()).count,
                scope: .known(.thread), channelID: DemoCompany.recordedChannel, threadID: Self.thread, ownerID: DemoThreads.me, createdBy: DemoThreads.claude,
                workspacePath: "reports/q1/" + file, sourceURL: id == Known.pdf ? "https://drive.example.com/demo/q1-board-pack" : nil, createdAt: at, updatedAt: at
            )
        }
        let kinds = [
            made(Known.pdf, "Q1 board pack", .pdf, "application/pdf", "q1-board-pack.pdf", minutes: 11),
            made(Known.sheet, "Revenue model", .sheet, "text/csv", "revenue-model.csv", minutes: 11.5),
            made(Known.slides, "Board deck", .slides, "application/vnd.openxmlformats-officedocument.presentationml.presentation", "board-deck.pptx", minutes: 12),
            made(Known.doc, "Launch memo", .doc, "text/markdown", "launch-memo.md", minutes: 12.5),
            made(Known.html, "Pricing page draft", .html, "text/html", "pricing.html", minutes: 6),
            made(Known.code, "Retry with backoff", .code, "text/x-swift", "Retry.swift", minutes: 6.5),
            made(Known.image, "Churn by cohort", .image, "image/png", "churn-by-cohort.png", minutes: 7),
            made(Known.data, "Accounts export", .data, "application/json", "accounts.json", minutes: 7.5),
            made(Known.file, "Build log", .file, "application/octet-stream", "build.log", minutes: 8),
            made(
                Known.large, "Board review recording, the full two hours with every question the board asked and every answer", .file, "video/mp4",
                "board-review.mp4", minutes: 30
            ),
            made(Known.svg, "Logo, dark", .image, "image/svg+xml", "logo.svg", minutes: 9),
            made(Known.lying, "Q1 summary", .pdf, "application/pdf", "q1-summary.pdf", minutes: 9.5),
            made(Known.binary, "Raw export", .data, "application/octet-stream", "export.bin", minutes: 10),
            made(Known.long, "Server log", .file, "text/plain", "server.log", minutes: 10.5),
            made(Known.profile, "Office Wi-Fi", .file, "application/x-apple-aspen-config", "office-wifi.mobileconfig", minutes: 11.2),
        ]
        guard mode == .many else { return kinds }
        return kinds + (1 ... 100).map { index in
            made("art_demo_note_\(index)", "Weekly note \(index)", .doc, "text/markdown", "weekly-note-\(index).md", minutes: 60 + Double(index) * 90)
        }
    }

    private func list(query: String) -> HTTPResponse? {
        switch mode {
        case .failed:
            return HTTPResponse(status: 500, body: (try? JSONSerialization.data(withJSONObject: [
                "error": ["code": "internal", "message": "The artifacts database is busy. Try again in a moment."], "schema_version": 1,
            ])) ?? Data())
        case .none: return ok(ArtifactPage(artifacts: []))
        case .kinds, .many:
            let sorted = all.sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
            let from = query.split(separator: "&").first { $0.hasPrefix("cursor=") }.flatMap { Int($0.dropFirst("cursor=".count)) } ?? 0
            let page = Array(sorted.dropFirst(from).prefix(50))
            return ok(ArtifactPage(artifacts: page, next: from + 50 < sorted.count ? String(from + 50) : nil))
        }
    }

    /// The artifacts whose title or file name hold every word of the query (`GET /v1/artifacts?q=`), newest change first, 20 a page;
    /// with no query, every artifact, as the thread's list holds them (Home's).
    private func found(query: String) -> HTTPResponse? {
        let items = URLComponents(string: "https://demo/?" + query)?.queryItems ?? []
        guard items.contains(where: { $0.name == "q" }) else { return list(query: query) }
        let words = (items.first { $0.name == "q" }?.value ?? "").lowercased().split(separator: " ").map(String.init)
        let matching = all.filter { artifact in words.allSatisfy { (artifact.title + " " + artifact.filename).lowercased().contains($0) } }
            .sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
        let from = items.first { $0.name == "cursor" }?.value.flatMap(Int.init) ?? 0
        let limit = items.first { $0.name == "limit" }?.value.flatMap(Int.init) ?? 50
        return ok(ArtifactPage(artifacts: Array(matching.dropFirst(from).prefix(limit)), next: from + limit < matching.count ? String(from + limit) : nil))
    }

    private func gone() -> HTTPResponse {
        HTTPResponse(status: 404, body: (try? JSONSerialization.data(withJSONObject: ["error": ["code": "not_found", "message": "Artifact not found."], "schema_version": 1])) ?? Data())
    }

    private func ok(_ value: some Encodable) -> HTTPResponse? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var text = encoder.singleValueContainer()
            try text.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        guard let data = try? encoder.encode(value), var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        object["schema_version"] = 1
        return HTTPResponse(status: 200, headers: ["content-type": "application/json", "seq": "1"], body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    // MARK: The bytes, made here

    /// The SHA-256 of `data`, as the server writes an artifact's `content_hash`.
    private static func hash(_ data: Data) -> String {
        CryptoKit.SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor
    private static func contents(many: Bool) -> [String: Data] {
        var made = words.mapValues { Data($0.utf8) }
        made[Known.pdf] = pdf()
        made[Known.image] = chart()
        made[Known.slides] = Data("Demo deck.\n".utf8)
        made[Known.profile] = Data("<?xml version=\"1.0\"?>\n<plist version=\"1.0\"><dict><key>PayloadDisplayName</key><string>Demo Wi-Fi</string></dict></plist>\n".utf8)
        made[Known.large] = Data(count: SessionStore.artifactFetchLimit + 1)
        made[Known.binary] = Data((0 ..< 2048).map { UInt8($0 % 256) })
        let line = "2026-12-24T09:00:00Z demo server: request served in 12 ms\n"
        made[Known.long] = Data((String(repeating: line, count: 4_000) + String(repeating: "x", count: 200_000) + "\n").utf8)
        if many { for index in 1 ... 100 { made["art_demo_note_\(index)"] = Data("# Weekly note \(index)\n\nDemo data.\n".utf8) } }
        return made
    }

    private static let words: [String: String] = [
        Known.sheet: "Month,Revenue,Customers\nJanuary,41200,318\nFebruary,44950,331\nMarch,49800,352\n",
        Known.doc: "# Launch memo\n\nDemo data. The Q1 launch moves to the second week of April.\n\n- The deck is final.\n- The model is in the sheet.\n",
        Known.code: """
        /// Demo code: retries `work` with a doubling wait, at most `times` times.
        func retry<T>(times: Int = 3, _ work: () async throws -> T) async throws -> T {
            var wait = Duration.milliseconds(200)
            for _ in 1 ..< times {
                do { return try await work() } catch { try await Task.sleep(for: wait) }
                wait *= 2
            }
            return try await work()
        }

        """,
        Known.data: "{\n  \"demo\": true,\n  \"accounts\": [\n    {\"name\": \"Harbor Labs\", \"seats\": 42},\n    {\"name\": \"Northwind\", \"seats\": 17}\n  ]\n}\n",
        Known.file: "demo build log\n[ok] compile\n[ok] test 412 passed\n",
        Known.svg: """
        <?xml version="1.0"?>
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 200 120" width="200" height="120">
        <rect x="10" y="10" width="180" height="100" rx="12" fill="#0e1217"/>
        <text x="100" y="70" font-size="28" text-anchor="middle" fill="#f6f1e9">demo</text>
        <image href="https://tracker.example.com/pixel.png" width="1" height="1"/>
        <script>document.documentElement.innerHTML = "<text>A script ran</text>"</script>
        </svg>
        """,
        Known.lying: """
        <!doctype html><html><head><meta name="viewport" content="width=device-width">
        <link rel="stylesheet" href="https://tracker.example.com/style.css"></head><body style="font:17px -apple-system;margin:24px">
        <h1>Q1 summary (demo)</h1><p>Published as a PDF, but it is a page: the app shows it as one, with nothing fetched.</p>
        <img src="https://tracker.example.com/open.png" alt=""></body></html>
        """,
        Known.html: """
        <!doctype html><html><head><meta name="viewport" content="width=device-width"><style>
        body{font:17px -apple-system,sans-serif;margin:24px;line-height:1.5}h1{font-size:24px;margin:0 0 8px}
        .plan{padding:12px 0}.price{font-size:28px;font-weight:600}
        </style></head><body>
        <h1>Pricing (demo)</h1><p>Two plans for the demo company.</p>
        <div class="plan"><div>Team</div><div class="price">$12</div><div>per seat a month</div></div>
        <div class="plan"><div>Company</div><div class="price">$24</div><div>per seat a month</div></div>
        <img src="https://tracker.example.com/pixel.png" alt="">
        <script>document.body.innerHTML = "<h1>A script ran</h1>"</script>
        <p><a href="https://example.com">A link that goes nowhere from here</a></p>
        </body></html>
        """,
    ]

    /// A one-page PDF that says it is a demo's.
    @MainActor
    private static func pdf() -> Data {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        return UIGraphicsPDFRenderer(bounds: page).pdfData { context in
            context.beginPage()
            let title: [NSAttributedString.Key: Any] = [.font: UIFont.preferredFont(forTextStyle: .largeTitle)]
            let body: [NSAttributedString.Key: Any] = [.font: UIFont.preferredFont(forTextStyle: .body)]
            NSAttributedString(string: "Q1 board pack", attributes: title).draw(at: CGPoint(x: 72, y: 72))
            NSAttributedString(string: "Demo data. Revenue grew 21% over the quarter; churn held at 2.1%.", attributes: body).draw(in: CGRect(x: 72, y: 140, width: 468, height: 200))
        }
    }

    /// A picture of four bars, in the design's own inks.
    @MainActor
    private static func chart() -> Data {
        let size = CGSize(width: 640, height: 400)
        let bars = UIColor(Color(Look.light.text)), ground = UIColor(Color(Look.light.surface))
        return UIGraphicsImageRenderer(size: size).pngData { context in
            ground.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            bars.setFill()
            for (index, height) in [220.0, 180, 140, 90].enumerated() {
                context.fill(CGRect(x: 80 + Double(index) * 130, y: 340 - height, width: 80, height: height))
            }
        }
    }
}
