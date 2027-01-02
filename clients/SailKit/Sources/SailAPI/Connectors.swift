import Foundation

extension Route {
    package static let connectors = ["v1", "connectors"]
    package static let personalConnectors = ["v1", "me", "connectors"]
    package static let pluginCatalog = ["v1", "plugins", "catalog"]
    package static let oauthApps = ["v1", "connectors", "oauth-apps"]

    /// The company's and its channels' connectors, or the person's own (`/v1/me/connectors`, WIRE.md 4y).
    static func connectorsRoute(personal: Bool) -> [String] {
        personal ? personalConnectors : connectors
    }
}

/// The company's connectors and those of the channels the caller belongs to (`GET /v1/connectors`, WIRE.md 4y), or the person's own
/// (`GET /v1/me/connectors`): never a credential.
public struct Connectors: Codable, Equatable, Sendable {
    public let connectors: [Connector]

    public init(connectors: [Connector]) {
        self.connectors = connectors
    }
}

/// What an agent may do with one of a connector's tools (WIRE.md 4p, 4y): use it without asking, ask in the Inbox first, or never.
/// Which of them a connector's `tool_policies` gives a tool, and what one it does not name does, is ``Connector/policy(of:reads:)``.
public enum ToolPolicy: String, CaseIterable, Sendable {
    case auto
    case askInbox = "ask_inbox"
    case deny
}

/// A connector (WIRE.md 4y, 4x, 4zzd AE5): its name and slug, what it reaches (its provider), whose it is (the company's, a channel's,
/// or one person's), where it stands and why its last check failed, the account it is signed in as where it signs in by OAuth, its
/// recorded `config`, the names of the credentials it holds (never their values), and what agents may do with each of its tools.
public struct Connector: Codable, Equatable, Sendable, Identifiable {
    /// What it reaches: an HTTP API through the host, Google Workspace or Microsoft 365 by OAuth, or an MCP server over HTTP.
    public enum Provider: String, CaseIterable, Sendable {
        case httpAPI = "http_api"
        case googleWorkspace = "google_workspace"
        case microsoft365 = "microsoft_365"
        case customMCP = "custom_mcp"

        /// It signs in by OAuth, with no credential typed.
        public var signsIn: Bool {
            self == .googleWorkspace || self == .microsoft365
        }
    }

    public enum Scope: String, CaseIterable, Sendable {
        case company, channel, person
    }

    /// Connected; its OAuth grant lapsed and someone must sign in to it again (`needs_reauth`); turned off (`disabled`, as a test of
    /// one says).
    public enum Status: String, Sendable {
        case connected
        case needsReauth = "needs_reauth"
        case disabled
    }

    public let id: String
    public let slug: String
    public let name: String
    public let provider: Open<Provider>
    public let scope: Open<Scope>
    public let channelID: String?
    public let personID: String?
    public let status: Open<Status>
    public let lastError: String?
    public let lastCheckedAt: Date?
    /// The account an OAuth connector is signed in as, where the server knows it.
    public let accountEmail: String?
    public let config: ConnectorConfig
    /// The names of the credentials it holds; their values never cross the wire.
    public let credentialKeys: [String]
    /// What agents may do with each tool it names (a tool's name, or a pattern of names such as `list_*`).
    public let toolPolicies: [String: Open<ToolPolicy>]
    /// The OAuth scopes it was granted.
    public let scopes: [String]
    public let createdAt: Date?
    public let createdBy: String?
    public let updatedAt: Date?
    public let updatedBy: String?
    public let updatedByName: String?

