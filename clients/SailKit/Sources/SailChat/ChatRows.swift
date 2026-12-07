import Foundation
import SailAPI

extension ChatModel {
    /// One row of the conversation, named by the seq of the item that began it.
    public struct Row: Identifiable, Equatable, Sendable {
        public let id: Int64
        public let at: Date
        public internal(set) var kind: Kind
    }

    public enum Kind: Equatable, Sendable {
        /// The person's message, and the stored paths of the files sent with it.
        case said(String, attachments: [String])
        case text(Text)
        case tool(Tool)
        case request(Request)
        /// A one-line row in its own words.
        case note(Note)
        /// The turn failed: the error card's words.
        case failed(ChatItem.Failed)
        /// The turn found the harness's own sign-in missing or ended.
        case signedOut(SignedOut)
    }

    /// A turn that found the harness's own sign-in missing or ended: the message it was sent for,
    /// nil where none is drawn, and the files that message carried, which a sign-in sends again;
    /// and whether it still asks for one, until a message is said after it.
    public struct SignedOut: Equatable, Sendable {
        public let message: String?
        public let attachments: [String]
        public internal(set) var asks = true
    }

    /// The agent's text, consecutive `text` items joined, a new paragraph after a blank line, read
    /// in blocks as it streams: a view lays out the settled blocks once and the open ones again.
    public struct Text: Equatable, Sendable {
        public let under: String?
        public internal(set) var blocks: MessageBlocks
        public internal(set) var clipped: Bool

        public static func == (one: Text, other: Text) -> Bool {
            one.under == other.under && one.clipped == other.clipped
                && one.blocks.settled == other.blocks.settled && one.blocks.open == other.blocks.open
        }
    }

    /// A tool call, its result once it came, what a sub-agent it started did, in order, and the
    /// permission it was made under once that was answered, which its row says.
    public struct Tool: Equatable, Sendable {
        public enum State: Equatable, Sendable { case running, done, failed }

        public let call: ChatItem.Tool
        public internal(set) var done: ChatItem.ToolDone?
        public internal(set) var rows: [Row] = []
        public internal(set) var permission: Request?

        public var state: State {
            guard let done else { return .running }
            return done.failed ? .failed : .done
        }
    }

    public enum Note: Equatable, Sendable {
        /// Sail's own words, verbatim.
        case told(String)
        case retrying(ChatItem.Retrying)
        case compacted(ChatItem.Compacted)
        case stopped
        case refused(ChatItem.Refused)
        case unreadable(ChatItem.Unreadable)
        /// An item this app could not read.
        case undecodable
    }

    /// What the agent asked of the person, open until it is closed; an answer this Mac sent is
    /// `sending` until its `answered` item arrives, and one the server refused is `refused`, the
    /// server's words for the card to say.
    public struct Request: Equatable, Sendable {
        public enum Asked: Equatable, Sendable {
            case permission(ChatItem.Permission)
            case question(ChatItem.Question)
            case plan(ChatItem.Plan)
            /// Asked in an item this app could not read, so it cannot be answered: only Stop.
            case unreadable
        }

        public enum Closed: Equatable, Sendable {
            case answered(ChatItem.Answered)
            case withdrawn
            /// Its turn ended or was cut; or, unreadable, one of several closed elsewhere.
            case ended
            /// The server refused this Mac's answer: answered, withdrawn or ended there.
            case refused
        }

        public let asked: Asked
        public internal(set) var closed: Closed?
        public internal(set) var sending: ChatAnswer?
        public internal(set) var refusal: SailError?
        /// Answered while its card was drawn, with an answer this Mac was not sending: on another
        /// Mac, or by another person. A log read whole (a chat opened again) says none was.
        public internal(set) var elsewhere = false

        public var id: String? {
            switch asked {
            case let .permission(permission): permission.id
            case let .question(question): question.id
            case let .plan(plan): plan.id
            case .unreadable: nil
            }
        }

