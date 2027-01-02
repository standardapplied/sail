import AppKit
import Foundation
import SailAPI
import SailControls
import SailKitSheet
import SailLook
import SailPanels
import SailSession
import SailShell
import SwiftUI

/// The SwiftUI shell drawn offscreen with `ImageRenderer`, no window and no control plane, to PNGs in the folder named (the
/// scratch folder by default): Home with its side panel, the Inbox with its open items, its items done and empty, Tasks' board across the card and empty,
/// Terminals with its Cloud sandboxes, Terminals signed out, and Settings' Company, with its people, as an admin and as anyone else, its Agents and an
/// agent's page, its Skills and a skill's page, its Connectors and Compute (as an admin and as a member, a machine's page, and the form that enrolls one: empty, filled, refused, its write under way, and the token shown once), in both looks; Home right to left; the rail close up; and the agent sign-in sheet in each state (``signIn(into:)``); Settings' own window (``SettingsShots``); a channel's setup (``ChannelSetupShots``); and the Cloud's sandboxes and New workspace (``CloudShots``). The AppKit
/// panes the card hosts are a placeholder here, which `ImageRenderer` cannot draw.
@MainActor
enum Shots {
    static let size = CGSize(width: 1180, height: 760)
    /// The app's bundled fonts, beside the package.
    static let labels = try! LabelFont(directory: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Fonts").standardized)
    static let mono = MonoFaces(labels)
    static let serif = SerifFaces(try! TitleFont(directory: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Fonts").standardized))

    final class NoActions: ShellActions {
        func choose(destination _: Destination) {}
        func showCompany() {}
        func account(_: UserMenuContent.Item) {}
        func theme(_: Appearance) {}
        func nameCompany() {}
        func back() {}
        func forward() {}
        func sidebar() {}
        func search() {}
    }

    struct Scene {
        let name: String
        let destination: Destination
        let signedIn: Bool
        var empty = false
        var admin = false
        var page: ConfigurePage?
        /// What is opened over the page's list: an agent's page, a skill's, a machine's, a form.
        var open: ConfigureOpened?
        var stand = Stand.plain
        /// How tall its frame is where the page is longer than the window.
        var tall: Double?

        /// A signed-in scene of Settings on `page`, its content in Settings' window with no title bar, named for it: `configure-<page>`, then `name`.
        static func configure(_ page: ConfigurePage, _ name: String? = nil, admin: Bool = false, open: ConfigureOpened? = nil, stand: Stand = .plain, tall: Double? = nil) -> Scene {
            Scene(name: "configure-\(page.rawValue)" + (name.map { "-" + $0 } ?? ""), destination: .home, signedIn: true, admin: admin, page: page, open: open, stand: stand, tall: tall)
        }
    }

    /// Where a scene's Configure page stands: as it is read, or put where one of its features says.
    enum Stand {
        case plain, enroll(ConfigureShots.Enroll), agent(AgentShots.Stand), skill(SkillShots.Stage), connector(ConnectorShots.At)
    }

    /// What the shots' control plane answers `GET /v1/terminals` with: two running thread computers of the person's, one session
    /// titled, one held by another client.
    struct CloudDesk: Transport {
        static var body: [String: Any] {
            [
            "schema_version": 1,
            "terminals": [
                [
                    "thread_id": "th1", "channel_id": "c1", "title": "V8c shell polish", "computer": ["state": "running"],
                    "sessions": [
                        [
                            "name": "app-claude", "opener": "uday", "attached": 0, "created_at": "2026-12-15T09:00:00.000Z", "command": ["claude"], "title": "API server",
                            "agent": ["harness": "claude-code", "display": "Claude Code", "mode": "default", "login": "inside", "sign_in": false],
                        ],
                        ["name": "app-shell", "opener": "uday", "attached": 1, "created_at": "2026-12-15T08:00:00.000Z", "command": ["bash", "-l"]],
                    ],
                ],
                [
                    "thread_id": "th2", "channel_id": "c2", "title": "ZFS pool", "computer": ["state": "running"],
                    "sessions": [
                        [
                            "name": "app-zfs", "opener": "uday", "attached": 0, "created_at": "2026-12-15T07:00:00.000Z", "command": ["codex"],
                            "agent": ["harness": "codex", "display": "Codex", "mode": "default", "login": "inside", "sign_in": false],
                        ],
                        [
                            "name": "app-agy", "opener": "uday", "attached": 0, "created_at": "2026-12-15T06:00:00.000Z", "command": ["agy"],
                            "agent": ["harness": "antigravity", "display": "Antigravity", "mode": "default", "login": "inside", "sign_in": false],
                        ],
                    ],
                ],
            ],
            ]
        }

        func send(_: HTTPRequest) async throws(SailError) -> HTTPResponse {
            HTTPResponse(status: 200, headers: ["seq": "1"], body: (try? JSONSerialization.data(withJSONObject: Self.body)) ?? Data())
        }

        func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
            throw .unexpected(route: request.route, status: 404)
        }
    }

    static let scenes = [
        Scene(name: "home", destination: .home, signedIn: true), Scene(name: "inbox", destination: .inbox, signedIn: true),
        Scene(name: "inbox-empty", destination: .inbox, signedIn: true, empty: true), Scene(name: "inbox-done", destination: .inbox, signedIn: true),
        Scene(name: "tasks", destination: .tasks, signedIn: true), Scene(name: "tasks-empty", destination: .tasks, signedIn: true, empty: true),
        Scene(name: "terminals", destination: .terminals, signedIn: true), Scene(name: "terminals-signed-out", destination: .terminals, signedIn: false),
        Scene.configure(.company, "admin", admin: true), Scene.configure(.company, "member"), Scene.configure(.agents, admin: true),
        Scene.configure(.agents, "agent", admin: true, open: .row(ConfigureShots.chief)), Scene.configure(.skills),
        Scene.configure(.skills, "skill-foundation", open: .row(ConfigureShots.skill)), Scene.configure(.connectors),
        Scene.configure(.compute, admin: true), Scene.configure(.compute, "member"),
        Scene.configure(.compute, "machine", admin: true, open: .row(ConfigureShots.machine)),
        Scene.configure(.compute, "machine-server", admin: true, open: .row("local")), Scene.configure(.compute, "enroll", admin: true, stand: .enroll(.empty)),
        Scene.configure(.compute, "enroll-member", stand: .enroll(.empty)), Scene.configure(.compute, "enroll-filled", admin: true, stand: .enroll(.filled)),
        Scene.configure(.compute, "enroll-refused", admin: true, stand: .enroll(.refused)),
        Scene.configure(.compute, "enroll-busy", admin: true, stand: .enroll(.busy)), Scene.configure(.compute, "enroll-token", admin: true, stand: .enroll(.token)),
        Scene.configure(.skills, "list", admin: true, stand: .skill(.list)), Scene.configure(.skills, "skill", admin: true, stand: .skill(.page)),
        Scene.configure(.skills, "skill-member", stand: .skill(.page)), Scene.configure(.skills, "version", admin: true, stand: .skill(.version)),
        Scene.configure(.skills, "new", admin: true, stand: .skill(.new)), Scene.configure(.skills, "new-filled", admin: true, stand: .skill(.filled)),
        Scene.configure(.skills, "new-refused", admin: true, stand: .skill(.refused)), Scene.configure(.skills, "new-busy", admin: true, stand: .skill(.busy)),
        Scene.configure(.skills, "edit", admin: true, stand: .skill(.edit)), Scene.configure(.skills, "edit-preview", admin: true, stand: .skill(.preview)),
        Scene.configure(.skills, "edit-changed", admin: true, stand: .skill(.changed)),
    ] + AgentShots.scenes + ConnectorShots.scenes

    /// Configure on the scene's page, drawn from a store over the shots' control plane and put where the scene stands.
    static func configure(_ scene: Scene) async -> (ConfigureModel, ConfigurePages) {
        let page = scene.page ?? .company
        SkillShots.begin(nil)
        switch scene.stand {
        case .plain: return await ConfigureShots.pages(page, open: scene.open, admin: scene.admin)
        case let .connector(at): return await ConnectorShots.pages(open: scene.open, admin: scene.admin, at: at)
        case let .enroll(enroll):
            let made = await ConfigureShots.pages(page, open: .new, admin: scene.admin, desk: ConfigureDesk(enroll: enroll))
            await ConfigureShots.put(made.1.compute.enrollment, at: enroll)
            return made
        case let .agent(agent):
            let made = await ConfigureShots.pages(page, open: scene.open, admin: scene.admin, desk: ConfigureDesk(agent: agent))
            await AgentShots.put(made.1, at: agent)
            return made
        case let .skill(stage):
            SkillShots.begin(stage)
            let made = await ConfigureShots.pages(page, open: SkillShots.opened(stage), admin: scene.admin)
            await SkillShots.put(made.1, at: stage)
            return made
        }
    }

    /// The Inbox's rows: on the Open list, three that need the person (the first open in the main surface, two unread, one waiting on
    /// a write, one refused) and one for their review; on the Done list, three marked done, one being reopened.
    static func inbox(_ scene: Scene) -> InboxPanelModel {
        let inbox = InboxPanelModel()
        if scene.name.hasSuffix("done") { inbox.choose(.done) }
        guard !scene.empty else {
            inbox.show(.empty, count: 0)
            return inbox
        }
        let done = inbox.tab == .done
        let row = { (id: String, kind: InboxKind, thread: String, text: String, channel: String, time: String, unread: Bool, pending: Bool, outcome: WriteOutcome?) in
            InboxRowFacts(
                id: id, channel: "c1", thread: "t\(id)", kind: kind, line: InboxLine(kind: kind, thread: thread, text: text, channel: channel, snoozed: nil, time: time),
                done: done, unread: unread, snoozes: done ? [] : Snooze.allCases, pending: pending, outcome: outcome
            )
        }
        inbox.show(.items(done ? [
            row("6", .mention, "Launch checklist", "Ada: the list is signed off", "sail", "5 min", false, false, nil),
            row("7", .waits, "Rotate the deploy keys", "Waits on you: Rotate the deploy keys", "infra", "1 h", false, true, nil),
            row("8", .review, "Release notes for 0.84", "Ready for your review: Release notes for 0.84", "sail", "2 d", false, false, nil),
        ] : [
            row("1", .approval, "Deploy the docs site", "Claude Code wants to run npm run deploy", "sail", "4 min", true, false, nil),
            row("2", .mention, "Launch checklist", "Ada: the launch list needs you before Friday", "infra", "12 min", true, false, nil),
            row("4", .waits, "Release notes for 0.85", "Waits on you: Release notes for 0.85", "sail", "2 h", false, false, .refused("This credential is read-only.")),
            row("3", .review, "Rotate the deploy keys", "Ready for your review: Rotate the deploy keys", "infra", "1 h", false, true, nil),
        ], more: false, failed: nil), count: 4)
        inbox.opened(InboxThread(item: "1", channel: "c1", thread: "t1"))
        return inbox
    }

    /// Tasks' board: a card that waits on the person, cards of two channels in each stage, one claimed and working, one whose write
    /// is under way, one refused, and Done paging behind.
    static func tasks(_ scene: Scene) -> TasksModel {
        let tasks = TasksModel()
        guard !scene.empty else {
            tasks.show(.empty)
            return tasks
        }
        let channels = ["c1": "sail", "c2": "infra", "c3": "design-review"]
        let tile = { (id: String, title: String, channel: String, claim: String?, state: ThreadState, pending: Bool, outcome: WriteOutcome?) in
            BoardTileFacts(
                id: id, card: BoardCardFacts(title: title, claimant: claim, state: state), offers: [.claim, .moveToDone, .drop], pending: pending, outcome: outcome,
                channel: BoardTileFacts.Channel(id: channel, name: channels[channel] ?? "")
            )
        }
        tasks.show(.columns([
            BoardColumnFacts(id: BoardWords.needsYou, title: BoardWords.needsYou, glyph: .waitsOnYou, tiles: [
                tile("t1", "Approve the deploy key rotation", "c2", BoardWords.staged(.inReview, claimant: "Ada"), .needsYou, false, nil),
            ]),
            BoardColumnFacts(id: "ready", title: TaskStage.ready.said, glyph: .ready, tiles: [
                tile("t2", "Ship the onboarding checklist", "c1", nil, .quiet, false, nil),
                tile("t3", "Rename the staging bucket", "c2", BoardWords.waitsFor(2), .quiet, false, nil),
                tile("t4", "Quarterly numbers for Acme", "c3", nil, .quiet, true, nil),
            ]),
            BoardColumnFacts(id: "in_progress", title: TaskStage.inProgress.said, glyph: .inProgress, tiles: [
                tile("t5", "Fix the flaky sign-in test", "c1", "Claude, for Uday", .working, false, nil),
                tile("t6", "Migrate the billing service off the legacy queue and onto the new event stream", "c2", "Grace", .quiet, false, .refused("Grace holds this task.")),
            ]),
            BoardColumnFacts(id: "in_review", title: TaskStage.inReview.said, glyph: .inReview, tiles: [
                tile("t7", "Write the release notes for 0.85", "c1", "Uday", .waiting(on: "Grace"), false, nil),
            ]),
            BoardColumnFacts(id: "done", title: TaskStage.done.said, glyph: .done, tiles: [
                tile("t8", "Nightly report", "c3", "Ada", .done, false, nil), tile("t9", "Rotate the signing keys", "c2", "Uday", .done, false, nil),
            ], more: true, asks: true),
        ], failed: nil))
        tasks.walk(.down)
        return tasks
    }

    static func models(_ scene: Scene, look: Look) async -> (ShellModel, ChannelsPanelModel, TerminalsPanelModel, ConfigureModel, ConfigurePages) {
        let defaults = UserDefaults(suiteName: "sail.shots") ?? .standard
        defaults.removePersistentDomain(forName: "sail.shots")
        let shell = ShellModel(defaults: defaults)
        shell.look = look
        shell.destination = scene.destination
        shell.signedIn = scene.signedIn
        shell.welcoming = !scene.signedIn
        shell.company = Company.named("Standard Applied")
        shell.inboxCount = scene.empty ? 0 : 4
        shell.canGoBack = true
        shell.admin = scene.admin
        shell.account = scene.signedIn
            ? .signedIn(handle: "uday", whoami: nil, server: "sail.standardapplied.com", unreachable: false, refreshing: false) : .signedOut
        defaults.set(["c1": true], forKey: ChannelsPanelModel.openKey)
        let channels = ChannelsPanelModel(defaults: defaults)
        let thread = { (id: String, title: String, new: Bool, glyph: StatusGlyph?, said: String) in
            ThreadRowFacts(key: .thread(id), row: TwoLineRow(title: title, time: "", detail: "", new: new, status: glyph.map { Status($0, said: said) }, keepsGlyphSlot: true))
        }
        channels.show([
            .channel(SidebarChannel(id: "c1", name: "sail", unread: true, agentsPaused: false)),
            .channel(SidebarChannel(id: "c2", name: "infra", unread: false, agentsPaused: false)),
            .channel(SidebarChannel(id: "c3", name: "design-review-and-the-long-channel-name", unread: false, agentsPaused: true)),
            .creating(ClientID(rawValue: "new"), name: "launch", unconfirmed: false),
        ], chosen: "c2", open: "t4", threads: [
            "c1": .rows([
                thread("t1", "V8c shell polish", true, .needsYou, "Needs you"), thread("t2", "ZFS pool on the main box", false, .working, "Working"),
                thread("t3", "Release notes for 0.85", false, nil, ""),
            ], more: true, failed: nil),
            "c2": .rows([thread("t4", "Rotate the deploy keys", false, .waiting, "Waits on Ada"), thread("t5", "Disk alerts", true, nil, "")], more: false, failed: nil),
            "c3": .loading,
        ])
        channels.offer(newThreadOff: nil, createsChannels: true)
        let terminals = TerminalsPanelModel(defaults: defaults)
        terminals.show(mac: "Uday's MacBook Pro", [
            LocalTerminals.Row(session: "t1", title: "Home", detail: ""),
            LocalTerminals.Row(session: "t2", title: "sail", detail: "~/Projects/sail", mark: "~/Projects/sail", program: ProgramMark.of(arguments: ["claude"]) ?? .shell),
            LocalTerminals.Row(session: "t3", title: "sail-website", detail: "~/Projects/sail-website", mark: "~/Projects/sail-website", program: ProgramMark.of(arguments: ["codex"]) ?? .shell),
            LocalTerminals.Row(session: "t4", title: "deep", detail: "/private/tmp/sail-split/deep", mark: "/private/tmp/sail-split/deep", program: ProgramMark.of(arguments: ["nvim"]) ?? .shell),
            LocalTerminals.Row(session: "t5", title: "build box", detail: "", program: ProgramMark.of(arguments: ["ssh", "box"]) ?? .shell),
            LocalTerminals.Row(session: "t6", title: "work", detail: "~/work", mark: "~/work", program: ProgramMark.of(arguments: ["tmux"]) ?? .shell),
            LocalTerminals.Row(session: "t7", title: "ci/check quick", detail: "Ended 2 minutes ago", ended: true, mark: TerminalsWords.ended),
        ], chosen: "t1")
        if scene.signedIn {
            terminals.cloud.reach = { SailClient(transport: CloudDesk(), token: "shots") }
            terminals.cloud.channelName = { ["c1": "sail", "c2": "infra"][$0] }
            await terminals.refresh()?.value
        }
        let (configure, pages) = await configure(scene)
        return (shell, channels, terminals, configure, pages)
    }

    /// What the card's main surface shows here: a placeholder naming the AppKit pane it hosts in the app.
    struct Pane: View {
        let words: String
        @Environment(\.look) private var look

        var body: some View {
            Text(words)
                .font(.interface(.label))
                .foregroundStyle(Color(look.textTertiary))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Settings on the scene's page: its sidebar, and the page with Back and Forward in its head, which stands where the window's
    /// buttons, not drawn here, would be level with it.
    static func settings(_ scene: Scene, look: Look) async -> some View {
        let (shell, _, _, configure, pages) = await models(scene, look: look), settings = SettingsModel(configure: configure, pages: pages)
        return SettingsView(shell: shell, settings: settings, mono: mono, headAbove: SettingsWindow.headAbove(in: SettingsWindow.made())) {
            ConfigurePageView(configure: configure, shell: shell, pages: pages).environment(\.pagePlaces, settings.places)
        }
        .environment(\.drawsOffscreen, true)
        .frame(width: SettingsWindow.standard.width, height: scene.tall ?? SettingsWindow.standard.height)
    }

    static func window(_ scene: Scene, look: Look, direction: LayoutDirection) async -> some View {
        let (shell, channels, terminals, _, _) = await models(scene, look: look)
        let pane = switch (scene.signedIn || scene.destination == .terminals, scene.destination) {
        case (false, _): "The welcome: the AppKit pane, hosted"
        case (true, .inbox): scene.empty ? "Nothing needs you: the AppKit empty state, hosted" : "The thread of the item open: the AppKit pane, hosted"
        case (true, .tasks): scene.empty ? "No tasks yet: the AppKit empty state, hosted" : ""
        case (true, _): "\(scene.destination.title): the AppKit pane, hosted"
        }
        return framed(shell: shell, channels: channels, terminals: terminals, inbox: inbox(scene), look: look, direction: direction) {
            if scene.destination == .tasks {
                ZStack {
                    TasksBoard(model: tasks(scene))
                    Pane(words: pane)
                }
            } else {
                Pane(words: pane)
            }
        }
        .frame(width: size.width, height: scene.tall ?? size.height)
    }

    /// The main window's shell with `main` on its card, under the band's controls.
    static func framed(
        shell: ShellModel, channels: ChannelsPanelModel, terminals: TerminalsPanelModel, inbox: InboxPanelModel, look: Look, direction: LayoutDirection,
        @ViewBuilder main: () -> some View
    ) -> some View {
        let actions = NoActions()
        return VStack(spacing: 0) {
            HStack(spacing: Look.Space.m) {
                Color.clear.frame(width: Look.Space.x3l * 2)
                SidebarToggle(shell: shell, actions: actions)
                Spacer(minLength: 0)
                BandPlaces(shell: shell, actions: actions, line: SearchLine(look: look))
                Spacer(minLength: 0)
            }
            .frame(height: NSWindow.titleRow)
            ShellView(shell: shell, channels: channels, terminals: terminals, inbox: inbox, actions: actions, mono: mono, main: main)
        }
        .background(Color(look.chrome))
        .environment(\.look, look)
        .environment(\.layoutDirection, direction)
        .environment(\.drawsOffscreen, true)
    }

    static func rail(look: Look) async -> some View {
        let (shell, _, _, _, _) = await models(scenes[0], look: look)
        return RailView(shell: shell, actions: NoActions())
            .frame(height: Look.Size.bar * 7)
            .background(Color(look.chrome))
            .environment(\.look, look)
            .environment(\.mono, mono)
    }

    static func write(_ view: some View, scale: Double, to url: URL) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
        print(url.path)
    }

    /// The kit's sheet, a page a component section, in both looks, into `kit/` in the folder.
    static func kit(into folder: URL) throws {
        let pages = folder.appending(path: "kit")
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        for (lookName, look) in [("light", Look.light), ("dark", Look.dark)] {
            for (name, page) in KitPages.pages {
                try write(KitPages.framed(page, look: look, mono: mono, serif: serif).environment(\.drawsOffscreen, true), scale: 2, to: pages.appending(path: "\(name)-\(lookName).png"))
            }
        }
    }

    static func run(into folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try kit(into: folder)
        try await signIn(into: folder)
        try SkillShots.asks(into: folder)
        try await SkillShots.windowed(into: folder)
        try await SettingsShots.run(into: folder)
        try await ChannelSetupShots.run(into: folder)
        try await TemplateShots.run(into: folder)
        try await CloudShots.run(into: folder)
        try await TasksShots.run(into: folder)
        for (lookName, look) in [("light", Look.light), ("dark", Look.dark)] {
            for scene in scenes {
                let url = folder.appending(path: "\(scene.name)-\(lookName).png")
                if scene.page == nil {
                    try write(await window(scene, look: look, direction: .leftToRight), scale: 1, to: url)
                } else {
                    try write(await settings(scene, look: look), scale: 1, to: url)
                }
            }
            try write(await rail(look: look), scale: 3, to: folder.appending(path: "rail-\(lookName).png"))
        }
        try write(await window(scenes[0], look: .light, direction: .rightToLeft), scale: 1, to: folder.appending(path: "home-light-rtl.png"))
    }
}

let folder = CommandLine.arguments.dropFirst().first.map { URL(filePath: $0) } ?? URL(filePath: "shots")
if CommandLine.arguments.dropFirst(2).first == "templates" {
    try await TemplateShots.run(into: folder)
} else if CommandLine.arguments.dropFirst(2).first == "tasks" {
    try await TasksShots.run(into: folder)
} else {
    try await Shots.run(into: folder)
}