    public init(
        id: String, slug: String, name: String, provider: Open<Provider>, scope: Open<Scope>, channelID: String? = nil, personID: String? = nil,
        status: Open<Status>, lastError: String? = nil, lastCheckedAt: Date? = nil, accountEmail: String? = nil, config: ConnectorConfig = ConnectorConfig(),
        credentialKeys: [String] = [], toolPolicies: [String: Open<ToolPolicy>] = [:], scopes: [String] = [], createdAt: Date? = nil, createdBy: String? = nil,
        updatedAt: Date? = nil, updatedBy: String? = nil, updatedByName: String? = nil
    ) {
        self.id = id
        self.slug = slug
        self.name = name
        self.provider = provider
        self.scope = scope
        self.channelID = channelID
        self.personID = personID
        self.status = status
        self.lastError = lastError
        self.lastCheckedAt = lastCheckedAt
        self.accountEmail = accountEmail
        self.config = config
        self.credentialKeys = credentialKeys
        self.toolPolicies = toolPolicies
        self.scopes = scopes
        self.createdAt = createdAt
        self.createdBy = createdBy
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
        self.updatedByName = updatedByName
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        slug = try fields.decode(String.self, forKey: .slug)
        name = try fields.decode(String.self, forKey: .name)
        provider = try fields.decode(Open<Provider>.self, forKey: .provider)
        scope = try fields.decode(Open<Scope>.self, forKey: .scope)
        channelID = try fields.decodeIfPresent(String.self, forKey: .channelID)
        personID = try fields.decodeIfPresent(String.self, forKey: .personID)
        status = try fields.decode(Open<Status>.self, forKey: .status)
        lastError = try fields.decodeIfPresent(String.self, forKey: .lastError)
        lastCheckedAt = try fields.decodeIfPresent(Date.self, forKey: .lastCheckedAt)
        accountEmail = try fields.decodeIfPresent(String.self, forKey: .accountEmail)
        config = try fields.decodeIfPresent(ConnectorConfig.self, forKey: .config) ?? ConnectorConfig()
        credentialKeys = try fields.decodeIfPresent([String].self, forKey: .credentialKeys) ?? []
        toolPolicies = try fields.decodeIfPresent([String: Open<ToolPolicy>].self, forKey: .toolPolicies) ?? [:]
        scopes = try fields.decodeIfPresent([String].self, forKey: .scopes) ?? []
        createdAt = try fields.decodeIfPresent(Date.self, forKey: .createdAt)
        createdBy = try fields.decodeIfPresent(String.self, forKey: .createdBy)
        updatedAt = try fields.decodeIfPresent(Date.self, forKey: .updatedAt)
        updatedBy = try fields.decodeIfPresent(String.self, forKey: .updatedBy)
        updatedByName = try fields.decodeIfPresent(String.self, forKey: .updatedByName)
    }

    /// Whether it is the person's own (`/v1/me/connectors*`), which they alone manage.
    public var personal: Bool {
        scope == .known(.person)
    }

    /// Whether this copy was written before `other`; one that gives no time is not known to be.
    public func written(before other: Connector) -> Bool {
        guard let updatedAt, let otherAt = other.updatedAt else { return false }
        return updatedAt < otherAt
    }

    /// What an agent may do with tool `tool` in a call that only reads (`reads`) or one that writes, as the server resolves
    /// `tool_policies` for every provider (WIRE.md 4y, 4zze AG4): what is kept for the tool's reads or writes alone
    /// (``effectKey(of:reads:)``), else under its own name, else the longest `prefix*` that takes it ("*" takes every tool), else
    /// ``everyOther``. Where none names it, a read runs without asking and a write asks in the Inbox first.
    public func policy(of tool: String, reads: Bool) -> Open<ToolPolicy> {
        if let named = toolPolicies[Self.effectKey(of: tool, reads: reads)] ?? toolPolicies[tool] { return named }
        let prefixes = toolPolicies.keys.filter { $0.hasSuffix("*") && tool.hasPrefix($0.dropLast()) }
        let longest = prefixes.max { $0.count < $1.count }.flatMap { toolPolicies[$0] }
        return longest ?? toolPolicies[Self.everyOther] ?? .known(reads ? .auto : .askInbox)
    }

    /// The name a policy of `tool`'s reads or writes alone is kept under: an HTTP API's `request:read`.
    public static func effectKey(of tool: String, reads: Bool) -> String {
        tool + (reads ? ":read" : ":write")
    }

    /// The name of the policy every tool no other names takes.
    public static let everyOther = "default"
    /// The one tool an HTTP API has, whose policies are kept by its reads and its writes.
    public static let httpRequest = "request"
    /// An HTTP API's two tools: its reads (`GET`, `HEAD`) and its writes (`POST`, `PUT`, `PATCH`, `DELETE`), WIRE.md 4y.
    public static let httpRead = "request:read"
    public static let httpWrite = "request:write"

    private enum CodingKeys: String, CodingKey {
        case id, slug, name, provider, scope, status, config, scopes
        case channelID = "channel_id"
        case personID = "person_id"
        case lastError = "last_error"
        case lastCheckedAt = "last_checked_at"
        case accountEmail = "account_email"
        case credentialKeys = "credential_keys"
        case toolPolicies = "tool_policies"
        case createdAt = "created_at"
        case createdBy = "created_by"
        case updatedAt = "updated_at"
        case updatedBy = "updated_by"
        case updatedByName = "updated_by_name"
    }
}

