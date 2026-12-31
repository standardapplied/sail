import Foundation
import SailAPI
import SailPanels
import SailSession
import SailShell

/// Configure ▸ Connectors' pages drawn from a store over the shots' own control plane (``ConnectorDesk``), each put where its shot
/// says through what the person would do: the list as an admin, with the person's own connector and one whose sign-in lapsed; the
/// catalog; a connector's page as it opens, tested, its test failed, its sign-in lapsed and under way, and as one who does not
/// manage it; a new connector's form for a preset API, the person's own API and an MCP server, each empty, filled, refused and with
/// its save under way; a new OAuth connector before its sign-in, signing in, refused and not set up; a tested MCP server's page,
/// its tools listed; an edit with a key set, one that heard someone else's change, and one refused for it; and a provider's OAuth app, none set, one set and one filled. Every key here is made up, and
/// none is drawn.
@MainActor
enum ConnectorShots {
    /// Where a form stands in a shot: as it opens, filled, the server's refusal on it, its write under way.
    enum Step: CaseIterable {
        case empty, filled, refused, busy

        var suffix: String {
            switch self {
            case .empty: ""
            case .filled: "-filled"
            case .refused: "-refused"
            case .busy: "-busy"
            }
        }
    }

    /// Where a shot stands.
    enum At: Equatable {
        case shown, tested, testFailed, signingIn, signInRefused, changed, conflict
        case form(Step)
    }

    static let stripe = "k1", mail = "k2", mcp = "k5", key = "not-a-real-key"

    static var scenes: [Shots.Scene] {
        let scene = { (name: String, admin: Bool, open: ConfigureOpened?, at: At) in
            Shots.Scene.configure(.connectors, name, admin: admin, open: open, stand: .connector(at))
        }
        let forms = [("new-api", "github"), ("new-own-api", "custom-http-api"), ("new-mcp", "custom-mcp")].flatMap { name, plugin in
            Step.allCases.map { scene(name + $0.suffix, true, .adding(plugin), .form($0)) }
        }
        return [
            scene("list", true, nil, .shown),
            scene("catalog", true, .new, .shown),
            scene("page", true, .row(stripe), .shown),
            scene("page-tested", true, .row(stripe), .tested),
            scene("page-test-failed", true, .row(stripe), .testFailed),
            scene("page-member", false, .row(stripe), .shown),
            scene("page-lapsed", true, .row(mail), .shown),
            scene("page-mcp", true, .row(mcp), .shown),
            scene("page-signing-in", true, .row(mail), .signingIn),
            scene("page-sign-in-refused", true, .row(mail), .signInRefused),
        ] + forms + [
            scene("new-oauth", true, .adding("microsoft-365"), .shown),
            scene("new-oauth-member", false, .adding("microsoft-365"), .shown),
            scene("new-oauth-signing-in", true, .adding("microsoft-365"), .signingIn),
            scene("new-oauth-refused", true, .adding("microsoft-365"), .signInRefused),
            scene("new-oauth-not-set-up", true, .adding("google-workspace"), .shown),
            scene("edit", true, .edit(stripe), .shown),
            scene("edit-changed", true, .edit(stripe), .changed),
            scene("edit-conflict", true, .edit(stripe), .conflict),
            scene("oauth-app", true, .setup(.googleWorkspace), .shown),
            scene("oauth-app-set", true, .setup(.microsoft365), .shown),
            scene("oauth-app-filled", true, .setup(.googleWorkspace), .form(.filled)),
        ]
    }

    /// The store, started, Connectors showing `open` and read whole, then put where `at` says.
    static func pages(open: ConfigureOpened?, admin: Bool, at: At) async -> (ConfigureModel, ConfigurePages) {
        let defaults = UserDefaults(suiteName: "sail.shots.connectors") ?? .standard
        defaults.removePersistentDomain(forName: "sail.shots.connectors")
        let configure = ConfigureModel(defaults: defaults)
        let pages = ConfigurePages(company: CompanyPageModel(server: CompanyServer()))
        let capabilities: [Open<Capability>] = admin ? [.known(.read), .known(.write), .known(.admin)] : [.known(.read), .known(.write)]
        pages.standing = { AgentsStanding(Whoami(role: .known(admin ? .admin : .member), capabilities: capabilities)) }
        pages.now = { ConfigureDesk.now }
        pages.connectors.presenter = StillPresenter()
        configure.form = { [pages] in pages.form(of: $0, $1) }
        let store = SessionStore(client: SailClient(transport: ConnectorDesk(at: at), token: "shots"))
        store.onChange = { [weak pages] changed in
            pages?.told(changed)
            pages?.told(store.me)
        }
        store.start()
        await ConfigureShots.until { store.me != nil }
        pages.use(store)
        pages.told(store.me)
        configure.show(.connectors, open: open)
        pages.show(.connectors, open: open)
        let connectors = pages.connectors
        await ConfigureShots.until { pages.foundation?.state == .listed }
        if open == .new || open.map({ if case .adding = $0 { true } else { false } }) == true { await ConfigureShots.until { connectors.offers != nil } }
        if case .setup? = open { await connectors.app.reading?.value }
        await put(connectors, at: at, store: store)
        return (configure, pages)
    }

