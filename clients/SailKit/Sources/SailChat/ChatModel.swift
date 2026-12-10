import Foundation
import SailAPI
import SailWorkbench

/// One chat as a person sees it and what they may do in it, read from its log: each item taken
/// once, in order (any at or below ``last`` is dropped, so a page read again changes nothing), the
/// turn and the state by the server's rule, the requests held, the person's messages sending and
/// queued, and the composer's verbs. A value: a view holds it and draws ``rows``, only those
/// ``appended`` and ``changed`` since it last ``drawn()``.
public struct ChatModel: Sendable {
    public internal(set) var rows: [Row] = []
    /// The seq of the last item taken: the next read is after it.
    public private(set) var last: Int64 = 0
    public private(set) var ended = false
    /// The chat is not this person's to read (erased, or not theirs): the server's words.
    public private(set) var gone: Refusal?
    /// Why the last read failed, until the next answer.
    public private(set) var trouble: SailError?
    public private(set) var turnOpen = false
    /// Stop was asked, until the turn closes.
    public private(set) var stopping = false
    public private(set) var mode: String?
    /// The models the chat's harness last listed for its sign-in: none where it lists none, which
    /// has none to choose.
    public private(set) var models: [ChatItem.Model] = []
    /// The model in force: the one last chosen, by its name among ``models``, else the one the
    /// harness last said a turn ran on.
    public private(set) var model: String?
    /// Why the harness did not take the model last asked for, in its words, until another is asked
    /// for or a message said.
    public private(set) var modelRefused: String?
    /// The model the log last said the chat is on by a choice, whoever made it.
    public private(set) var modelChosen: String?
    /// Each turn that ended, oldest first.
    public private(set) var turns: [Turn] = []
    /// The last turn was begun by the agent itself, not by a message of the person's.
    public private(set) var selfStarted = false
    public private(set) var session: ChatItem.Session?
    /// The first line with words of the person's first message, as the server titles a chat.
    public private(set) var title: String?
    /// The person's messages logged while a turn was open, until each is delivered.
    public private(set) var queued: [Queued] = []
    /// Messages this Mac sent whose item has not arrived, and whose words the log has not said
    /// meanwhile: a row already draws those.
    public var sending: [Sending] { outgoing.filter { !$0.heard } }
    /// The words of the messages sending that wait for no turn: drawn after the rows, until the
    /// log says them.
    public var pending: [String] { sending.filter { !$0.queued }.map { ChatWords.said($0.text, attachments: $0.attachments) } }
    /// Whether nothing is said yet: no row, no message sending, and the chat not gone.
    public var blank: Bool { rows.isEmpty && sending.isEmpty && gone == nil }
    /// The rows of the requests held, oldest first.
    public private(set) var held: [Int] = []
    /// The messages this Mac sent that were not taken, in the order sent, until each is dismissed.
    public private(set) var unsent: [Unsent] = []
    /// The rows a view drew before that changed since.
    public private(set) var changed: Set<Int> = []
    private var outgoing: [Sending] = []
    private var drawnRows = 0
    private var endings: [ChatItemType] = []
    /// The row of the request last asked by each id.
    private var requests: [String: Int] = [:]
    private var modesAsked = Asked()
    private var modelsAsked = Asked()
    var tools: [String: Slot] = [:]
    /// The row of the permission asked for each call, by the call.
    var permissions: [String: Int] = [:]
    private var sends = 0
    private var spoke = false
    private var unmatched = 0
    /// The first row of the turn under way or to come.
    private var turnFrom = 0
    /// The first row a sign-in may send a message again for: those before it it sent again.
    var signInFrom = 0

    /// A turn that ended: its rows, from the first after the turn before it to its last, and when
    /// it ended.
    public struct Turn: Equatable, Sendable {
        public let rows: Range<Int>
        public let ended: Date
    }

    public struct Queued: Identifiable, Equatable, Sendable {
        public let id: Int64
        public let at: Date
        public let text: String
        public let attachments: [String]
    }

    public struct Sending: Identifiable, Equatable, Sendable {
        public let id: Int
        public let text: String
        public let attachments: [String]
        /// Sent while a turn was open, so it waits above the composer: as the server said, once it did.
        public internal(set) var queued: Bool
        var seq: Int64?
        /// The same words came into the log while it was sending: this send, or another device's.
        /// Two unanswered sends of the same words are told apart by position only, so the second
        /// one's item can mark the first, which may then fail and be said maybe sent, until the
        /// log names the send that made each item.
        var heard = false
    }

