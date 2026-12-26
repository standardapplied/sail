import Foundation
import SailAPI
import SailChat
import SailDesign

/// What the open thread's pane draws: its header and the state it says, nil until the thread is read; who is in it; its lines, oldest first, each
/// as its component's facts; whether older messages are left to read; the newest message held, which reading to the end marks read;
/// what its composer offers, and over it the agents that wait behind the open turn, in the order they will run; the failure of the
/// last read of it; the connection; the computer its owner's Terminal and Files are in, for its owner alone; and, on a routine's desk,
/// the quiet checks since its newest loud run in words, which stand at the tail of its lines (WIRE.md 4zh, O1).
public struct ThreadScreen: Equatable, Sendable {
    public let id: String
    public let head: ThreadHeaderFacts?
    public let members: ThreadMembers?
    public let state: ThreadState
    public let lines: [ThreadLine]
    public let older: Bool
    public let newest: Int?
    public let composer: ThreadComposer
    public let queue: [ThreadQueueRow]
    public let failed: SailError?
    public let connection: SessionStore.Connection
    public let computer: ThreadComputerFacts?
    public let quiet: String?
    /// It holds a note that the person's own sign-in of a harness ended, in a thread of theirs a sign-in can be made for: the agents'
    /// list is needed (``SessionStore/watchCompanyAgents()``) to say whether they are signed out still, which alone offers Sign in.
    public let asksSignIn: Bool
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
    /// Why its owner's last stop or delete of it did nothing, in the server's words, while it stands as it did then.
    public let ended: String?

    public init(state: State, start: CommandOutcome? = nil, ended: String? = nil) {
        self.state = state
        self.start = start
        self.ended = ended
    }
}

/// A line of the conversation: what it is of, by which the pane keeps its view and acts on it, and what its component draws; that
/// it is a comment, a person's message the thread's agents were not given (`message.directed` false), which its row says after
/// its author's name; and the members its words name by their ids (``MentionTokens``), each id's name as the channel has it now.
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
        /// The sub-threads the thread's agent started one after another, by the id of the first one's note.
        case spawned(String)
    }

    public enum Facts: Equatable, Sendable {
        case message(MessageFacts)
        case ask(AskFacts)
        case spawned(SpawnFacts)
    }

    public let key: Key
    public let facts: Facts
    public let comment: Bool
    public let names: [String: String]
    /// The start of the calendar day this line opens, where it is the first of its day in the thread: a screen draws that day's
    /// name (``ThreadWords/day(_:now:calendar:)``) over it. Nil for every other line.
    public let day: Date?
    /// The divider a note of a routine's wake may be drawn as in place of its quiet line (its facts' words are the note's text,
    /// as before); nil on every other line.
    public let divider: WakeDivider?
    /// The harness the person may sign in to again from this line: on the note that a turn of their own thread closed on their sign-in
    /// of it having ended (``ChannelMessage/SignedOut``), the thread's turns running on its owner's sign-in, while the agents' list
    /// says they are signed out of it still. Nil on every other line; on that note in a thread of someone else's, whose owner alone
    /// can mend it, or on a Mac's; and once the person is signed in, or the list cannot say.
    public let signIn: String?
    /// The things the message refers to (``ChannelMessage/refs``), in the order sent, each with what the store holds of it; empty on
    /// every other line.
    public let refs: [ThreadRef]

    public init(
        key: Key, facts: Facts, comment: Bool = false, names: [String: String] = [:], day: Date? = nil, divider: WakeDivider? = nil, signIn: String? = nil,
        refs: [ThreadRef] = []
    ) {
        self.key = key
        self.facts = facts
        self.comment = comment
        self.names = names
        self.day = day
        self.divider = divider
        self.signIn = signIn
        self.refs = refs
    }

    /// The days `days` (each line's own, nil for a line that has none: the unread divider and the agent's open turn, which stay as
    /// they are) say the lines begin: the first line of each run of one day, in `calendar`, carries that day's start. A line's mark
    /// is a function of its own day and the dated line before it alone, so a screen with the divider and one without agree on every
    /// other line.
    public static func marked(_ lines: [ThreadLine], days: [Date?], calendar: Calendar) -> [ThreadLine] {
        precondition(lines.count == days.count, "a day for each line")
        var last: Date?
        var interval: (start: Date, end: Date)?
        return zip(lines, days).map { line, date in
            guard let date else { return line }
            // Lines run in time, so the day just found holds most of the next: its bounds are asked of the calendar once.
            let start: Date
            if let interval, date >= interval.start, date < interval.end {
                start = interval.start
            } else if let found = calendar.dateInterval(of: .day, for: date) {
                (start, interval) = (found.start, (found.start, found.end))
            } else {
                start = calendar.startOfDay(for: date)
            }
            defer { last = start }
            guard start != last else { return line }
            return ThreadLine(key: line.key, facts: line.facts, comment: line.comment, names: line.names, day: start, divider: line.divider, signIn: line.signIn, refs: line.refs)
        }
    }
}

