import Foundation
import SailAPI
import SailDesign

/// What the app holds of channels, threads and messages while it runs, from the server and nothing else: the person and their
/// channels, read at launch; a channel's threads and a thread's messages, read when a screen opens them; and the one stream, which
/// keeps all of it true. Nothing is kept on disk or owed across launches. After any break in the stream it reads again what it
/// holds and replaces it with the answers.
///
/// Every piece it holds is true at a cursor, and only two things move it: a read that replaces the piece, to the read's `Seq`, and each
/// stream event applied to it, to the event's `id`. An event is applied to a piece only when its `id` is greater, so nothing is applied
/// twice; the stream opens after the cursor the person was read at, which is never above any other piece's, and the events heard while
/// a read is in flight are kept and applied to its answer, so nothing is missed. A command's answer (a post, a new thread, an answer to
/// an ask, a stop, a read mark) moves no cursor: events below its `Seq` may not have been heard yet, and each must still be applied.
/// It places the object it carries in each piece whose cursor its `Seq` is above, by the object's id, and is kept as that object's
/// floor in that piece alone (a list's row, the open thread, the person's channel): a thread's, at its `Seq`, which an event at or
/// below it, heard later, does not take back there; a channel's `unread`, the only part of a channel a command sets, likewise; a
/// message, which never changes but by `message.changed`, replaced by its id. A piece the answer did not reach keeps no floor, so
/// the events below the answer still mend it. A read that replaces a piece, taken before such an answer, keeps what the answer
/// placed there: the thread it placed whole, a member it placed, and the channel's `unread`. So an answer's floor never outlives
/// what it protects. A channel read is kept as a cursor of the channel's, until what is held is let go: a read taken before it,
/// and an event heard after it, are read as far as it reaches, and a thread such a read holds unread past it is read again, once
/// a rise.
///
/// A piece may be held at no cursor: a thread seen before, shown again at once when it is opened, and a piece whose read again after a
/// break failed, which stays as it was with its failure said. No event is applied to it and nothing is written from it, and the
/// person's own row for what it will hold stays, until its read answers. After a break, what is held stays until its own read
/// answers; only the lists no screen has open are let go, once the person is read.
///
/// The person's own row for a post, a new thread or a new channel stays until the server's object under its client id takes its
/// place, once, by the command's answer, its event or a read, whichever comes first. One the server refused in words made nothing
/// (``SailError/tookNothing``): it says why, and goes when the person lets it go. Any other failure may follow a command the
/// server did, and from then the row may be the server's (``Outgoing/mayBeTaken``): it says not confirmed, never not sent, and is
/// sent again only as it was, under its client id, which makes nothing twice (WIRE.md, principle 4). That holds through every
/// later failure: a refusal of a retry for its rate or the person's access says nothing of the first attempt. It ends only when
/// the server's object comes, when a retry meets a conflict, which the server finds only after finding nothing under the client
/// id (``SailError/settlesARetry``), when the person leaves the channel a new thread was for (started or not, it is no longer
/// theirs to see), or, for a post, when the person lets it go: its row goes, nothing more is sent, and the message, if the
/// server has it, comes as any message does. A new thread or channel let go while it may be the server's, or on its way, is
/// kept unattended instead, until a screen attends to it again (``attend(_:)``): sent again under its client id at once when it
/// had failed, then by itself, one request at a time, while the stream is up and each failure is one that passes
/// (``SailError/passes``: unreached, the server's own error, its rate): after the reconnect's waits and then twice the last
/// each time, to ``resendCeiling``, or the wait a rate refusal asks when that is longer. A refusal in other words (not found,
/// forbidden) ends the asking by itself: the row stays not confirmed, asked again at the next reconnect or by the person. An
/// unattended thread that made nothing keeps its row and its words, not started, and an unattended channel, whose name is all
/// its words, is let go.
///
/// A person added to a channel is sent with no client id: the server adds whoever the id names, again if they have left since. So
/// an add is sent again only when the person asks, never unattended and never by the store. One that may be the server's stays
/// so through every later refusal, a conflict too, which here says nothing of an earlier send; it is done when the channel's
/// members hold the person, by its answer, an event or a read (``settleAdds(to:)``), and it goes when its screen lets it go, on
/// its way too, or when the person leaves the channel: the members say what came of it.
@MainActor
public final class SessionStore {
    /// After `signedOut` (the server ended the sign-in) and `needsUpdate` (it speaks a newer wire) nothing more is asked.
    public enum Connection: Equatable, Sendable {
        case connecting, live, reconnecting, stopped, signedOut, needsUpdate
    }

    /// A message the person posted, a thread they started, a channel they created, named `text`, or a person they added to a
    /// channel, by the person's id in `text`, that the server has not answered yet, or did not take.
    public struct Outgoing: Equatable, Sendable {
        public let clientID: ClientID
        public let text: String
        public let into: Into
        /// Whom a post or a new thread names, as sent: every send under its client id names the same, as the wire requires.
        public let mentions: [String]
        /// What a post or a new thread refers to, as sent (WIRE.md 4zg): every send under its client id refers to the same, as the
        /// server refuses other refs under one client id.
        public let refs: [MessageRef]
        /// When it was sent, on the store's clock (``SessionStore/uptime``): its row says how long ago, pending or failed.
        public let sent: Duration
        public internal(set) var failed: SailError?
        /// Whether the server may have taken it: from its first failure that does not say it took nothing, through every later
        /// one but a refusal that settles a retry (the class's rule).
        public internal(set) var mayBeTaken = false
        /// What the server made of a new channel or an added person, by its id, kept until its screen lets it go.
        public internal(set) var made: String?
        /// A new thread or channel on its way or whose outcome is not known, let go by its screen: the store sends it again under
        /// its client id until the server answers it.
        public internal(set) var unattended = false
        /// How many times it was asked again while unattended since the stream was last live: which of the reconnect's waits
        /// comes before the next.
        var resends = 0

        init(clientID: ClientID, text: String, into: Into, mentions: [String] = [], refs: [MessageRef] = [], sent: Duration, failed: SailError? = nil) {
            self.clientID = clientID
            self.text = text
            self.into = into
            self.mentions = mentions
            self.refs = refs
            self.sent = sent
            self.failed = failed
        }

        /// A thread a message is posted in; a channel a thread is started in; the person's channels, for a new one; or a channel a
        /// person is added to.
        public enum Into: Equatable, Sendable {
            case thread(String, when: Delivery)
            case channel(String, title: String?)
            case channels
            case member(String)
        }
    }

