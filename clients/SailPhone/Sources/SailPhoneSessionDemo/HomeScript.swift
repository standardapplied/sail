import Foundation
import SailAPI

/// Home's two reads across every channel as a launch asks the demo to play them (`-home NAME`), for frames of each of its states:
/// what needs the person (the active inbox) and the threads at work (`GET /v1/running`).
///
/// - `busy`: as the demo's threads and inbox hold them (the default; the script answers nothing).
/// - `quiet`: nothing at work (the inbox is emptied by the launch, `-fake-inbox empty`).
/// - `loading`: neither read answers, nor the company's agents nor every artifact, for the skeleton rows.
/// - `failed`: the server answers both with an error.
/// - `long`: 120 threads at work, read 50 a page, with titles longer than any row, a quarter of them in the channel with the longest
///   name, for the counts, the channel's tag cut at its width, and the Working list.
public struct HomeScript: DemoScript {
    public enum Mode: String, Sendable {
        case busy, quiet, loading, failed, long
    }

    public let mode: Mode

    public init(mode: Mode) {
        self.mode = mode
    }

    public func answer(_ request: HTTPRequest, goldens _: DemoGoldens) async -> HTTPResponse? {
        let path = request.path
        let running = request.method == .get && (path == "/v1/running" || path.hasPrefix("/v1/running?"))
        let inbox = request.method == .get && (path == "/v1/inbox" || path.hasPrefix("/v1/inbox?")) && !path.contains("state=done")
        let sections = request.method == .get && (path == "/v1/company/agents" || path == "/v1/artifacts" || path.hasPrefix("/v1/artifacts?limit"))
        if mode == .loading, sections {
            try? await Task.sleep(for: .seconds(3600))
            return nil
        }
        guard running || inbox else { return nil }
        switch mode {
        case .busy: return nil
        case .quiet: return running ? Self.page([], query: "") : nil
        case .loading:
            try? await Task.sleep(for: .seconds(3600))
            return nil
        case .failed: return HTTPResponse(status: 503, body: Data())
        case .long: return running ? Self.page(Self.many, query: Self.query(of: path)) : nil
        }
    }

    private static func query(of path: String) -> String {
        path.split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
    }

    private static func page(_ threads: [ChannelThread], query: String) -> HTTPResponse? {
        let page = DemoThreads.page(threads, query: query)
        guard let data = try? encoder.encode(page), var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        object["schema_version"] = 1
        guard let body = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return HTTPResponse(status: 200, headers: ["content-type": "application/json", "seq": "1"], body: body)
    }

    /// The demo's many threads at work: long titles, each in one of the company's channels, its agent on a step of its own.
    static let many: [ChannelThread] = {
        let titles = [
            "Migrate every customer's billing records to the new ledger before the quarter closes on Friday",
            "Reconcile the October invoices against the bank feed",
            "Draft the security questionnaire answers for Northwind's procurement team",
            "Benchmark the terminal renderer on the oldest supported iPhone",
        ]
        let steps = ["Reading the ledger's schema", "Matching 412 transactions", "Writing section 4 of 9", "Running the frame-time suite"]
        let channels = [DemoCompany.recordedChannel, DemoCompany.id(0), DemoCompany.id(1), DemoCompany.id(3)]
        let base = Date()
        return (0 ..< 120).map { index in
            let id = DemoThreads.id(5_000 + index), at = base.addingTimeInterval(-Double(index * 3 + 2) * 60)
            let agent = index % 3 == 0 ? DemoThreads.codex : DemoThreads.claude
            return ChannelThread(
                id: id, channelID: channels[index % channels.count], title: titles[index % titles.count], visibility: .known(.channel), owner: DemoThreads.me,
                participants: [DemoThreads.me], last: .init(seq: 2, author: agent, text: steps[index % steps.count], at: at), activity: 10_000 - index, lastReadSeq: 2,
                computer: .init(kind: .known(.none), state: .known(.none)), createdAt: at, direct: .known(.owner),
                agent: .init(id: agent, forPerson: DemoThreads.me, direct: .known(.owner), directEffective: .known(.owner)),
                turn: .init(turnID: id + ".turn", agent: agent, since: at, doing: steps[index % steps.count])
            )
        }
    }()

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        return encoder
    }()
}
