import SailAPI
import SailDesign

/// Where the person is in the app: a tab's root, a page pushed over it, or Settings presented over everything.
public enum PhoneDestination: Hashable, Sendable, Identifiable {
    /// The channels with their threads, a compact width's first tab.
    case home
    case inbox
    case terminals
    case channel(String)
    /// A thread, by its id: where a thread chosen in Home, the Inbox or Recent is shown.
    case thread(String)
    /// A thread opened from the one it was spawned by, over it: its Back goes to that thread, so it does not say what it was started from.
    case subthread(String)
    /// One terminal session, by its row's id.
    case terminal(String)
    /// A new workspace's form, pushed over Terminals: once made, it becomes the workspace's terminal in place
    /// (``PhoneShellModel/replace(_:with:)``).
    case newWorkspace
    /// Settings, presented over the app: its cards, from the person at the foot of the drawer and of the side column.
    case settings
    /// The Account page: Settings presented over the app with Account pushed in it.
    case account
    /// A new thread written, in the channel named by its id, or in one the person picks first: a page pushed as a thread is, which
    /// becomes the thread in place once the channel holds it (``PhoneShellModel/replace(_:with:)``).
    case newThread(channel: String?)
    /// Search across the person's channels, the Search tab's root; or in one channel, by its id, pushed over that channel's page.
    case search(channel: String?)
    /// Every thread at work across the person's channels, pushed over Home from its Working tile.
    case working
    /// The person's unread threads across every channel, pushed over Home from its Unread tile.
    case unread
    /// The threads the person last opened on this device, pushed over Home from its Recent tile.
    case recent
    /// A thread's artifacts, by the thread's id, pushed over the thread from its More menu; with none, every artifact the person may
    /// see, pushed over Home from its Artifacts section.
    case artifacts(thread: String?)
    /// One artifact's preview, by its id: pushed over the list or the conversation it was opened from.
    case artifact(String)
    /// The company's agents, from the drawer: who works on what, who runs next, who is paused.
    case agents
    /// One company agent's page, by its routine's id, over the Agents page or a thread.
    case agent(String)
    /// A company agent's edit page, by its routine's id, over its page; a new agent's (nil), over the Agents page.
    case agentEdit(String?)
    /// A new agent's edit page at home in one channel, by the channel's id: pushed over that channel's Setup.
    case newAgent(channel: String)
    /// Configure, from the drawer, and the pages it opens: the company's compute, skills and connectors.
    case configure(ConfigurePlace)
    /// What a channel is set up with (its template, agents, skills and connectors), by the channel's id: pushed over its page.
    case channelSetup(String)
    /// A channel's Environment, read-only, by the channel's id: pushed over its Setup.
    case environment(String)
    /// A thread's sandbox, by the thread's id: pushed over the thread from its More menu or its activity sheet.
    case sandbox(thread: String)
    /// A thread's files, by the thread's id: its sandbox's folder (`folder` nil), or one folder under it by its path's key, pushed over
    /// the folder it was opened from.
    case threadFiles(thread: String, folder: String?)
    /// One file of a thread's sandbox, by its path's key, read over the folder or the list it was opened from.
    case threadFile(thread: String, path: String)
    /// A thread's restore points (its checkpoints), by the thread's id: pushed over its sandbox.
    case kept(thread: String)
    /// What changed in one file of a thread's sandbox, by its path under its home folder, against `base` (a checkpoint's id; nil, the
    /// last commit): pushed over the list it was opened from.
    case threadDiff(thread: String, path: String, base: String?)
    /// The files of a thread's sandbox changed since one of its restore points, by the point's id: pushed over Restore points.
    case keptChanges(thread: String, checkpoint: String)
    /// Knowledge, from the drawer or a channel's menu, and the pages it opens: a scope's folder, a file, a change, the editor.
    case knowledge(KnowledgePlace)

    public var id: Self { self }