/// A connector's recorded `config` (WIRE.md 4y, 4x): for an HTTP API the hosts it may reach and how its credential is sent, with any
/// headers sent on every call; for a custom MCP server its address and the tools its last test found. Only the fields the server's
/// goldens record. A change sends it whole, so what it holds goes back as read.
public struct ConnectorConfig: Codable, Equatable, Sendable {
    public var url: String?
    public var allowedHosts: [String]?
    public var authHeader: String?
    public var authScheme: String?
    public var defaultHeaders: [String: String]?
    public var cachedTools: [CachedTool]?

    public init(
        url: String? = nil, allowedHosts: [String]? = nil, authHeader: String? = nil, authScheme: String? = nil, defaultHeaders: [String: String]? = nil,
        cachedTools: [CachedTool]? = nil
    ) {
        self.cachedTools = cachedTools
        self.url = url
        self.allowedHosts = allowedHosts
        self.authHeader = authHeader
        self.authScheme = authScheme
        self.defaultHeaders = defaultHeaders
    }

    /// Nothing set.
    public var isEmpty: Bool {
        self == ConnectorConfig()
    }

    private enum CodingKeys: String, CodingKey {
        case url
        case cachedTools = "cached_tools"
        case allowedHosts = "allowed_hosts"
        case authHeader = "auth_header"
        case authScheme = "auth_scheme"
        case defaultHeaders = "default_headers"
    }
}

/// One tool a custom MCP server listed when last tested (WIRE.md 4zze AG3): its name, what it says it does, whether it says it only
/// reads, and its parameters where it has any.
public struct CachedTool: Codable, Equatable, Sendable {
    public let name: String
    public let description: String
    public let readOnly: Bool
    public let parameters: [String: JSONValue]?

    public init(name: String, description: String, readOnly: Bool, parameters: [String: JSONValue]? = nil) {
        self.name = name
        self.description = description
        self.readOnly = readOnly
        self.parameters = parameters
    }

    private enum CodingKeys: String, CodingKey {
        case name, description, parameters
        case readOnly = "read_only"
    }
}

/// What can be connected (`GET /v1/plugins/catalog`, WIRE.md 4x): the curated presets, and the providers whose OAuth app the server
/// has set up.
public struct PluginCatalog: Codable, Equatable, Sendable {
    public let oauthAppsConfigured: [Open<Connector.Provider>]
    public let plugins: [Plugin]

    public init(oauthAppsConfigured: [Open<Connector.Provider>], plugins: [Plugin]) {
        self.oauthAppsConfigured = oauthAppsConfigured
        self.plugins = plugins
    }

    private enum CodingKeys: String, CodingKey {
        case plugins
        case oauthAppsConfigured = "oauth_apps_configured"
    }
}

/// One preset of the catalog: its name and what it does, what it reaches, whether it signs in by OAuth (and whether that OAuth app is
/// set up), the `config` a new connector of it starts from, what its credential is, and whose it may be.
public struct Plugin: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let description: String
    public let category: String
    public let provider: Open<Connector.Provider>
    public let oauth: Bool
    public let oauthConfigured: Bool?
    public let credentialHint: String?
    public let defaultConfig: ConnectorConfig
    public let supportedScopes: [Open<Connector.Scope>]

    public init(
        id: String, name: String, description: String, category: String, provider: Open<Connector.Provider>, oauth: Bool, oauthConfigured: Bool? = nil,
        credentialHint: String? = nil, defaultConfig: ConnectorConfig = ConnectorConfig(), supportedScopes: [Open<Connector.Scope>]
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.category = category
        self.provider = provider
        self.oauth = oauth
        self.oauthConfigured = oauthConfigured
        self.credentialHint = credentialHint
        self.defaultConfig = defaultConfig
        self.supportedScopes = supportedScopes
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, description, category, provider, oauth
        case oauthConfigured = "oauth_configured"
        case credentialHint = "credential_hint"
        case defaultConfig = "default_config"
        case supportedScopes = "supported_scopes"
    }
}

/// The OAuth apps the server holds (`GET /v1/connectors/oauth-apps`, WIRE.md 4y, AE5): none where it holds none.
public struct OAuthApps: Codable, Equatable, Sendable {
    public let oauthApps: [OAuthApp]

    public init(oauthApps: [OAuthApp]) {
        self.oauthApps = oauthApps
    }

    private enum CodingKeys: String, CodingKey {
        case oauthApps = "oauth_apps"
    }
}

