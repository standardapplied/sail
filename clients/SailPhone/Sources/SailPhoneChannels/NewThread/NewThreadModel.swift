import Foundation
import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailTouchChat
import SailPhoneSession
import SailSession

/// Starting a thread: the channel it is in, the agent the person asked for, and where the start stands once sent. The store shows a
/// started thread at once and replaces it with the server's when it answers; this is the page's view of that, ending when the
/// channel holds the thread (then it opens) or saying why it did not.
@MainActor
final class NewThreadModel {
    /// Where the person's start stands.
    enum Phase: Equatable {
        case writing
        /// Sent under `client`, not answered yet.
        case sending
        /// Not taken: the server's words, and whether asking again may find it was taken after all.
        case failed(String, maybeTaken: Bool)
        /// The channel holds it: its id.
        case opened(String)
    }

    let session: PhoneSession
    private(set) var channel: String?
    private(set) var started: ClientID?
    private var text = ""

    init(session: PhoneSession, channel: String?) {
        self.session = session
        self.channel = channel
    }

    private var store: SessionStore {
        session.store
    }

    func choose(_ channel: String) {
        guard self.channel != channel, started == nil else { return }
        self.channel = channel
        store.open(channel: channel)
    }

    var channelRow: Channel? {
        channel.flatMap { id in store.me?.channels.first { $0.id == id } }
    }

    /// The channel's agents the person may name in the first message, as its members list them.
    var agents: [Member] {
        channel.flatMap { store.members[$0] }?.filter { $0.kind == .known(.agent) && !$0.left } ?? []
    }

    var members: [Member] {
        channel.flatMap { store.members[$0] } ?? []
    }

    /// The `@` list over the channel's members: a new thread is the person's own, so every agent the channel offers.
    var mentions: MentionSource {
        MentionSource(members: members, me: store.me?.person.id, agents: nil)
    }

    /// The channel was picked and the person's channels no longer hold it (left, archived): nothing can be started in it.
    var channelGone: Bool {
        channel != nil && store.me != nil && channelRow == nil
    }

    var spec: ThreadComposerSpec {
        ThreadComposerSpec(
            placeholder: channel == nil ? "Choose a channel, then write the first message" : ThreadComposerSpec.firstPlaceholder(channel: channelRow, members: members),
            canPost: channel != nil && !channelGone && store.asks && started == nil, sendOrQueue: false, canInterrupt: false,
            notice: channelGone ? "You are not in this channel any more. Choose another." : store.asks ? nil : PanelWords.notReached
        )
    }

    /// Sends `words` as the thread's first message, naming `agent` where one was asked for and every member the words name. The
    /// agent's mention is written into the words, as the `@` list writes it. Sent again under its client id while the words are the
    /// attempt's.
    func start(_ words: String, title: String?, agent: String?) {
        guard let channel, !channelGone, words.contains(where: { !$0.isWhitespace }) else { return }
        let named = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = Self.words(words, agent: agent)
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

    /// Where the start stands now.
    var phase: Phase {
        guard let started, let channel else { return .writing }
        if let thread = store.threads[channel]?.first(where: { $0.clientID == started }) { return .opened(thread.id) }
        switch store.outcome(of: started) {
        case let .refused(words)?: return .failed(words, maybeTaken: false)
        case let .unconfirmed(words)?: return .failed(words, maybeTaken: true)
        case .underWay?, .made?, nil: return .sending
        }
    }
}