/// What the composer offers: posting at all, and answering an ask, once the thread's read has answered; Send or Queue, while the
/// agent's turn is open and the person may direct it (MODEL.md, threads rule 3); stopping the turn; the server's refusal of the
/// last stop; and that the thread has an agent the person may not direct, so their reply is a comment; and that a stop is on its
/// way, which is asked no second time.
public struct ThreadComposer: Equatable, Sendable {
    public let canPost: Bool
    public let sendOrQueue: Bool
    public let canInterrupt: Bool
    public let refused: SailError?
    public let commentsOnly: Bool
    public var stopping = false
}

extension SessionStore {
    /// The open thread's posts not answered yet, or not taken.
    public var outgoing: [Outgoing] {
        pending.filter { if case let .thread(id, _) = $0.into { id == openThread } else { false } }
    }

    /// The open thread's screen, its times said as of `now` by `ago` (the Mac's "12 min ago"; the phone's shorter "12 min"); nil
    /// while no thread is open.
    public func threadScreen(now: Date, calendar: Calendar = .current, ago: (Double) -> String = Ago.said) -> ThreadScreen? {
        guard let id = openThread else { return nil }
        let me = me?.person.id
        let named = named(in: thread?.channelID)
        let head = thread.map { ThreadHeaderFacts(title: ThreadWords.title($0.title), restricted: $0.visibility == .known(.restricted), parts: ThreadPart.offered(owner: $0.owner == me)) }
        let directs = thread.map { $0.directed(by: me, agent: $0.agent) } ?? false
        let working = directs && thread?.turn != nil && writable
        let commentsOnly = thread?.agent != nil && !directs
        return ThreadScreen(
            id: id, head: head, members: thread.map { members(of: $0, me: me, named: named) }, state: thread.map { state(of: $0, named: named) } ?? .quiet, lines: days(of: lines(me: me, named: named, now: now, calendar: calendar, ago: ago), now: now, calendar: calendar),
            older: (messages.first?.seq ?? 1) > 1, newest: messages.last?.seq,
            composer: ThreadComposer(canPost: writable, sendOrQueue: working, canInterrupt: working, refused: refusals[id], commentsOnly: commentsOnly, stopping: interrupting.contains(id)),
            queue: thread.map { queue(of: $0, me: me, named: named) } ?? [], failed: failed[.thread(id)],
            connection: connection, computer: thread.flatMap { computer(of: $0, me: me) },
            quiet: thread?.routine?.quietBefore.map { RoutineWords.quiet($0, now: now, calendar: calendar) },
            asksSignIn: signsIn(me: me) && messages.contains { $0.signedOut != nil }
        )
    }