    /// Connectors put where `at` says, through what the person would do.
    static func put(_ connectors: ConfigureConnectors, at: At, store: SessionStore) async {
        switch at {
        case .shown: break
        case .tested, .testFailed:
            connectors.runTest()
            await connectors.testing?.value
        case .signingIn:
            sign(connectors)
            await ConfigureShots.until { connectors.stage == .inBrowser }
        case .signInRefused:
            sign(connectors)
            await connectors.signingIn?.value
        case .changed:
            connectors.form.draft?.hosts = "api.stripe.com, files.stripe.com"
            _ = await store.testConnector(stripe, personal: false)
        case .conflict:
            connectors.form.draft?.hosts = "api.stripe.com, files.stripe.com"
            connectors.form.submit()
            await connectors.form.sending?.value
        case let .form(step):
            await fill(connectors, step)
        }
    }

    private static func sign(_ connectors: ConfigureConnectors) {
        if connectors.setup != nil { connectors.signInNew() } else { connectors.signInAgain() }
    }

    /// The form shown filled as its provider asks, then sent where `step` says.
    private static func fill(_ connectors: ConfigureConnectors, _ step: Step) async {
        guard step != .empty else { return }
        if connectors.app.draft != nil {
            connectors.app.draft?.clientID = "412907-made-up.apps.googleusercontent.com"
            connectors.app.draft?.secret = key
            connectors.app.draft?.redirect = "https://sail.standardapplied.com"
            return
        }
        let form = connectors.form
        if form.draft?.provider == .customMCP {
            form.draft?.name = "Linear MCP"
            form.draft?.address = "https://mcp.linear.app/sse"
        } else if form.draft?.name.isEmpty == true {
            form.draft?.name = "Pricing API"
            form.draft?.hosts = "api.pricing.example, internal.pricing.example"
        } else {
            form.draft?.name = "Ops GitHub"
            form.draft?.hosts = "api.github.com, github.internal.example"
            form.draft?.whose = .channel("c2")
        }
        form.draft?.key = key
        guard step != .filled else { return }
        form.submit()
        if step == .busy { return await ConfigureShots.until { form.busy } }
        await form.sending?.value
    }
}

/// A provider's page that is never shown and never ends, for the frame of a sign-in under way.
@MainActor
private final class StillPresenter: WebSignInPresenter {
    private let wait = WebSignInWait()

    func present(_: URL, callbackScheme _: String, sharesBrowser _: Bool) async -> WebSignInEnd {
        await wait.show { (_: Int) -> (@MainActor () -> Void)? in {} }
    }

    func cancel() {
        wait.cancel()
    }
}

/// What the shots' control plane answers Connectors' reads and writes with, on top of what it answers Configure's (``ConfigureDesk``):
/// the connectors as their pages need them, the catalog, a test that works or fails (and, for the edit that hears someone else's
/// change, answers the connector as they left it), a save refused on a field or never answered, a sign-in started or refused, and
/// the OAuth apps, as `at` says.
struct ConnectorDesk: Transport {
    let at: ConnectorShots.At

    /// The company's Stripe connector; `changed`, as someone else left it a minute ago, reaching one more host.
    static func stripe(changed: Bool = false) -> [String: Any] { [
        "id": "k1", "slug": "stripe", "name": "Company Stripe", "provider": "http_api", "scope": "company", "status": "connected",
        "config": ["allowed_hosts": changed ? ["api.stripe.com", "eu.stripe.com"] : ["api.stripe.com"], "auth_header": "Authorization", "auth_scheme": "Bearer"],
        "credential_keys": ["token"], "tool_policies": ["request:write": "ask_inbox"], "scopes": [] as [String],
        "updated_at": ConfigureDesk.at(changed ? -60 : -86400), "updated_by": changed ? "grace" : "ada",
    ] }

