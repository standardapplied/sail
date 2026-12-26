import Observation
import SailAPI
import SailSession

/// The new threads the person has started from a New thread page, held for the session and not by the page: a page rebuilt (the
/// width changed, the fold opened) or opened again finds its start under way, refused or made, and a start whose page is gone is
/// settled here. A page is named by its draft's key (``SessionDrafts/newThread(in:)``), so it is the same page however it is opened.
///
/// The words are the draft's until the thread is made: kept when sent, dropped when the channel holds the thread. A refusal that
/// lands with no page leaves the words in the draft and the server's words beside them, for the page opened again. A start whose
/// outcome is not known and that the person lets go is the store's to send again by itself (``SessionStore/discard(_:)``); the page
/// is told it may still be made, and told when it is.
@MainActor @Observable
public final class NewThreadStarts {
    /// One page's start.
    public struct Start: Equatable, Sendable {
        public let client: ClientID
        public let channel: String
        /// The words as the person wrote them: the draft's.
        public let words: String
        /// The words as sent: with the agent asked for named first.
        public let text: String
        /// The agent asked for, by its id.
        public let agent: String?
        /// What the words refer to, as sent: every send under its client id refers to the same, as the server refuses other refs under it.
        public let refs: [MessageRef]
        /// A page shows it.
        public internal(set) var shown: Bool
    }

    /// A start the person let go while its outcome was not known: the store may still make it.
    public struct Doubt: Equatable, Sendable {
        public let client: ClientID
        public let channel: String
    }

    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private let drafts: SessionDrafts
    public private(set) var starts: [String: Start] = [:]
    public private(set) var doubts: [String: Doubt] = [:]
    /// The server's words for a start refused while no page showed it, by page.
    public private(set) var refusals: [String: String] = [:]

    public init(store: SessionStore, drafts: SessionDrafts) {
        self.store = store
        self.drafts = drafts
    }

    public func start(on page: String) -> Start? {
        starts[page]
    }

    /// Starts a thread from `page` in `channel`: `words` as written (kept as the page's draft until the thread is made), `text` as
    /// sent, referring to `refs`. The same text and refs sent again from a page whose start failed asks again under its client id;
    /// other words, other refs (which the server refuses under the same client id) or another channel let a refused start go and make
    /// a new one. Nil, none started (the store does not ask).
    @discardableResult
    public func start(
        page: String, channel: String, words: String, text: String, agent: String?, title: String? = nil, mentions: [String], refs: [MessageRef] = []
    ) -> ClientID? {
        if let held = starts[page] {
            if held.text == text, held.channel == channel, held.refs == refs {
                store.retry(held.client)
                drafts.keep(words, for: page)
                return held.client
            }
            store.discard(held.client)
        }
        guard let client = store.startThread(in: channel, text: text, title: title, mentions: mentions, refs: refs) else { return nil }
        starts[page] = Start(client: client, channel: channel, words: words, text: text, agent: agent, refs: refs, shown: true)
        refusals[page] = nil
        drafts.keep(words, for: page)
        return client
    }

    /// The id of the thread `start` made, once its channel holds it.
    public func made(_ start: Start) -> String? {
        store.threads[start.channel]?.first { $0.clientID == start.client }?.id
    }

    /// Whether `doubt` was made after all: its channel holds it.
    public func wasMade(_ doubt: Doubt) -> Bool {
        store.threads[doubt.channel]?.contains { $0.clientID == doubt.client } == true
    }

    /// A page shows `page`'s start again.
    public func show(_ page: String) {
        guard starts[page]?.shown == false else { return }
        starts[page]?.shown = true
    }

    /// The page is gone (Back, not a page drawn again): its start is settled here from now on.
    public func leave(_ page: String) {
        doubts[page] = nil
        guard starts[page]?.shown == true else { return }
        starts[page]?.shown = false
        settle()
    }

    /// The page became the thread: its start is done.
    public func done(_ page: String) {
        guard let start = starts.removeValue(forKey: page) else { return }
        if drafts.draft(for: page) == start.words { drafts.drop(page) }
    }

    /// The person lets go of the start whose outcome is not known, to write again: the store sends it again by itself until the
    /// server answers, and the page says it may still be made. A refused start is let go with nothing to doubt. The words stay the draft.
    public func letGo(_ page: String) {
        guard let start = starts.removeValue(forKey: page) else { return }
        if case .unconfirmed? = store.outcome(of: start.client) { doubts[page] = Doubt(client: start.client, channel: start.channel) }
        store.discard(start.client)
    }

    /// Settles what the store has answered: a made start drops its draft (and, with no page, is done: its channel's list shows it);
    /// with no page, a refused one leaves its words in the draft with the server's beside them, and one not known is let go to the
    /// store to send again, doubted.
    func settle() {
        guard !starts.isEmpty else { return }
        for (page, start) in starts {
            if made(start) != nil {
                if drafts.draft(for: page) == start.words { drafts.drop(page) }
                if !start.shown { starts[page] = nil }
                continue
            }
            guard !start.shown else { continue }
            switch store.outcome(of: start.client) {
            case let .refused(words)?:
                refusals[page] = words
                starts[page] = nil
                store.discard(start.client)
            case .unconfirmed?:
                letGo(page)
            case .underWay?, .made?, nil:
                break
            }
        }
    }
}