/// The server's OAuth app of one provider: its client id, whether a client secret is set (its value is never sent back), the address
/// the provider sends the person back to, and who set it when.
public struct OAuthApp: Codable, Equatable, Sendable {
    public let provider: Open<Connector.Provider>
    public let clientID: String
    public let hasClientSecret: Bool
    public let redirectBaseURL: String?
    public let updatedAt: Date?
    public let updatedBy: String?
    public let updatedByName: String?

    public init(
        provider: Open<Connector.Provider>, clientID: String, hasClientSecret: Bool, redirectBaseURL: String? = nil, updatedAt: Date? = nil, updatedBy: String? = nil,
        updatedByName: String? = nil
    ) {
        self.provider = provider
        self.clientID = clientID
        self.hasClientSecret = hasClientSecret
        self.redirectBaseURL = redirectBaseURL
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
        self.updatedByName = updatedByName
    }

    private enum CodingKeys: String, CodingKey {
        case provider
        case clientID = "client_id"
        case hasClientSecret = "has_client_secret"
        case redirectBaseURL = "redirect_base_url"
        case updatedAt = "updated_at"
        case updatedBy = "updated_by"
        case updatedByName = "updated_by_name"
    }
}

/// What a `PUT /v1/connectors/oauth-apps/{provider}` sends: the client id, the client secret only where one is typed (it is write-only),
/// and the address the provider sends the person back to, where one is given. Its description never holds the secret.
public struct OAuthAppChange: Encodable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let clientID: String
    public let clientSecret: String?
    public let redirectBaseURL: String?

    public init(clientID: String, clientSecret: String? = nil, redirectBaseURL: String? = nil) {
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.redirectBaseURL = redirectBaseURL
    }

    public var description: String {
        "an OAuth app for \(clientID)" + (clientSecret == nil ? "" : " with a new secret")
    }

    public var debugDescription: String {
        description
    }

    private enum CodingKeys: String, CodingKey {
        case clientID = "client_id"
        case clientSecret = "client_secret"
        case redirectBaseURL = "redirect_base_url"
    }
}

/// A new connector (`POST /v1/connectors`, `/v1/me/connectors`, WIRE.md 4y, 4x): an HTTP API or a custom MCP server, by slug and name,
/// with its `config`, its credentials and its tools' policies where given. A channel's names its channel; the company's and a person's
/// name no scope (their route says whose). Its description never holds a credential.
public struct ConnectorCreate: Encodable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let scope: Connector.Scope?
    public let channelID: String?
    public let slug: String
    public let name: String
    public let provider: Connector.Provider
    public let config: ConnectorConfig?
    public let credentials: [String: String]?
    public let toolPolicies: [String: Open<ToolPolicy>]?

    public init(
        channel: String? = nil, slug: String, name: String, provider: Connector.Provider, config: ConnectorConfig? = nil, credentials: [String: String]? = nil,
        toolPolicies: [String: Open<ToolPolicy>]? = nil
    ) {
        scope = channel == nil ? nil : .channel
        channelID = channel
        self.slug = slug
        self.name = name
        self.provider = provider
        self.config = config
        self.credentials = credentials
        self.toolPolicies = toolPolicies
    }

    public var description: String {
        "a new \(provider.rawValue) connector \(slug)"
    }

    public var debugDescription: String {
        description
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encodeIfPresent(scope?.rawValue, forKey: .scope)
        try fields.encodeIfPresent(channelID, forKey: .channelID)
        try fields.encode(slug, forKey: .slug)
        try fields.encode(name, forKey: .name)
        try fields.encode(provider.rawValue, forKey: .provider)
        try fields.encodeIfPresent(config, forKey: .config)
        try fields.encodeIfPresent(credentials, forKey: .credentials)
        try fields.encodeIfPresent(toolPolicies?.mapValues(\.rawValue), forKey: .toolPolicies)
    }

    private enum CodingKeys: String, CodingKey {
        case scope, slug, name, provider, config, credentials
        case channelID = "channel_id"
        case toolPolicies = "tool_policies"
    }
}