    /// The destinations the regular width's side column lists above the channels, in order: the compact width's tabs, then the
    /// company's agents and its knowledge, which the compact width reaches from its drawer.
    public static let listed: [PhoneDestination] = [.inbox, .terminals, .search(channel: nil), .agents, .knowledge(.top(.company)), .configure(.home)]

    /// Whether its page is a list with what it opens beside it: such a page wants the width the side column would take.
    public var holdsItsOwnList: Bool {
        switch self {
        case .inbox, .terminals: true
        default: false
        }
    }

    /// Whether it is presented over the app (a sheet), where every other destination is a page in a tab: Settings alone, on its
    /// first page or on Account.
    public var isPresented: Bool {
        self == .settings || self == .account
    }

    /// The words that name it where the app has no channel to name it by: the page's title.
    public var title: String {
        switch self {
        case .home: "Home"
        case .inbox: "Inbox"
        case .terminals: "Terminals"
        case .channel: "Channel"
        case .settings: "Settings"
        case .account: "Account"
        case .thread, .subthread: "Thread"
        case .terminal: "Terminal"
        case .newWorkspace: "New workspace"
        case .newThread: "New thread"
        case .search: "Search"
        case .working: "Working"
        case .unread: "Unread"
        case .recent: "Recent"
        case .artifacts: "Artifacts"
        case .artifact: "Artifact"
        case .agents: "Agents"
        case .agent: "Agent"
        case .agentEdit: "Edit agent"
        case .newAgent: "New agent"
        case .channelSetup: "Channel setup"
        case let .configure(place): place.title
        case .environment: "Environment"
        case .sandbox: "Sandbox"
        case .threadFiles: "Files"
        case .threadFile: "File"
        case .kept: "Restore points"
        case .threadDiff: "Changes"
        case .keptChanges: "Changed since"
        case let .knowledge(place): place.title
        }
    }

    /// The SF Symbol that draws it, one of the design's own (``Symbol``).
    public var symbol: Symbol {
        switch self {
        case .home: .home
        case .inbox: .inbox
        case .terminals, .terminal, .newWorkspace: .terminals
        case .channel, .thread, .subthread: .hash
        case .settings, .account: .person
        case .newThread: .compose
        case .search: .lens
        case .working: .home
        case .unread: .bubble
        case .recent: .clock
        case .artifacts, .artifact: .document
        case .agents, .agent: .agent
        case .agentEdit, .newAgent: .agent
        case .channelSetup: .configure
        case let .configure(place): place.symbol
        case .environment: .environment
        case .sandbox: .computer
        case .threadFiles: .folder
        case .threadFile: .document
        case .kept: .clock
        case .threadDiff: .document
        case .keptChanges: .document
        case .knowledge: .knowledge
        }
    }

    /// The thread it shows, if it is one.
    public var thread: String? {
        switch self {
        case let .thread(id), let .subthread(id): id
        default: nil
        }
    }
}

/// A knowledge file as the pages over its own name it: whose, its id, its path, and whether only admins write it.
public struct KnowledgeFileName: Hashable, Sendable {
    public let scope: KnowledgeScope
    public let id: String
    public let path: String
    public let protected: Bool

    public init(scope: KnowledgeScope, id: String, path: String, protected: Bool) {
        self.scope = scope
        self.id = id
        self.path = path
        self.protected = protected
    }
}

/// One version of a knowledge file as its page shows it: revision `to` against `from`, said by `detail`; the newest revision its history
/// listed and whether that list was at the server's cap (a restore then lets the oldest kept version go); and whether the person may
/// restore it there (it is not the newest, and they may write the file).
public struct KnowledgeVersion: Hashable, Sendable {
    public let from: Int
    public let to: Int
    public let detail: String
    public let newest: Int
    public let capped: Bool
    public let restores: Bool

    public init(from: Int, to: Int, detail: String, newest: Int, capped: Bool, restores: Bool) {
        self.from = from
        self.to = to
        self.detail = detail
        self.newest = newest
        self.capped = capped
        self.restores = restores
    }
}