    /// A message whose send failed: its words for the draft, why, and whether the same message came
    /// into the log since, so it may have been taken after all (its answer lost on the way back).
    public struct Unsent: Identifiable, Equatable, Sendable {
        /// The send's id, as ``send(_:attachments:)`` gave it.
        public let id: Int
        public let text: String
        public let attachments: [String]
        public let reason: SailError
        public internal(set) var maybeSent: Bool
    }

    public init() {}

    /// The rows added since the view last drew.
    public var appended: Range<Int> { drawnRows ..< rows.count }

    /// The view drew every row as it is now.
    public mutating func drawn() {
        drawnRows = rows.count
        changed = []
    }

    /// Where the chat stands, as the server lists it: ended; needs you while a turn is open and a
    /// request held, or when its last turn found the harness signed out, which only the person's
    /// sign-in mends; working; error when its last turn failed; your turn; idle before any turn.
    public var state: ChatState {
        if ended { return .ended }
        if turnOpen { return held.isEmpty ? .working : .needsYou }
        guard let ending = endings.last else { return .idle }
        guard ending == .turnEnded, endings.count == 2 else { return .yourTurn }
        return endings.first == .failed ? .error : endings.first == .signedOut ? .needsYou : .yourTurn
    }

    public var composer: Composer {
        guard !ended, gone == nil else { return Composer(verb: nil, stop: nil, changes: false) }
        let unanswerable = held.contains { request(at: $0)?.asked == .unreadable }
        return Composer(
            verb: unanswerable ? nil : turnOpen ? .queue : .send,
            stop: turnOpen ? stopping ? .stopping : .stop : nil,
            changes: !turnOpen)
    }

    public func request(_ id: String) -> Request? {
        row(of: id).flatMap(request(at:))
    }

    /// The row of the request `id` names: the one held, else the one last asked. A harness's ids
    /// restart with its process (Antigravity's are its JSON-RPC ids), so a chat may ask several
    /// requests by one id, and only the one its process holds is answered or withdrawn.
    public func row(of id: String) -> Int? {
        held.last { request(at: $0)?.id == id } ?? requests[id]
    }

    public func request(at row: Int) -> Request? {
        guard rows.indices.contains(row), case let .request(request) = rows[row].kind else { return nil }
        return request
    }

    public mutating func take(_ read: ChatRead) {
        switch read {
        case let .page(page): take(page.items, ended: page.ended)
        case let .trouble(error): trouble = error
        case let .gone(refusal): gone = refusal
        }
    }

    public mutating func take(_ items: some Sequence<ChatItem>, ended: Bool) {
        trouble = nil
        for item in items where item.seq > last {
            last = item.seq
            apply(item)
        }
        if ended {
            self.ended = true
            stopping = false
        }
    }

    /// Shows `text` and the files stored at `attachments` as sending at once; the id to pass
    /// ``sent(_:_:)`` or ``notSent(_:_:)``.
    public mutating func send(_ text: String, attachments: [String] = []) -> Int {
        sends += 1
        outgoing.append(Sending(id: sends, text: text, attachments: attachments, queued: turnOpen))
        return sends
    }

    /// The server took send `id` at the seq it says: its item, arrived or to come, is the message.
    public mutating func sent(_ id: Int, _ answer: ChatSent) {
        guard let at = outgoing.firstIndex(where: { $0.id == id }) else { return }
        if answer.seq <= last {
            outgoing.remove(at: at)
        } else {
            outgoing[at].seq = answer.seq
            outgoing[at].queued = answer.queued
        }
    }

    /// Send `id` failed for `reason`: it is ``unsent``, never sent again by itself. What comes
    /// back is its unsent entry, nil for a send that is not under way.
    @discardableResult
    public mutating func notSent(_ id: Int, _ reason: SailError) -> Unsent? {
        guard let at = outgoing.firstIndex(where: { $0.id == id }) else { return nil }
        let failed = outgoing.remove(at: at)
        let entry = Unsent(id: id, text: failed.text, attachments: failed.attachments, reason: reason, maybeSent: failed.heard)
        unsent.append(entry)
        return entry
    }

    /// The view is done with unsent message `id`: its words left the draft, or its line was closed.
    public mutating func dismiss(_ id: Int) {
        unsent.removeAll { $0.id == id }
    }

