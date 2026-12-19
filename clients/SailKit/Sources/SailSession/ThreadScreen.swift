import Foundation
import SailAPI
import SailChat
import SailDesign

/// What the open thread's pane draws: its header and the state it says, nil until the thread is read; who is in it; its lines, oldest first, each
/// as its component's facts; whether older messages are left to read; the newest message held, which reading to the end marks read;
/// what its composer offers; the failure of the last read of it; the connection; and the computer its owner's Terminal and Files are
/// in, for its owner alone.
public struct ThreadScreen: Equatable, Sendable {
    public let id: String
    public let head: ThreadHeaderFacts?
    public let members: ThreadMembers?
    public let state: ThreadState
    public let lines: [ThreadLine]
    public let older: Bool
    public let newest: Int?
    public let composer: ThreadComposer
    public let failed: SailError?
    public let connection: SessionStore.Connection
    public let computer: ThreadComputerFacts?
}

/// A thread's computer as its owner's Terminal and Files say it: where it stands, why it failed when its owner's read of it has said
/// (WIRE.md section 4i), and where the person's start of it stands: under way, refused in the server's words, or not confirmed.
public struct ThreadComputerFacts: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case none, starting, running, stopped
        case failed(reason: String?)
    }

    public let state: State
    public let start: CommandOutcome?

    public init(state: State, start: CommandOutcome? = nil) {
        self.state = state
        self.start = start
    }
}

/// A line of the conversation: what it is of, by which the pane keeps its view and acts on it, and what its component draws.
public struct ThreadLine: Equatable, Sendable {
    public enum Key: Hashable, Sendable {
        /// A message of the thread's, by its id.
        case message(String)
        /// The person's post the server has not answered, refused, or may have taken.
        case mine(ClientID)
        /// What the agent has said so far in its open turn.
        case speaking
        /// Where the person's unread messages began when the thread was opened.
        case new
    }

    public enum Facts: Equatable, Sendable {
        case message(MessageFacts)
        case ask(AskFacts)
    }

    public let key: Key
    public let facts: Facts

    public init(key: Key, facts: Facts) {
        self.key = key
        self.facts = facts
    }
}

/// What the composer offers: posting at all, and answering an ask, once the thread's read has answered; Send or Queue, while the
/// agent's turn is open and the person may direct it (MODEL.md, threads rule 3); stopping the turn; the server's refusal of the
/// last stop; and that the thread has an agent the person may not direct, so their reply is a comment.
public struct ThreadComposer: Equatable, Sendable {
    public let canPost: Bool
    public let sendOrQueue: Bool
    public let canInterrupt: Bool
    public let refused: SailError?
    public let commentsOnly: Bool
}

extension SessionStore {
    /// The open thread's posts not answered yet, or not taken.
    public var outgoing: [Outgoing] {
        pending.filter { if case let .thread(id, _) = $0.into { id == openThread } else { false } }
    }

    /// The open thread's screen, its times said as of `now`; nil while no thread is open.
    public func threadScreen(now: Date) -> ThreadScreen? {
        guard let id = openThread else { return nil }
        let me = me?.person.id
        let named = { [self] (member: String) in
            thread.flatMap { name(of: member, in: $0.channelID) } ?? (member == me ? self.me?.person.name : nil) ?? Self.someone
        }
        let head = thread.map { ThreadHeaderFacts(title: ThreadWords.title($0.title), restricted: $0.visibility == .known(.restricted), parts: ThreadPart.offered(owner: $0.owner == me)) }
        let directs = thread.map { $0.owner == me || $0.agent?.directEffective == .known(.participants) } ?? false
        let working = directs && thread?.turn != nil && writable
        let commentsOnly = thread?.agent != nil && !directs
        return ThreadScreen(
            id: id, head: head, members: thread.map { members(of: $0, me: me, named: named) }, state: thread.map { state(of: $0, named: named) } ?? .quiet, lines: lines(me: me, named: named, now: now),
            older: (messages.first?.seq ?? 1) > 1, newest: messages.last?.seq,
            composer: ThreadComposer(canPost: writable, sendOrQueue: working, canInterrupt: working, refused: refusals[id], commentsOnly: commentsOnly), failed: failed[.thread(id)],
            connection: connection, computer: thread.flatMap { computer(of: $0, me: me) }
        )
    }

