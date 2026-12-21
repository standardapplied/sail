import Foundation
import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailTouchChat
import SailPhoneSession
import SailSession

/// What a thread screen does with the store, and no more: opens the thread and its channel, reads the screen the store shows of it,
/// and says what the person does (post, retry, answer, stop, queue, older, read) as the store's own calls. It decides nothing the
/// store decides: a post is refused by the store while the thread is not writable, and the screen shows what the store then says.
///
/// One thread is open in the store at a time: opening one lets go of the one before, so a screen that comes back to the front
/// (a sub-thread popped) opens its own thread again (``open()``).
@MainActor
final class ThreadModel {
    let session: PhoneSession
    let id: String
    let drafts: SessionDrafts
    private let now: @MainActor () -> Date
    private var store: SessionStore { session.store }

    init(session: PhoneSession, id: String, drafts: SessionDrafts? = nil, now: @escaping @MainActor () -> Date = { Date() }) {
        self.session = session
        self.id = id
        self.drafts = drafts ?? session.drafts
        self.now = now
    }

    /// This thread open in the store, and its channel beside it, which holds its members for the `@` list and the names on its
    /// lines. Where it already is, nothing is asked again.
    func open() {
        if store.openThread != id { store.open(thread: id) }
        openChannel()
    }

    /// The thread's channel open in the store, once the thread says which it is.
    func openChannel() {
        guard let channel = held?.channelID, store.openChannel != channel else { return }
        store.open(channel: channel)
    }

    /// The thread as the store holds it, whether or not it is the one open.
    var held: ChannelThread? {
        store.held(thread: id)
    }

    /// The screen of this thread, none while another is open in the store or it is not read.
    func screen() -> ThreadScreen? {
        guard store.openThread == id, let screen = store.threadScreen(now: now(), calendar: .current), screen.head != nil else { return nil }
        return screen
    }

    /// Why there is no screen: the read of the thread failed, or it is still being read.
    var failure: SailError? {
        store.openThread == id ? store.failed[.thread(id)] : nil
    }

    var channel: Channel? {
        held.flatMap { held in store.me?.channels.first { $0.id == held.channelID } }
    }

    var members: [Member] {
        held.flatMap { store.members[$0.channelID] } ?? []
    }

    var me: String? {
        store.me?.person.id
    }

    /// The parent a sub-thread was started from, by its id.
    var parent: (id: String, title: String)? {
        guard let id = held?.parentThreadID else { return nil }
        return (id, store.held(thread: id).map { ThreadWords.title($0.title) } ?? "Parent thread")
    }

    func composerSpec(for screen: ThreadScreen) -> ThreadComposerSpec {
        ThreadComposerSpec.of(screen: screen, thread: held, channel: channel, members: members, me: me)
    }

    /// The `@` list for this thread: its channel's members, the agents it offers as the thread's owner and agents allow.
    func mentions() -> MentionSource {
        let reach = held.map { AgentReach(thread: AgentReach.Thread($0), me: me) }
        return MentionSource(members: members, me: me, agents: reach?.listed)
    }

    /// Everything the conversation view is given for `screen`.
    func chat(for screen: ThreadScreen, atEnd: @escaping @MainActor (Bool) -> Void = { _ in }, push: @escaping @MainActor (String) -> Void) -> ThreadChat {
        let store = store
        var actions = ChatActions()
        actions.answer = { key, answer in
            guard case let .message(ask) = key else { return }
            store.answer(ask: ask, with: answer)
        }
        actions.tryAgain = { key in
            if case let .mine(client) = key { store.retry(client) }
        }
        actions.toggleSteps = { key in
            if case let .message(message) = key { store.toggle(steps: message) }
        }
        actions.inspect = push
        actions.takeOver = { child in
            store.interrupt(thread: child)
            push(child)
        }
        // The kit's queue rows say an agent by its name and the words it will answer; the store's, by id and the whole sentence.
        let channel = held?.channelID
        var agents: [String: String] = [:]
        let queue = screen.queue.map { row -> ThreadQueueRow in
            let name = channel.flatMap { store.name(of: row.agent, in: $0) } ?? row.agent
            let preview = held?.queue?.first { $0.agent == row.agent }.map { queued in
                TwoLineRow.oneLine(channel.map { store.preview(queued.textPreview, in: $0) } ?? queued.textPreview)
            }
            agents[name] = row.agent
            return ThreadQueueRow(agent: name, words: preview ?? row.words, offers: row.offers, underWay: row.underWay, free: row.free, failed: row.failed)
        }
        actions.queue = { row, offer in store.queue(offer, agent: agents[row.agent] ?? row.agent) }
        let working = screen.members?.agents.first { $0.state == .working }?.name
        let queueing = screen.composer.sendOrQueue
        return ThreadChat(
            thread: id, lines: screen.lines.filter { $0.key != .speaking }, speaking: { [session] in
                session.watch(.spoken)
                return session.store.speakingLine()
            }, working: working, older: screen.older, olderFailed: Self.olderFailure(screen.failed), queue: queue, composer: ComposerFacts(composerSpec(for: screen)), mentions: mentions(),
            drafts: ComposerDrafts(drafts), actions: actions, loadOlder: { [id] in if store.failed[.thread(id)] != nil { store.retry(.thread(id)) } else { store.older() } }, send: { [weak self] text in self?.send(text, queueing: queueing) },
            stop: { store.interrupt() }, atEnd: atEnd
        )
    }

    /// What the conversation says at its top when the read of older messages failed: the Mac's words (a title, then why).
    static func olderFailure(_ error: SailError?) -> String? {
        error.map { ThreadWords.unread + "\n" + $0.description }
    }

    /// Posts `text` in the thread, queued behind the agent's step while its turn is open, naming whom its words mention. Its
    /// draft is let go once the store has taken the post (which shows at once, and says if the server did not take it).
    @discardableResult
    func send(_ text: String, queueing: Bool) -> Bool {
        guard text.contains(where: { !$0.isWhitespace }) else { return false }
        guard store.post(text, when: queueing ? .afterThisStep : .now, mentions: ThreadComposerSpec.named(in: text)) != nil else { return false }
        drafts.drop(id)
        return true
    }

    /// The person has read the thread up to its newest message, now in sight.
    func markRead(_ screen: ThreadScreen) {
        guard let newest = screen.newest else { return }
        store.read(thread: id, through: newest)
    }

    /// Marks the thread done for the person, or open again.
    func mark(done: Bool) {
        store.mark(thread: id, done: done)
    }

    func stop() {
        store.interrupt()
    }
}