    static var connectors: [[String: Any]] { [
        stripe(),
        [
            "id": "k2", "slug": "microsoft-365", "name": "Microsoft 365", "provider": "microsoft_365", "scope": "company", "status": "needs_reauth",
            "account_email": "ops@standardapplied.com", "config": [:] as [String: Any], "credential_keys": [] as [String], "tool_policies": ["mail.read": "auto", "drive.search": "auto"],
            "scopes": [] as [String],
        ],
        [
            "id": "k3", "slug": "linear", "name": "Ops Linear", "provider": "http_api", "scope": "channel", "channel_id": "c2", "status": "connected",
            "config": ["allowed_hosts": ["api.linear.app"], "auth_header": "Authorization", "auth_scheme": ""], "credential_keys": ["token"],
            "tool_policies": [:] as [String: Any], "scopes": [] as [String],
        ],
        [
            "id": "k5", "slug": "linear-mcp", "name": "Linear MCP", "provider": "custom_mcp", "scope": "company", "status": "connected",
            "config": [
                "url": "https://mcp.linear.app/mcp",
                "cached_tools": [
                    ["name": "list_issues", "description": "Search issues in Linear", "read_only": true],
                    ["name": "create_issue", "description": "Create a Linear issue", "read_only": false],
                    ["name": "delete_comment", "description": "", "read_only": false],
                ] as [[String: Any]],
            ] as [String: Any],
            "credential_keys": ["token"], "tool_policies": ["delete_*": "deny"], "scopes": [] as [String],
        ],
    ] }

    static var own: [[String: Any]] { [[
        "id": "k4", "slug": "github", "name": "My GitHub", "provider": "http_api", "scope": "person", "person_id": "p3", "status": "connected",
        "config": ["allowed_hosts": ["api.github.com"], "auth_header": "Authorization", "auth_scheme": "Bearer"], "credential_keys": ["token"],
        "tool_policies": [:] as [String: Any], "scopes": [] as [String],
    ]] }

    static func plugin(_ id: String, _ name: String, _ description: String, _ provider: String, category: String, oauth: Bool = false, set: Bool? = nil, hint: String? = nil, config: [String: Any] = [:]) -> [String: Any] {
        var plugin: [String: Any] = [
            "id": id, "name": name, "description": description, "category": category, "provider": provider, "oauth": oauth, "default_config": config,
            "installed_connectors": [] as [String], "supported_scopes": ["company", "channel", "person"],
        ]
        plugin["oauth_configured"] = set
        plugin["credential_hint"] = hint
        return plugin
    }

    static var catalog: [String: Any] {
        let bearer = { (host: String) -> [String: Any] in ["allowed_hosts": [host], "auth_header": "Authorization", "auth_scheme": "Bearer"] }
        return [
            "schema_version": 1, "oauth_apps_configured": ["microsoft_365"],
            "plugins": [
                plugin("google-workspace", "Google Workspace", "Google Docs, Drive, Sheets, Slides, Gmail, and Calendar via OAuth 2.0.", "google_workspace", category: "workspace", oauth: true, set: false),
                plugin("microsoft-365", "Microsoft 365", "OneDrive, SharePoint, Excel, Outlook Mail, and Calendar via Microsoft Graph.", "microsoft_365", category: "workspace", oauth: true, set: true),
                plugin(
                    "github", "GitHub", "Issues, pull requests, repositories, releases, and Actions via GitHub REST API.", "http_api", category: "developer",
                    hint: "Fine-grained or classic GitHub Personal Access Token", config: bearer("api.github.com")
                ),
                plugin(
                    "slack", "Slack", "Read channels, search messages, post updates, and manage Slack canvases.", "http_api", category: "communication",
                    hint: "Slack Bot or User OAuth Token", config: bearer("slack.com")
                ),
                plugin(
                    "linear", "Linear", "Search issues, create tickets, update project status, and read roadmaps.", "http_api", category: "productivity",
                    hint: "Linear Personal API Key", config: ["allowed_hosts": ["api.linear.app"], "auth_header": "Authorization", "auth_scheme": ""]
                ),
                plugin(
                    "atlassian", "Atlassian (Jira & Confluence)", "Query Jira issues, update tickets, and read or publish Confluence pages.", "http_api", category: "productivity",
                    hint: "Atlassian API Token", config: bearer("api.atlassian.com")
                ),
                plugin(
                    "custom-mcp", "Custom MCP Server", "Connect any remote Streamable HTTP MCP server with host-brokered secrets.", "custom_mcp", category: "custom",
                    hint: "Bearer token (if required by the MCP server)", config: ["auth_header": "Authorization", "auth_scheme": "Bearer"]
                ),
                plugin(
                    "custom-http-api", "Custom HTTP API", "Connect any HTTPS REST or GraphQL API with allowlisted hosts and opaque secrets.", "http_api", category: "custom",
                    hint: "API token or key", config: ["auth_header": "Authorization", "auth_scheme": "Bearer"]
                ),
            ],
        ]
    }

