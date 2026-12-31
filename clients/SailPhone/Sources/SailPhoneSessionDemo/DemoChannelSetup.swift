import Foundation
import SailAPI

/// The demo server's answers for a channel's Setup (`-fake-setup MODE`, `-setup-write MODE`): every channel's setup and the company's
/// templates, from the server's goldens (`wire-next/channel-setup`, `wire-next/templates`) with a second template and a connector
/// whose sign-in ended, and what a write of them answers.
public struct DemoChannelSetup: DemoScript {
    /// What a channel is set up with: all four; its template alone; all but a template; nothing, to one who may only read; never
    /// answered; refused; gone for the person.
    public enum Mode: String, Sendable {
        case full, template, noTemplate = "no-template", empty, loading, failed, gone
    }

    /// How an assignment, an attach and a detach answer: taken, never, or refused in the recorded words.
    public enum Write: String, Sendable {
        case ok, hangs, refused
    }

    let mode: Mode
    let write: Write

    public init(mode: Mode = .full, write: Write = .ok) {
        self.mode = mode
        self.write = write
    }

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let parts = request.path.split(separator: "?")[0].split(separator: "/").map(String.init)
        if request.method == .get {
            switch parts {
            case ["v1", "templates"]: return try? templates(goldens)
            case ["v1", "whoami"] where mode == .empty: return try? reader(goldens)
            case let route where route.count == 4 && route[1] == "channels" && route[3] == "setup": return await setup(of: route[2], goldens: goldens)
            default: return nil
            }
        }
        guard parts.count >= 4, parts[1] == "channels", parts[3] == "template" || parts[3] == "skills" else { return nil }
        switch write {
        case .hangs:
            try? await Task.sleep(for: .seconds(3600))
            return nil
        case .refused: return try? goldens.exchange("refusal-template-not-admin").response
        case .ok: return parts[3] == "template" ? try? assigned(to: parts[2], goldens: goldens) : nil
        }
    }

    private func setup(of channel: String, goldens: DemoGoldens) async -> HTTPResponse? {
        switch mode {
        case .loading:
            try? await Task.sleep(for: .seconds(3600))
            return nil
        case .failed: return DemoFoundations.refused(503, code: "unavailable", "The server could not read this channel. Try again in a moment.")
        case .gone: return DemoFoundations.refused(404, code: "not_found", "Channel not found.")
        case .full, .template, .noTemplate, .empty: return try? recorded(goldens, channel: channel)
        }
    }

    private func recorded(_ goldens: DemoGoldens, channel: String) throws -> HTTPResponse {
        let exchange = try goldens.exchange("channel-setup", in: "wire-next")
        var body = try exchange.with(body: try exchange.object()).object()
        let recorded = body["channel_id"] as? String ?? ""
        let text = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self).replacingOccurrences(of: recorded, with: channel)
        body = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
        var environment = try goldens.exchange("environment").object()
        environment["channel_id"] = channel
        DemoFoundations.sized(&environment)
        (body["template"], body["environment"]) = ("backend", environment)
        var connectors = body["connectors"] as? [[String: Any]] ?? []
        if var ended = connectors.first {
            (ended["id"], ended["name"], ended["slug"]) = ("con_demo_setup", "Support Mailbox", "support-mailbox")
            (ended["provider"], ended["status"], ended["config"]) = ("google_workspace", "needs_reauth", [String: Any]())
            connectors.append(ended)
        }
        body["connectors"] = connectors
        if mode == .template || mode == .empty {
            for list in ["agents", "skills", "auto_attached_skills", "connectors"] { body[list] = [Any]() }
        }
        if mode == .noTemplate || mode == .empty {
            (body["template"], body["environment"]) = (nil, try goldens.exchange("environment-not-set-up").object().merging(["channel_id": channel]) { _, new in new })
        }
        return try exchange.with(body: body).response
    }

    private func templates(_ goldens: DemoGoldens) throws -> HTTPResponse {
        let exchange = try goldens.exchange("templates", in: "wire-next")
        var body = try exchange.object()
        var templates = body["templates"] as? [[String: Any]] ?? []
        if var second = templates.first {
            (second["slug"], second["name"], second["description"]) = ("data", "Data analysis", "Python, notebooks and the warehouse client.")
            templates.append(second)
        }
        body["templates"] = templates
        return try exchange.with(body: body).response
    }

    private func assigned(to channel: String, goldens: DemoGoldens) throws -> HTTPResponse {
        let exchange = try goldens.exchange("channel-template-assigned", in: "wire-next")
        var body = try exchange.object()
        body["channel_id"] = channel
        var environment = body["environment"] as? [String: Any] ?? [:]
        environment["channel_id"] = channel
        body["environment"] = environment
        return try exchange.with(body: body).response
    }

    /// The person as one who may only read.
    private func reader(_ goldens: DemoGoldens) throws -> HTTPResponse {
        let exchange = try goldens.exchange("whoami", in: "http")
        var body = try exchange.object()
        (body["capabilities"], body["role"]) = (["read"], "member")
        return try exchange.with(body: body).response
    }
}
