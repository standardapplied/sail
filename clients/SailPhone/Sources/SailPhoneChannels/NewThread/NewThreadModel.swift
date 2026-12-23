import Foundation
import Observation
import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailTouchChat
import SailPhoneSession
import SailSession

/// Starting a thread: the channel it is in, the agent the person asked for, and where the start stands once sent. The store shows a
/// started thread at once and replaces it with the server's when it answers; this is the page's view of that, ending when the
/// store has the thread open (then the page becomes it) or saying why it did not.
@MainActor @Observable
final class NewThreadModel {
    /// Where the person's start stands.
    enum Phase: Equatable {
        case writing
        /// Sent under `client`, not answered yet; or answered, and the thread is being read so the page can become it whole.
        case sending
        /// Not taken: the server's words, and whether asking again may find it was taken after all.
        case failed(String, maybeTaken: Bool)
        /// The store has the thread open: its id.
        case opened(String)
    }

    @ObservationIgnored let session: PhoneSession
    private(set) var channel: String?
    /// The agent the person asked for, by its member id; nil, the channel's own default answers.
    private(set) var agent: String?
    private(set) var started: ClientID?
    @ObservationIgnored private var text = ""
    /// The words last sent, as the person wrote them: given back to the composer if the start fails.
    @ObservationIgnored private(set) var sent = ""

    init(session: PhoneSession, channel: String?) {
        self.session = session
        self.channel = channel
    }

    private var store: SessionStore {
        session.store
    }

    /// The thread starts in `channel`, until it is sent: an agent asked for in another channel is let go with it.
    func choose(_ channel: String) {
        guard self.channel != channel, !busy else { return }
        // A start that failed in the channel left is let go: the words are the person's again, to send in this one.
        discard()
        self.channel = channel
        agent = nil
        store.open(channel: channel)
    }

    /// `agent` answers the first message, one of the channel's ``agents``; nil, or the channel's default, is the default.
    func choose(agent: String?) {
        guard !busy else { return }
        self.agent = agent == defaultAgent?.id ? nil : agent.flatMap { id in agents.contains { $0.id == id } ? id : nil }
    }

    /// The channels the person may start a thread in, as their list holds them.
    var channels: [Channel] {
        store.me?.channels ?? []
    }

    var channelRow: Channel? {
        channel.flatMap { id in store.me?.channels.first { $0.id == id } }
    }

    /// Whether the channel's members are read: until they are, who answers is not known.
    var membersRead: Bool {
        channel.flatMap { store.members[$0] } != nil
    }

    /// The channel's agents the person may name in the first message, as its members list them.
    var agents: [Member] {
        channel.flatMap { store.members[$0] }?.filter { $0.kind == .known(.agent) && !$0.left } ?? []
    }

    var members: [Member] {
        channel.flatMap { store.members[$0] } ?? []
    }

    /// The agent a plain first message reaches in the channel: its default, while the channel offers it and its agents are not paused.
    var defaultAgent: Member? {
        guard let row = channelRow, let id = row.defaultAgent, !row.agentsPaused else { return nil }
        return agents.first { $0.id == id }
    }

    /// The agent that answers the first message: the one asked for, else the channel's default; nil, no agent unless one is mentioned.
    var answering: Member? {
        agent.flatMap { id in agents.first { $0.id == id } } ?? defaultAgent
    }

    /// The `@` list over the channel's members: a new thread is the person's own, so every agent the channel offers.
    var mentions: MentionSource {
        MentionSource(members: members, me: store.me?.person.id, agents: nil)
    }

    /// The channel was picked and the person's channels no longer hold it (left, archived): nothing can be started in it.
    var channelGone: Bool {
        channel != nil && store.me != nil && channelRow == nil
    }

    /// What the empty page says: where the thread starts, and who answers it.
    var lede: (title: String, words: String) {
        guard let row = channelRow else { return (NewThreadWords.start, NewThreadWords.chooseChannel) }
        let words = answering.map { NewThreadWords.answers($0.name) } ?? (membersRead ? NewThreadWords.noAgent : "")
        return (NewThreadWords.start(in: row.name), words)
    }

