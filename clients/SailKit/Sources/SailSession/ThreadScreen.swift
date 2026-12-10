import Foundation
import SailAPI
import SailDesign

/// What the open thread's pane draws: its head, nil until the thread is read; its rows, oldest first; whether older messages are
/// left to read; what its composer offers; the failure of the last read of it; and the connection.
public struct ThreadScreen: Equatable, Sendable {
    public let id: String
    public let head: ThreadHead?
    public let rows: [ThreadRow]
    public let older: Bool
    public let composer: ThreadComposer
    public let failed: SailError?
    public let connection: SessionStore.Connection
}

/// A thread's title, the state it says, whether only its participants see it, and the parts the person gets of it.
public struct ThreadHead: Equatable, Sendable {
    public let title: String
    public let state: ThreadState
    public let restricted: Bool
    public let parts: [ThreadPart]
}

/// The parts of a thread: its owner gets all three, everyone else the Conversation (MODEL.md, threads rule 5).
public enum ThreadPart: CaseIterable, Sendable {
    case conversation, terminal, files
}

/// What the composer offers: posting at all, and answering an ask, once the thread's read has answered; Send or Queue, while the
/// agent's turn is open and the person may direct it (MODEL.md, threads rule 3); stopping the turn; and the server's refusal of the
/// last stop.
public struct ThreadComposer: Equatable, Sendable {
    public let canPost: Bool
    public let sendOrQueue: Bool
    public let canInterrupt: Bool
    public let refused: SailError?
}

/// A line of the conversation. `time` is said as of the screen's `now`.
public enum ThreadRow: Equatable, Sendable {
    case said(id: String, author: String, agent: Bool, text: String, time: String)
    /// The person's own post not answered yet, or not taken: its failure says so.
    case mine(ClientID, text: String, failed: SailError?)
    /// What the agent has said so far in its open turn.
    case speaking(agent: String, text: String)
    case steps(id: String, count: Int, seconds: Int)
    case ask(ThreadAsk)
    case answer(id: String, author: String, decision: Open<ChatDecision>, time: String)
    case note(id: String, text: String)
    /// The first message the person had not read when the thread was opened comes next.
    case new
}

/// An agent's ask as WIRE.md gives it, where it stands, and the server's refusal of the person's last answer to it.
public struct ThreadAsk: Equatable, Sendable {
    public let id: String
    public let agent: String
    public let ask: ChannelMessage.Ask
    public let state: State
    public let refused: SailError?

    public enum State: Equatable, Sendable {
        case open
        case answering(ChatDecision)
        case answered(by: String, decision: Open<ChatDecision>, message: String?, answers: JSONValue?)
        case withdrawn(String)
    }
}

extension SessionStore {
    /// The open thread's screen, its times said as of `now`; nil while no thread is open.
    public func threadScreen(now: Date) -> ThreadScreen? {
        guard let id = openThread else { return nil }
        let me = me?.person.id
        let named = { [self] (member: String) in thread.flatMap { name(of: member, in: $0.channelID) } ?? Self.someone }
        let agents = Set(thread.flatMap { members[$0.channelID] }?.filter { $0.kind == .known(.agent) }.map(\.id) ?? [])
        var rows: [ThreadRow] = []
        for message in messages {
            if message.seq == unreadFrom { rows.append(.new) }
            rows.append(row(message, named: named, agents: agents, now: now))
        }
        if let spoken, !spoken.text.isEmpty { rows.append(.speaking(agent: named(thread?.turn?.agent ?? ""), text: spoken.text)) }
        rows += outgoing.map { .mine($0.clientID, text: $0.text, failed: $0.failed) }
        let head = thread.map { thread in
            ThreadHead(
                title: thread.title, state: state(of: thread, named: named), restricted: thread.visibility == .known(.restricted),
                parts: thread.owner == me ? ThreadPart.allCases : [.conversation]
            )
        }
        let directs = thread.map { $0.owner == me || $0.agent?.directEffective == .known(.participants) } ?? false
        let working = directs && thread?.turn != nil && threadAt != nil
        let composer = ThreadComposer(canPost: threadAt != nil, sendOrQueue: working, canInterrupt: working, refused: refusals[id])
        return ThreadScreen(
            id: id, head: head, rows: rows, older: (messages.first?.seq ?? 1) > 1, composer: composer, failed: failed[.thread(id)], connection: connection
        )
    }

    private func row(_ message: ChannelMessage, named: (String) -> String, agents: Set<String>, now: Date) -> ThreadRow {
        let time = Ago.said(now.timeIntervalSince(message.at))
        switch message.kind {
        case .known(.steps): return .steps(id: message.id, count: message.steps?.count ?? 0, seconds: message.steps?.seconds ?? 0)
        case .known(.note): return .note(id: message.id, text: message.text ?? "")
        case .known(.answer):
            return .answer(id: message.id, author: named(message.author), decision: message.answer?.decision ?? .unknown(""), time: time)
        case .known(.ask):
            guard let ask = message.ask else { break }
            return .ask(ThreadAsk(id: message.id, agent: named(message.author), ask: ask, state: state(of: message.id, ask, named: named), refused: refusals[message.id]))
        default: break
        }
        return .said(id: message.id, author: named(message.author), agent: agents.contains(message.author), text: message.text ?? "", time: time)
    }

    /// An ask answered by an answer message held, though its own change is not heard yet, is answered; `by` is the name of who did.
    private func state(of id: String, _ ask: ChannelMessage.Ask, named: (String) -> String) -> ThreadAsk.State {
        if let withdrawn = ask.withdrawn { return .withdrawn(withdrawn) }
        if let given = ask.answered { return .answered(by: named(given.by), decision: given.decision, message: given.message, answers: given.answers) }
        if let reply = messages.first(where: { $0.answer?.ask == id }), let given = reply.answer {
            return .answered(by: named(reply.author), decision: given.decision, message: given.message, answers: given.answers)
        }
        return answering[id].map { .answering($0) } ?? .open
    }
}
