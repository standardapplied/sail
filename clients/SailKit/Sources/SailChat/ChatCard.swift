import SailAPI
import SailDesign

/// One button at a card's foot: its words, how much it weighs, the decision it gives, and the
/// side it stands on. The one thing to do leads in the primary; saying no is quiet, at the end.
public struct CardButton: Equatable, Sendable {
    public let title: String
    public let kind: ButtonKind
    public let decision: ChatDecision
    public let trailing: Bool
}

/// What a press on a card's button does: an answer sent as it stands, or a denial that takes the
/// composer's words with it.
public enum CardPress: Equatable, Sendable {
    case answer(ChatAnswer)
    case deny
}

extension ChatModel.Request {
    /// The buttons its card offers: a permission's Allow, Always Allow where the harness offers
    /// it, and Don't Allow; a question's Answer; a plan's Approve and Keep Planning.
    public var buttons: [CardButton] {
        switch asked {
        case .permission:
            let always = offersAlways ? [CardButton(title: ChatWords.alwaysAllow, kind: .secondary, decision: .allowAlways, trailing: false)] : []
            return [CardButton(title: ChatWords.allow, kind: .primary, decision: .allow, trailing: false)] + always + [CardButton(title: ChatWords.dontAllow, kind: .quiet, decision: .deny, trailing: true)]
        case .question: return [CardButton(title: ChatWords.answer, kind: .primary, decision: .answer, trailing: true)]
        case .plan: return [CardButton(title: ChatWords.approve, kind: .primary, decision: .allow, trailing: false), CardButton(title: ChatWords.keepPlanning, kind: .quiet, decision: .deny, trailing: true)]
        case .unreadable: return []
        }
    }

    /// Whether `button` takes a press now: none while an answer is being sent; Answer only once
    /// every question has one in `draft`.
    public func offers(_ button: CardButton, draft: QuestionDraft?) -> Bool {
        guard closed == nil, sending == nil else { return false }
        guard button.decision == .answer, case let .question(question) = asked else { return true }
        return (draft ?? QuestionDraft()).answer(question) != nil
    }
}

extension ChatConversation {
    /// What pressing the button of `decision` on `request`'s card does; nothing while its answer
    /// is being sent, or while a question has no answer yet.
    public func press(_ decision: ChatDecision, on request: ChatModel.Request) -> CardPress? {
        guard request.sending == nil, let id = request.id else { return nil }
        switch decision {
        case .allow: return .answer(.allow)
        case .allowAlways: return .answer(.allowAlways)
        case .deny: return .deny
        case .answer:
            guard case let .question(question) = request.asked else { return nil }
            return drafts[id]?.answer(question).map(CardPress.answer)
        }
    }
}
