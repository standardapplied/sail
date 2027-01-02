import Foundation
import SailAPI
import SailSession

/// Who may manage a connector (WIRE.md 4y): the company's and a channel's are an admin's alone (`Gate.PEOPLE`); the person's own are
/// theirs. Nothing is managed by one who may not write, or whose standing could not be read.
public enum ConnectorManaging {
    public static func manages(_ connector: Connector, standing: AgentsStanding) -> Bool {
        guard standing.writes, standing.unread == nil else { return false }
        return connector.personal || standing.admin
    }
}

/// Where a test of a connector stands on its page: not asked, on its way, or its answer: that it worked (with how many tools it found)
/// or the server's words for why not, in place; a request that did not go is said as its refusal.
public enum ConnectorTestState: Equatable, Sendable {
    case idle
    case testing
    case worked(String)
    case failed(String)

    /// What a test answered.
    public static func landed(_ answer: Result<ConnectorTest, SailError>) -> Self {
        switch answer {
        case let .success(test) where test.ok: .worked(ConnectorWords.worked(tools: test.toolsDiscovered))
        case let .success(test): .failed(Self.words(test.error) ?? Self.words(test.connector.lastError) ?? ConnectorWords.testFailed)
        case let .failure(error): .failed(ConnectorWords.refusal(error))
        }
    }

    private static func words(_ said: String?) -> String? {
        said.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
}

/// What a pick of a tool's policy sends: at once, or, where someone else changed that same tool since the page was drawn, after the
/// person chose to replace their change (what they changed is said).
public enum PolicyPick: Equatable, Sendable {
    case send(ConnectorChange)
    case asks(String, ConnectorChange)
}

/// A change of one tool's policy on its way, or refused: the tool, and the server's words once it did not take.
public struct ToolPolicyWrite: Equatable, Sendable {
    public let tool: String
    public let policy: ToolPolicy
    public var refusal: String?

    public init(tool: String, policy: ToolPolicy, refusal: String? = nil) {
        self.tool = tool
        self.policy = policy
        self.refusal = refusal
    }
}

/// One connector's page (drawing `ConnectorPage`): its name and whose it is; where its sign-in lapsed, Needs you with why and Sign in
/// again (for one who manages it); what agents may do with each of its tools, the fail-closed default said where some are unnamed;
/// who it is signed in as, where the server says; Test the connection and where that stands; and what the person may do with it. One
/// who does not manage it sees the same page with nothing to press. Built whole from what the store holds; a connector no longer
/// among either list is gone.
public struct ConnectorPageModel: Equatable, Sendable {
    /// A tool's row: its words, what agents may do with it now (as a write on its way asks it; nil for a word a newer server sent,
    /// said as it came), what may be chosen, and the write's refusal in the server's words.
    public struct ToolRow: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        /// What the tool says it does; nil where it says nothing.
        public let detail: String?
        public let policy: ToolPolicy?
        public let said: String
        public let picks: [ToolPolicy]
        public let busy: Bool
        public let refusal: String?
    }

    public let state: OpenedPageState
    public let connector: Connector?
    private let me: Myself
    public let title: String
    public let whose: String
    public let needsYou: Bool
    public let tools: [ToolRow]
    /// The fail-closed default, said where some tools are unnamed.
    public let othersSaid: String?
    public let signedInAs: String?
    public let manages: Bool
    /// Sign in again is offered: its grant lapsed, it signs in by OAuth, and the person manages it.
    public let signsInAgain: Bool
    public let test: ConnectorTestState
    /// What the page's foot says of where its credential is kept.
    public let foot: String?

