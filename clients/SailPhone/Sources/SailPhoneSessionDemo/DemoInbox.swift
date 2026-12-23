import Foundation
import SailAPI

/// What the demo's inbox holds: every kind of item the server sends (a company agent's post and plan to approve, an agent the server
/// paused, a permission's approval, a question, a limit an agent reached, a task that waits on the person, a review, a mention), open,
/// snoozed and done, built from the recorded inbox's own item (its fields, nothing the server did not send) with the demo company's
/// channels and times measured back from now. Asked for the list the person chose, it answers as the server does: the active list
/// holds the open and the snoozed, the done list those marked done.
public struct DemoInbox: Sendable {
    /// What the inbox answers: its items, none, or that the server cannot be reached.
    public enum Mode: String, Sendable {
        case full, empty, failed
    }

    public let mode: Mode

    public init(_ mode: Mode = .full) {
        self.mode = mode
    }

    private struct Seed {
        enum Place { case open, snoozedUntilTomorrow, snoozedUntilReply, done }
        let kind: String
        let thread: String
        let text: String
        let channel: Int
        let minutesAgo: Double
        let place: Place
        var unread = true
        /// The answers the ask's card offers (`options` on the wire), for an ask or an approval.
        var options: [String]?
        /// What a company agent asks leave for (`approval`), for an approval its row settles.
        var approval: Approval?
        /// The company agent the server paused, for an `agent_paused` item.
        var paused: InboxItem.Paused?
    }

    /// The thread an inbox item is for, as ``DemoThreads`` holds it: the item's own words, asked of the person where the item asks.
    struct ThreadSeed {
        let id: String
        let title: String
        /// 0 is the recorded channel, then the company's added ones.
        let channel: Int
        let kind: String
        let text: String
        let minutesAgo: Double
        let options: [String]?
        let approval: Approval?
        let done: Bool
        let unread: Bool
    }

    /// Where the inbox's threads' ids begin: clear of the company's own threads (``DemoThreads``).
    static let threadBase = 1_000

    static func threadID(_ index: Int) -> String {
        "00000000-0000-7000-8000-" + String(format: "%012d", threadBase + index)
    }

    /// The thread of each item, so every row opens a thread that says what the row says.
    static var threads: [ThreadSeed] {
        seeds.enumerated().map { index, seed in
            ThreadSeed(
                id: threadID(index), title: seed.thread, channel: seed.channel, kind: seed.kind, text: seed.text, minutesAgo: seed.minutesAgo, options: seed.options,
                approval: seed.approval, done: seed.place == .done, unread: seed.unread
            )
        }
    }

    /// Channel 0 is the recorded channel, then the company's added ones in order (infra, design, release-notes, …).
    private static let seeds: [Seed] = [
        Seed(
            kind: "approval", thread: "Northwind renewal", text: "Approve outbound post to # sales: \(post)", channel: 0, minutesAgo: 9, place: .open,
            options: ["allow", "allow_always", "deny"],
            approval: Approval(
                action: .known(.postMessage), agent: "claude-code", routineID: chiefOfStaff, routineName: "Chief of Staff", targetChannelName: "sales", text: post,
                alwaysAllowScope: .init(kind: "channel_outbound_post", channelName: "sales")
            )
        ),
        Seed(
            kind: "approval", thread: "Chief of Staff", text: "Approve spawning 3 child threads?", channel: 2, minutesAgo: 22, place: .open, options: ["allow", "deny"],
            approval: Approval(action: .known(.spawnPlan), agent: "claude-code", routineID: chiefOfStaff, routineName: "Chief of Staff", spawnPlan: [
                .init(title: "CTO questions"), .init(title: "Insurance checks"), .init(title: "October invoice"),
            ])
        ),
        Seed(
            kind: "agent_paused", thread: "Eng Lead", text: "Eng Lead paused after 3 failures: It could not reach GitHub.", channel: 0, minutesAgo: 41, place: .open,
            paused: InboxItem.Paused(routineID: engLead, routineName: "Eng Lead", failures: 3, reason: "It could not reach GitHub.")
        ),
        Seed(kind: "approval", thread: "Staging migration", text: "Run the migration on staging", channel: 0, minutesAgo: 60, place: .open, options: ["allow", "deny"]),
        Seed(kind: "limit", thread: "Prod Monitor paused", text: "3 failures in a row, last 07:02", channel: 1, minutesAgo: 80, place: .open),
        Seed(kind: "waits", thread: "Review the copy", text: "Waits on you: Review the copy", channel: 3, minutesAgo: 95, place: .open),
        Seed(kind: "mention", thread: "Ship the inbox", text: "Bob, the inbox is ready to try.", channel: 0, minutesAgo: 190, place: .open, unread: false),
        Seed(kind: "review", thread: "Update the design spec", text: "Ready for your review", channel: 2, minutesAgo: 1_500, place: .open),
        Seed(kind: "review", thread: "Tighten the onboarding copy", text: "Ready for your review", channel: 0, minutesAgo: 3_000, place: .open, unread: false),
        Seed(kind: "ask", thread: "Q1 launch plan", text: "Which region goes first?", channel: 1, minutesAgo: 600, place: .snoozedUntilTomorrow),
        Seed(kind: "waits", thread: "Rotate the staging keys", text: "Waits on you: Rotate the staging keys", channel: 1, minutesAgo: 2_000, place: .snoozedUntilReply, unread: false),
        Seed(kind: "mention", thread: "Hotfix 1.4.2", text: "Uday, can you confirm the rollout?", channel: 0, minutesAgo: 4_000, place: .done, unread: false),
        Seed(kind: "approval", thread: "Stamp release", text: "Write current date into stamp.txt", channel: 3, minutesAgo: 5_000, place: .done, unread: false),
        Seed(kind: "review", thread: "Pricing page refresh", text: "Ready for your review", channel: 2, minutesAgo: 9_000, place: .done, unread: false),
    ]

