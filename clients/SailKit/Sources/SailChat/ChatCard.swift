import SailAPI
import SailDesign

extension CardButton {
    /// The buttons a card of a `type` request offers: a permission's Allow, Always Allow where
    /// `always` (the harness offers it), and Don't Allow; a question's Answer; a plan's Approve and
    /// Keep Planning. The lead answer is the ink primary, never flare: a thread holds many cards.
    public static func offered(_ type: AskRequestType, always: Bool) -> [CardButton] {
        switch type {
        case .permission:
            let kept = always ? [CardButton(title: ChatWords.alwaysAllow, kind: .secondary, decision: .allowAlways, trailing: false)] : []
            return [CardButton(title: ChatWords.allow, kind: .inkPrimary, decision: .allow, trailing: false)] + kept + [CardButton(title: ChatWords.dontAllow, kind: .quiet, decision: .deny, trailing: true)]
        case .question: return [CardButton(title: ChatWords.answer, kind: .inkPrimary, decision: .answer, trailing: true)]
        case .plan: return [CardButton(title: ChatWords.approve, kind: .inkPrimary, decision: .allow, trailing: false), CardButton(title: ChatWords.keepPlanning, kind: .quiet, decision: .deny, trailing: true)]
        }
    }
}
