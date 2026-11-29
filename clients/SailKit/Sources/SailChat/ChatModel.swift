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
    public private(set) var session: ChatItem.Session?
    /// The first line with words of the person's first message, as the server titles a chat.
    public private(set) var title: String?
    /// The person's messages logged while a turn was open, until each is delivered.
    public private(set) var queued: [Queued] = []
    /// Messages this Mac sent whose item has not arrived.
    public private(set) var sending: [Sending] = []
    /// The rows of the requests held, oldest first.
    public private(set) var held: [Int] = []
    /// The last message this Mac sent that was not taken.
    public private(set) var unsent: Unsent?
    /// The rows a view drew before that changed since.
    public private(set) var changed: Set<Int> = []
    private var drawnRows = 0
    private var endings: [ChatItemType] = []
    private var requests: [String: Int] = [:]
    var tools: [String: Slot] = [:]
    private var sends = 0
    private var spoke = false
    private var unmatched = 0

    public struct Queued: Identifiable, Equatable, Sendable {
        public let id: Int64
        public let at: Date
        public let text: String
    }

    public struct Sending: Identifiable, Equatable, Sendable {
        public let id: Int
        public let text: String
        /// Sent while a turn was open, so it waits above the composer: as the server said, once it did.
        public internal(set) var queued: Bool
        var seq: Int64?
        /// The same words came into the log while it was sending: this send, or another device's.
        var heard = false
    }

    /// A message whose send failed: its words for the draft, why, and whether the same words came
    /// into the log since, so it may have been taken after all (its answer lost on the way back).
    public struct Unsent: Equatable, Sendable {
        public let text: String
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
    /// request held; working; error when its last turn failed; your turn; idle before any turn.
    public var state: ChatState {
        if ended { return .ended }
        if turnOpen { return held.isEmpty ? .working : .needsYou }
        guard let ending = endings.last else { return .idle }
        return ending == .turnEnded && endings.first == .failed && endings.count == 2 ? .error : .yourTurn
    }

    public var composer: Composer {
        guard !ended, gone == nil else { return Composer(verb: nil, stop: nil, changesMode: false) }
        let unanswerable = held.contains { request(at: $0)?.asked == .unreadable }
        return Composer(
            verb: unanswerable ? nil : turnOpen ? .queue : .send,
            stop: turnOpen ? stopping ? .stopping : .stop : nil,
            changesMode: !turnOpen)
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

    /// Shows `text` as sending at once; the id to pass ``sent(_:_:)`` or ``notSent(_:_:)``.
    public mutating func send(_ text: String) -> Int {
        sends += 1
        sending.append(Sending(id: sends, text: text, queued: turnOpen))
        unsent = nil
        return sends
    }

    /// The server took send `id` at the seq it says: its item, arrived or to come, is the message.
    public mutating func sent(_ id: Int, _ answer: ChatSent) {
        guard let at = sending.firstIndex(where: { $0.id == id }) else { return }
        if answer.seq <= last {
            sending.remove(at: at)
        } else {
            sending[at].seq = answer.seq
            sending[at].queued = answer.queued
        }
    }

    /// Send `id` failed for `reason`: its text, for the draft, and ``unsent``; never sent again by
    /// itself. Nil once the server's answer named its item.
    public mutating func notSent(_ id: Int, _ reason: SailError) -> String? {
        guard let at = sending.firstIndex(where: { $0.id == id }) else { return nil }
        let failed = sending.remove(at: at)
        unsent = Unsent(text: failed.text, reason: reason, maybeSent: failed.heard)
        return failed.text
    }

    /// This Mac answers request `id` with `answer`: sending until its `answered` item arrives.
    public mutating func answer(_ id: String, with answer: ChatAnswer) {
        changeRequest(id) {
            $0.sending = answer
            $0.refusal = nil
        }
    }

    /// The answer to request `id` was not taken: said on its card; one the server refused because
    /// the request is answered, withdrawn or gone, or the chat ended, closes it.
    public mutating func notAnswered(_ id: String, _ reason: SailError) {
        changeRequest(id) {
            $0.sending = nil
            $0.refusal = reason
        }
        guard case let .refused(refusal) = reason, Self.closing.contains(refusal.code), let row = requests[id] else { return }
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
        rows.append(row)
    }

    mutating func touch(_ row: Int) {
        if row < drawnRows { changed.insert(row) }
    }

    private mutating func apply(_ item: ChatItem) {
        switch item.body {
        case let .message(message): said(message, item)
        case let .delivered(delivered):
            if let at = queued.firstIndex(where: { $0.id == delivered.message }) {
                let message = queued.remove(at: at)
                append(Row(id: message.id, at: message.at, kind: .said(message.text)))
            }
            turnOpen = true
        case let .answered(answered): close(answered.request, .answered(answered))
        case let .withdrawn(withdrawn): close(withdrawn.id, .withdrawn)
        case let .modeSet(set): mode = set.mode
        case let .modeChanged(changed): mode = changed.mode
        case let .session(session):
            self.session = session
            mode = session.mode ?? mode
        case .text, .tool:
            turnOpen = true
            draw(item)
        case let .permission(permission): hold(.permission(permission), item)
        case let .question(question): hold(.question(question), item)
        case let .plan(plan): hold(.plan(plan), item)
        case let .undecodable(type, _) where Self.asks(type): hold(.unreadable, item)
        case .selfStarted: turnOpen = true
        case .interrupted:
            draw(item)
            end(.interrupted)
        case .failed:
            draw(item)
            endings = (endings + [.failed]).suffix(2)
        case .turnEnded: end(.turnEnded)
        default: draw(item)
        }
    }

    private mutating func said(_ message: ChatItem.Message, _ item: ChatItem) {
        if !spoke { title = Self.title(message.text) }
        spoke = true
        if let at = sending.firstIndex(where: { $0.seq == item.seq }) {
            sending.remove(at: at)
        } else if let at = sending.firstIndex(where: { $0.seq == nil && !$0.heard && $0.text == message.text }) {
            sending[at].heard = true
        }
        if unsent?.text == message.text { unsent?.maybeSent = true }
        if message.queued {
            queued.append(Queued(id: item.seq, at: item.at, text: message.text))
        } else {
            append(Row(id: item.seq, at: item.at, kind: .said(message.text)))
            turnOpen = true
        }
    }

    private mutating func hold(_ asked: Request.Asked, _ item: ChatItem) {
        turnOpen = true
        append(Row(id: item.seq, at: item.at, kind: .request(Request(asked: asked))))
        held.append(rows.count - 1)
        if let id = request(at: rows.count - 1)?.id { requests[id] = rows.count - 1 }
    }

    private mutating func close(_ id: String, _ closed: Request.Closed) {
        guard let row = requests[id] else { return closeUnread(closed) }
        changeRequest(at: row) {
            $0.closed = closed
            $0.sending = nil
        }
        held.removeAll { $0 == row }
    }

    /// An answer or a withdrawal naming no request this app read is for one it could not read,
    /// which one it cannot tell: those held close once each of them is accounted for.
    private mutating func closeUnread(_ closed: Request.Closed) {
        let unread = held.filter { request(at: $0)?.asked == .unreadable }
        unmatched += 1
        guard !unread.isEmpty, unmatched >= unread.count else { return }
        for row in unread {
            close(row, unread.count == 1 ? closed : .ended)
        }
        unmatched = 0
    }

    private mutating func close(_ row: Int, _ closed: Request.Closed) {
        changeRequest(at: row) { $0.closed = $0.closed ?? closed }
        held.removeAll { $0 == row }
    }

    private mutating func end(_ ending: ChatItemType) {
        endings = (endings + [ending]).suffix(2)
        for row in held {
            changeRequest(at: row) { $0.closed = $0.closed ?? .ended }
        }
        held = []
        unmatched = 0
        turnOpen = false
        stopping = false
    }

    private mutating func changeRequest(_ id: String, _ change: (inout Request) -> Void) {
        guard let row = requests[id] else { return }
        changeRequest(at: row, change)
    }

    private mutating func changeRequest(at row: Int, _ change: (inout Request) -> Void) {
        guard case var .request(request) = rows[row].kind else { return }
        change(&request)
        rows[row].kind = .request(request)
        touch(row)
    }

    /// The server's title (`ChatListing.title`): the first line with a letter, number, punctuation
    /// or symbol, each run of control characters, separators and bidi embeddings, overrides and
    /// isolates one space, cut on the last whole word within 80 code points, or the last whole
    /// grapheme when one word is longer.
    static func title(_ said: String) -> String? {
        guard let line = said.split(whereSeparator: \.isNewline).lazy.map(folded).first(where: { $0.unicodeScalars.contains(where: worded) }) else { return nil }
        let scalars = Array(line.unicodeScalars), most = 80
        guard scalars.count > most else { return line }
        if let space = scalars[...most].lastIndex(of: " ") { return String(String.UnicodeScalarView(scalars[..<space])) }
        var whole = 0
        for grapheme in line {
            guard whole + grapheme.unicodeScalars.count <= most else { break }
            whole += grapheme.unicodeScalars.count
        }
        return String(String.UnicodeScalarView(scalars[..<(whole > 0 ? whole : most)]))
    }

    private static func folded(_ line: Substring) -> String {
        var out = String.UnicodeScalarView(), blank = false
        for scalar in line.unicodeScalars {
            if blanks(scalar) {
                blank = true
            } else {
                if blank, !out.isEmpty { out.append(" ") }
                out.append(scalar)
                blank = false
            }
        }
        return String(out)
    }

    private static func blanks(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .spaceSeparator, .lineSeparator, .paragraphSeparator: true
        default: (0x202A ... 0x202E).contains(scalar.value) || (0x2066 ... 0x2069).contains(scalar.value)
        }
    }

    private static func worded(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber,
             .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol: true
        default: false
        }
    }
}

/// What the composer offers: Send while no turn is open, Queue while one is; Stop while one is,
/// then stopping until it closes; the mode only between turns; nothing once the chat ended, and
/// only Stop while a request this app cannot read is held.
public struct Composer: Equatable, Sendable {
    public enum Verb: Equatable, Sendable { case send, queue }
    public enum Stop: Equatable, Sendable { case stop, stopping }

    public let verb: Verb?
    public let stop: Stop?
    public let changesMode: Bool
}

extension Workbench {
    /// Chat `pane` shows `chat`: its state, which marks its tab, and its title once it has one.
    public mutating func show(_ chat: ChatModel, in pane: PaneID) {
        setChatState(.known(chat.state), of: pane)
        if let title = chat.title { setChatTitle(title, of: pane) }
    }
}
