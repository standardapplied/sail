import AppKit
import Foundation
import SailAPI
import SailControls
import SailLook
import SailPanels
import SailSession
import SailShell
import SwiftUI

/// The Cloud's sandboxes in Terminals' side panel, and New workspace on its sheet, over the shots' control plane, drawn by AppKit at 2x
/// in both looks through what the person would do: a list of every kind of sandbox it lists (kept and running with sessions, running,
/// starting, kept and stopped; one stopped and not kept, which the server sends too, has no head); every head as it is under the pointer, a stopped one's Start showing, and one being started; a start refused; a
/// head's menu, of a stopped one and of a running one; and the form empty, filled with every field, refused under a field and over the
/// whole, on its way, with its choices not read, and its machines' menu open, one draining. No window is ordered in, and each stands off every screen, as its menus float in panels of their own.
@MainActor
enum CloudShots {
    enum Stand: String, CaseIterable {
        case mixed, start, starting, refused, menu, running
    }

    enum Form: String, CaseIterable {
        case empty, filled, field, refused, busy, unread, machines
    }

    static func run(into folder: URL) async throws {
        for (lookName, look) in [("light", Look.light), ("dark", Look.dark)] {
            for stand in Stand.allCases {
                try await draw(stand, look: look, to: folder.appending(path: "terminals-cloud-\(stand.rawValue)-\(lookName).png"))
            }
            for form in Form.allCases {
                try await draw(form, look: look, to: folder.appending(path: "new-workspace-\(form.rawValue)-\(lookName).png"))
            }
        }
    }

    // MARK: The list

    private static func draw(_ stand: Stand, look: Look, to url: URL) async throws {
        let (shell, channels, terminals, _, _) = await Shots.models(Shots.scenes[0], look: look)
        shell.destination = .terminals
        (terminals.standing, terminals.newWorkspaceOff) = (AgentsStanding(admin: false, writes: true), nil)
        terminals.cloud.reach = { SailClient(transport: SandboxDesk(stand: stand), token: "shots") }
        await terminals.refresh()?.value
        if stand == .starting || stand == .refused, let stopped = terminals.cloud.group(SandboxDesk.stopped) {
            terminals.act(.start, on: stopped)
            if stand == .refused { await ConfigureShots.until { terminals.cloud.group(SandboxDesk.stopped)?.refusal != nil } }
        }
        let view = Shots.framed(shell: shell, channels: channels, terminals: terminals, inbox: InboxPanelModel(), look: look, direction: .leftToRight) {
            Shots.Pane(words: "A Cloud terminal: the AppKit pane, hosted")
        }
        .environment(\.drawsOffscreen, false)
        .environment(\.kitShows, KitShows(hovered: stand == .start || stand == .starting))
        let window = window(view.frame(width: Shots.size.width, height: Shots.size.height), size: Shots.size, look: look)
        try await ChannelSetupShots.settle(window)
        let menu: MenuPresenter? = switch stand {
        case .menu: try open(terminals, SandboxDesk.stopped, in: window)
        case .running: try open(terminals, SandboxDesk.kept, in: window)
        case .mixed, .start, .starting, .refused: nil
        }
        try await ChannelSetupShots.settle(window)
        try ChannelSetupShots.write(window, to: url)
        menu?.close()
    }

    /// The menu of `thread`'s head opened as a right-click on its words opens it.
    private static func open(_ panel: TerminalsPanelModel, _ thread: String, in window: NSWindow) throws -> MenuPresenter {
        NSApplication.shared.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        defer { NSApplication.shared.accessibilitySetValue(false, forAttribute: ShellIDs.assistive) }
        guard let group = panel.cloud.group(thread), let content = window.contentView, let frame = ShellIDs.element(ShellIDs.cloudThread(thread), in: window)?.accessibilityFrame?() else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let local = content.convert(window.convertFromScreen(frame), from: nil)
        let menu = MenuPresenter(panel.menu(of: group), look: Look.of(window.effectiveAppearance), byKeys: true) { _ in }
        menu.open(in: window, anchor: nil, trigger: CGRect(x: local.minX + Look.Space.x3l, y: local.midY, width: 0, height: 0), .pointer)
        return menu
    }

    // MARK: The form

    private static func draw(_ stand: Form, look: Look, to url: URL) async throws {
        let store = SessionStore(client: SailClient(transport: SandboxDesk(form: stand), token: "shots"))
        let form = NewWorkspaceModel(store: store, home: "c2", standing: { AgentsStanding(admin: false, writes: true) })
        store.onChange = { [weak form] _ in form?.heard() }
        store.start()
        await ConfigureShots.until { store.me != nil }
        form.start()
        await ConfigureShots.until { stand == .unread ? form.unread.count == 2 : !form.templates.isEmpty && !form.hosts.isEmpty }
        if stand == .unread {
            form.title = "Billing service"
        } else if stand != .empty {
            form.title = "Billing service"
            (form.template, form.host) = ("data", "n1")
        }
        let creating = [.empty, .filled, .unread, .machines].contains(stand) ? nil : form.create()
        if stand != .busy { await creating?.value }
        let view = NewWorkspaceView(form: form) {}.environment(\.look, look).environment(\.mono, Shots.mono).environment(\.serif, Shots.serif)
        if stand == .machines { try await drawMenu(of: form, over: view, look: look, to: url) } else { try Shots.hosted(view, look: look, to: url) }
        form.stop()
        store.stop()
    }

