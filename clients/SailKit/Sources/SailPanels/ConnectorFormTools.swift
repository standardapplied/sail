import Foundation
import SailAPI

/// One tool of a connector, as its page lists it: the name its policy is kept under, its words, and whether it always asks (WIRE.md
/// 4z: Gmail's and Outlook's send are `always_gate`: only Never may override their Inbox ask, never Without asking).
public struct ConnectorTool: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let alwaysAsks: Bool

    init(_ id: String, _ title: String, alwaysAsks: Bool = false) {
        self.id = id
        self.title = title
        self.alwaysAsks = alwaysAsks
    }

    /// What may be chosen for it: Without asking, Asks in Inbox, Never; Without asking not for a tool that always asks.
    public var picks: [ToolPolicy] {
        alwaysAsks ? [.askInbox, .deny] : ToolPolicy.allCases
    }
}

/// The tools of each provider, as WIRE.md names them (4y: an HTTP API's reads and writes; 4z: Google Workspace's thirteen, Microsoft
/// 365's eleven), each in plain words. A custom MCP server's tools are its own and the wire does not record their list, so its page
/// lists the names its policies hold; any name a policy holds that is not one of these is listed after them as it is.
public enum ConnectorTools {
    static let http = [ConnectorTool(Connector.httpRead, ConnectorWords.read), ConnectorTool(Connector.httpWrite, ConnectorWords.change)]

    static let google = [
        ConnectorTool("gmail.search", "Search mail"), ConnectorTool("gmail.read", "Read mail"), ConnectorTool("gmail.draft", "Draft mail"),
        ConnectorTool("gmail.send", "Send mail", alwaysAsks: true), ConnectorTool("drive.search", "Search Drive"), ConnectorTool("drive.export", "Export Drive files"),
        ConnectorTool("docs.read", "Read Docs"), ConnectorTool("docs.create", "Create Docs"), ConnectorTool("docs.append", "Add to Docs"),
        ConnectorTool("sheets.read", "Read Sheets"), ConnectorTool("sheets.write", "Change Sheets"), ConnectorTool("calendar.list", "Read the calendar"),
        ConnectorTool("calendar.create", "Add to the calendar"),
    ]

    static let microsoft = [
        ConnectorTool("mail.search", "Search mail"), ConnectorTool("mail.read", "Read mail"), ConnectorTool("mail.draft", "Draft mail"),
        ConnectorTool("mail.send", "Send mail", alwaysAsks: true), ConnectorTool("drive.search", "Search files"), ConnectorTool("drive.download", "Download files"),
        ConnectorTool("drive.upload", "Upload files"), ConnectorTool("excel.read_range", "Read Excel"), ConnectorTool("excel.write_range", "Change Excel"),
        ConnectorTool("calendar.list", "Read the calendar"), ConnectorTool("calendar.create", "Add to the calendar"),
    ]

    /// `connector`'s tools: its provider's, then every other name its policies hold, in name order ("*" as every other tool).
    public static func of(_ connector: Connector) -> [ConnectorTool] {
        let known: [ConnectorTool] = switch connector.provider {
        case .known(.httpAPI): http
        case .known(.googleWorkspace): google
        case .known(.microsoft365): microsoft
        case .known(.customMCP), .unknown: []
        }
        let named = Set(known.map(\.id))
        let others = connector.toolPolicies.keys.filter { !named.contains($0) }.sorted()
        let rest = others.map { (name: String) -> ConnectorTool in ConnectorTool(name, name == "*" ? ConnectorWords.everyOtherTool : name) }
        return known + rest
    }

    /// Whether some of `connector`'s tools are named by no policy of its own and no row of its page: a custom MCP server's (its list
    /// unknown here) unless a policy holds "*".
    public static func leavesSomeUnnamed(_ connector: Connector) -> Bool {
        let fixed: [Open<Connector.Provider>] = [.known(.httpAPI), .known(.googleWorkspace), .known(.microsoft365)]
        return !fixed.contains(connector.provider) && connector.toolPolicies["*"] == nil
    }
}