    /// This Mac answers the request at `row` with `answer`: sending until its `answered` item
    /// arrives.
    public mutating func answer(at row: Int, with answer: ChatAnswer) {
        changeRequest(at: row) {
            $0.sending = answer
            $0.refusal = nil
        }
    }

    /// The answer to the request at `row` was not taken: said on its card; one the server refused
    /// because the request is answered, withdrawn or gone, or the chat ended, closes it.
    public mutating func notAnswered(at row: Int, _ reason: SailError) {
        changeRequest(at: row) {
            $0.sending = nil
            $0.refusal = reason
        }
        guard case let .refused(refusal) = reason, Self.closing.contains(refusal.code) else { return }
        close(row, .refused)
    }

    private static let closing: Set<Open<ErrorCode>> = [.known(.requestAnswered), .known(.requestWithdrawn), .known(.conflict), .known(.notFound)]

    /// Stop was asked of the open turn.
    public mutating func stop() {
        stopping = turnOpen
    }

    /// The turn is not stopping after all: the server said so, or the call failed.
    public mutating func notStopping() {
        stopping = false
    }

    mutating func append(_ row: Row) {
        if case .said = row.kind { settleSignIn() }
        rows.append(row)
    }

    mutating func touch(_ row: Int) {
        if row < drawnRows { changed.insert(row) }
    }

    /// The changes of one kind (a mode, a model) asked of the chat's process, in order, each with
    /// what was in force before it, until each answers.
    private struct Asked: Sendable {
        private var waiting: [(request: String, before: String?)] = []

        /// A change asked as `request` over `before`; one asked of no process waits for no answer,
        /// and none before it matters.
        mutating func ask(_ request: String?, over before: String?) {
            if let request { waiting.append((request, before)) } else { waiting = [] }
        }

        mutating func settle() {
            waiting = []
        }

        /// Whether `id` is one of these, refused: what was before it is `inForce` again or, while
        /// a later change waits, what that later change goes back to if it is refused too.
        mutating func refuse(_ id: String?, _ inForce: inout String?) -> Bool {
            guard let at = waiting.firstIndex(where: { $0.request == id }) else { return false }
            let before = waiting.remove(at: at).before
            if at < waiting.count { waiting[at].before = before } else { inForce = before }
            return true
        }
    }

    private mutating func apply(_ item: ChatItem) {
        switch item.body {
        case let .message(message): said(message, item)
        case let .delivered(delivered):
            if let at = queued.firstIndex(where: { $0.id == delivered.message }) {
                let message = queued.remove(at: at)
                append(Row(id: message.id, at: message.at, kind: .said(message.text, attachments: message.attachments)))
            }
            turnOpen = true
            selfStarted = false
        case let .answered(answered): close(answered.request, .answered(answered))
        case let .withdrawn(withdrawn): close(withdrawn.id, .withdrawn)
        case let .modeSet(set):
            modesAsked.ask(set.request, over: mode)
            mode = set.mode
        case let .modeChanged(changed):
            modesAsked.settle()
            mode = changed.mode
        case let .modelSet(set):
            modelsAsked.ask(set.request, over: model)
            model = set.model
            modelRefused = nil
        case let .modelChanged(changed):
            modelsAsked.settle()
            model = changed.model
            modelChosen = changed.model
        case let .models(listed): models = listed.models
        case let .refused(refused):
            if modelsAsked.refuse(refused.id, &model) {
                modelRefused = refused.words ?? ""
            } else {
                _ = modesAsked.refuse(refused.id, &mode)
                draw(item)
            }
        case let .session(session):
            self.session = session
            mode = session.mode ?? mode
            if let said = session.model, models.first(where: { $0.name == model })?.resolved != said { model = said }
        case .text, .tool:
            turnOpen = true
            draw(item)
        case let .permission(permission): hold(.permission(permission), item)
        case let .question(question): hold(.question(question), item)
        case let .plan(plan): hold(.plan(plan), item)
        case let .undecodable(type, _) where Self.asks(type): hold(.unreadable, item)
        case .selfStarted: (turnOpen, selfStarted) = (true, true)
        case .interrupted:
            draw(item)
            end(.interrupted, at: item.at)
        case .failed:
            draw(item)
            endings = (endings + [.failed]).suffix(2)
        case .signedOut:
            draw(item)
            endings = (endings + [.signedOut]).suffix(2)
        case .turnEnded: end(.turnEnded, at: item.at)
        default: draw(item)
        }
    }

