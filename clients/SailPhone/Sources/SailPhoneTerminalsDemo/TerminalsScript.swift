import Foundation
import SailAPI
import SailPhoneSession

/// The Terminals' part of the demo server: `GET /v1/terminals` as the server recorded it with sessions that ask something (WIRE.md 4t,
/// `wire-next/terminals-attention`), a second computer made from it, a ticket for each session and a rename answered, so the real
/// store and client list, rename and attach as they do against a server. What the launch asks:
///
///     -terminals-empty    no computer runs a terminal (the recorded empty list)
///     -terminals-failed   the list is refused (the recorded refusal)
///     -terminals-loading  the list is never answered
///     -terminals-one      one computer, the recorded one
///
/// A second computer is the recorded one with its sessions renamed and what they ask changed, as a test alters a golden; nothing else
/// is typed here that the server did not send.
public struct TerminalsScript: DemoScript {
    public enum Mode: Equatable, Sendable {
        case two, one, empty, failed, loading
    }

    public let mode: Mode
    private let now: @Sendable () -> Date

    public init(mode: Mode, now: @escaping @Sendable () -> Date = { Date() }) {
        self.mode = mode
        self.now = now
    }

    /// The script the launch arguments ask for; nil with no `-fake`.
    public init(arguments: [String], now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
        let modes: [(String, Mode)] = [
            ("-terminals-empty", .empty), ("-terminals-failed", .failed), ("-terminals-loading", .loading), ("-terminals-one", .one),
        ]
        mode = modes.first { arguments.contains($0.0) }?.1 ?? .two
    }

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let path = request.path
        if request.method == .get, path == "/v1/terminals" { return await terminals(goldens) }
        if request.method == .post, path.hasSuffix(":ticket") || path.hasSuffix("%3Aticket"), path.contains("/terminal") { return ticket(request, goldens) }
        if request.method == .patch, path.contains("/terminal/sessions/") { return titled(request, goldens) }
        return nil
    }

    // MARK: The list

    private func terminals(_ goldens: DemoGoldens) async -> HTTPResponse? {
        do {
            switch mode {
            case .loading:
                try? await Task.sleep(for: .seconds(3600))
                return nil
            case .empty:
                return try goldens.exchange("terminals-empty").response
            case .failed:
                return try goldens.exchange("refusal-terminals-forbidden").response
            case .one, .two:
                let recorded = try goldens.exchange("terminals-attention", in: "wire-next")
                var body = try recorded.object()
                let computers = (body["terminals"] as? [[String: Any]] ?? []).map { computer -> [String: Any] in
                    var computer = computer
                    computer["channel_id"] = Self.app
                    return computer
                }
                body["terminals"] = (mode == .two ? computers + computers.map(Self.another) : computers).map(fresh)
                return try recorded.with(body: body).response
            }
        } catch {
            return nil
        }
    }

    /// The sessions' times measured back from now, as the recorded ones are from the day the server recorded them: opened a few hours,
    /// minutes ago, and what they ask asked a little after.
    private func fresh(_ computer: [String: Any]) -> [String: Any] {
        var computer = computer
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let opened: [TimeInterval] = [3 * 3600, 52 * 60, 14 * 60, 5 * 60]
        var sessions = computer["sessions"] as? [[String: Any]] ?? []
        for index in sessions.indices {
            let at = now().addingTimeInterval(-opened[min(index, opened.count - 1)])
            sessions[index]["created_at"] = format.format(at)
            if sessions[index]["attention"] != nil {
                var attention = sessions[index]["attention"] as? [String: Any] ?? [:]
                attention["at"] = format.format(at.addingTimeInterval(opened[min(index, opened.count - 1)] * 0.8))
                sessions[index]["attention"] = attention
            }
        }
        computer["sessions"] = sessions
        return computer
    }

    /// A second computer from the recorded one: its thread and title, its sessions named and asking differently.
    private static func another(_ computer: [String: Any]) -> [String: Any] {
        var other = computer
        other["channel_id"] = Self.infra
        other["thread_id"] = "00000000-0000-7000-8000-000000000056"
        other["title"] = "Migrate the billing tables"
        other["thread_state"] = "working"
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

    /// The demo company's channels the computers' threads belong to: the recorded one, "app", and the first added, "infra".
    private static let app = "00000000-0000-7000-8000-000000000001", infra = "00000000-0000-7000-8000-000000000900"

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
