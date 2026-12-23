import Foundation
import SailAPI
import SailChat
import SailDesign
import SailSession
import SailTouchChat

/// What is happening in a thread, from what the wire says of it and nothing more: the line over its composer (``line(of:)``) and
/// the sheet it opens (``sheet(of:)``). Pure over plain facts, so every state the line can say is a test.
enum ThreadActivity {
    /// What the line is read from. Agents are by their ids; `name` says one as the person reads it.
    struct Facts {
        /// The agent whose turn is open (`thread.turn.agent`).
        var turn: String?
        /// The step its turn is on, one line (`thread.turn.doing`, WIRE.md N1): told only when it changes, never a word at a time.
        var doing: String?
        /// The agents queued behind it, in the order they will run (`thread.queue`).
        var queued: [String] = []
        /// How many of the thread's sub-threads have a turn open (`thread.children_running`).
        var running = 0
        /// The thread is a sub-thread (`parent_thread_id`): the title of the one it was started from, nil where it is not held.
        var parent: Parent?
        /// The sheet has something besides the open turn (agents queued, sub-threads, a computer): a sub-thread's line opens it only
        /// then, as the composer's Stop already stops the turn.
        var more = false
        /// An agent's ask is open (`thread.ask`): its card says it in the conversation.
        var asks = false
        /// The thread is a routine's desk (`thread.routine`), as its line says it.
        var desk: Desk?
        var name: (String) -> String = { $0 }
    }

    struct Parent: Equatable {
        let title: String?
    }

    /// A routine's desk, as its line says it (``RoutineWords/line(of:now:calendar:)``): at rest "Idle · next check at 14:00", else
    /// what its channel's pinned row says of its last run, "Last check failed at 08:30".
    struct Desk: Equatable {
        let said: String
    }

    /// Where the parent's title is not held: the line still says what the thread is.
    static let unknownParent = "its parent thread"

    /// The line over the composer, most important first: a sub-thread says what it was started from; else an agent's open turn,
    /// the step it is on or that it is working, and who is next behind it; else who is next; else how many sub-threads are
    /// working; else, on a routine's desk with no ask open, what its desk says (idle and when it next checks, at rest); else nothing
    /// (no line at all).
    static func line(of facts: Facts) -> ActivityLine? {
        if let parent = facts.parent {
            return ActivityLine(mark: facts.turn == nil ? .steered : .working, lead: "Steered from ", strong: parent.title ?? unknownParent, steered: true, opens: facts.more)
        }
        if let turn = facts.turn {
            let doing = facts.doing.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : " · " + $0 } ?? " is working"
            return ActivityLine(mark: .working, strong: facts.name(turn), trail: doing + next(facts.queued, name: facts.name))
        }
        if let first = facts.queued.first {
            return ActivityLine(mark: .waiting, strong: facts.name(first), trail: " is next")
        }
        if facts.running > 0 {
            return ActivityLine(mark: .working, lead: "\(SubThreadWords.count(facts.running)) working")
        }
        if let desk = facts.desk, !facts.asks {
            return ActivityLine(mark: .idle, lead: desk.said)
        }
        return nil
    }

    /// Who runs after the open turn: " · Codex is next"; " · 2 next" for two or more.
    private static func next(_ queued: [String], name: (String) -> String) -> String {
        switch queued.count {
        case 0: ""
        case 1: " · \(name(queued[0])) is next"
        default: " · \(queued.count) next"
        }
    }

    /// What the sheet is read from: the thread as the store holds it; whether the person may stop its open turn, whether a stop is
    /// on its way and why the server refused the last stop (the composer's); its queue's rows (what the person may do with each queued agent); its sub-threads
    /// held, each with the state its row leads with; whether more are left to read and why the last read failed.
    struct SheetFacts {
        var thread: ChannelThread
        var stops = false
        /// A stop is on its way.
        var stopping = false
        var refused: SailError?
        var queue: [ThreadQueueRow] = []
        var children: [(thread: ChannelThread, status: Status?)] = []
        var moreChildren = false
        var childrenFailed: SailError?
        var name: (String) -> String = { $0 }
        /// A queued message's words as a preview says them (its mentions named), on one line.
        var preview: (String) -> String = { $0 }
    }

    static func sheet(of facts: SheetFacts) -> ActivitySheetFacts {
        let thread = facts.thread, name = facts.name
        let now = thread.turn.map { turn in
            ActivitySheetFacts.Working(
                agent: name(turn.agent), mark: ProgramMark.of(agent: turn.agent), since: turn.since, stops: facts.stops,
                refused: facts.refused.flatMap(ChatWords.refusal), stopping: facts.stopping
            )
        }
        let next = facts.queue.map { row in
            ActivitySheetFacts.Waiting(
                id: row.agent, name: name(row.agent), mark: ProgramMark.of(agent: row.agent),
                words: thread.queue?.first { $0.agent == row.agent }.map { facts.preview($0.textPreview) } ?? "",
                offers: row.offers, underWay: row.underWay, free: row.free, failed: row.failed
            )
        }
        let children = facts.children.map { child, status in
            let working = status?.glyph == .working ? child.turn?.since : nil
            return ActivitySheetFacts.Child(
                id: child.id, title: ThreadWords.title(child.title), glyph: status?.glyph, agent: child.agent.map { name($0.id) }, since: working,
                state: working == nil ? status?.said : nil, deliverable: child.latestArtifact
            )
        }
        return ActivitySheetFacts(
            now: now, next: next, children: children, moreChildren: facts.moreChildren, childrenFailed: facts.childrenFailed.map(\.description),
            computer: computer(of: thread.computer)
        )
    }

    /// A thread's computer in plain words, and how many of its files changed where the server counted any; none where it has no
    /// computer or one of a kind this app does not know.
    static func computer(of computer: ChannelThread.Computer) -> ActivitySheetFacts.Computer? {
        let title: String
        switch computer.kind {
        case .known(.workspace): title = "Cloud computer"
        case .known(.mac): title = "Personal Mac"
        case .known(.none), .unknown: return nil
        }
        let state = switch computer.state {
        case .known(.starting): "Starting"
        case .known(.running): "Running"
        case .known(.stopped): "Stopped"
        case .known(.failed): ThreadWords.couldNotStart
        case .known(.none), .unknown: "Not started"
        }
        return ActivitySheetFacts.Computer(title: title, state: state, changed: computer.changedFiles)
    }

    /// An agent's name: as its channel's members give it, else its program's, else that it is an agent.
    static func agentName(_ id: String, member: String?) -> String {
        member ?? ProgramMark.of(agent: id)?.said ?? "An agent"
    }
}

extension ThreadActivity.Desk {
    /// `routine`'s line as of `now`, read by `calendar`.
    init(of routine: ChannelThread.Desk, now: Date, calendar: Calendar) {
        said = RoutineWords.line(of: routine, now: now, calendar: calendar)
    }
}