    /// What a change touched, so a screen redraws only what shows it: `threads` is a channel's list, its members and its pages;
    /// `spoken` alone is all an agent's words ever change, one frame about every 50 ms; `inbox` is the open inbox, the writes of its
    /// items and the person's count of open items (`me.inboxOpen`), which a read of the person may change too; `environment` is the
    /// open Environment and the person's change of one; `computers` is any thread sandbox's `computer.changed`, held here or not,
    /// which a list of the person's running sandboxes reads again. The rest are lists the store does not hold, each told changed by
    /// its event so a screen that lists it reads it again: `terminals` a running sandbox's terminal sessions
    /// (`terminal.sessions.changed`, WIRE.md 4n), `routines`, `skills` and `connectors` the company's foundations of that kind
    /// (`foundations.changed`, 4p), `agents` the agents the person's channels offer (`foundations.changed` of kind `agent`, and a
    /// channel joined or left, 4n),
    /// `runners` a runner (`runner.changed`, 4o), and `people` the company's people, one who joined, left or changed role
    /// (`person.changed`, 4n). `children` is the sub-threads held of a thread (``children``), which its row in the side panel and
    /// its conversation show.
    public struct Changed: OptionSet, Sendable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        public static let me = Self(rawValue: 1), threads = Self(rawValue: 2), thread = Self(rawValue: 4), messages = Self(rawValue: 8)
        public static let spoken = Self(rawValue: 16), connection = Self(rawValue: 32), board = Self(rawValue: 64), inbox = Self(rawValue: 128)
        public static let environment = Self(rawValue: 256), computers = Self(rawValue: 512), terminals = Self(rawValue: 1024)
        public static let routines = Self(rawValue: 2048), skills = Self(rawValue: 4096)
        public static let runners = Self(rawValue: 16384), people = Self(rawValue: 32768), agents = Self(rawValue: 65536)
        public static let children = Self(rawValue: 131_072)
        /// The threads at work across the person's channels (``runningThreads``).
        public static let running = Self(rawValue: 262_144)
        /// The person's counts of what is at work for them and of their open tasks (`me.running`, `me.tasksOpen`), told alone by
        /// `counts.changed`.
        public static let counts = Self(rawValue: 524_288)
        /// The artifacts held of a thread, one read alone, and a delete of one (``artifacts``).
        public static let artifacts = Self(rawValue: 1_048_576)
        /// The bytes of an artifact a screen shows, as they arrive (``downloads``): apart, so their progress redraws that screen alone.
        public static let downloads = Self(rawValue: 2_097_152)
        /// The company's and the person's channels' connectors (`foundations.changed` of kind `connector`, WIRE.md 4zr W1).
        public static let connectors = Self(rawValue: 4_194_304)
        /// A thread sandbox's checkpoints changed (`checkpoints.changed`, WIRE.md 4zt): apart, so an open Kept page re-reads once.
        public static let checkpoints = Self(rawValue: 8_388_608)
        /// A knowledge file written, moved or put in the trash (`knowledge.changed`, WIRE.md 4zu): apart, so the knowledge pages that show
        /// it read again and nothing else redraws.
        public static let knowledge = Self(rawValue: 16_777_216)
        /// What a channel a page shows is set up with, and the person's assignments of a template (``channelSetups``).
        public static let channelSetup = Self(rawValue: 33_554_432)
        /// The company's sandbox templates, one of them made, changed, deleted or assigned (`foundations.changed` of kind `template`),
        /// and what the store holds of them and the person's writes of them (``namedTemplates``, ``namedTemplateWrites``).
        public static let templates = Self(rawValue: 67_108_864)
        static let held: Self = [.me, .threads, .thread, .messages, .spoken, .board, .inbox, .environment, .children, .running, .artifacts]
    }

    /// What is asked of the server one at a time: a read, whose failure a screen says and asks again, or, quietly, a thread's read
    /// mark, a thread read alone for its row, one read alone for its card on the open board, or why the open thread's sandbox
    /// failed, read by its owner; or a channel's Environment while a screen shows it. A board's first page and its next are
    /// asked apart (`board` and `cards`), so the one never holds the other back, and the inbox's likewise (`inbox` and `inboxPage`),
    /// each of the list it reads, and the threads at work across channels (`running` and `runningPage`). A thread's sub-threads are
    /// asked by the thread (`children`), their next page as a channel's is.
    public enum Scope: Hashable, Sendable {
        case me
        case channel(String)
        case children(String)
        case thread(String)
        case board(BoardScope)
        case cards(BoardScope)
        case inbox(InboxList)
        case inboxPage(InboxList)
        case mark(String)
        case row(String)
        case card(String)
        case computer(String)
        case environment(String)
        case running
        case runningPage
        /// A thread's artifacts, their first page or the next; one artifact read alone, by its id.
        case artifacts(String)
        case artifact(String)
        /// The person's unread threads across every channel, their first page and the next (``listUnread()``).
        case unread
        case unreadPage

        var changed: Changed {
            switch self {
            case .me: [.me, .inbox]
            case .channel: .threads
            case .children: .children
            case .thread: [.thread, .messages, .spoken]
            case .mark: .held
            case .row: [.threads, .thread]
            case .computer: .thread
            case .board, .cards, .card: .board
            case .inbox, .inboxPage: .inbox
            case .environment: .environment
            case .running, .runningPage: .running
            case .artifacts, .artifact: .artifacts
            case .unread, .unreadPage: .threads
            }
        }
    }

    /// What the agent has said so far in the open thread's turn.
    public struct Spoken: Equatable, Sendable {
        public let turnID: String
        public internal(set) var text: String
        var next: Int
    }

    /// An object a command's answer placed, by the piece it placed it in: the person's channels (a channel's `unread`), a list's
    /// row, a member of a channel's list, the open thread, a card of the open board, an item of the open inbox, the open
    /// thread's sandbox, or the open Environment, by its channel; or a sub-thread among its parent's.
    enum Placed: Hashable {
        case me(String), list(String), member(String, String), thread(String), card(String), item(String), computer(String), environment(String)
        case child(String)
        /// A thread among those at work across channels.
        case running(String)
    }

    /// The people who can be added to a channel, as Add People holds them: being read, read, or why they could not be.
    public enum Roster: Equatable, Sendable {
        case reading
        case read([Candidate])
        case failed(SailError)
    }

    public internal(set) var me: Me?
    /// The threads of each channel opened since launch, newest activity first.
    public internal(set) var threads: [String: [ChannelThread]] = [:]
    /// The members of each channel whose threads are held, those who left included.
    public internal(set) var members: [String: [Member]] = [:]
    public internal(set) var openChannel: String?
    /// The channels whose threads a screen lists beside the open one's (Home's side panel's channels shown open): each held as the
    /// open one's is, and read again with it after a break (``list(channels:)``).
    public internal(set) var listed: Set<String> = []
    /// The sub-threads held of each thread they were asked of, newest made first (``list(childrenOf:)``).
    public internal(set) var children: [String: [ChannelThread]] = [:]
    /// The threads whose sub-threads a screen lists under them (Home's side panel's threads shown open): each read again after a
    /// break while it is listed.
    public internal(set) var listedChildren: Set<String> = []
    /// The artifacts held of each thread a screen listed them for, newest change first (``list(artifactsOf:)``), the cursor each is
    /// held at and the cursor of its next page; none after the last.
    public internal(set) var artifacts: [String: [Artifact]] = [:]
    var artifactsAt: [String: Cursor] = [:]
    var artifactsNext: [String: String] = [:]
    /// The threads whose artifacts a screen lists, by how many screens do: each read again after a break while one does.
    var artifactLists: [String: Int] = [:]
    /// Artifacts read alone, by id, for a screen that shows one (a preview, opened from a list or a message's reference to it).
    public internal(set) var artifactsRead: [String: Artifact] = [:]
    /// The artifacts a screen shows, by how many screens do (``keep(artifact:)``): each read alone again after a break.
    var artifactKeeps: [String: Int] = [:]
    /// The artifacts the server said it has not for the person (not found, or forbidden): said so until a read finds them again,
    /// across breaks, which let every other failure go.
    var artifactsGone: Set<String> = []
    /// The artifacts the person deleted, which no list held or read later than the delete shows again.
    var artifactsDeleted: Set<String> = []
    /// The person's deletes of artifacts on their way, or refused, by artifact.
    public internal(set) var artifactDeletes: [String: ArtifactDelete] = [:]
    /// The bytes of each artifact a screen shows (``fetch(artifact:)``), as they arrive and once written, and how many screens hold them.
    public internal(set) var downloads: [String: ArtifactDownload] = [:]
    var downloadHolders: [String: Int] = [:]
    var downloadTasks: [String: Task<Void, Never>] = [:]
    /// This store's folder of artifact bytes, under ``artifactRoot``: one folder a fetch inside it, the whole removed when it stops.
    public let artifactFolder = SessionStore.artifactRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
    public internal(set) var openThread: String?
    public internal(set) var thread: ChannelThread?
    /// The open thread's messages, oldest first.
    public internal(set) var messages: [ChannelMessage] = []
    /// The board a screen shows, a channel's or every channel's (``open(board:)``).
    public internal(set) var board: Board?
    /// The person's writes to tasks not answered yet, or not taken, by thread: one a thread at a time.
    public internal(set) var taskWrites: [String: TaskWrite] = [:]
    /// The person's starts of threads' sandboxes not answered yet, or not taken, by thread: one a thread at a time.
    public internal(set) var computerStarts: [String: ComputerStart] = [:]
    /// The person's stops and deletes of threads' sandboxes not done yet, or not taken, by thread: one a thread at a time.
    public internal(set) var computerEnds: [String: ComputerEnd] = [:]
    /// The look at what a thread's stopped sandbox holds its owner asked before they delete it, until they confirm or cancel.
    public internal(set) var computerLook: ComputerLook?
    /// The threads whose sandbox's checkpoints the stream told changed (`checkpoints.changed`, WIRE.md 4zt Y2) since they were last
    /// taken (``takeCheckpointsTold()``), and whether the stream came back after a break, in which such a change may have gone untold.
    /// Told the owner alone; nothing else is held of them, and a thread removed leaves the set.
    public internal(set) var checkpointsTold = CheckpointsTold()
    /// The knowledge files the stream told changed (`knowledge.changed`, WIRE.md 4zu) since they were last taken
    /// (``takeKnowledgeTold()``), in the order told, and whether the stream came back after a break, in which a change may have gone
    /// untold. Nothing else is held of them: the pages that show knowledge read it themselves.
    public internal(set) var knowledgeTold = KnowledgeTold()

    /// What the stream told of knowledge since this was last asked; taken, it is let go.
    public func takeKnowledgeTold() -> KnowledgeTold {
        defer { knowledgeTold = KnowledgeTold() }
        return knowledgeTold
    }

    /// What the stream told of checkpoints since this was last asked: the threads whose checkpoints changed, or that any may have
    /// (`afterBreak`). Taken, it is let go, so it holds no more than what changed between two asks.
    public func takeCheckpointsTold() -> CheckpointsTold {
        defer { checkpointsTold = CheckpointsTold() }
        return checkpointsTold
    }
    /// How many looks were asked: the newest answers for itself alone.
    var lookAsked = 0
    /// Why the open thread's sandbox failed, as its owner's read of it said, for the failure that entered `failed` at `since`; no
    /// reason while it is read, or when its read failed.
    var whyFailed: (thread: String, since: Date?, reason: String?)?
    /// Why the owner's last stop or delete of the open thread's sandbox did nothing, as their read of it said once that end came back
    /// with the sandbox unmoved (``readWhyEnded(_:of:)``); kept for the sandbox as it stood then.
    var whyEnded: EndedWhy?
    /// The person's inbox a screen shows, one of its lists (``openInbox(_:)``).
    public internal(set) var inbox: Inbox? {
        didSet { letGoSettled() }
    }

    /// The threads at work across every channel the person sees, as Home lists them (``watchRunning()``).
    public internal(set) var runningThreads: RunningThreads?
    /// The person's unread threads across every channel, as a screen lists them (``listUnread()``), and how many screens do.
    public internal(set) var unreadThreads: UnreadThreads?
    var unreadLists = 0
    /// The cursor the person's count of what is at work (`me.running`) is true at: a `counts.changed`, or the read of the person.
    var runningAt: Cursor?
    /// The threads the store learned are gone for the person, by their channel: taken away by an event, or held in a channel they
    /// left; one told again (added back to a restricted thread, its channel joined again) is gone no more. A thread whose read was
    /// refused is ``gone(thread:)``.
    var forgotten: [String: String] = [:]

    /// Whether thread `id` is gone for the person as far as the store has learned: taken away, in a channel they left, or refused.
    /// A place kept on the device (Home's Recent) that names one is not shown.
    public func forgot(thread id: String) -> Bool {
        forgotten[id] != nil || gone(thread: id)
    }

    /// The person's writes to inbox items not answered yet, or not taken, by item: one an item at a time.
    public internal(set) var inboxWrites: [String: InboxWrite] = [:]
    /// Who waits to hear what the server made of an inbox item's answer (``answer(item:with:ended:)``), by item: told once.
    var inboxAnswered: [String: @MainActor (SailError?) -> Void] = [:]
    /// The person's writes to their channels (rename, read, notifications, pin, archive, leave) not answered yet, or not taken, by
    /// channel: one a channel at a time.
    public internal(set) var channelWrites: [String: ChannelWrite] = [:]
    /// Each thread's last line as a channel's page last read it, by thread (``lastLine(of:members:)``): read again only once its
    /// message or the names in it change.
    var lastLines: [String: LastLineRead] = [:]
    /// How many last lines were read (parsed), for the tests that hold the reads to the threads that changed.
    var lastLinesRead = 0
    /// The person's marks of threads done or open again not answered yet, or not taken, by thread.
    public internal(set) var threadDoneWrites: [String: ThreadDoneWrite] = [:]
    /// The person's renames of threads not answered yet, or failed, by thread: one a thread at a time.
    public internal(set) var threadRenames: [String: ThreadRename] = [:]
    /// The thread whose rename shows: a failure of a rename of another thread is let go as it lands.
    var threadRenameShown: String?
    /// The title each thread with a sandbox was last told by, where the store holds no row of it: the terminals' lists name a
    /// sandbox by its thread's title and are told when it changes (``retitles(computerOf:)``). One a sandbox, so few.
    var computerTitles: [String: String] = [:]
    /// What the person asked of agents that wait behind a thread's open turn, not answered yet, or not taken: one an agent of a
    /// thread at a time.
    public internal(set) var queueWrites: [QueueWrite.Key: QueueWrite] = [:]
    /// The channel's Environment a screen shows (``open(environment:)``).
    public internal(set) var environment: HeldEnvironment?
    /// The person's change of an Environment, until its screen lets it go: one at a time.
    public internal(set) var environmentWrite: EnvironmentWrite?
    /// What the person asked of a channel's template, until its screen lets it go: one at a time.
    public internal(set) var templateWrite: TemplateWrite?
    /// The people who can be added to the channel Add People shows, held only while it shows (``readCandidates(of:)``).
    public internal(set) var candidates: (channel: String, list: Roster)?
    /// How many reads of them were asked: only the last one's answer is held.
    var candidatesAsked = 0
    /// The agents the person's channels offer and the company's own, with what each is doing and whether the person is signed in to
    /// each harness, held only while a screen shows them (``readCompanyAgents()``), and read again while it does as the stream says
    /// they changed (``agentsChanged()``).
    public internal(set) var companyAgents: AgentsRead?
    /// How many reads of them were asked: only the last one's answer is held.
    var agentsAsked = 0
    /// A read of them is on its way, and something was heard since it was asked that asks one more after it.
    var agentsReading = false, agentsStale = false
    /// The read owed after the one on its way is owed at once (``agentsChangedNow()``), not after the floor.
    var agentsStaleNow = false
    /// What shows the agents' list now: People and agents (``readCompanyAgents()``, the holder 0) and each thread screen that watches
    /// it (``watchCompanyAgents()``), by token; and how many tokens were given. The list is let go once none does.
    var agentHolders: Set<Int> = [], agentWatches = 0
    /// The channel whose members a screen keeps live (``watchMembers(of:)``): read again as the stream says its open turns moved.
    public internal(set) var watchedMembers: String?
    /// The screen that watches them now, by the token ``watchMembers(of:)`` gave it, and how many tokens were given.
    var membersWatcher = 0, membersWatches = 0
    /// While a change from the stream is applied: whether it moved the open turns of the channel watched (``turnMoved(_:removed:)``).
    var turnsMoved = false
    /// How many reads again of them were asked: only the last one's answer is held. One is due (waiting out ``membersFloor`` or on its
    /// way), it is on its way, and something was heard since it went that asks one more after it.
    var membersAsked = 0, membersDue = false, membersSent = false, membersStale = false
    /// When the last read again of them went, on the store's clock.
    var membersReadAt: Duration?
    /// How many members the stream told of the watched channel: a read again that a member's own event overtook is not held.
    var membersTold = 0
    /// The person's adds of agents to threads not answered yet, or failed, by thread and agent: one an agent of a thread at a time.
    public internal(set) var agentAdds: [AgentAdd.Key: AgentAdd] = [:]
    /// The thread whose Add agents shows: a failure of an add to another thread is let go as it lands.
    var agentAddsShown: String?
    /// The person's resumes of paused company agents, by routine, until the server answers and the members held say it resumed.
    public internal(set) var routineResumes: [String: RoutineResume] = [:]
    /// The company's routines, read whole while the Agents page shows (``showAgents()``), and read again as the stream says they changed.
    public internal(set) var routines: PageRead<[Routine]>?
    /// The recent runs of each company agent whose page shows, by routine (``showRuns(of:limit:)``): one an agent page held, let go
    /// with its last page.
    public internal(set) var routineRuns: [String: RunsShown] = [:]
    /// The person's pauses, resumes and runs of company agents from the Agents page, by routine: one a routine at a time, held until the
    /// agents' list read after its answer says what it made, or while it failed.
    public internal(set) var agentWrites: [String: AgentWrite] = [:]
    /// The person's hold or release of every agent of the company (an admin's), until the server answers it, or while it failed.
    public internal(set) var companyHold: CompanyHold?
    /// The Agents page's hold of the agents' list and its reads in flight.
    var agentsPage = AgentsPageHold()
    /// The company agents whose edit page shows, their reads, and the writes of them on their way.
    var agentEdits = AgentEdits()
    /// The company's machines, skills (and the person's own) and connectors, each read as a page of Configure first shows it
    /// (``showFoundations(_:)``).
    public internal(set) var foundations = Foundations()
    /// The pages that show them, and each kind's reads in flight.
    var foundationsHold = FoundationsHold()
    /// What each channel whose setup a page shows is set up with (``showChannelSetup(_:)``), and how many tokens were given to pages.
    public internal(set) var channelSetups: [String: HeldChannelSetup] = [:]
    var channelSetupTokens = 0
    /// The person's assignments of a template, by channel: one a channel at a time, on its way or failed.
    public internal(set) var templateAssigns: [String: TemplateAssign] = [:]
    /// The company's named templates while a screen shows them (``showTemplates()``), how many tokens were given to screens, and
    /// the number of the last answer of one asked for.
    public internal(set) var namedTemplates = HeldTemplates()
    var templateTokens = 0, templateNumber = 0
    /// The person's writes of named templates, by slug: one a template at a time, kept until its screen lets it go
    /// (``write(template:_:asker:)``).
    public internal(set) var namedTemplateWrites: [String: NamedTemplateWrite] = [:]
    /// The person's writes of skills, by skill: one a skill at a time, kept until its page lets it go (``write(_:skill:)``).
    public internal(set) var skillWrites: [SkillKey: SkillWrite] = [:]
    /// Skills' versions their histories read, by skill (``readSkillVersions(_:)``).
    public internal(set) var skillVersions: [SkillKey: SkillVersionsRead] = [:]
    /// The connectors (by id, ``ConnectorWrites/new`` for one being made, ``ConnectorWrites/app(_:)`` for an OAuth app) a write of the
    /// person's is on its way to: one at a time each (``SessionStore/writing(connector:)``).
    public internal(set) var connectorWrites: Set<String> = []
    /// The machines (by id, ``RunnerWrites/enrolling`` for one being enrolled) a write of the person's is on its way to.
    public internal(set) var runnerWrites: Set<String> = []
    /// The pulls to refresh waiting for an agents' read that goes after them, by how many had gone when each asked.
    var agentsRefreshes: [(after: Int, done: CheckedContinuation<Void, Never>)] = []
    /// The pulls to refresh waiting for the read each asked, by the number each was given (``pulled(until:_:)``), and how many were.
    var pulls: [Int: Pull] = [:]
    var pullsMade = 0
    /// Every post, new thread, new channel and added person not answered yet, in the order made, whichever thread or channel shows.
    public internal(set) var pending: [Outgoing] = []
    /// The decision of each ask whose answer is on its way.
    public internal(set) var answering: [String: ChatDecision] = [:]
    /// What the server refused of an answer to an ask, by the ask's id, or of a stop of a turn, by the thread's.
    public internal(set) var refusals: [String: SailError] = [:]
    /// The first message of the open thread the person had not read when it was opened; it stays while the thread is open.
    public internal(set) var unreadFrom: Int?
    public internal(set) var spoken: Spoken?
    /// The open thread's folded work the person opened, by its message's id.
    public internal(set) var steps: [String: StepsDetail] = [:]
    public internal(set) var connection = Connection.stopped
    /// The `id` of the last event heard: how far the person has seen.
    public internal(set) var cursor: Cursor?
    /// The last read of each scope that failed, until it is asked again.
    public internal(set) var failed: [Scope: SailError] = [:]

    /// Told after every change, with what it touched; empty when only the store's own work moved.
    public var onChange: @MainActor (Changed) -> Void = { _ in }
    /// A `change` or `words` frame this app could not read was skipped.
    public var onUnreadable: @MainActor (SailError) -> Void = { _ in }

    /// The seconds without a byte after which the connection is taken as lost (WIRE.md section 4).
    static let silence = Duration.seconds(45)
    /// The longest wait before an unattended create is asked again by itself.
    static let resendCeiling = Duration.seconds(300)
    /// The page a list asks for: WIRE.md's default, said as the recorded examples ask it.
    public static let page = 50
    /// What a read of a list's active threads is asked under beside a read of its next page, so neither holds back the other.
    static let activePage = "active"
    /// The most pages of a list's active threads one read asks for: 500 threads at once for the person, past which the rest are
    /// held as the plain pages under Earlier reach them, like any other thread of the list.
    static let activePages = 10

    let client: SailClient
    let boardPage: Int
    let sleep: @Sendable (Duration) async throws -> Void
    let uptime: @Sendable () -> Duration
    var meAt: Cursor?
    /// The cursor the counts `me` holds (open items, what needs the person, the icon's badge) are true at: the read, answer or event that
    /// last told them. One cursor for all, as the server tells them together.
    var inboxOpenAt: Cursor?
    var listsAt: [String: Cursor] = [:]
    /// The channel a screen shows now sorted by what its threads ask of the person, whose active threads are read to join its list
    /// (``open(channel:active:)``), until the screen goes away (``unsort(channel:)``).
    var sorting: String?
    /// The lists that hold every thread active for the person, however far down it stands: their active threads joined them
    /// (``joinActive(of:)``), and each that comes to ask something of them since is read alone and joins too. Let go when the list
    /// is read again in place of what was held, which holds its plain first page only.
    var activeJoined: Set<String> = []
    /// The rows of each list held only as its active threads joined it, below its plain pages: the next of those pages takes them
    /// in as its own when it lists them.
    var activeOnly: [String: Set<String>] = [:]
    /// The token of each held list's next page; none after its last.
    var next: [String: String] = [:]
    /// The threads whose open turn the person asked to stop and the server has not answered yet: asked once at a time.
    public internal(set) var interrupting: Set<String> = []
    var threadAt: Cursor?
    /// The cursor each thread's sub-threads are held at, and the token of their next page; none after their last.
    var childrenAt: [String: Cursor] = [:]
    var childrenNext: [String: String] = [:]
    /// Each sub-thread met, and the thread it was started from, which never changes: a message of it moves no row of its
    /// channel's list, which holds no sub-thread.
    var parents: [String: String] = [:]
    /// The newest message of each thread the server took this app's read mark through.
    var marked: [String: Int] = [:]
    /// The newest message each thread's read mark failed through, and whether reading the thread again may mend it.
    var unmarked: [String: (seq: Int, again: Bool)] = [:]
    /// How far the person read each channel, as a channel read said it: what is heard later at or below it is read. Let go with what
    /// is held, as every piece read again after is read above it.
    var readTo: [String: Int] = [:]
    /// The cursor of the answer or event that last raised each channel's ``readTo``, and the rise each thread was last read again
    /// for its mark at: a read taken before the rise that holds a thread still unread past it asks once more, once a rise.
    var readRise: [String: Cursor] = [:]
    var remarked: [String: Cursor] = [:]
    /// A thread held as its shared `thread.added` at `at` left it: its first message is the next event, so until then its activity
    /// is the event before that message's, and a channel read up to it reads none of it.
    var firstUnheard: (thread: String, at: Cursor)?
    /// The `Seq` of the command's answer that last set each object, in the one piece it placed it in.
    var answeredAt: [Placed: Cursor] = [:]
    /// The answer last pressed on each ask and its client id, sent again as it was when the same answer is pressed again.
    var pressed: [String: (answer: ChatAnswer, clientID: ClientID)] = [:]
    /// What was held of each thread opened before, as another was opened; the threads last opened, the oldest first, the open one last.
    var recent: [String: (thread: ChannelThread, messages: [ChannelMessage])] = [:]
    var order: [String] = []
    var heard = Duration.zero
    /// The threads the person looks at, as far as the server is told (``focus(thread:)``).
    var focusing = FocusLine()
    /// A `change` or `words` frame of the stream was skipped as unreadable since it last went live.
    var skipped = false
    var failures = 0
    var generation = 0
    /// How many reads the opening of each channel and thread has started since everything was last read again, which a read of it
    /// held again, asked before, is not placed over.
    var opens: [Scope: Int] = [:]
    /// How many times each folded work of the open thread has been opened, until another thread shows: the read of a detail shut and
    /// opened again since is not placed.
    var stepsReads: [String: Int] = [:]
    var reading = 0
    var kept: [Change] = []
    var asking: Set<Asked> = []
    var waiting: Task<Void, any Error>?
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var made = 0
    private var started = false

    /// With the waits and the clock handed in, as a test plays them; else the wall clock's sleep (``WallClock/sleep``, a value: why,
    /// it says) and the time since it was made. A board is read `boardPage` cards a page.
    public init(
        client: SailClient, sleep: @escaping @Sendable (Duration) async throws -> Void = WallClock.sleep,
        uptime: @escaping @Sendable () -> Duration = { [start = ContinuousClock.now] in start.duration(to: .now) }, boardPage: Int = SessionStore.page
    ) {
        self.client = client
        self.boardPage = boardPage
        self.sleep = sleep
        self.uptime = uptime
    }

    /// How many tasks of the store's own are still running, a stopped one until it has ended.
    package var running: Int {
        tasks.count
    }

    /// Whether the store still asks the server (started, and not stopped, signed out or speaking a newer wire); while not, no call does.
    public var asks: Bool {
        started && [.connecting, .live, .reconnecting].contains(connection)
    }

    /// Whether the stream is live now with no gap since it went live: heard (an event or its heartbeat) within ``silence``, after
    /// which it is taken as lost, and no frame of it skipped as unreadable since. False through a sleep, which the clock counts,
    /// until the stream is heard again or taken as lost; while it reconnects; and from a skipped frame until it is live again.
    public var liveWithoutGap: Bool {
        connection == .live && !skipped && uptime() - heard < Self.silence
    }

    /// Whether what is held of thread `id` is the server's word as it stands: the stream ``liveWithoutGap``, and the thread the open
    /// one, held at a cursor. Everything held was read again before the stream went live and kept true by it since; a thread whose
    /// read again failed is held at no cursor and takes no event, so its word may be stale.
    public func holdsCurrent(thread id: String) -> Bool {
        liveWithoutGap && openThread == id && threadAt != nil
    }

    /// Whether the open thread can be written from and marked read: the store asks, and the thread's read has answered.
    public var writable: Bool {
        asks && threadAt != nil
    }

    /// Reads the person, then keeps the stream, until ``stop()`` or the server ends the sign-in; once, a stopped store is not started
    /// again.
    public func start() {
        guard !started else { return }
        started = true
        set(.connecting)
        spawn { [self] in await run() }
    }

    /// Ends every task of the store's, for good; an answer that comes after is not used. What is held stays, but the board, the inbox,
    /// the Environment and the writes of tasks, items, sandboxes, Environments and templates, which nothing would answer or keep true
    /// any more.
    public func stop() {
        moveOn()
        focusing.closed()
        for task in tasks.values { task.cancel() }
        (board, taskWrites, inbox, inboxWrites, computerStarts, environment, environmentWrite, templateWrite) = (nil, [:], nil, [:], [:], nil, nil, nil)
        runningThreads = nil
        inboxAnswered = [:]
        (channelWrites, threadDoneWrites, threadRenames) = ([:], [:], [:])
        queueWrites = [:]
        (routineResumes, agentAdds) = ([:], [:])
        (routines, routineRuns, agentWrites, companyHold, agentsPage) = (nil, [:], [:], nil, AgentsPageHold())
        agentEdits = AgentEdits()
        (foundations, foundationsHold) = (Foundations(), FoundationsHold())
        (channelSetups, templateAssigns) = ([:], [:])
        (namedTemplates, namedTemplateWrites) = (HeldTemplates(), [:])
        (skillWrites, skillVersions) = ([:], [:])
        refreshed(sent: .max)
        letGoMembersRead()
        (computerEnds, computerLook, checkpointsTold) = ([:], nil, CheckpointsTold())
        knowledgeTold = KnowledgeTold()
        letGoDownloads()
        set(.stopped)
    }

    /// A screen shows the channel: its threads and members are read unless they are held at a cursor. Read again after a break
    /// meanwhile, the read that answers first holds them, and the other's failure after that says nothing. A screen that sorts the
    /// threads by what they ask of the person (`active`) has every thread active for them join the list once it is held, wherever
    /// it stands (``joinActive(of:)``), in place of the channel sorted before; its list is drawn from its first page without
    /// waiting for them.
    public func open(channel id: String, active: Bool = false) {
        guard asks else { return }
        if active { sorting = id }
        openChannel = id
        onChange(.threads)
        readList(of: id)
        joinActive(of: id)
    }

    /// The screen that sorted channel `id` went away: its active threads are read no more, by a read of the list or a reconnect,
    /// and one on its way is let go. Those joined stay held, and kept true, as long as the list is.
    public func unsort(channel id: String) {
        if sorting == id { sorting = nil }
    }

    /// A screen lists the threads of `ids` beside the open channel's: each read as an opened one is, unless it is held at a cursor,
    /// and read again after a break while it is listed; one whose read failed is asked again only by ``retry(_:)``. One no longer
    /// listed is held as long as one no screen has open is.
    public func list(channels ids: Set<String>) {
        listed = ids
        for id in ids.sorted() where asks && failed[.channel(id)] == nil {
            readList(of: id)
        }
    }

    /// The threads and members of channel `id` read, unless they are held at a cursor.
    private func readList(of id: String) {
        guard listsAt[id] == nil else { return }
        opens[.channel(id), default: 0] += 1
        fetch(.channel(id), { [self] () async throws(SailError) in try await readChannel(id) }, still: { [self] in listsAt[id] == nil }) { [self] read, at in
            hold(read.0, read.1, of: id, at: at)
            joinActive(of: id)
        }
    }

    /// A screen shows the thread: what was held of it shows at once, it and its newest messages are read, and what is held of the one
    /// open before is remembered, with the 20 opened last before it. Read again after a break meanwhile, the read that answers first
    /// holds it, and the other's failure after that says nothing. Before the store is started it is only remembered as the thread
    /// asked for (``openThread``, read with the person once the store starts, as after a break); once it has ended, nothing is asked
    /// or changed.
    public func open(thread id: String) {
        guard asks || !started else { return }
        if unmarked[id]?.again == true { unmarked[id] = nil }
        remember()
        show(thread: id)
        (thread, messages) = recent[id] ?? (nil, [])
        order = order.filter { $0 != id } + [id]
        if order.count > 21 { recent[order.removeFirst()] = nil }
        onChange(Scope.thread(id).changed)
        opens[.thread(id), default: 0] += 1
        fetch(.thread(id), { [self] () async throws(SailError) in try await readThread(id) }, still: { [self] in openThread == id && threadAt == nil }) {
            [self] read, at in
            hold(read.0, read.1, at: at)
        }
    }

    /// A screen shows no thread: what is held of the one open is remembered, as when another is opened.
    public func closeThread() {
        guard openThread != nil else { return }
        remember()
        show(thread: nil)
        onChange([.thread, .messages, .spoken])
    }

    /// What is held of the open thread, at a cursor or not, kept to show at once when it is opened again.
    private func remember() {
        if let thread { recent[thread.id] = (thread, messages) }
    }

    /// Asks again the read of `scope` that failed: the person's (the wait before the next connection is cut, or they are read
    /// again), a channel's (its first page, or the next when it holds one at a cursor), the board's or the inbox's first page or its
    /// next, the open Environment's, or the open thread's (the page before the oldest held when it is held at a cursor and has one, or
    /// else the thread, opened again where it was let go).
    public func retry(_ scope: Scope) {
        if case let .channel(id) = scope { joinActive(of: id) }
        guard failed[scope] != nil else { return }
        switch scope {
        case .me where waiting != nil: reconnectNow()
        case .me: readMe()
        case let .channel(id) where listsAt[id] != nil: more(channel: id)
        case let .channel(id) where openChannel == id: open(channel: id)
        case let .channel(id) where listed.contains(id): readList(of: id)
        case let .children(id) where childrenAt[id] != nil: moreChildren(of: id)
        case let .children(id): readChildren(of: id)
        case let .thread(id) where openThread == id && threadAt != nil && (messages.first?.seq ?? 1) > 1: older(id)
        case let .thread(id): open(thread: id)
        case let .board(scope): open(board: scope)
        case let .cards(scope) where board?.scope == scope: moreCards()
        case let .inbox(list): openInbox(list)
        case let .inboxPage(list) where inbox?.list == list: moreInbox()
        case let .environment(id): open(environment: id)
        case .running: watchRunning()
        case .runningPage: moreRunning()
        case let .artifacts(id) where artifactsAt[id] != nil: moreArtifacts(of: id)
        case let .artifacts(id): readArtifacts(of: id)
        case let .artifact(id): read(artifact: id)
        case .unread: readUnreadFirstPage()
        case .unreadPage: moreUnread()
        case .channel, .mark, .row, .cards, .card, .inboxPage, .computer: break
        }
    }

    /// The person has read the open thread up to message `seq`: sent once its read has answered, when `seq` is newer than its mark,
    /// one at a time, and kept once the server took it. One that failed is not sent again for the same message until the thread is
    /// read again (a reconnect, or opened again), and one the server refused in words only for a newer message.
    public func read(thread id: String, through seq: Int) {
        guard writable, openThread == id, seq > max(marked[id] ?? 0, thread?.lastReadSeq ?? 0, unmarked[id]?.seq ?? 0) else { return }
        let failed: @MainActor (SailError) -> Void = { [self] error in
            let refused = if case .refused = error { true } else { false }
            unmarked[id] = (seq, error.mayTryAgain && !refused)
        }
        fetch(
            .mark(id), failure: failed, { [client] () async throws(SailError) in try await client.read(try .readThread(id, through: seq)) },
            still: { true }
        ) { [self] thread, at in
            marked[id] = max(marked[id] ?? 0, seq)
            place(thread, at: at, answer: true)
        }
    }

    /// The person has read every thread of the channel up to `cursor`, the stream's as they saw it.
    public func read(channel id: String, upTo cursor: Cursor) {
        fetch(nil, { [client] () async throws(SailError) in try await client.read(try .readChannel(id, upTo: cursor)) }, still: { true }) {
            [self] channel, at in
            if fresh(&meAt, at, .me(channel.id), answer: true) { place(channel) }
            read(threadsOf: channel, at: at)
        }
    }

    func set(_ connection: Connection) {
        self.connection = connection
        onChange(.connection)
    }

    /// Runs `work` as a task of the store's, which ``stop()`` ends.
    func spawn(_ work: @escaping @MainActor () async -> Void) {
        made += 1
        let id = made
        tasks[id] = Task { [weak self] in
            await work()
            self?.tasks[id] = nil
            self?.onChange([])
        }
    }

    /// A read on its way: of `scope`, and when it is a next page, of the page after `page`, so the next page of a list read again
    /// meanwhile is asked though the old list's is still on its way.
    struct Asked: Hashable {
        var scope: Scope
        var page: String?
    }

    /// Asks `read` and gives its answer to `place`, unless the store moved on meanwhile (a stop, a read again of everything) or
    /// `still` no longer holds; then applies to it the events heard while it was asked. A read of a `scope` (and of the page after
    /// `page`) already being asked is not asked twice; its hold is let go exactly once, as its answer or its failure comes and before
    /// either is told, so a read of the same scope that the telling starts holds it in turn. Its failure is kept for the screen to
    /// say, or given to `failure`, which leaves the scope's as it was. `ended` is told once a read that was asked is over, however
    /// it ended: placed, failed, or let go unheld (the store moved on, `still` no longer holds, the error ended the store).
    func fetch<Answer>(
        _ scope: Scope?, page: String? = nil, failure: (@MainActor (SailError) -> Void)? = nil,
        _ read: @escaping @MainActor () async throws(SailError) -> (Answer, Cursor),
        still: @escaping @MainActor () -> Bool, ended: (@MainActor () -> Void)? = nil, _ place: @escaping @MainActor (Answer, Cursor) -> Void
    ) {
        guard asks else { return }
        let asked = generation
        let asking = scope.map { Asked(scope: $0, page: page) }
        if let scope, let asking {
            guard self.asking.insert(asking).inserted else { return }
            if failure == nil, failed.removeValue(forKey: scope) != nil { onChange(scope.changed) }
        }
        reading += 1
        spawn { [self] in
            defer {
                reading -= 1
                if reading == 0 { kept = [] }
                ended?()
            }
            let result: Result<(Answer, Cursor), SailError>
            do throws(SailError) {
                result = .success(try await read())
            } catch {
                result = .failure(error)
            }
            if let asking, asked == generation { self.asking.remove(asking) }
            switch result {
            case let .success((answer, at)):
                guard asked == generation, still() else { return }
                place(answer, at)
                var changed = scope?.changed ?? .held
                for change in kept where change.id > at { changed.formUnion((try? apply(change)) ?? []) }
                onChange(changed)
            case let .failure(error):
                guard asked == generation, !ends(error), still() else { return }
                if let failure { return failure(error) }
                guard let scope else { return }
                failed[scope] = error
                onChange(scope.changed)
            }
        }
    }

    /// Everything asked before is let go: its answers, the events kept for them, their failures, and what the server refused; and the
    /// cursor the count of open items was told at, so the next read of the person is held whatever cursor it is at (a server put in
    /// place of another starts its cursors again lower); and why the open thread's sandbox failed, unless that was read.
    func moveOn() {
        generation += 1
        letGoPulls()
        inboxOpenAt = nil
        runningAt = nil
        board?.joinedAt = nil
        runningThreads?.joinedAt = nil
        kept = []
        answeredAt = [:]
        asking = []
        failed = [:]
        refusals = [:]
        opens = [:]
        unmarked = unmarked.filter { !$0.value.again }
        (readTo, readRise, remarked, firstUnheard) = ([:], [:], [:], nil)
        if whyFailed?.reason == nil { whyFailed = nil }
        if whyEnded?.reason == nil { whyEnded = nil }
    }

    /// The threads, members and pages held of channel `id` are let go, and what failed of their reads.
    func letGo(channel id: String) {
        (threads[id], members[id], next[id], listsAt[id], readTo[id]) = (nil, nil, nil, nil, nil)
        failed[.channel(id)] = nil
        unsort(channel: id)
        activeJoined.remove(id)
        activeOnly[id] = nil
    }

    /// The open thread `id` let go because the server no longer has it for the person (it was removed, its channel was, or a read of
    /// it was refused), and why, as its read's failure: the screen that asked for it says so (``gone(thread:)``) and asks again by
    /// ``retry(_:)``, and opening the thread again lets the failure go (it stays while another thread is open).
    func letGo(thread id: String, because error: SailError) {
        show(thread: nil)
        failed[.thread(id)] = error
    }

    /// Whether the server has no thread `id` for the person: a read of it, or the person's hold of it, ended refused as not found or
    /// forbidden, which stays until the thread is opened again or the store reads everything again.
    public func gone(thread id: String) -> Bool {
        guard case let .refused(refusal)? = failed[.thread(id)] else { return false }
        return [.known(.notFound), .known(.forbidden)].contains(refusal.code)
    }

    /// The thread `id` is the open one, and nothing of another is held: a look at another thread's sandbox is let go with it, and
    /// what failed of another's queue, which no screen says.
    func show(thread id: String?) {
        if computerLook?.thread != id { computerLook = nil }
        openThread = id
        queueWrites = queueWrites.filter { $0.key.thread == id || $0.value.failed == nil }
        thread = nil
        messages = []
        unreadFrom = nil
        spoken = nil
        (steps, stepsReads) = ([:], [:])
        threadAt = nil
        whyFailed = nil
        whyEnded = nil
    }

    func readThread(_ id: String) async throws(SailError) -> ((ChannelThread, MessagePage), Cursor) {
        try await read(.thread(id), then: .messages(thread: id, limit: Self.page), while: { [self] in openThread == id })
    }

    /// Channel `id`'s first page of threads and its members, true at the older of the two reads.
    func readChannel(_ id: String) async throws(SailError) -> ((ThreadPage, MemberList), Cursor) {
        try await read(.threads(channel: id, limit: Self.page), then: .members(channel: id))
    }

    /// Channel `id`'s threads active for the person (WIRE.md section 4x, `filter=active`), page after page to the last, true at the
    /// oldest of their cursors. Paging stops at a `next` it has asked already and after ``activePages`` pages, holding what it read;
    /// it ends, unanswered, once channel `id` is no longer the one sorted (``sorting``).
    func readActive(_ id: String) async throws(SailError) -> ([ChannelThread], Cursor) {
        var (page, at) = try await client.read(.activeThreads(channel: id, limit: Self.page))
        var (rows, asked) = (page.threads, Set<String>())
        for _ in 1 ..< Self.activePages {
            guard let next = page.next, asked.insert(next).inserted else { break }
            guard !Task.isCancelled, sorting == id else { throw .unreachable("cancelled") }
            let then: Cursor
            (page, then) = try await client.read(.activeThreads(channel: id, before: next, limit: Self.page))
            rows += page.threads
            at = min(at, then)
        }
        return (rows, at)
    }

    /// Two reads, true together at the older of their cursors; the second is not asked once the task is cancelled or `wanted` no
    /// longer holds, as when the thread the reads are of was let go while the first was asked.
    private func read<First, Second>(
        _ first: Endpoint<First>, then second: Endpoint<Second>, while wanted: () -> Bool = { true }
    ) async throws(SailError) -> ((First, Second), Cursor) {
        let (one, at) = try await client.read(first)
        guard !Task.isCancelled, wanted() else { throw .unreachable("cancelled") }
        let (two, then) = try await client.read(second)
        return ((one, two), min(at, then))
    }

    /// A read's answer in place of what was held, but for what a command answered above it placed, and read as far as the channel's
    /// read reaches (the class's rule); the person's own rows it holds are let go, and a read of its first page or of a next one
    /// that failed before says nothing.
    func hold(_ page: ThreadPage, _ list: MemberList, of channel: String, at: Cursor) {
        failed[.channel(channel)] = nil
        activeJoined.remove(channel)
        activeOnly[channel] = nil
        let held = threads[channel] ?? []
        let placed = listsAt[channel] == nil ? [] : held.filter { answered(.list($0.id), after: at) }
        let read = page.threads.filter { row in !placed.contains { $0.id == row.id } }.map { $0.read(upTo: readTo[channel]) }
        reread(read, of: channel, at: at)
        threads[channel] = (placed + read).sorted(by: Self.newest)
        members[channel] = (listsAt[channel] == nil ? [] : members[channel] ?? []).filter { answered(.member(channel, $0.id), after: at) }
            .reduce(list.members) { $0.placing($1) }
        memberTold(in: channel)
        settleAdds(to: channel)
        next[channel] = page.next
        listsAt[channel] = at
        pending.removeAll { outgoing in page.threads.contains { $0.clientID == outgoing.clientID } }
    }

    /// As a channel's; what was pressed on each ask it says is settled is let go too.
    func hold(_ thread: ChannelThread, _ page: MessagePage, at: Cursor) {
        failed[.thread(thread.id)] = nil
        if let parent = thread.parentThreadID { parents[thread.id] = parent }
        if threadAt == nil { unreadFrom = page.messages.map(\.seq).filter { $0 > page.lastReadSeq }.min() }
        let read = (threadAt != nil && answered(.thread(thread.id), after: at) ? self.thread ?? thread : thread).read(upTo: readTo[thread.channelID])
        self.thread = keepingStart(read, below: at)
        settleQueueWrites(of: read)
        reread([thread], of: thread.channelID, at: at)
        messages = page.messages.sorted { $0.seq < $1.seq }
        threadAt = at
        spoken = Spoken(self.thread?.turn?.turnID == thread.turn?.turnID ? thread.turn : self.thread?.turn)
        pending.removeAll { outgoing in page.messages.contains { $0.clientID == outgoing.clientID } }
        for message in page.messages where message.ask?.answered != nil || message.ask?.withdrawn != nil { pressed[message.id] = nil }
        readWhy()
        readSpawned()
    }

    /// The person as a read at `at` tells them, but for what a command answered above it placed: a channel's `unread`, the only part
    /// of a channel a command sets, or a channel it placed whole (the class's rule); and but for the counts told later than
    /// the read, by an answer or an event.
    func hold(_ me: Me, at: Cursor) {
        let placed = self.me?.channels.filter { answered(.me($0.id), after: at) } ?? []
        let read = me.channels.map { channel in placed.first { $0.id == channel.id }.map { channel.marked($0.unread) } ?? channel }
        let counted = inboxOpenAt.map { $0 > at } == true ? self.me?.inboxOpen : nil
        let countedNeedsYou = inboxOpenAt.map { $0 > at } == true ? self.me?.inboxNeedsYou : nil
        let countedBadge = inboxOpenAt.map { $0 > at } == true ? self.me?.badgeCount : nil
        let told = runningAt.map { $0 > at } == true ? self.me : nil
        var held = me.replacing(read + placed.filter { held in !me.channels.contains { $0.id == held.id } })
            .counting(counted ?? me.inboxOpen, needsYou: countedNeedsYou ?? me.inboxNeedsYou, badge: countedBadge ?? me.badgeCount)
        if let told, let running = told.running {
            held = held.running(
                running, tasksOpen: told.tasksOpen ?? held.tasksOpen ?? 0, runningTurns: told.runningTurns,
                unreadThreads: told.unreadThreads
            )
        } else {
            runningAt = at
        }
        self.me = held
        if counted == nil { inboxOpenAt = at }
    }

    /// Whether a command's answer above a read at `at` placed `object` in its piece: the read does not show it yet.
    func answered(_ object: Placed, after at: Cursor) -> Bool {
        answeredAt[object].map { $0 > at } ?? false
    }

    /// An error that ends what the store can do: the sign-in ended, or the wire is newer.
    func ends(_ error: SailError) -> Bool {
        switch error {
        case .signIn(.ended): halt(.signedOut)
        case .newerThanThisApp: halt(.needsUpdate)
        default: return false
        }
        return true
    }

    private func halt(_ connection: Connection) {
        stop()
        set(connection)
    }

    static func newest(_ first: ChannelThread, _ second: ChannelThread) -> Bool {
        (first.activity ?? 0) > (second.activity ?? 0)
    }
}

