import SailAPI
import SailDesign
import SailSession

/// What an item asks that its row settles itself (WIRE.md 4v): a company agent's ask for leave its row can say whole (the thread's
/// card's facts, ``ApprovalFacts``), or a company agent the server paused. Its row says it in the question's words, who asks and
/// where, and what is asked, and offers the answers the thread's card offers; anything else is answered in its thread.
public struct InboxAsk: Equatable, Sendable {
    public enum Asks: Equatable, Sendable {
        /// Leave to post or to start threads, as the thread's card says it.
        case approval(ApprovalFacts)
        /// To resume the company agent the server paused, its routine.
        case paused(routine: String)
    }

    public let asks: Asks
    /// The row's title: the card's question ("Post in # sales?", "Start 3 sub-threads?"), or "Eng Lead is paused".
    public let question: String
    /// Who asks and where: the agent (none where the question names it), then the thread it asks in, or the thread's channel where
    /// the thread is the agent's own (named as it is).
    public let byline: String
    /// What is asked: the post's words in quotes, the threads' titles, or why the agent was paused.
    public let words: String

    /// What `item` asks in `channel` (its channel's name) that its row settles; nil for any other item, which its thread answers.
    public init?(_ item: InboxItem, channel: String) {
        let agent: String?, named: Bool
        switch item.kind {
        case .known(.approval):
            guard let approval = item.approval, let facts = ApprovalFacts(approval, channel: item.channelID, options: item.options ?? []) else { return nil }
            asks = .approval(facts)
            question = facts.question
            words = switch facts.asks {
            case let .post(text): InboxWords.quoted(text)
            case let .plan(planned): planned.map(\.title).joined(separator: ", ")
            }
            (agent, named) = (approval.routineName, false)
        case .known(.agentPaused):
            guard let paused = item.paused else { return nil }
            let name = paused.routineName ?? item.threadTitle ?? ""
            guard !name.isEmpty else { return nil }
            asks = .paused(routine: paused.routineID)
            question = InboxWords.paused(name)
            words = InboxWords.failed(paused.failures, reason: paused.reason) ?? TwoLineRow.oneLine(item.text)
            (agent, named) = (name, true)
        default:
            return nil
        }
        let thread = item.threadTitle.map(TwoLineRow.oneLine) ?? ""
        let place = thread.isEmpty || thread == agent ? ApprovalWords.channel(channel) : thread
        let who = named ? nil : agent.flatMap { $0.isEmpty ? nil : $0 }
        byline = [who, place].compactMap(\.self).joined(separator: " · ")
    }

    /// What the row offers, side by side and under its ⋯: for a post, Approve and send and Edit first, then Deny and the standing grant
    /// where the card offers it; for a plan, Start and Not now; for a paused agent, Resume.
    public var actions: InboxAskActions {
        switch asks {
        case let .approval(facts):
            let allow = InboxAskAction(title: facts.allow, does: .answer(.allow), primary: true)
            let deny = InboxAskAction(title: facts.deny, does: .answer(.deny(nil)))
            guard case let .post(text) = facts.asks else { return InboxAskActions(main: [allow, deny], more: []) }
            let always = facts.alwaysAllow.map { InboxAskAction(title: $0, does: .answer(.allowAlways)) }
            return InboxAskActions(main: [allow, InboxAskAction(title: ApprovalWords.editFirst, does: .edit(text))], more: [deny] + (always.map { [$0] } ?? []))
        case .paused:
            return InboxAskActions(main: [InboxAskAction(title: InboxWords.resume, does: .resume, primary: true)], more: [])
        }
    }
}

/// The actions a row of an ``InboxAsk`` offers: those side by side, the primary first, and those under its ⋯.
public struct InboxAskActions: Equatable, Sendable {
    public let main: [InboxAskAction]
    public let more: [InboxAskAction]
}

/// One action of a row of an ``InboxAsk``: its words, what it does, and whether it is the one to do.
public struct InboxAskAction: Equatable, Sendable, Identifiable {
    public enum Does: Equatable, Sendable {
        /// Answers the ask, as its card in its thread would.
        case answer(ChatAnswer)
        /// Opens the post's words, `draft`, to edit before it is allowed (Edit first).
        case edit(String)
        /// Resumes the paused agent.
        case resume
    }

    public let title: String
    public let does: Does
    public var primary = false

    public var id: String {
        title
    }

    /// Whether `write`, under way on its item, is this action's: its answer's decision, or a resume.
    public func sends(_ write: InboxWrite.Kind?) -> Bool {
        switch (does, write) {
        case let (.answer(answer), .answer(sent, _, _, _)?): answer == sent
        case (.edit, .answer(.allowEdited, _, _, _)?), (.resume, .resume?): true
        default: false
        }
    }
}
