import Foundation
import Observation
import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailTouchChat
import SailPhoneSession
import SailSession

/// Starting a thread: the channel it is in, the agent the person asked for, and where the start stands once sent. The start itself
/// is the session's (``NewThreadStarts``), named by the page's draft key, so a page drawn again finds it; this is the page's view of it,
/// ending when the thread is made and the page, on top, becomes it, or saying why it was not.
@MainActor @Observable
final class NewThreadModel {
    /// Where the person's start stands.
    enum Phase: Equatable {
        case writing
        /// Sent, not answered yet.
        case sending
        /// Not taken: the server's words, and whether asking again may find it was taken after all.
        case failed(String, maybeTaken: Bool)
        /// The channel holds it: its id. The page becomes it once it is on top.
        case made(String)
    }

    /// What the page says of a start that is not its own any more.
    enum Note: Equatable {
        /// Refused while no page showed it: the server's words. The words are the draft again.
        case refused(String)
        /// Let go while its outcome was not known: it may still be made in the channel named.
        case mayBeMade(String)
        /// Let go while not known, and made after all, in the channel named.
        case wasMade(String)
    }

    @ObservationIgnored let session: PhoneSession
    /// The page's name: its draft's key, the channel it was opened in.
    @ObservationIgnored let page: String
    private(set) var channel: String?
    /// The agent the person asked for, by its member id; nil, the channel's own default answers.
    private(set) var agent: String?

    init(session: PhoneSession, channel: String?) {
        self.session = session
        page = SessionDrafts.newThread(in: channel)
        // A page drawn again, or opened again while its start is under way, is where that start is.
        let held = session.starts.start(on: page)
        self.channel = held?.channel ?? channel
        agent = held?.agent
    }

    private var store: SessionStore {
        session.store
    }

    private var starts: NewThreadStarts {
        session.starts
    }

    /// The page's start, while it has one.
    var held: NewThreadStarts.Start? {
        starts.start(on: page)
    }

    var started: ClientID? {
        held?.client
    }