    /// Connector `id` among the company's (`read`) and the person's own (`personal`): shown as soon as either holds it, else read while
    /// either is, failed where either failed, and gone once both are read without it.
    public init(
        _ id: String, read: PageRead<[Connector]>?, personal: PageRead<[Connector]>?, standing: AgentsStanding, channelNames: [String: String] = [:],
        policyWrite: ToolPolicyWrite? = nil, test: ConnectorTestState = .idle, me: Myself = Myself()
    ) {
        self.me = me
        let found = read?.value?.first { $0.id == id } ?? personal?.value?.first { $0.id == id }
        connector = found
        if found != nil {
            state = .shown
        } else if let unlisted = FoundationPage.unlisted(read, personal) {
            state = if case let .failed(words, again) = unlisted { .failed(words, mayTryAgain: again) } else { .reading }
        } else {
            state = .gone
        }
        title = found?.name ?? ""
        whose = found.map { Self.whose($0, channelNames: channelNames) } ?? ""
        let manages = found.map { ConnectorManaging.manages($0, standing: standing) } ?? false
        self.manages = manages
        needsYou = found?.status == .known(.needsReauth)
        signsInAgain = needsYou && manages && found?.provider.known?.signsIn == true
        tools = found.map { Self.rows($0, write: policyWrite) } ?? []
        othersSaid = found.flatMap { ConnectorTools.leavesSomeUnnamed($0) ? ConnectorWords.othersAsk : nil }
        signedInAs = found?.accountEmail.flatMap { $0.isEmpty ? nil : $0 }
        self.test = manages ? test : .idle
        foot = found.map { $0.provider.known?.signsIn == true ? ConnectorWords.keptOnServerSignIn : ConnectorWords.keptOnServerKey }
    }

    /// Whose it is: the company's, a channel's by its name, or the person's own.
    static func whose(_ connector: Connector, channelNames: [String: String]) -> String {
        switch connector.scope {
        case .known(.channel): ConnectorWords.channelConnector(connector.channelID.flatMap { channelNames[$0] })
        case .known(.person): ConnectorWords.yourConnector
        case .known(.company), .unknown: ConnectorWords.companyConnector
        }
    }

    static func rows(_ connector: Connector, write: ToolPolicyWrite?) -> [ToolRow] {
        ConnectorTools.of(connector).map { (tool: ConnectorTool) -> ToolRow in
            let mine = write?.tool == tool.id ? write : nil
            let held = tool.policy(on: connector)
            let busy = mine != nil && mine?.refusal == nil
            let policy: ToolPolicy? = busy ? mine?.policy : held?.known
            let said = policy.map(ConnectorWords.said) ?? FoundationWords.told(held?.rawValue ?? "")
            return ToolRow(id: tool.id, title: tool.title, detail: tool.detail, policy: policy, said: said, picks: tool.picks, busy: busy, refusal: mine?.refusal)
        }
    }

    /// What a pick of `policy` for `tool` sends, the page drawn from ``connector`` and the store holding `fresh` now: the policies
    /// whole (the wire replaces them), read from `fresh` and sent over its `updated_at`, that tool's set, so nobody's change to another
    /// tool is undone; asked first where someone else changed what agents may do with this same tool since, by its name or by a pattern
    /// that takes it. Nil where it is what they may do with it already, so nothing of its own needs keeping, a write of the page is on
    /// its way, the person does not manage it, or the tool may not be that.
    public func pick(_ tool: String, to policy: ToolPolicy, writing: Bool, fresh: Connector?) -> PolicyPick? {
        guard manages, !writing, let drawn = connector, let shown = ConnectorTools.of(drawn).first(where: { $0.id == tool }), shown.picks.contains(policy) else { return nil }
        let latest = fresh.flatMap { $0.id == drawn.id ? $0 : nil } ?? drawn
        let asked = ConnectorTools.of(latest).first { $0.id == tool } ?? shown
        let now = asked.policy(on: latest)
        guard now != .known(policy) else { return nil }
        let change = ConnectorChange(toolPolicies: asked.picked(policy, in: latest.toolPolicies), expectedUpdatedAt: latest.updatedAt)
        guard now != shown.policy(on: drawn) else { return .send(change) }
        return .asks(ConnectorWords.changedBy(latest.updatedByName ?? latest.updatedBy, mine: me.wrote(latest.updatedBy)), change)
    }
}

extension Open {
    /// The word this app knows, or nil for one a newer server sent.
    var known: Known? {
        if case let .known(word) = self { word } else { nil }
    }
}