    static func refusal(_ code: String, _ message: String, field: String? = nil, remedy: String? = nil) -> [String: Any] {
        let fields: [[String: String]] = field.map { [["field": $0, "message": message].merging(remedy.map { ["remedy": $0] } ?? [:]) { _, new in new }] } ?? []
        return ["schema_version": 1, "error": ["code": code, "message": field == nil ? message : "The connector was not saved.", "field_errors": fields] as [String: Any]]
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        let route = String(request.route.prefix { $0 != "?" })
        switch route {
        case "GET /v1/connectors":
            return Self.answer(["schema_version": 1, "connectors": Self.connectors])
        case "GET /v1/me/connectors": return Self.answer(["schema_version": 1, "connectors": Self.own])
        case "GET /v1/plugins/catalog": return Self.answer(Self.catalog)
        case "GET /v1/connectors/oauth-apps":
            let app: [String: Any] = ["provider": "microsoft_365", "client_id": "8c1d2e3f-made-up-client-id", "has_client_secret": true, "redirect_base_url": "https://sail.standardapplied.com"]
            return Self.answer(["schema_version": 1, "oauth_apps": [app]])
        case "POST /v1/connectors/k1:test":
            let failed = at == .testFailed
            var body: [String: Any] = ["schema_version": 1, "ok": !failed, "tools_discovered": failed ? 0 : 2, "checked_at": ConfigureDesk.at(0), "connector": Self.stripe(changed: at == .changed)]
            if failed { body["error"] = "api.stripe.com answered 401 Unauthorized. Check the key." }
            return Self.answer(body, seq: 2)
        case "POST /v1/connectors", "PUT /v1/connectors/k1":
            if at == .conflict {
                var moved = Self.refusal("conflict", "Connector 'stripe' was updated since it was read.")
                moved.merge(["updated_by": "grace", "updated_by_name": "Grace Hopper", "updated_at": ConfigureDesk.at(-60)]) { _, new in new }
                return Self.answer(moved, status: 409, seq: 2)
            }
            return await saved(request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:])
        case "POST /v1/connectors/oauth:start":
            if at == .signInRefused { return Self.answer(Self.refusal("invalid_request", "Microsoft refused this server’s OAuth app. Check its client ID and secret."), status: 422, seq: 2) }
            return Self.answer(["schema_version": 1, "authorize_url": "https://accounts.example.com/authorize", "state": "shots", "expires_at": ConfigureDesk.at(600), "expires_in": 600])
        default:
            return try await ConfigureDesk().send(request)
        }
    }

    /// A save of `asked` answered as the shot asks: refused, on the last of its hosts, or, an MCP server's, on its name with no
    /// field named; one whose write is under way never.
    private func saved(_ asked: [String: Any]) async -> HTTPResponse {
        if at == .form(.busy) { await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in } }
        guard let host = ((asked["config"] as? [String: Any])?["allowed_hosts"] as? [String])?.last else {
            return Self.answer(Self.refusal("conflict", "A connector named \(asked["name"] as? String ?? "") exists already. Choose another name."), status: 409, seq: 2)
        }
        let refusal = Self.refusal(
            "invalid_request", "\(host) is not a public host. Sail reaches public HTTPS hosts only.", field: "config.allowed_hosts",
            remedy: "Use bare public hostnames or *.domain patterns (for example, 'api.github.com' or '*.example.com'), without https:// or paths."
        )
        return Self.answer(refusal, status: 422, seq: 2)
    }

    static func answer(_ body: [String: Any], status: Int = 200, seq: Int = 1) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["seq": String(seq)], body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await ConfigureDesk().open(request)
    }
}