/// A change to a connector (`PUT /v1/connectors/{id}`, `/v1/me/connectors/{id}`, WIRE.md 4y): only what changed. Its tools' policies
/// are sent whole (they replace what it held; `{}` clears them, `null` is refused); a credential is only ever sent, never read. It is
/// refused (`409`) where the connector moved past ``expectedUpdatedAt`` (4zze AG10). Its description never holds a credential.
public struct ConnectorChange: Encodable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var name: String?
    public var config: ConnectorConfig?
    public var credentials: [String: String]?
    public var toolPolicies: [String: Open<ToolPolicy>]?
    /// The `updated_at` of the connector the change was made over.
    public var expectedUpdatedAt: Date?

    public init(
        name: String? = nil, config: ConnectorConfig? = nil, credentials: [String: String]? = nil, toolPolicies: [String: Open<ToolPolicy>]? = nil,
        expectedUpdatedAt: Date? = nil
    ) {
        self.expectedUpdatedAt = expectedUpdatedAt
        self.name = name
        self.config = config
        self.credentials = credentials
        self.toolPolicies = toolPolicies
    }

    /// Nothing changes.
    public var isEmpty: Bool {
        name == nil && config == nil && credentials == nil && toolPolicies == nil
    }

    public var description: String {
        let parts: [String?] = [name.map { _ in "name" }, config.map { _ in "config" }, credentials.map { _ in "credentials" }, toolPolicies.map { _ in "tool policies" }]
        return "a change of " + parts.compactMap(\.self).joined(separator: ", ")
    }

    public var debugDescription: String {
        description
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encodeIfPresent(name, forKey: .name)
        try fields.encodeIfPresent(config, forKey: .config)
        try fields.encodeIfPresent(credentials, forKey: .credentials)
        try fields.encodeIfPresent(toolPolicies?.mapValues(\.rawValue), forKey: .toolPolicies)
        try fields.encodeIfPresent(expectedUpdatedAt, forKey: .expectedUpdatedAt)
    }

    private enum CodingKeys: String, CodingKey {
        case name, config, credentials
        case toolPolicies = "tool_policies"
        case expectedUpdatedAt = "expected_updated_at"
    }
}

/// What a test of a connector answers (`POST …/{id}:test`, WIRE.md 4x, AE5): always a 200, whether it worked, the server's words where
/// it did not, how many tools it found, when, and the connector as it stands after.
public struct ConnectorTest: Codable, Equatable, Sendable {
    public let ok: Bool
    public let error: String?
    public let toolsDiscovered: Int
    public let checkedAt: Date
    public let connector: Connector

    public init(ok: Bool, error: String? = nil, toolsDiscovered: Int, checkedAt: Date, connector: Connector) {
        self.ok = ok
        self.error = error
        self.toolsDiscovered = toolsDiscovered
        self.checkedAt = checkedAt
        self.connector = connector
    }

    private enum CodingKeys: String, CodingKey {
        case ok, error, connector
        case toolsDiscovered = "tools_discovered"
        case checkedAt = "checked_at"
    }
}

/// A native OAuth sign-in asked of the server (`POST …/oauth:start` with `native_callback: true`, WIRE.md 4y, AE5): a new connector of
/// `provider` (its slug and name where given, a channel's naming its channel), or a sign-in again to connector `connectorID`.
public struct OAuthStart: Encodable, Equatable, Sendable {
    public let provider: Connector.Provider
    public let connectorID: String?
    public let slug: String?
    public let name: String?
    public let channelID: String?

    /// A new connector of `provider`: the company's or the person's (as the route says), or channel `channel`'s.
    public static func new(_ provider: Connector.Provider, slug: String? = nil, name: String? = nil, channel: String? = nil) -> Self {
        Self(provider: provider, connectorID: nil, slug: slug, name: name, channelID: channel)
    }

    /// Connector `id`, of `provider`, signed in to again.
    public static func again(_ id: String, provider: Connector.Provider) -> Self {
        Self(provider: provider, connectorID: id, slug: nil, name: nil, channelID: nil)
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(provider.rawValue, forKey: .provider)
        try fields.encode(true, forKey: .nativeCallback)
        try fields.encodeIfPresent(connectorID, forKey: .connectorID)
        try fields.encodeIfPresent(slug, forKey: .slug)
        try fields.encodeIfPresent(name, forKey: .name)
        try fields.encodeIfPresent(channelID == nil ? nil : Connector.Scope.channel.rawValue, forKey: .scope)
        try fields.encodeIfPresent(channelID, forKey: .channelID)
    }

    private enum CodingKeys: String, CodingKey {
        case provider, slug, name, scope
        case nativeCallback = "native_callback"
        case connectorID = "connector_id"
        case channelID = "channel_id"
    }
}