    /// Who is in `thread`: its participants, the person reading first and the rest by name, each said to direct or to comment while
    /// an agent takes part (its owner directs, and everyone where the agent's direction in force is its participants'); then its
    /// agents as the channel's members name them, the one whose turn is open working.
    private func members(of thread: ChannelThread, me: String?, named: (String) -> String) -> ThreadMembers {
        let agents = thread.agents ?? thread.agent.map { [$0] } ?? []
        let everyone = thread.agent?.directEffective == .known(.participants)
        let directs = { (id: String) -> Bool? in agents.isEmpty ? nil : id == thread.owner || everyone }
        let others = thread.participants.filter { $0 != me }.map { (id: $0, name: named($0)) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let people = thread.participants.filter { $0 == me }.map { ThreadMembers.Person(name: named($0), you: true, directs: directs($0)) }
            + others.map { ThreadMembers.Person(name: $0.name, directs: directs($0.id)) }
        return ThreadMembers(people: people, agents: agents.map { ThreadMembers.Agent(name: named($0.id), working: thread.turn?.agent == $0.id) })
    }

    /// The open thread's computer as its owner's Terminal and Files say it; nil for anyone else, or for a computer this app does not
    /// know.
    private func computer(of thread: ChannelThread, me: String?) -> ThreadComputerFacts? {
        guard thread.owner == me else { return nil }
        let computer = thread.computer
        let state: ThreadComputerFacts.State
        switch (computer.kind, computer.state) {
        case (.known(.none), _), (_, .known(.none)): state = .none
        case (.known(.workspace), .known(.starting)): state = .starting
        case (.known(.workspace), .known(.running)): state = .running
        case (.known(.workspace), .known(.stopped)): state = .stopped
        case (.known(.workspace), .known(.failed)):
            state = .failed(reason: whyFailed.flatMap { $0.thread == thread.id && $0.since == computer.since ? $0.reason : nil })
        default: return nil
        }
        let start = computerStarts[thread.id].flatMap { start -> CommandOutcome? in
            guard let error = start.failed else { return .underWay }
            guard start.on == computer else { return nil }
            let words = Self.refused(error)
            return start.mayBeTaken ? .unconfirmed(words) : .refused(words)
        }
        return ThreadComputerFacts(state: state, start: start)
    }

    /// The open thread's line of what its agent has said so far in its open turn, alone, as ``threadScreen(now:)`` says it: none
    /// while it has said nothing. Its words change every frame, and nothing else needs drawing again for them.
    public func speakingLine() -> ThreadLine? {
        guard let spoken, !spoken.text.isEmpty, let agent = thread?.turn?.agent else { return nil }
        let named = thread.flatMap { name(of: agent, in: $0.channelID) } ?? Self.someone
        let asked = askIDs
        let last = messages.reduce(nil as String?) { said, message in self.said(after: message, said, asked: asked) }
        return ThreadLine(key: .speaking, facts: .message(.speaking(by: named, text: spoken.text, grouped: last == agent)))
    }

    /// The ids of the open thread's asks: an answer to one of them is said on its card, not on a line of its own.
    private var askIDs: Set<String> {
        Set(messages.filter { $0.kind == .known(.ask) }.map(\.id))
    }

    /// Whose words stand last before `message`'s line, `said` those before it: no one's once the New divider stands before it.
    private func said(before message: ChannelMessage, _ said: String?) -> String? {
        message.seq == unreadFrom ? nil : said
    }

    /// Whose words stand last once `message` is drawn, `said` those before it, which the next message of the same author groups
    /// under: a message is its author's, the person's own too; an ask, folded work, a note or an answer is no one's; an answer
    /// said on its ask's card, or none, draws nothing and leaves what stood before it.
    private func said(after message: ChannelMessage, _ said: String?, asked: Set<String>) -> String? {
        switch message.kind {
        case .known(.ask) where message.ask != nil, .known(.steps), .known(.note): nil
        case .known(.answer): message.answer.map { asked.contains($0.ask) } == false ? nil : self.said(before: message, said)
        default: message.author
        }
    }

    private func lines(me: String?, named: (String) -> String, now: Date) -> [ThreadLine] {
        let agents = Set((thread.flatMap { members[$0.channelID] } ?? []).filter { $0.kind == .known(.agent) }.map(\.id) + [thread?.agent?.id].compactMap(\.self))
        let asked = askIDs
        var lines: [ThreadLine] = [], said: String?
        func add(_ key: ThreadLine.Key, _ facts: MessageFacts) {
            lines.append(ThreadLine(key: key, facts: .message(facts)))
        }
        for message in messages {
            if message.seq == unreadFrom { add(.new, .new) }
            let key = ThreadLine.Key.message(message.id), author = message.author, before = self.said(before: message, said)
            said = self.said(after: message, said, asked: asked)
            if message.kind == .known(.ask), let ask = message.ask {
                lines.append(ThreadLine(key: key, facts: .ask(self.ask(message, ask, me: me, named: named))))
                continue
            }
            switch message.kind {
            case .known(.steps): add(key, .steps(folded(message)))
            case .known(.note): add(key, .line(message.text ?? ""))
            case .known(.answer):
                guard let given = message.answer, !asked.contains(given.ask) else { continue }
                add(key, .line(ThreadWords.answered(by: named(author), given.decision, plan: false, message: given.message, answers: given.answers)))
            case _ where author == me:
                add(key, .mine(by: named(author), at: Ago.said(now.timeIntervalSince(message.at)), text: message.text ?? "", sending: .sent, grouped: before == author))
            default:
                let by = MessageFacts.Author(named(author), agent: agents.contains(author))
                add(key, .said(by: by, at: Ago.said(now.timeIntervalSince(message.at)), text: message.text ?? "", grouped: before == author))
            }
        }
        if let speaking = speakingLine() {
            lines.append(speaking)
            said = nil
        }
        for post in outgoing {
            let sending: MessageFacts.Sending = post.failed.map { post.mayBeTaken ? .unconfirmed : .failed(Self.refused($0)) } ?? .pending
            add(.mine(post.clientID), .mine(by: me.map(named) ?? Self.someone, at: Ago.said((uptime() - post.sent) / .seconds(1)), text: post.text, sending: sending, grouped: me != nil && said == me))
            said = me
        }
        return lines
    }

    /// A `steps` message's line, open with its detail while the person has it open.
    private func folded(_ message: ChannelMessage) -> MessageFacts.Steps {
        let count = message.steps?.count ?? 0, worked = Double(message.steps?.seconds ?? 0)
        switch steps[message.id] {
        case nil: return MessageFacts.Steps(count: count, worked: worked)
        case .reading?: return MessageFacts.Steps(count: count, worked: worked, open: true)
        case let .read(items)?: return MessageFacts.Steps(count: count, worked: worked, open: true, lines: Self.lines(items))
        case let .failed(error)?:
            return MessageFacts.Steps(count: count, worked: worked, open: true, lines: [MessageFacts.Step(Self.refused(error), failed: true)])
        }
    }

    /// Why the server did not take or give something, in the words the chat's refusals say it.
    private static func refused(_ error: SailError) -> String {
        ChatWords.refusal(error) ?? error.description
    }

    /// Each tool call of a turn's items as its line says it: its words, what it acted on, and that it failed.
    private static func lines(_ items: [ChatItem]) -> [MessageFacts.Step] {
        let failed = Set(items.compactMap { if case let .toolDone(done) = $0.body, done.failed { done.id } else { nil } })
        return items.compactMap { item in
            guard case let .tool(tool) = item.body else { return nil }
            let broke = failed.contains(tool.id)
            let words = tool.words ?? ChatWords.whole(of: tool)
            return MessageFacts.Step(words, target: ChatWords.target(of: tool), meta: broke ? ChatWords.failed : "", failed: broke)
        }
    }

    /// An ask's card: who asks for whom and what for, what it asks, the buttons only for whom it asks, where it stands, and the
    /// server's refusal of this Mac's last answer.
    private func ask(_ message: ChannelMessage, _ ask: ChannelMessage.Ask, me: String?, named: (String) -> String) -> AskFacts {
        let request = Self.request(ask.request)
        let type = request.type ?? .permission
        let body: AskBody = type == .question ? .questions(request.questions) : .words(ask.question)
        let about = ChannelWords.agent(named(message.author), for: named(thread?.owner ?? ask.to)) + " · " + ChatWords.wants(type, kind: request.kind)
        let buttons = ask.to == me ? CardButton.offered(type, always: ask.options.contains(.known(.allowAlways))) : []
        let state = state(of: message.id, ask, plan: type == .plan, named: named)
        return AskFacts(about: about, body: body, buttons: buttons, state: state, refused: refusals[message.id].flatMap(ChatWords.refusal), answerable: writable)
    }

    /// An ask answered by an answer message held, though its own change is not heard yet, is answered.
    private func state(of id: String, _ ask: ChannelMessage.Ask, plan: Bool, named: (String) -> String) -> AskState {
        if let withdrawn = ask.withdrawn { return .withdrawn(withdrawn) }
        if let given = ask.answered { return .answered(ThreadWords.answered(by: named(given.by), given.decision, plan: plan, message: given.message, answers: given.answers)) }
        if let reply = messages.first(where: { $0.answer?.ask == id }), let given = reply.answer {
            return .answered(ThreadWords.answered(by: named(reply.author), given.decision, plan: plan, message: given.message, answers: given.answers))
        }
        return answering[id].map(AskState.sending) ?? .open
    }

    /// What an ask's request says of itself (the chat's own item): its type, a permission's call's kind, a question's questions.
    private static func request(_ request: JSONValue) -> (type: AskRequestType?, kind: Open<ChatToolKind>?, questions: [ChatItem.Asked]) {
        guard case let .object(fields) = request else { return (nil, nil, []) }
        let type = if case let .string(type)? = fields["type"] { AskRequestType(rawValue: type) } else { AskRequestType?.none }
        let kind = if case let .string(kind)? = fields["kind"] { ChatToolKind(rawValue: kind).map(Open.known) ?? .unknown(kind) } else { Open<ChatToolKind>?.none }
        let questions = (try? SailJSON.decode(Asking.self, from: SailJSON.encode(request), route: "ask.request").questions) ?? []
        return (type, kind, questions)
    }

    private struct Asking: Decodable {
        let questions: [ChatItem.Asked]
    }
}