    /// The agents that wait behind `thread`'s open turn, each as its row says it: its name and the start of the message it will
    /// answer, that message's mentions named. A person who may direct it is offered its removal, and its run now where they may
    /// also direct the agent whose turn is open, which a run now stops (WIRE.md section 4s, K1c); anyone else nothing. While a
    /// write of it is under way, or the thread takes no writes, nothing can be pressed; one that failed is said under it.
    private func queue(of thread: ChannelThread, me: String?, named: (String) -> String) -> [ThreadQueueRow] {
        let agents = thread.agents ?? thread.agent.map { [$0] } ?? []
        let directs = { (id: String) in thread.directed(by: me, agent: agents.first { $0.id == id }) }
        let stops = thread.turn.map { directs($0.agent) } ?? true
        return (thread.queue ?? []).enumerated().map { index, queued in
            let name = named(queued.agent), write = queueWrites[QueueWrite.Key(thread: thread.id, agent: queued.agent)]
            let words = TwoLineRow.oneLine(preview(queued.textPreview, in: thread.channelID))
            let offers: [QueueOffer] = directs(queued.agent) ? (stops ? [.runNow, .remove] : [.remove]) : []
            let failed = write.flatMap { write in write.failed.map { write.mayBeTaken ? ThreadWords.notKnown(write.offer, name) : Self.refused($0) } }
            return ThreadQueueRow(
                agent: queued.agent, words: ThreadWords.queued(name, first: index == 0, answering: words), offers: offers,
                underWay: write.flatMap { $0.failed == nil ? $0.offer : nil }, free: writable, failed: failed
            )
        }
    }

    /// Who is in `thread`, held open or not, as its screen says it (``ThreadScreen/members``): read from the thread and its channel's
    /// members alone, never its lines.
    public func members(of thread: ChannelThread) -> ThreadMembers {
        members(of: thread, me: me?.person.id, named: named(in: thread.channelID))
    }

    /// A member as the threads of `channel` name them: by the channel's members, the person by their own name, else someone.
    private func named(in channel: String?) -> (String) -> String {
        let me = me?.person
        return { [self] member in
            channel.flatMap { name(of: member, in: $0) } ?? (member == me?.id ? me?.name : nil) ?? Self.someone
        }
    }