    var spec: ThreadComposerSpec {
        ThreadComposerSpec(
            placeholder: channel == nil ? NewThreadWords.chooseFirst : ThreadComposerSpec.firstPlaceholder(channel: channelRow, members: members),
            canPost: channel != nil && !channelGone && store.asks && !busy, sendOrQueue: false, canInterrupt: false,
            notice: channelGone ? NewThreadWords.channelGone : store.asks ? nil : PanelWords.notReached
        )
    }

    /// Why Send is off, said to VoiceOver on it; nil while it is on for the words.
    var unsendable: String? {
        if channel == nil { return NewThreadWords.chooseFirst }
        return spec.canPost ? nil : spec.notice
    }

    /// Sends `words` as the thread's first message, naming the agent asked for and every member the words name. The agent's mention
    /// is written into the words, as the `@` list writes it. Sent again under its client id while the words are the attempt's.
    func start(_ words: String, title: String? = nil) {
        guard let channel, !channelGone, words.contains(where: { !$0.isWhitespace }) else { return }
        let named = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = Self.words(words, agent: agent)
        sent = words
        if let started, self.text == text {
            store.retry(started)
            return
        }
        guard let client = store.startThread(in: channel, text: text, title: named?.isEmpty == false ? named : nil, mentions: MentionTokens.ids(in: text)) else { return }
        if let started { store.discard(started) }
        started = client
        self.text = text
    }

    /// `words` with `agent`'s mention before them where the person asked for one that they do not name already.
    static func words(_ words: String, agent: String?) -> String {
        guard let agent, !MentionTokens.ids(in: words).contains(agent) else { return words }
        return MentionTokens.token(agent) + " " + words
    }

    /// Asks again for a start that failed, under the client id it was first sent under.
    func again() {
        if let started { store.retry(started) }
    }

    /// Lets go of a start that failed: the page is for writing again.
    func discard() {
        if let started { store.discard(started) }
        started = nil
    }

    /// A start that failed gives its words back to the composer's draft under `key`, unless the person has written there since. True
    /// where it did, for the composer to read them.
    func giveBack(to drafts: SessionDrafts, key: String) -> Bool {
        guard case .failed = phase, !sent.isEmpty, drafts.draft(for: key) == nil else { return false }
        drafts.keep(sent, for: key)
        return true
    }

    /// The thread's id once the channel holds the start.
    var made: String? {
        guard let started, let channel else { return nil }
        return store.threads[channel]?.first { $0.clientID == started }?.id
    }

    /// The thread made is opened in the store, so the page that takes this one's place draws it whole from its first frame.
    func openMade() {
        if let made, store.openThread != made { store.open(thread: made) }
    }

    /// Sent and not refused: nothing is chosen or sent again until the server says.
    var busy: Bool {
        switch phase {
        case .sending, .opened: true
        case .writing, .failed: false
        }
    }

    /// Where the start stands now.
    var phase: Phase {
        guard let started else { return .writing }
        if let made {
            let read = store.openThread == made && (store.thread?.id == made || store.failed[.thread(made)] != nil)
            return read ? .opened(made) : .sending
        }
        switch store.outcome(of: started) {
        case let .refused(words)?: return .failed(words, maybeTaken: false)
        case let .unconfirmed(words)?: return .failed(words, maybeTaken: true)
        case .underWay?, .made?, nil: return .sending
        }
    }
}

/// What a new thread's page says.
enum NewThreadWords {
    static let title = "New thread"
    static let start = "Start a thread"
    static let chooseChannel = "Choose a channel for it below."
    static let chooseFirst = "Choose a channel first"
    static let pickChannel = "Choose a channel"
    static let channelGone = "You are not in this channel any more. Choose another."
    static let noAgent = "No agent answers unless you mention one."
    static let starting = "Starting the thread…"
    static let askAgain = "Ask again"
    static let channelSheet = "Start in"
    static let agentSheet = "Who answers"
    static let searchChannels = "Search channels"
    static let searchAgents = "Search agents"
    static let channel = "Channel"
    static let answers = "Answers"
    static let noOne = "No agent"
    static let defaultMark = "Default"

    static func start(in channel: String) -> String {
        "Start a thread in # " + channel
    }

    static func answers(_ agent: String) -> String {
        "\(agent) answers unless you mention someone else."
    }
}
