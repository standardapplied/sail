import Foundation
import SailAPI

/// The demo server's connectors and machines, for frames of Connectors and Compute and the pages they open (`-fake-foundations MODE`,
/// `-fake-connectors-refuse WHAT`, `-fake-connector-test ok|failed`, `-fake-oauth-apps none`): the company's and its channels'
/// connectors (`GET /v1/connectors`) and the person's own (`GET /v1/me/connectors`), the catalog, the server's OAuth apps, a
/// connector made, changed, tested, deleted and signed in to by native OAuth, and the machines (`GET /v1/runners`, the server itself
/// first) enrolled and revoked, each in the shape its golden records (`plugins-catalog`, `connector-*`, `runners-with-local`,
/// `runner-enrolled-*`, `refusal-connector-*`, `refusal-runner-*`), its names and numbers plainly made up and its credentials the
/// goldens' placeholders.
public struct DemoConnectors: DemoScript {
    /// What the server refuses: a sign-in whose OAuth app is not set up, a state that ended, a code the provider refused, a member's
    /// enrolment of a cloud server.
    public enum Refusal: String, Sendable {
        case notConfigured = "not-configured"
        case stateExpired = "state-expired"
        case providerRefused = "provider-refused"
        case notAdmin = "not-admin"
    }

    /// How a test of a connector answers.
    public enum Test: String, Sendable {
        case ok, failed
    }

    let mode: DemoFoundations.Mode
    let refusal: Refusal?
    let test: Test
    let oauthApps: Bool

