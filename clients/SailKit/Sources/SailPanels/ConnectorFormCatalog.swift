import Foundation
import SailAPI
import SailSession

/// What can be connected (`GET /v1/plugins/catalog`, WIRE.md 4x), as Connectors' "+" offers it: those that sign in by OAuth, then the
/// APIs reached with a key, then the person's own MCP server or API; each by its name and what it does, one whose OAuth app the server
/// has not set up saying so; only what the person may add somewhere (an admin the company's or a channel's, anyone their own).
public struct ConnectorCatalogModel: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let detail: String
        public let note: String?
    }

    public struct Section: Equatable, Sendable, Identifiable {
        public let title: String
        public let rows: [Row]

        public var id: String {
            title
        }
    }

    public let sections: [Section]

    public init(_ catalog: PluginCatalog, standing: AgentsStanding) {
        let offered = catalog.plugins.filter { !ConnectorWhose.offered($0.supportedScopes, standing: standing).isEmpty && $0.provider.known != nil }
        let rows = { (plugins: [Plugin]) -> [Row] in
            plugins.map { Row(id: $0.id, title: $0.name, detail: $0.description, note: Self.configured($0, in: catalog) ? nil : ConnectorWords.notSetUp) }
        }
        let parts: [Section] = [
            Section(title: ConnectorWords.signsIn, rows: rows(offered.filter(\.oauth))),
            Section(title: ConnectorWords.withKey, rows: rows(offered.filter { !$0.oauth && $0.category != "custom" })),
            Section(title: ConnectorWords.yourOwn, rows: rows(offered.filter { !$0.oauth && $0.category == "custom" })),
        ]
        sections = parts.filter { !$0.rows.isEmpty }
    }

    /// Whether `plugin` may be signed in to now: one with no OAuth needs nothing set up; one with OAuth needs its provider's app.
    public static func configured(_ plugin: Plugin, in catalog: PluginCatalog) -> Bool {
        guard plugin.oauth else { return true }
        return plugin.oauthConfigured ?? catalog.oauthAppsConfigured.contains(plugin.provider)
    }
}

/// A new OAuth connector before its sign-in (drawing `ConnectorPage`'s flow from Connectors' "+"): of `plugin`, whose (Company, A
/// channel and which, Yours, as the person may), named as the plugin is; whether the server's OAuth app for it is set up, and where it
/// is not, an admin's way to set it (its page) or anyone else's line to ask one. It says what the sign-in starts with.
public struct ConnectorSignInSetup: Equatable, Sendable {
    public let plugin: Plugin
    public let offered: [ConnectorWhose]
    public var whose: ConnectorWhose
    public let configured: Bool
    /// Its OAuth app may be set by the person (an admin), on its page.
    public let setsUp: Bool

    /// `home`: the channel it is added from, whose it starts as.
    public init(_ plugin: Plugin, in catalog: PluginCatalog, standing: AgentsStanding, home: String? = nil) {
        self.plugin = plugin
        offered = ConnectorWhose.offered(plugin.supportedScopes, standing: standing)
        whose = ConnectorWhose.starting(offered, home: home)
        configured = ConnectorCatalogModel.configured(plugin, in: catalog)
        setsUp = !configured && standing.admin && standing.writes && standing.unread == nil
    }

    /// What is said where its app is not set up: that, and who may set it.
    public var notSetUpSaid: String? {
        guard !configured else { return nil }
        let line = ConnectorWords.notSetUp(plugin.name)
        return setsUp ? line : line + " " + ConnectorWords.askAnAdmin
    }

    /// The sign-in may start: its app is set up, the person may make it somewhere, and a channel is chosen where it is a channel's.
    public var starts: Bool {
        guard configured, !offered.isEmpty, let provider = plugin.provider.known, provider.signsIn else { return false }
        if case .channel(nil) = whose { return false }
        return true
    }

    /// What the sign-in starts with: a new connector named as the plugin, its slug made from that name, a channel's naming its channel.
    public var start: OAuthStart? {
        guard starts, let provider = plugin.provider.known else { return nil }
        let channel: String? = if case let .channel(id) = whose { id } else { nil }
        return .new(provider, slug: ConnectorDraft.slug(of: plugin.name), name: plugin.name, channel: channel)
    }
}