    /// The thread starts in `channel`, until it is sent: an agent asked for in another channel is let go with it, and so is a start
    /// the server refused there.
    func choose(_ channel: String) {
        guard self.channel != channel, !busy else { return }
        if held != nil { starts.letGo(page) }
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

    var members: [Member] {
        channel.flatMap { store.members[$0] } ?? []
    }

    /// The agents that may answer: the channel's agents and the company agents it lists.
    var agents: [Member] {
        Self.offered(members)
    }

    /// Of `members`, those that may answer a new thread: agents and company agents that have not left and are not paused (a paused
    /// company agent is listed, and refused if named: WIRE.md 4zh).
    static func offered(_ members: [Member]) -> [Member] {
        members.filter { isAgent($0) && !$0.left && $0.status != .known(.paused) }
    }

    private static func isAgent(_ member: Member) -> Bool {
        member.kind == .known(.agent) || member.kind == .known(.companyAgent)
    }

    /// The member `id`, a channel's `default_agent`, names, paused or not: a company agent is named by its id or its slug (WIRE.md 4w).
    static func named(default id: String?, in members: [Member]) -> Member? {
        guard let id else { return nil }
        return members.first { isAgent($0) && !$0.left && ($0.id == id || $0.kind == .known(.companyAgent) && $0.handle == id) }
    }

    private var namedDefault: Member? {
        Self.named(default: channelRow?.defaultAgent, in: members)
    }

    /// The agent a plain first message reaches in the channel: its default, while the channel's agents are not paused and it is not.
    var defaultAgent: Member? {
        guard channelRow?.agentsPaused == false, let named = namedDefault, named.status != .known(.paused) else { return nil }
        return named
    }

    /// The channel's default where it is a paused company agent: the server attaches no agent then (WIRE.md 1552 attaches the default
    /// "when offered", and 4zh refuses a paused one by name).
    var pausedDefault: Member? {
        guard let named = namedDefault, named.status == .known(.paused) else { return nil }
        return named
    }

    /// The agent asked for while the channel still offers it.
    private var askedFor: String? {
        Self.stillOffered(agent, in: agents)
    }

    /// `agent` where `agents` still offer it; else nil, and the default answers, as the chip then shows.
    static func stillOffered(_ agent: String?, in agents: [Member]) -> String? {
        agent.flatMap { id in agents.contains { $0.id == id } ? id : nil }
    }

    /// The agent that answers the first message: the one asked for, else the channel's default; nil, no agent unless one is mentioned.
    var answering: Member? {
        askedFor.flatMap { id in agents.first { $0.id == id } } ?? defaultAgent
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
        let words = if let answering { NewThreadWords.answers(answering.name) }
            else if let paused = pausedDefault { NewThreadWords.paused(paused.name) }
            else if membersRead { NewThreadWords.noAgent }
            else { "" }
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

    /// Sends `words` as the thread's first message, naming the agent asked for (while the channel still offers it) and every member
    /// the words name. The words stay the page's draft until the thread is made. The same words sent again after a failure ask again
    /// under the first client id.
    func start(_ words: String, title: String? = nil) {
        start(ComposerMessage(markdown: words), title: title)
    }

    /// Sends `message` as the thread's first message, as ``start(_:title:)`` does, referring to what it refers to: its draft (each
    /// reference kept) stays the page's until the thread is made, and the same words and refs sent again ask again under the first
    /// client id.
    func start(_ message: ComposerMessage, title: String? = nil) {
        guard let channel, !channelGone, !busy, message.markdown.contains(where: { !$0.isWhitespace }) else { return }
        let named = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = Self.words(message.markdown, agent: askedFor)
        starts.start(
            page: page, channel: channel, words: message.draft, text: text, agent: askedFor, title: named?.isEmpty == false ? named : nil, mentions: MentionTokens.ids(in: text),
            refs: message.refs
        )
    }

    /// What the `@` list finds to refer to in a new thread: the chosen channel's artifacts and threads, and the company's skills; no
    /// files, as the thread has no computer yet.
    @ObservationIgnored private(set) lazy var finder = ReferenceFinder(session: session, thread: nil, channel: { [weak self] in self?.channel })

    /// `words` with `agent`'s mention before them where the person asked for one that they do not name already.
    static func words(_ words: String, agent: String?) -> String {
        guard let agent, !MentionTokens.ids(in: words).contains(agent) else { return words }
        return MentionTokens.token(agent) + " " + words
    }

    /// Asks again for a start that failed, under the client id it was first sent under, with the same words.
    func again() {
        if let started { store.retry(started) }
    }

    /// Lets go of a start that failed, to write again: one whose outcome is not known the store sends again by itself, and the page
    /// says it may still be made.
    func letGo() {
        starts.letGo(page)
    }

    /// The thread's id once the channel holds the start.
    var made: String? {
        held.flatMap { starts.made($0) }
    }

    /// Whether the page should ask the store for the thread made: it is on top (a page out of sight never takes the store's one
    /// open thread from the page on screen), the store asks, and has another open. Asked again whenever this turns true (a reconnect).
    func wantsOpen(onTop: Bool) -> Bool {
        onTop && store.asks && made.map { store.openThread != $0 } == true
    }

    /// The thread made opened in the store, so the page that takes this one's place draws it at once.
    func openMade(onTop: Bool) {
        guard wantsOpen(onTop: onTop), let made else { return }
        store.open(thread: made)
    }

    /// Whether the thread made is read, so the thread's page draws it whole from its first frame (or its read failed, which that page says).
    var madeIsRead: Bool {
        guard let made else { return false }
        return store.openThread == made && (store.thread?.id == made || store.failed[.thread(made)] != nil)
    }

    /// The page became the thread: its start is done, its draft let go.
    func becameThread() {
        starts.done(page)
    }

    /// Sent and not refused: nothing is chosen or written until the server says. A start whose outcome is not known holds the page
    /// too: it may be asked again, or let go.
    var busy: Bool {
        switch phase {
        case .sending, .made, .failed(_, maybeTaken: true): true
        case .writing, .failed(_, maybeTaken: false): false
        }
    }

    /// Where the start stands now.
    var phase: Phase {
        guard let start = held else { return .writing }
        if let made = starts.made(start) { return .made(made) }
        switch store.outcome(of: start.client) {
        case let .refused(words)?: return .failed(words, maybeTaken: false)
        case let .unconfirmed(words)?: return .failed(words, maybeTaken: true)
        case .underWay?, .made?, nil: return .sending
        }
    }

    /// What the page says of a start no longer its own, while it has none of its own.
    var note: Note? {
        guard held == nil else { return nil }
        if let refused = starts.refusals[page] { return .refused(refused) }
        guard let doubt = starts.doubts[page] else { return nil }
        let name = store.me?.channels.first { $0.id == doubt.channel }?.name ?? ""
        return starts.wasMade(doubt) ? .wasMade(name) : .mayBeMade(name)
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
    static let letGo = "Discard and edit"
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

    static func paused(_ agent: String) -> String {
        "\(agent) is paused, so no agent answers unless you mention one."
    }

    /// Under a start whose outcome is not known: what asking again and letting go do.
    static let unconfirmed = "Ask again sends the same message; if the first did start a thread, you will not get two."

    static func mayBeMade(_ channel: String) -> String {
        "Your earlier message may still start a thread. If it does, it will be in # \(channel)."
    }

    static func wasMade(_ channel: String) -> String {
        "Your earlier message did start a thread. It is in # \(channel)."
    }

    static func refusedEarlier(_ words: String) -> String {
        "Your last message did not start a thread: " + words
    }
}
