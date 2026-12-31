import AppKit
import Foundation
import SailAPI
import SailControls
import SailLook
import SailPanels
import SailSession
import SailShell
import SwiftUI

/// A channel's setup in the main window, under the channel's header with its side panel beside it, over the shots' control plane, drawn
/// by AppKit at 2x in both looks through what the person would do: a channel with all four sections; one with its template alone, to
/// someone who only reads; one with nothing yet, to an admin, who is offered each section, and to someone who only reads; a skill
/// being attached; a template refused, with what to do; the menus of Attach a skill and Change template open; and a setup that could
/// not be read, and one of a channel that is gone. The window is never ordered in, and stands off every screen, as its menus float
/// in panels of their own.
@MainActor
enum ChannelSetupShots {
    enum Stand: String, CaseIterable {
        case full, template, offers, empty, attaching, refused, skills, templates, failed, gone

        /// The person may write, and is an admin.
        var admin: Bool {
            ![.template, .empty].contains(self)
        }
    }

    /// The channel whose setup shows, chosen in the shots' side panel.
    nonisolated static let channel = "c2"
    private static let size = CGSize(width: Shots.size.width, height: 1160)

    static func run(into folder: URL) async throws {
        for (lookName, look) in [("light", Look.light), ("dark", Look.dark)] {
            for stand in Stand.allCases {
                try await draw(stand, look: look, to: folder.appending(path: "channel-setup-\(stand.rawValue)-\(lookName).png"))
            }
        }
    }

    private static func draw(_ stand: Stand, look: Look, to url: URL) async throws {
        let (shell, channels, terminals, _, _) = await Shots.models(Shots.scenes[0], look: look)
        let place = ChannelSetupPlace(), store = SessionStore(client: SailClient(transport: ChannelSetupDesk(stand: stand), token: "shots"))
        let capabilities: [Open<Capability>] = stand.admin ? [.known(.read), .known(.write), .known(.admin)] : [.known(.read)]
        place.standing = { AgentsStanding(Whoami(role: .known(stand.admin ? .admin : .viewer), capabilities: capabilities)) }
        place.now = { ConfigureDesk.now }
        store.onChange = { [weak place] _ in place?.heard() }
        store.start()
        await ConfigureShots.until { store.me != nil }
        place.show(channel, of: store)
        await ConfigureShots.until { place.model?.page.state != .reading && (!stand.admin || place.model?.page.skillChoices.isEmpty == false || place.model?.page.state != .shown) }
        let members = ChannelMembers(people: [.init(name: "Uday Chandra", you: true), .init(name: "Ada Lovelace")], agents: ["Claude Code"])
        let header = ChannelHeader(name: "infra", members: members, parts: ChannelPart.tabs, chosen: .setup, look: look, mono: Shots.labels)
        let view = Shots.framed(shell: shell, channels: channels, terminals: terminals, inbox: InboxPanelModel(), look: look, direction: .leftToRight) {
            VStack(spacing: 0) {
                Placed(view: header).frame(height: HeaderMeasure.height)
                ChannelSetupSurface(shell: shell, place: place, mono: Shots.mono).environment(\.drawsOffscreen, false)
            }
        }
        .frame(width: size.width, height: size.height)
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: view)
        try await settle(window)
        try await act(stand, on: place, in: window)
        try write(window, to: url)
        MenuPresenter.shown?.close()
        place.show(nil, of: nil)
        store.stop()
    }

    /// What `stand` shows done as the person would do it.
    private static func act(_ stand: Stand, on place: ChannelSetupPlace, in window: NSWindow) async throws {
        guard let model = place.model else { return }
        switch stand {
        case .full, .template, .offers, .empty, .failed, .gone: return
        case .attaching: model.attach(skill: "s5")
        case .refused:
            model.assign(template: "data")
            await ConfigureShots.until { model.refusal != nil }
        case .skills: try press(ChannelSetupIDs.offer(ChannelSetupIDs.section(.skills)), in: window)
        case .templates: try press(ChannelSetupIDs.offer(ChannelSetupIDs.template), in: window)
        }
        try await settle(window)
    }

    private static func press(_ id: String, in window: NSWindow) throws {
        NSApplication.shared.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        defer { NSApplication.shared.accessibilitySetValue(false, forAttribute: ShellIDs.assistive) }
        window.displayIfNeeded()
        guard ShellIDs.element(id, in: window)?.accessibilityPerformPress?() == true else { throw CocoaError(.validationMissingMandatoryProperty) }
    }

    /// What changed drawn, once what fades in stands whole.
    private static func settle(_ window: NSWindow) async throws {
        for _ in 0 ..< 3 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .seconds(Look.Timing.panel))
        }
    }

    /// `window`'s content, and over it the menu open in its own panel.
    private static func write(_ window: NSWindow, to url: URL) throws {
        guard let content = window.contentView else { throw CocoaError(.fileWriteUnknown) }
        let image = try SettingsShots.drawn(content)
        if let menu = window.childWindows?.first, let box = menu.contentView, let context = NSGraphicsContext(bitmapImageRep: image) {
            let floating = NSImage(size: box.bounds.size)
            floating.addRepresentation(try SettingsShots.drawn(box))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            floating.draw(in: window.convertFromScreen(menu.frame))
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let png = image.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
        print(url.path)
    }

    /// An AppKit view stood in the frame, as the app's window hosts it.
    private struct Placed: NSViewRepresentable {
        let view: NSView

        func makeNSView(context _: Context) -> NSView {
            view
        }

        func updateNSView(_: NSView, context _: Context) {}
    }
}