        /// Whether Always is offered: only where the harness suggests a rule the card can word.
        public var offersAlways: Bool {
            guard case let .permission(permission) = asked else { return false }
            return ChatWords.always(permission) != nil
        }
    }

    /// Where a row is: the row of the conversation, and its place among the rows under that one.
    struct Slot: Hashable, Sendable {
        let row: Int
        let under: Int?
    }

    /// The row the item at `seq` begins, or goes on: text joining the text before it, a sub-agent's
    /// item under the row that started it, a retry in place of the one before.
    mutating func draw(_ item: ChatItem) {
        switch item.body {
        case let .text(text): write(text, item)
        case let .tool(tool):
            let row = Row(id: item.seq, at: item.at, kind: .tool(Tool(call: tool)))
            tools[tool.id] = place(row, under: tool.under)
            answer(call: tool.id)
        case let .toolDone(done):
            guard let place = tools[done.id] else { return }
            changeTool(at: place) { $0.done = done }
        case let .retrying(retrying):
            if case .note(.retrying)? = rows.last?.kind {
                rows[rows.count - 1].kind = .note(.retrying(retrying))
                touch(rows.count - 1)
            } else {
                append(Row(id: item.seq, at: item.at, kind: .note(.retrying(retrying))))
            }
        case let .told(told): append(Row(id: item.seq, at: item.at, kind: .note(.told(told.words))))
        case let .compacted(compacted): append(Row(id: item.seq, at: item.at, kind: .note(.compacted(compacted))))
        case .interrupted: append(Row(id: item.seq, at: item.at, kind: .note(.stopped)))
        case let .refused(refused): append(Row(id: item.seq, at: item.at, kind: .note(.refused(refused))))
        case let .unreadable(unreadable): append(Row(id: item.seq, at: item.at, kind: .note(.unreadable(unreadable))))
        case let .failed(failed): append(Row(id: item.seq, at: item.at, kind: .failed(failed)))
        case .signedOut: append(Row(id: item.seq, at: item.at, kind: .signedOut(SignedOut(message: lastSaid?.text, attachments: lastSaid?.attachments ?? []))))
        case let .undecodable(type, _) where !Self.asks(type):
            append(Row(id: item.seq, at: item.at, kind: .note(.undecodable)))
        default: break
        }
    }

    /// The row of the call `call` takes the permission it was made under once that is answered,
    /// whichever of the two came first.
    mutating func answer(call: String) {
        guard let slot = tools[call], let asked = permissions[call], let request = request(at: asked), case .answered? = request.closed else { return }
        changeTool(at: slot) { $0.permission = request }
    }

    /// The row of the answered permission `tool`'s row says, nil where it says none: that request
    /// is told by its call, never by its id, which a harness may give another request in the chat.
    func permissionRow(of tool: Tool) -> Int? {
        guard tool.permission != nil, let row = permissions[tool.call.id], case .answered? = request(at: row)?.closed else { return nil }
        return row
    }

    /// The last message drawn, nil before any.
    private var lastSaid: (text: String, attachments: [String])? {
        rows.lazy.reversed().compactMap { if case let .said(text, attachments) = $0.kind { (text, attachments) } else { nil } }.first
    }

    /// The highest number a file sent in this chat was uploaded under, 0 before any: the next is
    /// numbered on from it, so a name sent before is not taken again.
    var attachedMost: Int {
        let said = rows.flatMap { row -> [String] in
            if case let .said(_, attachments) = row.kind { attachments } else { [] }
        }
        return (said + queued.flatMap(\.attachments) + sending.flatMap(\.attachments)).compactMap(ChatWords.number).max() ?? 0
    }

    /// The signed-out row that still asks for a sign-in, nil when none does.
    public var signInAsked: Int? {
        rows.lastIndex { if case let .signedOut(out) = $0.kind { out.asks } else { false } }
    }