    /// Who is in `thread`: its participants, the person reading first and the rest by name, each said to direct or to comment while
    /// an agent takes part (its owner directs, and everyone where the agent's direction in force is its participants'); then its
    /// agents as the channel's members name them, the one whose turn is open working, the first of its queue next and the rest
    /// of it queued. Its agents are `thread.agents`, which the server sends whenever one takes part; an older server's thread
    /// with one agent names it in `thread.agent` alone.
    private func members(of thread: ChannelThread, me: String?, named: (String) -> String) -> ThreadMembers {
        let agents = thread.agents ?? thread.agent.map { [$0] } ?? []
        let everyone = thread.agent?.directEffective == .known(.participants)
        let directs = { (id: String) -> Bool? in agents.isEmpty ? nil : id == thread.owner || everyone }
        let others = thread.participants.filter { $0 != me }.map { (id: $0, name: named($0)) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let people = thread.participants.filter { $0 == me }.map { ThreadMembers.Person(id: $0, name: named($0), you: true, directs: directs($0)) }
            + others.map { ThreadMembers.Person(id: $0.id, name: $0.name, directs: directs($0.id)) }
        let waiting = (thread.queue ?? []).map(\.agent)
        return ThreadMembers(people: people, agents: agents.map { agent in
            let state: ThreadMembers.Agent.State? = if thread.turn?.agent == agent.id {
                .working
            } else if let place = waiting.firstIndex(of: agent.id) {
                place == 0 ? .next : .queued
            } else {
                nil
            }
            return ThreadMembers.Agent(id: agent.id, name: named(agent.id), state: state)
        })
    }

    /// Thread `id`'s computer as its owner's pages say it (where it stands, why it failed, their start of it, why their stop or delete
    /// did nothing), read from the thread wherever the store holds it, with no screen laid out; nil for anyone but its owner, a thread
    /// not held, or a computer this app does not know. Why it failed, and why an end did nothing, are known only while it is the open
    /// thread (``readWhy()``, ``readWhyEnded(_:of:)``).
    public func computerFacts(of id: String) -> ThreadComputerFacts? {
        held(thread: id).flatMap { computer(of: $0, me: me?.person.id) }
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
        let ended = whyEnded.flatMap { (why: EndedWhy) -> String? in why.holds(for: thread.id, computer) ? why.reason : nil }
        return ThreadComputerFacts(state: state, start: start, ended: ended)
    }

    /// The open thread's line of what its agent has said so far in its open turn, alone, as ``threadScreen(now:)`` says it: none
    /// while it has said nothing. Its words change every frame, and nothing else needs drawing again for them.
    public func speakingLine() -> ThreadLine? {
        guard let spoken, !spoken.text.isEmpty, let agent = thread?.turn?.agent else { return nil }
        let named = thread.flatMap { name(of: agent, in: $0.channelID) } ?? Self.someone
        let asked = askIDs
        let last = messages.reduce(nil as String?) { said, message in self.said(after: message, said, asked: asked) }
        return ThreadLine(key: .speaking, facts: .message(.speaking(by: named, text: spoken.text, grouped: last == agent)), names: names(in: spoken.text, of: thread?.channelID))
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
    /// said on its ask's card, or none, draws nothing and leaves what stood before it. A comment is its author's apart
    /// (``voice(of:)``): it groups under a comment of theirs and never under a message the agents were given, nor one under it,
    /// so the line that says it is a comment always stands over it.
    private func said(after message: ChannelMessage, _ said: String?, asked: Set<String>) -> String? {
        switch message.kind {
        case .known(.ask) where message.ask != nil, .known(.steps), .known(.note): nil
        case .known(.answer): message.answer.map { asked.contains($0.ask) } == false ? nil : self.said(before: message, said)
        default: Self.voice(of: message)
        }
    }

    /// Who speaks in `message`, as messages group by: its author, a comment of theirs apart from what the agents were given.
    private static func voice(of message: ChannelMessage) -> String {
        message.isComment ? message.author + "\u{0}comment" : message.author
    }

    /// The members `text` names by their ids, each id's name as `channel`'s members have it now: what a line's row shows for
    /// each token; an id that is no member's has no name, and its token is shown as typed.
    private func names(in text: String, of channel: String?) -> [String: String] {
        guard text.contains("<@"), let channel, let members = members[channel] else { return [:] }
        return MentionTokens.ids(in: text).reduce(into: [:]) { names, id in
            names[id] = members.first { $0.id == id }?.name
        }
    }

    /// `lines` with the first of each day marked: a message's line is of the day it was said, a line of the person's own post of
    /// `now`'s; the unread divider and the agent's open turn (``SessionStore/speakingLine()`` alone, which the line must equal) none.
    /// Lines and messages run in one order, so each line's message is found by walking on, not by a table.
    private func days(of lines: [ThreadLine], now: Date, calendar: Calendar) -> [ThreadLine] {
        var next = messages.startIndex
        let days: [Date?] = lines.map { line in
            switch line.key {
            case let .message(id), let .spawned(id):
                guard let found = messages[next...].firstIndex(where: { $0.id == id }) else { return nil }
                next = found
                return messages[found].at
            case .mine: return now
            case .speaking, .new: return nil
            }
        }
        return ThreadLine.marked(lines, days: days, calendar: calendar)
    }

    private func lines(me: String?, named: (String) -> String, now: Date, calendar: Calendar, ago: (Double) -> String) -> [ThreadLine] {
        let agents = Set((thread.flatMap { members[$0.channelID] } ?? []).filter { $0.kind == .known(.agent) }.map(\.id) + [thread?.agent?.id].compactMap(\.self))
        let asked = askIDs
        let channel = thread?.channelID
        var lines: [ThreadLine] = [], said: String?
        func add(
            _ key: ThreadLine.Key, _ facts: MessageFacts, comment: Bool = false, names text: String? = nil, divider: WakeDivider? = nil, signIn: String? = nil,
            refs: [MessageRef]? = nil
        ) {
            lines.append(ThreadLine(
                key: key, facts: .message(facts), comment: comment, names: text.map { names(in: $0, of: channel) } ?? [:], divider: divider, signIn: signIn,
                refs: (refs ?? []).map { ThreadRef($0, artifact: $0.kind == .known(.artifact) ? artifact($0.id) : nil) }
            ))
        }
        let owns = signsIn(me: me)
        for message in messages {
            if message.seq == unreadFrom { add(.new, .new) }
            let key = ThreadLine.Key.message(message.id), author = message.author, text = message.text ?? ""
            let grouped = self.said(before: message, said) == Self.voice(of: message)
            said = self.said(after: message, said, asked: asked)
            if message.kind == .known(.ask), let ask = message.ask {
                lines.append(ThreadLine(key: key, facts: .ask(self.ask(message, ask, me: me, named: named))))
                continue
            }
            switch message.kind {
            case .known(.steps): add(key, .steps(folded(message)))
            case .known(.note): add(key, .line(text), divider: message.woke.map { woke in
                WakeDivider(woke, text: text, quiet: woke.quietBefore.map { RoutineWords.quiet($0, now: now, calendar: calendar) })
            }, signIn: message.signedOut.flatMap { owns && signedOut(of: $0.agent) ? $0.agent : nil })
            case .known(.answer):
                guard let given = message.answer, !asked.contains(given.ask) else { continue }
                add(key, .line(ThreadWords.answered(by: named(author), given.decision, plan: false, message: given.message, answers: given.answers)))
            case _ where author == me:
                add(key, .mine(by: named(author), at: ago(now.timeIntervalSince(message.at)), text: text, sending: .sent, grouped: grouped), comment: message.isComment, names: text, refs: message.refs)
            default:
                let by = MessageFacts.Author(named(author), agent: agents.contains(author))
                add(key, .said(by: by, at: ago(now.timeIntervalSince(message.at)), text: text, grouped: grouped), comment: message.isComment, names: text, refs: message.refs)
            }
        }
        if let speaking = speakingLine() {
            lines.append(speaking)
            said = nil
        }
        for post in outgoing {
            let sending: MessageFacts.Sending = post.failed.map { post.mayBeTaken ? .unconfirmed : .failed(Self.refused($0)) } ?? .pending
            let mine = MessageFacts.mine(by: me.map(named) ?? Self.someone, at: ago((uptime() - post.sent) / .seconds(1)), text: post.text, sending: sending, grouped: me != nil && said == me)
            add(.mine(post.clientID), mine, names: post.text, refs: post.refs.isEmpty ? nil : post.refs)
            said = me
        }
        return spawnBlocks(in: lines, me: me, now: now)
    }

    /// Whether a note of the thread open may offer the person a sign-in: it is theirs (its turns run on its owner's sign-in), and its
    /// computer is not a Mac, where the server makes no sign-in and says so (WIRE.md 4u, "sign in locally on your Mac"). A thread run
    /// by a remote runner, which the server refuses too, is not told apart by anything the thread says.
    private func signsIn(me: String?) -> Bool {
        guard let me, let thread, thread.owner == me else { return false }
        return thread.computer.kind != .known(.mac)
    }

    /// Whether the agents' list says the person is signed out of `harness` now: never where it is not read, or cannot say (`null`).
    private func signedOut(of harness: String) -> Bool {
        companyAgents?.list?.agents.first { $0.harness == harness }?.signedIn == false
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
        let approval = ask.approval.flatMap { ApprovalFacts($0, channel: thread?.channelID, options: ask.options) }
        return AskFacts(
            about: about, body: body, buttons: buttons, state: state, refused: refusals[message.id].flatMap(ChatWords.refusal), answerable: writable, approval: approval
        )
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

extension ChannelThread {
    /// Whether `person` directs `agent` in this thread (WIRE.md section 4, "Agents"): they own the thread, or the agent's
    /// direction in force is its participants'. Anyone else's reply is a comment, and they are offered nothing that acts on it.
    func directed(by person: String?, agent: Agent?) -> Bool {
        owner == person || agent?.directEffective == .known(.participants)
    }
}