/// The server's answer to a native sign-in's start: the provider's page to open, the state that page's callback carries back, and when
/// that state ends (ten minutes on). All three are credentials: its description holds none of them.
public struct OAuthStarted: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let authorizeURL: String
    public let state: String
    public let expiresAt: Date

    public init(authorizeURL: String, state: String, expiresAt: Date) {
        self.authorizeURL = authorizeURL
        self.state = state
        self.expiresAt = expiresAt
    }

    public var description: String {
        "a sign-in until \(expiresAt)"
    }

    public var debugDescription: String {
        description
    }

    private enum CodingKeys: String, CodingKey {
        case state
        case authorizeURL = "authorize_url"
        case expiresAt = "expires_at"
    }
}

/// What a native sign-in's end sends (`POST …/oauth:complete`, WIRE.md 4y, AE5): exactly the state and the code its callback carried.
/// Its description holds neither.
public struct OAuthCompletion: Encodable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let state: String
    public let code: String

    public init(state: String, code: String) {
        self.state = state
        self.code = code
    }

    public var description: String {
        "a sign-in's end"
    }

    public var debugDescription: String {
        description
    }
}

extension Endpoint where Response == Connectors {
    public static var connectors: Self {
        Self(.get, Route.connectors)
    }

    /// The person's own connectors (`GET /v1/me/connectors`, WIRE.md 4y).
    public static var personalConnectors: Self {
        Self(.get, Route.personalConnectors)
    }
}

extension Endpoint where Response == PluginCatalog {
    public static var pluginCatalog: Self {
        Self(.get, Route.pluginCatalog)
    }
}

extension Endpoint where Response == Connector {
    /// Makes `create`: the company's or a channel's (an admin's alone, `403` otherwise), or the person's own where `personal`.
    public static func createConnector(_ create: ConnectorCreate, personal: Bool) throws(SailError) -> Self {
        Self(.post, Route.connectorsRoute(personal: personal), body: try SailJSON.encode(create))
    }

    /// Changes connector `id` by `change` (only what changed): the company's or a channel's an admin's alone; the person's own theirs.
    public static func changeConnector(_ id: String, _ change: ConnectorChange, personal: Bool) throws(SailError) -> Self {
        Self(.put, Route.connectorsRoute(personal: personal) + [id], body: try SailJSON.encode(change))
    }

    /// Ends a native sign-in with the state and code its callback carried (WIRE.md AE5): the connector it made or signed in again.
    /// Refused `404` where the state is unknown, expired or another's, `422` where the provider refused the code.
    public static func completeOAuth(_ completion: OAuthCompletion, personal: Bool) throws(SailError) -> Self {
        Self(.post, Route.connectorsRoute(personal: personal) + ["oauth"], action: "complete", body: try SailJSON.encode(completion))
    }
}

extension Endpoint where Response == ConnectorTest {
    /// Tests connector `id`: always answered 200, whether it worked or not.
    public static func testConnector(_ id: String, personal: Bool) -> Self {
        Self(.post, Route.connectorsRoute(personal: personal) + [id], action: "test")
    }
}

extension Endpoint where Response == OAuthStarted {
    /// Starts a native sign-in (`native_callback: true`): refused `404` where the server holds no OAuth app for its provider.
    public static func startOAuth(_ start: OAuthStart, personal: Bool) throws(SailError) -> Self {
        Self(.post, Route.connectorsRoute(personal: personal) + ["oauth"], action: "start", body: try SailJSON.encode(start))
    }
}

extension Endpoint where Response == OAuthApps {
    /// The server's OAuth apps: an admin's alone.
    public static var oauthApps: Self {
        Self(.get, Route.oauthApps)
    }
}

extension Endpoint where Response == OAuthApp {
    /// Sets the OAuth app of `provider`: an admin's alone.
    public static func setOAuthApp(_ provider: Connector.Provider, _ change: OAuthAppChange) throws(SailError) -> Self {
        Self(.put, Route.oauthApps + [provider.rawValue], body: try SailJSON.encode(change))
    }
}

extension Endpoint where Response == NoContent {
    /// Deletes connector `id`: the company's or a channel's an admin's alone; the person's own theirs.
    public static func deleteConnector(_ id: String, personal: Bool) -> Self {
        Self(.delete, Route.connectorsRoute(personal: personal) + [id])
    }

    /// Deletes the OAuth app of `provider`: an admin's alone.
    public static func deleteOAuthApp(_ provider: Connector.Provider) -> Self {
        Self(.delete, Route.oauthApps + [provider.rawValue])
    }
}