extension SailError {
    /// What a thread taken away says in place of a server's refusal, in the words one says: the thread is not found.
    static let threadGone = SailError.refused(Refusal(code: .known(.notFound), message: ThreadWords.gone))
}

/// What the stream told of knowledge files since it was last taken: the latest change of each file, in the order first told, and
/// whether it came back after a break, in which a change of any file may have gone untold. It holds at most ``most`` files: past them
/// it lets the changes go and says what a break says, that any file may have changed, so a store no page takes from stays small.
public struct KnowledgeTold: Equatable, Sendable {
    /// The most files whose changes are held.
    public static let most = 200

    public private(set) var changes: [KnowledgeChange] = []
    public var afterBreak = false

    public init(changes: [KnowledgeChange] = [], afterBreak: Bool = false) {
        self.afterBreak = afterBreak
        for change in changes { told(change) }
    }

    /// `change` told: in place of an earlier change of its file; past ``most`` files, every change let go for `afterBreak`.
    public mutating func told(_ change: KnowledgeChange) {
        guard !afterBreak else { return }
        if let at = changes.firstIndex(where: { $0.id == change.id }) {
            changes[at] = change
        } else if changes.count < Self.most {
            changes.append(change)
        } else {
            changes = []
            afterBreak = true
        }
    }
}

/// What the stream told of a thread sandbox's checkpoints between two asks (``SessionStore/takeCheckpointsTold()``).
public struct CheckpointsTold: Equatable, Sendable {
    /// The threads whose checkpoints changed.
    public var threads: Set<String> = []
    /// The stream came back after a break: a change of any thread's may have gone untold.
    public var afterBreak = false

    public init(threads: Set<String> = [], afterBreak: Bool = false) {
        self.threads = threads
        self.afterBreak = afterBreak
    }
}