    /// The messages a sign-in sends again for the signed-out row `row`, oldest first: its own and
    /// those of the signed-out turns straight before it, a message queued behind one that came back
    /// signed out among them; none a sign-in sent again already.
    public func heldBySignIn(at row: Int) -> [SignedOut] {
        var held: [SignedOut] = []
        for index in stride(from: row, through: signInFrom, by: -1) {
            switch rows[index].kind {
            case let .signedOut(out): if out.message != nil { held.insert(out, at: 0) }
            case .said: continue
            default: return held
            }
        }
        return held
    }

    /// A sign-in sends the messages it held again: no row before now is held again.
    mutating func sentAgain() {
        signInFrom = rows.count
    }

    /// A message said: the signed-out row asking before it asks no more, its line kept.
    mutating func settleSignIn() {
        guard let row = signInAsked, case var .signedOut(out) = rows[row].kind else { return }
        out.asks = false
        rows[row].kind = .signedOut(out)
        touch(row)
    }

    /// Whether an item of `type` asks the person something.
    static func asks(_ type: ChatItemType) -> Bool {
        [.permission, .question, .plan].contains(type)
    }

    private mutating func write(_ text: ChatItem.Text, _ item: ChatItem) {
        let more = text.newParagraph ? "\n\n" + text.text : text.text
        if let place = lastText(under: text.under) {
            changeText(at: place) {
                $0.blocks.append(more)
                $0.clipped = $0.clipped || text.clipped
            }
            return
        }
        let row = Row(id: item.seq, at: item.at, kind: .text(Text(under: text.under, blocks: MessageBlocks(text.text), clipped: text.clipped)))
        place(row, under: text.under)
    }

    /// The text row a text item `under` goes on: the last row where it would be placed, if text.
    private func lastText(under: String?) -> Slot? {
        if let parent = under.flatMap({ tools[$0] }) {
            guard case let .tool(tool) = rows[parent.row].kind, case .text? = tool.rows.last?.kind else { return nil }
            return Slot(row: parent.row, under: tool.rows.count - 1)
        }
        guard case let .text(text)? = rows.last?.kind, text.under == under else { return nil }
        return Slot(row: rows.count - 1, under: nil)
    }

    /// Places `row` under the tool row of `under`, at the end where there is none.
    @discardableResult
    private mutating func place(_ row: Row, under: String?) -> Slot {
        guard let parent = under.flatMap({ tools[$0] }) else {
            append(row)
            return Slot(row: rows.count - 1, under: nil)
        }
        var at = 0
        changeTool(at: Slot(row: parent.row, under: nil)) {
            $0.rows.append(row)
            at = $0.rows.count - 1
        }
        return Slot(row: parent.row, under: at)
    }

    private mutating func changeTool(at place: Slot, _ change: (inout Tool) -> Void) {
        alter(row: place) { kind in
            let held = Self.moved(&kind)
            guard case var .tool(tool) = held else {
                kind = held
                return
            }
            _ = consume held
            change(&tool)
            kind = .tool(tool)
        }
    }

    private mutating func changeText(at place: Slot, _ change: (inout Text) -> Void) {
        alter(row: place) { kind in
            let held = Self.moved(&kind)
            guard case var .text(text) = held else {
                kind = held
                return
            }
            _ = consume held
            change(&text)
            kind = .text(text)
        }
    }

    /// Changes the row at `place`, or the row under it there.
    private mutating func alter(row place: Slot, _ change: (inout Kind) -> Void) {
        touch(place.row)
        var kind = Self.moved(&rows[place.row].kind)
        if let under = place.under, case var .tool(parent) = kind {
            kind = Self.vacant
            var child = Self.moved(&parent.rows[under].kind)
            change(&child)
            parent.rows[under].kind = child
            kind = .tool(parent)
        } else {
            change(&kind)
        }
        rows[place.row].kind = kind
    }

    /// `kind`, moved out and left vacant: what it holds (a message's blocks, a sub-agent's rows)
    /// is then held once, so it changes in place rather than being copied whole at every item.
    private static func moved(_ kind: inout Kind) -> Kind {
        let held = kind
        kind = vacant
        return held
    }

    private static let vacant = Kind.note(.undecodable)
}
