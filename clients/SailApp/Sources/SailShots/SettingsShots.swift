import AppKit
import Foundation
import SailAPI
import SailControls
import SailLook
import SailPanels
import SailSession
import SailShell

/// Settings' window as the app makes it (``SettingsWindow``), never ordered in, over the shots' control plane, drawn by AppKit with
/// its title bar at 2x in both looks: each page of its sidebar, an agent's page, an agent's and a skill's form, the sidebar narrowed
/// by what is typed and by what matches nothing, the least size it takes, and the question leaving a form asks. AppKit draws a
/// window that is not on screen as one in the back, so its buttons are grey here; and the question is drawn over it by hand, where
/// a sheet would hang, since a sheet shows only over a window that does.
@MainActor
enum SettingsShots {
    /// What a frame does to the window once it stands at its place.
    enum Act {
        case none, typed(String), least, asks
    }

    static let frames: [(name: String, place: ConfigurePlace, act: Act)] =
        ConfigurePage.allCases.map { ($0.rawValue, ConfigurePlace($0), Act.none) } + [
            ("agent", ConfigurePlace(.agents, open: .row(ConfigureShots.chief)), .none), ("agent-edit", ConfigurePlace(.agents, open: .edit(ConfigureShots.chief)), .none),
            ("skill-edit", ConfigurePlace(.skills, open: .edit(ConfigureShots.skill)), .none), ("search", ConfigurePlace(.compute), .typed("co")),
            ("search-none", ConfigurePlace(.compute), .typed("billing")), ("least", ConfigurePlace(.agents, open: .edit(ConfigureShots.chief)), .least),
            ("leave-ask", ConfigurePlace(.skills, open: .edit(ConfigureShots.skill)), .asks),
        ]

    /// The person signed in as the account's reads are asked, from the shots' own control plane.
    struct Vault: TokenVault {
        func session(for _: ControlPlane) throws(VaultFailure) -> PasskeySession? {
            PasskeySession(sessionToken: "shots", fde: "uday", expiresAt: .distantFuture)
        }

        func keep(_: PasskeySession, for _: ControlPlane) throws(VaultFailure) {}
        func forget(_: ControlPlane) throws(VaultFailure) {}
    }

    struct NoPasskeys: PasskeyAuthenticator {
        func register(_: PasskeyRegistrationRequest) async throws(PasskeyFailure) -> PasskeyRegistration {
            throw .cancelled
        }

        func assert(_: PasskeyAssertionRequest) async throws(PasskeyFailure) -> PasskeyAssertion {
            throw .cancelled
        }
    }

    /// Answers the Account page's reads: two passkeys, two harnesses and a key of one.
    struct AccountDesk: Transport {
        static var bodies: [String: [String: Any]] { [
            "GET /v1/passkeys": [
                "schema_version": 1, "total": 2,
                "passkeys": [
                    ["id": "UDE", "label": "Sail for Mac", "current": true, "created_at": ConfigureDesk.at(-864_000), "last_used_at": ConfigureDesk.at(-3600)],
                    ["id": "UDI", "label": "Sail for iPhone", "current": false, "created_at": ConfigureDesk.at(-864_000)],
                ],
            ],
            "GET /v1/agents": ["schema_version": 1, "agents": [harness("claude-code", "Claude Code", "Your Claude account"), harness("codex", "Codex CLI", "Your ChatGPT account")]],
            "GET /v1/logins": [
                "schema_version": 1, "fde": "uday",
                "logins": [["default": true, "fde": "uday", "fingerprint": "191b148d", "harness": "codex", "kind": "api-key", "name": "work", "stored_at": ConfigureDesk.at(-864_000)]],
            ],
        ] }

        private static func harness(_ name: String, _ display: String, _ account: String) -> [String: Any] {
            [
                "name": name, "display_name": display, "modes": [["mode": "full", "supported": true]], "sign_in": ["name": account, "how": [["text": "Sign in when it starts."]]],
                "kinds": [["kind": "api-key", "label": "API key", "how": [["text": "Create an API key"]]]],
            ]
        }

        func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
            guard let body = Self.bodies[String(request.route.prefix { $0 != "?" })] else { throw .unexpected(route: request.route, status: 404) }
            return HTTPResponse(status: 200, body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
        }