/// What the shots' control plane answers a channel's setup with, by the frame drawn; everything else as ``ConfigureDesk`` does.
struct ChannelSetupDesk: Transport {
    let stand: ChannelSetupShots.Stand

    private static let setup = "GET /v1/channels/\(ChannelSetupShots.channel)/setup"

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        switch String(request.route.prefix { $0 != "?" }) {
        case Self.setup where stand == .failed: throw .unreachable("The connection to the server was lost.")
        case Self.setup where stand == .gone: return Self.answer(404, Self.refusal("not_found", "Channel not found."))
        case Self.setup: return Self.answer(200, body)
        case "GET /v1/templates": return Self.answer(200, ["schema_version": 1, "templates": Self.templates])
        case "GET /v1/skills": return Self.answer(200, ["schema_version": 1, "skills": Self.skills])
        case "PUT /v1/channels/\(ChannelSetupShots.channel)/template":
            let said = "Template data sets no size, so no sandbox can be made from it."
            return Self.answer(422, Self.refusal("invalid_request", said, remedy: "Set its size on its Environment page, then choose it again."))
        case "GET /v1/channels/\(ChannelSetupShots.channel)/skills" where stand == .attaching:
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
            throw .unexpected(route: request.route, status: 404)
        default: return try await ConfigureDesk().send(request)
        }
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await ConfigureDesk().open(request)
    }

    private static func answer(_ status: Int, _ body: [String: Any]) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["seq": "1"], body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }

    private static func refusal(_ code: String, _ message: String, remedy: String? = nil) -> [String: Any] {
        let field = remedy.map { ["field": "template", "message": message, "remedy": $0] }
        return ["schema_version": 1, "error": ["code": code, "message": message, "field_errors": [field].compactMap(\.self)] as [String: Any]]
    }

    private var body: [String: Any] {
        let whole = ![.template, .offers, .empty].contains(stand), setUp = whole || stand == .template
        var body: [String: Any] = [
            "schema_version": 1, "channel_id": ChannelSetupShots.channel, "environment": Self.environment(setUp: setUp, may: stand.admin), "agents": whole ? Self.agents : [],
            "skills": whole ? Array(Self.skills[0 ..< 2]) : [], "auto_attached_skills": whole ? [Self.skills[2]] : [], "connectors": whole ? Self.connectors : [],
        ]
        if setUp { body["template"] = "backend" }
        return body
    }

    private static func environment(setUp: Bool, may: Bool) -> [String: Any] {
        var environment: [String: Any] = [
            "channel_id": ChannelSetupShots.channel, "set_up": setUp, "tag": "9dbe53cdf668", "agents_found": ["claude-code", "codex"], "repositories": [] as [Any],
            "may": ["change": may && setUp, "set_up": may && !setUp, "template": may],
        ]
        guard setUp else { return environment }
        environment["repositories"] = [["path": "sail", "url": "https://github.com/standardapplied/sail.git"], ["path": "infra", "url": "https://github.com/standardapplied/infra.git"]]
        environment["computer"] = ["cpu": 4, "memory": "8GB", "disk": "50GB"]
        environment["template"] = ["state": "ready", "stale": false, "version": "v3", "saved_by": "p1", "saved_at": ConfigureDesk.at(-86400)]
        return environment
    }

    private static var templates: [[String: Any]] { [
        template("backend", "Backend services"), template("data", "Data pipelines"), template("web", "Website"),
    ] }

    private static func template(_ slug: String, _ name: String) -> [String: Any] {
        ["slug": slug, "name": name, "may": ["change": true, "template": true]]
    }

    private static var skills: [[String: Any]] { [
        skill("s1", "Deploy checks", "What to verify before a deploy to production."), skill("s2", "Incident runbook", "Who to page, in what order, and what to write down as it happens."),
        skill("s3", "House style", "How Standard Applied writes: plain words, short sentences.", every: true), skill("s4", "Postmortem", "How to write up an incident once it is over."),
        skill("s5", "Release notes", "Draft user-facing release notes from merged commits."),
    ] }

    private static func skill(_ id: String, _ name: String, _ description: String, every: Bool = false) -> [String: Any] {
        ["id": id, "slug": id, "name": name, "description": description, "auto_attach": every, "version": 1]
    }

    private static var agents: [[String: Any]] { [
        [
            "id": "a2", "name": "Release captain", "channel_id": ChannelSetupShots.channel, "owner_id": "p1", "enabled": true, "trigger_kind": "schedule", "schedule_cron": "30 8 * * 1-5",
            "timezone": "UTC",
            "triggers": [
                ["id": "t1", "routine_id": "a2", "kind": "event", "enabled": true, "event_type": "task.changed", "event_stage": "in_review", "event_channel_id": ChannelSetupShots.channel],
                ["id": "t2", "routine_id": "a2", "kind": "webhook", "enabled": true],
            ].map { $0.merging(["created_at": ConfigureDesk.at(-86400), "updated_at": ConfigureDesk.at(-86400)]) { $1 } },
        ],
        ["id": "a4", "name": "Court watch", "channel_id": ChannelSetupShots.channel, "owner_id": "p2", "enabled": false, "trigger_kind": "manual"],
    ] }

    private static var connectors: [[String: Any]] { [
        ["id": "k3", "slug": "linear", "name": "Ops Linear", "provider": "http_api", "scope": "channel", "channel_id": ChannelSetupShots.channel, "status": "connected"],
        ["id": "k4", "slug": "mail", "name": "Support mail", "provider": "google_workspace", "scope": "channel", "channel_id": ChannelSetupShots.channel, "status": "needs_reauth"],
    ] }
}