    /// The words the demo's company agent asks leave to post, and the routines that ask.
    private static let post = "@Jon the Northwind renewal is due Friday and the contract still shows last year's seats."
    private static let chiefOfStaff = "00000000-0000-7000-8000-000000000072", engLead = "00000000-0000-7000-8000-000000000082"

    /// The answer to `GET /v1/inbox` for `done` (the done list) or the active one, from the recorded inbox `recorded` and the
    /// demo's `company`, as of `now`; nil where it fails.
    func answer(recorded: DemoGoldens.Exchange, company: DemoCompany, done: Bool, now: Date) throws -> DemoGoldens.Exchange? {
        if mode == .failed { return nil }
        var body = try recorded.object()
        let template = (body["items"] as? [[String: Any]])?.first ?? [:]
        let channels = [DemoCompany.recordedChannel] + company.channels.indices.map { DemoCompany.id($0) }
        let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let items: [[String: Any]] = mode == .empty ? [] : try Self.seeds.enumerated().compactMap { index, seed in
            guard (seed.place == .done) == done else { return nil }
            var item = template
            item["id"] = "00000000-0000-7000-8000-" + String(format: "%012d", 700 + index)
            item["thread_id"] = Self.threadID(index)
            item["channel_id"] = channels[min(seed.channel, channels.count - 1)]
            item["kind"] = seed.kind
            item["thread_title"] = seed.thread
            item["text"] = seed.text
            item["unread"] = seed.unread
            item["message"] = seed.options == nil ? nil : Self.threadID(index) + ".2"
            item["options"] = seed.options
            item["approval"] = try seed.approval.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
            if let paused = seed.paused {
                (item["routine_id"], item["routine_name"]) = (paused.routineID, paused.routineName)
                (item["consecutive_failures"], item["paused_reason"]) = (paused.failures, paused.reason)
            }
            let at = now.addingTimeInterval(-seed.minutesAgo * 60)
            item["at"] = stamp.format(at)
            switch seed.place {
            case .open: item["state"] = "open"
            case .snoozedUntilTomorrow:
                item["state"] = "snoozed"
                item["snoozed_until"] = stamp.format(now.addingTimeInterval(20 * 3_600))
            case .snoozedUntilReply:
                item["state"] = "snoozed"
                item["snoozed_until"] = "next_reply"
            case .done:
                item["state"] = "done"
                item["done_at"] = stamp.format(at.addingTimeInterval(600))
            }
            return item
        }
        let open = mode == .empty ? 0 : Self.seeds.filter { $0.place == .open }.count
        body["items"] = items
        body["next"] = nil
        body["inbox_open"] = open
        body["inbox_needs_you"] = mode == .empty ? 0 : Self.seeds.filter { $0.place == .open && $0.kind != "review" }.count
        return try recorded.with(body: body)
    }
}