    private mutating func said(_ message: ChatItem.Message, _ item: ChatItem) {
        modelRefused = nil
        if !spoke { title = Self.title(message.text) }
        spoke = true
        if let at = outgoing.firstIndex(where: { $0.seq == item.seq }) {
            outgoing.remove(at: at)
        } else if let at = outgoing.firstIndex(where: { $0.seq == nil && !$0.heard && $0.text == message.text && $0.attachments == message.attachments }) {
            outgoing[at].heard = true
        } else if let at = unsent.firstIndex(where: { !$0.maybeSent && $0.text == message.text && $0.attachments == message.attachments }) {
            unsent[at].maybeSent = true
        }
        if message.queued {
            queued.append(Queued(id: item.seq, at: item.at, text: message.text, attachments: message.attachments))
        } else {
            append(Row(id: item.seq, at: item.at, kind: .said(message.text, attachments: message.attachments)))
            (turnOpen, selfStarted) = (true, false)
        }
    }

    private mutating func hold(_ asked: Request.Asked, _ item: ChatItem) {
        turnOpen = true
        append(Row(id: item.seq, at: item.at, kind: .request(Request(asked: asked))))
        held.append(rows.count - 1)
        if let id = request(at: rows.count - 1)?.id { requests[id] = rows.count - 1 }
        if case let .permission(permission) = asked, let call = permission.call { permissions[call] = rows.count - 1 }
    }

    private mutating func close(_ id: String, _ closed: Request.Closed) {
        guard let row = row(of: id) else { return closeUnread(closed) }
        let drawn = row < drawnRows
        changeRequest(at: row) {
            if case let .answered(answered) = closed { $0.elsewhere = drawn && $0.sending.map { .known($0.decision) != answered.decision } ?? true }
            $0.closed = closed
            $0.sending = nil
        }
        held.removeAll { $0 == row }
        if case let .permission(permission)? = request(at: row)?.asked, let call = permission.call { answer(call: call) }
    }

    /// An answer or a withdrawal naming no request this app read is for one it could not read,
    /// which one it cannot tell: those held close once each of them is accounted for.
    private mutating func closeUnread(_ closed: Request.Closed) {
        let unread = held.filter { request(at: $0)?.asked == .unreadable }
        guard !unread.isEmpty else { return }
        unmatched += 1
        guard unmatched >= unread.count else { return }
        for row in unread {
            close(row, unread.count == 1 ? closed : .ended)
        }
        unmatched = 0
    }

    private mutating func close(_ row: Int, _ closed: Request.Closed) {
        changeRequest(at: row) { $0.closed = $0.closed ?? closed }
        held.removeAll { $0 == row }
    }

    private mutating func end(_ ending: ChatItemType, at: Date) {
        if turnOpen { turns.append(Turn(rows: turnFrom ..< rows.count, ended: at)) }
        turnFrom = rows.count
        endings = (endings + [ending]).suffix(2)
        for row in held {
            changeRequest(at: row) { $0.closed = $0.closed ?? .ended }
        }
        held = []
        unmatched = 0
        turnOpen = false
        stopping = false
    }

    private mutating func changeRequest(at row: Int, _ change: (inout Request) -> Void) {
        guard rows.indices.contains(row), case var .request(request) = rows[row].kind else { return }
        change(&request)
        rows[row].kind = .request(request)
        touch(row)
    }
}

/// What the composer offers: Send while no turn is open, Queue while one is; Stop while one is,
/// then stopping until it closes; the mode and the model only between turns (`changes`); nothing
/// once the chat ended, and
/// only Stop while a request this app cannot read is held.
public struct Composer: Equatable, Sendable {
    public enum Verb: Equatable, Sendable { case send, queue }
    public enum Stop: Equatable, Sendable { case stop, stopping }

    public let verb: Verb?
    public let stop: Stop?
    public let changes: Bool

    public init(verb: Verb?, stop: Stop?, changes: Bool) {
        self.verb = verb
        self.stop = stop
        self.changes = changes
    }
}

extension Workbench {
    /// Chat `pane` shows `chat`: its state, which marks its tab, and its title once it has one.
    public mutating func show(_ chat: ChatModel, in pane: PaneID) {
        setChatState(.known(chat.state), of: pane)
        if let title = chat.title { setChatTitle(title, of: pane) }
    }
}
