import Foundation
import SailAPI

/// One tool of a connector, as its page lists it: the name its policy is kept under, its words, whether it only reads, and whether it
/// always asks (WIRE.md 4z: Gmail's and Outlook's send are `always_gate`: only Never may override their Inbox ask, never Without
/// asking); or a policy that names no one tool listed, a pattern of names.
public struct ConnectorTool: Equatable, Sendable, Identifiable {
    /// What the server judges a call of it by.
    struct Call: Equatable {
        let tool: String
        let reads: Bool
    }

    public let id: String
    public let title: String
    public let detail: String?
    public let alwaysAsks: Bool
    /// Nil for a policy that names no one tool listed.
    let call: Call?

    init(_ id: String, _ title: String, detail: String? = nil, alwaysAsks: Bool = false, call: Call?) {
        self.id = id
        self.title = title
        self.detail = detail
        self.alwaysAsks = alwaysAsks
        self.call = call
    }

    static func reads(_ id: String, _ title: String) -> Self {
        Self(id, title, call: Call(tool: id, reads: true))
    }

    static func writes(_ id: String, _ title: String, alwaysAsks: Bool = false) -> Self {
        Self(id, title, alwaysAsks: alwaysAsks, call: Call(tool: id, reads: false))
    }

    /// What may be chosen for it: Without asking, Asks in Inbox, Never; Without asking not for a tool that always asks.
    public var picks: [ToolPolicy] {
        alwaysAsks ? [.askInbox, .deny] : ToolPolicy.allCases
    }

    /// What agents may do with it on `connector`, as the server judges a call of it (``Connector/policy(of:reads:)``), one that always
    /// asks asking even where it is let run; for a pattern, what it says of the tools it names, nil where the connector holds none.
    func policy(on connector: Connector) -> Open<ToolPolicy>? {
        guard let call else { return connector.toolPolicies[id] }
        let judged = connector.policy(of: call.tool, reads: call.reads)
        return alwaysAsks && judged == .known(.auto) ? .known(.askInbox) : judged
    }

    /// `policies` with `policy` picked for it, kept under its name; one kept for its reads or writes alone, which would go before
    /// that, is let go.
    func picked(_ policy: ToolPolicy, in policies: [String: Open<ToolPolicy>]) -> [String: Open<ToolPolicy>] {
        var policies = policies
        if let call { policies[Connector.effectKey(of: call.tool, reads: call.reads)] = nil }
        policies[id] = .known(policy)
        return policies
    }
}

/// The tools of each provider, as WIRE.md names them (4y: an HTTP API's reads and writes; 4z: Google Workspace's twenty, Microsoft
/// 365's sixteen), each in plain words. A custom MCP server's tools are those its last test found (4zze AG3), each under its own
/// name, none before a test. Any other name a policy holds is listed after them as it is.
public enum ConnectorTools {
    static let http = [
        ConnectorTool(Connector.httpRead, ConnectorWords.read, call: ConnectorTool.Call(tool: Connector.httpRequest, reads: true)),
        ConnectorTool(Connector.httpWrite, ConnectorWords.change, call: ConnectorTool.Call(tool: Connector.httpRequest, reads: false)),
    ]

    static let google: [ConnectorTool] = [
        .reads("gmail.search", "Search mail"), .reads("gmail.read", "Read mail"), .writes("gmail.draft", "Draft mail"),
        .writes("gmail.send", "Send mail", alwaysAsks: true), .reads("drive.search", "Search Drive"), .reads("drive.list_folder", "List Drive folders"),
        .reads("drive.export", "Export Drive files"), .writes("drive.upload", "Upload to Drive"), .writes("drive.create_folder", "Create Drive folders"),
        .reads("docs.read", "Read Docs"), .writes("docs.create", "Create Docs"), .writes("docs.append", "Add to Docs"),
        .reads("sheets.read", "Read Sheets"), .reads("sheets.list_tabs", "List Sheets tabs"), .writes("sheets.create", "Create Sheets"),
        .writes("sheets.write", "Change Sheets"), .reads("slides.read", "Read Slides"), .writes("slides.create", "Create Slides"),
        .reads("calendar.list", "Read the calendar"), .writes("calendar.create", "Add to the calendar"),
    ]

    static let microsoft: [ConnectorTool] = [
        .reads("mail.search", "Search mail"), .reads("mail.read", "Read mail"), .writes("mail.draft", "Draft mail"),
        .writes("mail.send", "Send mail", alwaysAsks: true), .reads("sites.search", "Search sites"), .reads("drive.search", "Search files"),
        .reads("drive.list_folder", "List folders"), .reads("drive.download", "Download files"), .reads("drive.export_pdf", "Export files as PDF"),
        .writes("drive.upload", "Upload files"), .writes("drive.create_folder", "Create folders"), .reads("excel.list_worksheets", "List Excel worksheets"),
        .reads("excel.read_range", "Read Excel"), .writes("excel.write_range", "Change Excel"), .reads("calendar.list", "Read the calendar"),
        .writes("calendar.create", "Add to the calendar"),
    ]

    /// The tools `config`'s last test found; of two of one name the first, which is the one the server judges by.
    /// Unnamed custom MCP tools always ask in the Inbox regardless of remote `read_only` hints (WIRE.md AP1).
    private static func discovered(_ config: ConnectorConfig) -> [ConnectorTool] {
        var seen: Set<String> = []
        return (config.cachedTools ?? []).filter { seen.insert($0.name).inserted }.map { (tool: CachedTool) -> ConnectorTool in
            ConnectorTool(tool.name, tool.name, detail: tool.description.isEmpty ? nil : tool.description, call: ConnectorTool.Call(tool: tool.name, reads: false))
        }
    }

    /// `connector`'s tools: its provider's, then every other name its policies hold, in name order ("*", or the default where there is
    /// no "*", as every other tool). A name that is only another way to say a tool listed is that tool's row, and a default under a
    /// "*" is none: the server never comes to it.
    public static func of(_ connector: Connector) -> [ConnectorTool] {
        let known: [ConnectorTool] = switch connector.provider {
        case .known(.httpAPI): http
        case .known(.googleWorkspace): google
        case .known(.microsoft365): microsoft
        case .known(.customMCP): discovered(connector.config)
        case .unknown: []
        }
        var said = Set(known.map(\.id))
        for call in known.compactMap(\.call) {
            said.formUnion([call.tool, Connector.effectKey(of: call.tool, reads: true), Connector.effectKey(of: call.tool, reads: false)])
        }
        if connector.toolPolicies[everything] != nil { said.insert(Connector.everyOther) }
        let others = connector.toolPolicies.keys.filter { !said.contains($0) }.sorted()
        let rest = others.map { (name: String) -> ConnectorTool in
            ConnectorTool(name, name == everything || name == Connector.everyOther ? ConnectorWords.everyOtherTool : name, call: nil)
        }
        return known + rest
    }

    /// Whether some of `connector`'s tools may be named by no policy of its own and no row of its page, and so ask: a custom MCP
    /// server's (it may offer more than its last test found) unless a policy names every other tool.
    public static func leavesSomeUnnamed(_ connector: Connector) -> Bool {
        let fixed: [Open<Connector.Provider>] = [.known(.httpAPI), .known(.googleWorkspace), .known(.microsoft365)]
        return !fixed.contains(connector.provider) && connector.toolPolicies[everything] == nil && connector.toolPolicies[Connector.everyOther] == nil
    }

    /// The pattern that takes every tool.
    private static let everything = "*"
}