    public init(mode: DemoFoundations.Mode = .full, refusal: Refusal? = nil, test: Test = .ok, oauthApps: Bool = true) {
        self.mode = mode
        self.refusal = refusal
        self.test = test
        self.oauthApps = oauthApps
    }

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let path = request.path.split(separator: "?").first.map(String.init) ?? request.path
        let parts = path.split(separator: "/").map(String.init)
        switch (request.method, parts) {
        case (.get, ["v1", "runners"]): return await list { Runners(runners: mode == .empty ? [] : Self.runners) }
        case (.post, ["v1", "runners", "enroll"]): return try? enrolled(request, goldens: goldens)
        case let (.delete, route) where route.count == 3 && route[1] == "runners": return Self.nothing
        case (.get, ["v1", "connectors"]): return await list { Connectors(connectors: mode == .empty ? [] : Self.connectors) }
        case (.get, ["v1", "me", "connectors"]): return await list { Connectors(connectors: mode == .empty ? [] : Self.personal) }
        case (.get, ["v1", "plugins", "catalog"]): return try? goldens.exchange("plugins-catalog").response
        case (.get, ["v1", "connectors", "oauth-apps"]): return try? goldens.exchange(oauthApps ? "connector-oauth-apps" : "connector-oauth-apps-empty").response
        case let (.put, route) where route.starts(with: ["v1", "connectors", "oauth-apps"]): return try? goldens.exchange("connector-oauth-app-put").response
        case let (.delete, route) where route.starts(with: ["v1", "connectors", "oauth-apps"]): return Self.nothing
        default: return try? connectorWrite(request, parts: parts, goldens: goldens)
        }
    }

    /// A write to a connector: made, changed, deleted, tested, or a sign-in started or ended.
    private func connectorWrite(_ request: HTTPRequest, parts: [String], goldens: DemoGoldens) throws -> HTTPResponse? {
        let personal = parts.count > 2 && parts[1] == "me"
        let rest = Array(parts.dropFirst(personal ? 3 : 2))
        guard parts.starts(with: personal ? ["v1", "me", "connectors"] : ["v1", "connectors"]) else { return nil }
        let body = (request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        switch (request.method, rest) {
        case (.post, []): return try made(body, personal: personal, goldens: goldens)
        case (.post, ["oauth:start"]):
            if refusal == .notConfigured { return try goldens.exchange("refusal-connector-oauth-not-configured").response }
            let exchange = try goldens.exchange(personal ? "me-connector-oauth-start-native" : "connector-oauth-start-native")
            var started = try exchange.object()
            started["expires_at"] = Date(timeIntervalSinceNow: 600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            return try exchange.with(body: started).response
        case (.post, ["oauth:complete"]):
            if refusal == .stateExpired { return try goldens.exchange("refusal-connector-oauth-state-expired").response }
            if refusal == .providerRefused { return try goldens.exchange("refusal-connector-oauth-provider-refused").response }
            let exchange = try goldens.exchange("connector-oauth-complete")
            var signedIn = try exchange.object()
            (signedIn["id"], signedIn["name"], signedIn["slug"]) = ("con_demo_1", "Google Workspace", "google")
            signedIn["tool_policies"] = Self.googleTools.mapValues(\.rawValue)
            return try exchange.with(body: signedIn).response
        case let (.put, route) where route.count == 1: return Self.changed(route[0], body)
        case let (.delete, route) where route.count == 1: return Self.nothing
        case let (.post, route) where route.count == 1 && route[0].hasSuffix(":test"): return try tested(String(route[0].dropLast(":test".count)), goldens: goldens)
        default: return nil
        }
    }

    private func made(_ body: [String: Any], personal: Bool, goldens: DemoGoldens) throws -> HTTPResponse {
        let exchange = try goldens.exchange("connector-mcp-created")
        var made = try exchange.object()
        for key in ["name", "slug", "provider", "channel_id"] { made[key] = body[key] ?? made[key] }
        made["config"] = body["config"] ?? made["config"]
        made["scope"] = personal ? "person" : (body["scope"] ?? "company")
        made["tool_policies"] = body["tool_policies"] ?? [:]
        made["id"] = "con_demo_made"
        return try exchange.with(body: made).response
    }

    private static func changed(_ id: String, _ body: [String: Any]) -> HTTPResponse? {
        guard let held = (connectors + personal).first(where: { $0.id == id }), var object = try? JSONSerialization.jsonObject(with: DemoFoundations.json(held).body) as? [String: Any]
        else { return nil }
        for key in ["name", "config", "tool_policies"] where body[key] != nil { object[key] = body[key] }
        object["schema_version"] = 1
        let bytes = (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)) ?? Data()
        return HTTPResponse(status: 200, headers: ["content-type": "application/json", "seq": "2"], body: bytes)
    }

    private func tested(_ id: String, goldens: DemoGoldens) throws -> HTTPResponse? {
        guard let held = (Self.connectors + Self.personal).first(where: { $0.id == id }) else { return nil }
        let exchange = try goldens.exchange(test == .ok ? "connector-tested-ok" : "connector-tested-failed")
        var body = try exchange.object()
        body["connector"] = try JSONSerialization.jsonObject(with: DemoFoundations.json(held).body)
        body["tools_discovered"] = test == .ok ? 13 : 0
        if test == .failed { body["error"] = "The provider refused the token: it was revoked." }
        return try exchange.with(body: body).response
    }

    private func enrolled(_ request: HTTPRequest, goldens: DemoGoldens) throws -> HTTPResponse {
        let body = (request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let cloud = body["kind"] as? String == CompanyRunner.Kind.cloud.rawValue
        if cloud, refusal == .notAdmin { return try goldens.exchange("refusal-runner-enroll-not-admin").response }
        let exchange = try goldens.exchange(cloud ? "runner-enrolled-cloud" : "runner-enrolled-mac")
        var answer = try exchange.object()
        var runner = answer["runner"] as? [String: Any] ?? [:]
        runner["name"] = body["name"] ?? runner["name"]
        answer["runner"] = runner
        return try exchange.with(body: answer).response
    }

    private func list(_ body: () -> some Encodable) async -> HTTPResponse {
        if mode == .loading { try? await Task.sleep(for: .seconds(3600)) }
        if mode == .failed { return DemoFoundations.refused(503, code: "unavailable", "The server could not read its foundations. Try again in a moment.") }
        return DemoFoundations.json(body())
    }

    private static let nothing = HTTPResponse(status: 204, headers: ["seq": "3"], body: Data())

    /// The server itself, the company's Cloud servers (one finishing its sandboxes), and the person's own Mac.
    static let runners = [
        CompanyRunner(id: "local", name: "This server", kind: .known(.local), status: .known(.online), activeComputers: 3, maxComputers: 16, os: "linux", arch: "amd64", local: true),
        CompanyRunner(id: "run_demo_1", name: "cloud-eu-1", kind: .known(.cloud), status: .known(.online), activeComputers: 6, maxComputers: 16, os: "linux", arch: "amd64"),
        CompanyRunner(id: "run_demo_2", name: "cloud-us-2", kind: .known(.cloud), status: .known(.online), activeComputers: 2, maxComputers: 16, os: "linux", arch: "arm64"),
        CompanyRunner(id: "run_demo_3", name: "cloud-us-3", kind: .known(.cloud), status: .known(.draining), activeComputers: 1, maxComputers: 8, os: "linux", arch: "amd64"),
        CompanyRunner(
            id: "run_demo_4", name: "uday-macbook", kind: .known(.mac), status: .known(.offline), activeComputers: 0, maxComputers: 2, os: "macos", arch: "arm64",
            lastSeen: Date(timeIntervalSinceNow: -3600 * 26), ownerID: DemoThreads.me
        ),
    ]

    /// The machine named `id`, for the demo's sandboxes made on it.
    public static func machine(_ id: String) -> CompanyRunner? {
        runners.first { $0.id == id }
    }

    private static let googleTools: [String: Open<ToolPolicy>] = [
        "gmail.read": .known(.auto), "gmail.search": .known(.auto), "gmail.send": .known(.askInbox), "drive.search": .known(.auto), "docs.create": .known(.deny),
    ]

    /// The company's connectors and those of two of the person's channels: Google Workspace's sign-in ended; Stripe, an HTTP API;
    /// Linear's MCP server; a channel's API and its SharePoint, whose sign-in ended.
    static let connectors = [
        Connector(
            id: "con_demo_1", slug: "google", name: "Google Workspace", provider: .known(.googleWorkspace), scope: .known(.company), status: .known(.needsReauth),
            accountEmail: "ada@harbor.example", credentialKeys: ["access_token", "refresh_token"], toolPolicies: googleTools
        ),
        Connector(
            id: "con_demo_2", slug: "stripe", name: "Stripe", provider: .known(.httpAPI), scope: .known(.company), status: .known(.connected),
            config: ConnectorConfig(allowedHosts: ["api.stripe.com"], authHeader: "Authorization", authScheme: "Bearer"), credentialKeys: ["token"],
            toolPolicies: [Connector.httpWrite: .known(.askInbox)]
        ),
        Connector(
            id: "con_demo_5", slug: "linear-mcp", name: "Linear MCP", provider: .known(.customMCP), scope: .known(.company), status: .known(.connected),
            config: ConnectorConfig(
                url: "https://mcp.linear.app/sse", authHeader: "Authorization", authScheme: "Bearer",
                cachedTools: [
                    CachedTool(name: "list_issues", description: "Search issues in Linear", readOnly: true),
                    CachedTool(name: "create_issue", description: "Create a Linear issue", readOnly: false),
                ]
            ),
            credentialKeys: ["token"],
            toolPolicies: ["list_*": .known(.auto), "create_*": .known(.askInbox)]
        ),
        Connector(
            id: "con_demo_3", slug: "pricing", name: "Pricing API", provider: .known(.httpAPI), scope: .known(.channel), channelID: DemoCompany.recordedChannel,
            status: .known(.connected), config: ConnectorConfig(allowedHosts: ["api.pricing.example"]), credentialKeys: ["token"]
        ),
        Connector(
            id: "con_demo_4", slug: "sharepoint", name: "Ops SharePoint", provider: .known(.microsoft365), scope: .known(.channel), channelID: DemoCompany.id(0),
            status: .known(.needsReauth)
        ),
    ]

    /// The person's own: their GitHub.
    static let personal = [
        Connector(
            id: "con_demo_mine_1", slug: "github", name: "My GitHub", provider: .known(.httpAPI), scope: .known(.person), personID: DemoThreads.me,
            status: .known(.connected), config: ConnectorConfig(allowedHosts: ["api.github.com"], authHeader: "Authorization", authScheme: "Bearer"),
            credentialKeys: ["token"]
        ),
    ]
}