    /// The machines' menu over `view`, under its select, as pressing it opens it.
    private static func drawMenu(of form: NewWorkspaceModel, over view: some View, look: Look, to url: URL) async throws {
        let content = NSHostingView(rootView: view)
        let window = window(view, size: content.fittingSize, look: look)
        try await ChannelSetupShots.settle(window)
        NSApplication.shared.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        defer { NSApplication.shared.accessibilitySetValue(false, forAttribute: ShellIDs.assistive) }
        guard ShellIDs.element(NewWorkspaceIDs.host, in: window)?.accessibilityPerformPress?() == true else { throw CocoaError(.validationMissingMandatoryProperty) }
        try await ChannelSetupShots.settle(window)
        try ChannelSetupShots.write(window, to: url)
    }

    private static func window(_ view: some View, size: CGSize, look: Look) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: view)
        return window
    }
}

/// What the shots' control plane lists of the person's sandboxes and answers a start and a new workspace with, by the frame drawn;
/// everything else as ``ConfigureDesk`` does.
struct SandboxDesk: Transport {
    static let kept = "k1", stopped = "s1"
    var stand = CloudShots.Stand.mixed
    var form = CloudShots.Form.empty

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        switch String(request.route.prefix { $0 != "?" }) {
        case "GET /v1/terminals": return Self.answer(200, ["schema_version": 1, "terminals": Self.sandboxes])
        case "POST /v1/threads/\(Self.stopped)/computer:start":
            guard stand == .refused else { return await Self.never() }
            return Self.answer(409, Self.refusal("You have 4 sandboxes running, in “ZFS pool”, “Docs for the release”, “Bump the SDK” and “Try Postgres 17”.", remedy: "Stop one in its thread first."))
        case "POST /v1/channels/c2/threads":
            switch form {
            case .field: return Self.answer(422, Self.refusal("Template Data pipelines sets no size, so no sandbox can be made from it.", remedy: "Set its size, or choose another.", field: "template"))
            case .refused: return Self.answer(409, Self.refusal("You have 4 sandboxes running.", remedy: "Stop one in its thread first."))
            case .empty, .filled, .busy, .unread, .machines: return await Self.never()
            }
        case "GET /v1/channels/c2/setup" where form == .unread, "GET /v1/runners" where form == .unread:
            return Self.answer(500, Self.refusal("The server could not read it.", remedy: ""))
        case "GET /v1/channels/c2/setup", "GET /v1/templates": return try await ChannelSetupDesk(stand: .full).send(request)
        default: return try await ConfigureDesk().send(request)
        }
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await ConfigureDesk().open(request)
    }

    /// No answer while the shot is drawn.
    private static func never() async -> HTTPResponse {
        await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
        return answer(500, [:])
    }

    private static func answer(_ status: Int, _ body: [String: Any]) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["seq": "1"], body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }

    private static func refusal(_ message: String, remedy: String, field: String = "thread") -> [String: Any] {
        ["schema_version": 1, "error": ["code": "conflict", "message": message, "field_errors": [["field": field, "message": message, "remedy": remedy]]] as [String: Any]]
    }

    private static var sandboxes: [[String: Any]] { [
        sandbox(kept, "c1", "Billing service", "running", kept: true, state: "working", sessions: [
            session("app-claude", "claude", title: "API server", harness: "claude-code"), session("app-shell", "bash"),
        ]),
        sandbox("r1", "c2", "ZFS pool", "running", state: "needs_you", sessions: [session("app-codex", "codex", harness: "codex")]),
        sandbox("r2", "c1", "Docs for the release", "running"),
        sandbox("b1", "c2", "Try Postgres 17", "starting"),
        sandbox(stopped, "c1", "Bump the SDK", "stopped", kept: true),
        sandbox("k2", "c2", "Postgres failover drill", "stopped", kept: true),
        sandbox("s2", "c1", "Fix the flaky upload test on every runner", "stopped", state: "waiting"),
    ] }

    private static func sandbox(
        _ thread: String, _ channel: String, _ title: String, _ stands: String, kept: Bool = false, state: String = "quiet", sessions: [[String: Any]] = []
    ) -> [String: Any] {
        [
            "thread_id": thread, "channel_id": channel, "title": title, "thread_state": state, "computer": ["state": stands], "keep_alive": kept, "sessions": sessions,
            "template_name": "Backend services", "runner_id": "local", "runner_kind": "local_incus", "runner_name": "This server",
        ]
    }

    private static func session(_ name: String, _ command: String, title: String? = nil, harness: String? = nil) -> [String: Any] {
        var session: [String: Any] = ["name": name, "opener": "uday", "attached": 0, "created_at": "2026-12-15T09:00:00.000Z", "command": [command]]
        if let title { session["title"] = title }
        if let harness { session["agent"] = ["harness": harness, "display": harness, "mode": "default", "login": "inside", "sign_in": false] }
        return session
    }
}