        func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
            throw .unexpected(route: request.route, status: 404)
        }
    }

    static func run(into folder: URL) async throws {
        for (lookName, look) in [("light", Look.light), ("dark", Look.dark)] {
            for frame in frames {
                try await draw(frame.place, frame.act, look: look, to: folder.appending(path: "settings-\(frame.name)-\(lookName).png"))
            }
        }
    }

    private static func draw(_ place: ConfigurePlace, _ act: Act, look: Look, to url: URL) async throws {
        SkillShots.begin(nil)
        let defaults = UserDefaults(suiteName: "sail.shots.settings") ?? .standard
        defaults.removePersistentDomain(forName: "sail.shots.settings")
        let shell = ShellModel(defaults: defaults)
        (shell.look, shell.signedIn, shell.admin, shell.company) = (look, true, true, Company.named("Standard Applied"))
        let plane = try ControlPlane(address: "https://sail.standardapplied.com")
        let flow = AccountFlow(account: Account(authenticator: NoPasskeys(), vault: Vault(), on: .mac, connect: { _ in AccountDesk() }), memory: SignInMemory(defaults))
        let who = Whoami(fde: "uday", name: "uday", displayName: "Uday Chandra", role: .known(.admin), capabilities: [.known(.read), .known(.write), .known(.admin)])
        flow.show(SignedIn(controlPlane: plane, fde: "uday", until: (try? Date("2027-01-20T00:00:00Z", strategy: .iso8601)) ?? .distantFuture, whoami: .success(who)))
        let account = AccountModel(flow: flow)
        account.now = { ConfigureDesk.now }
        account.update()
        let fonts = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Fonts").standardized, titleFont = try TitleFont(directory: fonts)
        let window = SettingsWindow.made()
        window.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        let settings = SettingsWindow(
            window: window, shell: shell, company: CompanyServer(), account: account, alerts: TerminalAlerts(defaults: defaults), defaults: defaults, look: look, labels: Shots.labels,
            titleFont: titleFont, bringForward: { _ in }
        )
        let store = SessionStore(client: SailClient(transport: ConfigureDesk(), token: "shots")), pages = settings.pages
        pages.reach = { SailClient(transport: ConfigureDesk(), token: "shots") }
        pages.now = { ConfigureDesk.now }
        pages.agents.now = { ConfigureDesk.now }
        pages.standing = { AgentsStanding(who) }
        store.onChange = { [weak settings] changed in settings?.model.told(changed) }
        store.start()
        await ConfigureShots.until { store.me != nil }
        settings.use(store, of: "shots")
        settings.show(place)
        await ConfigureShots.until { ConfigureShots.drawn(place.page, open: place.opened, pages) }
        await pages.people.reading?.value
        await account.loading?.value
        switch act {
        case .none: break
        case let .typed(words): settings.model.query = words
        case .least: window.setContentSize(SettingsWindow.least)
        case .asks: pages.skills.editor.summary = "Draft release notes a customer can read."
        }
        let sheet = if case .asks = act { try leaving(look: look, titleFont: titleFont) } else { NSImage?.none }
        try await write(window, under: sheet, look: look, to: url)
        store.stop()
    }

    /// The question leaving a form with something to lose asks, as its sheet draws it.
    private static func leaving(look: Look, titleFont: TitleFont) throws -> NSImage? {
        let ask = ConfigureAsk(.unsaved)
        let sheet = Sheet(title: ask.title, body: ask.body, confirm: ask.confirm, cancel: ask.cancel, kind: .destructive, look: look, titleFont: titleFont)
        sheet.window.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        guard let content = sheet.window.contentView else { return nil }
        content.layoutSubtreeIfNeeded()
        let image = NSImage(size: content.bounds.size)
        image.addRepresentation(try drawn(content))
        return image
    }

    /// `window`'s frame, its title bar with its content, once SwiftUI has drawn what changed; under `sheet`, the look's scrim.
    private static func write(_ window: NSWindow, under sheet: NSImage?, look: Look, to url: URL) async throws {
        for _ in 0 ..< 3 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .seconds(Look.Timing.panel))
        }
        guard let frame = window.contentView?.superview else { throw CocoaError(.fileWriteUnknown) }
        let bitmap = try drawn(frame)
        if let sheet, let context = NSGraphicsContext(bitmapImageRep: bitmap) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            NSColor(look.scrim).setFill()
            NSRect(origin: .zero, size: frame.bounds.size).fill(using: .sourceOver)
            let size = sheet.size, at = NSRect(x: (frame.bounds.width - size.width) / 2, y: (frame.bounds.height - size.height) / 2, width: size.width, height: size.height)
            NSBezierPath(roundedRect: at, xRadius: Look.Corner.panel, yRadius: Look.Corner.panel).addClip()
            sheet.draw(in: at)
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
        print(url.path)
    }

    private static func drawn(_ view: NSView) throws -> NSBitmapImageRep {
        let scale = 2.0, size = view.bounds.size
        guard let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(Double(size.width) * scale), pixelsHigh: Int(Double(size.height) * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { throw CocoaError(.fileWriteUnknown) }
        image.size = size
        view.cacheDisplay(in: view.bounds, to: image)
        return image
    }
}