/// A page of Knowledge (WIRE.md 4zu): a scope's files under a folder (`prefix` its path with its slash; "" the scope's top, the
/// Knowledge page itself), one file by its id, what someone else changed in a file between two revisions, the editor of a file (by its
/// id) or of a new one at `path`, a file's history, and one version of it.
public enum KnowledgePlace: Hashable, Sendable {
    case folder(KnowledgeScope, prefix: String)
    case file(KnowledgeScope, id: String)
    case diff(file: String, path: String, from: Int, to: Int)
    case edit(KnowledgeScope, file: String?, path: String)
    case history(KnowledgeFileName)
    case version(KnowledgeFileName, KnowledgeVersion)

    /// The Knowledge page of `scope`.
    public static func top(_ scope: KnowledgeScope) -> Self {
        .folder(scope, prefix: "")
    }

    public var title: String {
        switch self {
        case .folder: "Knowledge"
        case .file: "File"
        case .diff: "Their change"
        case .edit: "Edit"
        case .history: "History"
        case .version: "Version"
        }
    }
}

/// A page of Configure: its first, or one it opens.
public enum ConfigurePlace: Hashable, Sendable {
    case home, compute, skills, connectors
    /// The company's templates; one template's page, by its slug; a new template's form, over the list; its change, over its page.
    case templates
    case template(String)
    case newTemplate
    case templateChange(String)
    /// One skill's page, by its id.
    case skill(String)
    /// A new skill's page: the company's, or the person's own.
    case newSkill(SkillScope)
    /// A skill's text in the Markdown editor, over its page, by its page's key: the skill's id, or `new:company` or `new:personal`.
    case skillText(String)
    /// A skill's history, by its id, and one version of it.
    case skillHistory(String)
    case skillVersion(String, version: Int)
    /// One connector's page, by its id; its form, to edit it.
    case connector(String)
    case editConnector(String)
    /// What can be connected, from Connectors' "+" or a channel's Setup; a new connector of one of it, by the plugin's id (its sign-in
    /// or its form). `channel`: the channel it is added from, whose it starts as.
    case catalog(channel: String? = nil)
    case addConnector(String, channel: String? = nil)
    /// The server's OAuth app of a provider, by its wire name.
    case oauthApp(String)
    /// One machine's page, by its id; a machine enrolled, from Compute's "+".
    case runner(String)
    case enroll

    public var title: String {
        switch self {
        case .home: "Configure"
        case .compute: "Compute"
        case .skills: "Skills"
        case .connectors: "Connectors"
        case .templates: "Templates"
        case .template: "Template"
        case .newTemplate: "New template"
        case .templateChange: "Change"
        case .skill: "Skill"
        case .newSkill: "New skill"
        case .skillText: "Skill"
        case .skillHistory: "History"
        case .skillVersion: "Version"
        case .connector: "Connector"
        case .editConnector: "Edit"
        case .catalog: "Add a connector"
        case .addConnector: "New connector"
        case .oauthApp: "OAuth app"
        case .runner: "Machine"
        case .enroll: "Enroll a machine"
        }
    }

    public var symbol: Symbol {
        switch self {
        case .home: .configure
        case .compute: .computer
        case .templates, .template, .newTemplate, .templateChange: .environment
        case .skills, .skill: .skill
        case .newSkill, .skillText, .skillHistory, .skillVersion: .skill
        case .connectors: .connector
        case .connector, .editConnector, .catalog, .addConnector, .oauthApp: .connector
        case .runner, .enroll: .computer
        }
    }
}

/// The four tabs of a compact width: where the person browses. Each owns a stack of pages whose path the shell's model holds.
public enum PhoneTab: String, CaseIterable, Sendable {
    case home, inbox, terminals
    case search

    /// The page at the bottom of the tab's stack.
    public var root: PhoneDestination {
        switch self {
        case .home: .home
        case .inbox: .inbox
        case .terminals: .terminals
        case .search: .search(channel: nil)
        }
    }

    public var title: String { root.title }
    public var symbol: Symbol { root.symbol }
}
