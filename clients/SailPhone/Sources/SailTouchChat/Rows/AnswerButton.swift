import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// What an answer's button says while it is on its way, the work in an "-ing" word, by what it does, never by its words: an ask's
/// answer its card's (``CardButton/busy``); a company agent's ask for leave by what it asks (Sending a post, Starting threads, Denying
/// or Declining them); an Inbox act by the act.
public enum AnswerWords {
    static let sending = ChatWords.sending, resuming = "Resuming"
    public static let snoozing = "Snoozing"

    /// An answer of `decision` to a company agent's ask for leave of `asks`.
    public static func busy(_ decision: ChatDecision, asks: ApprovalFacts.Asks) -> String {
        switch (decision, asks) {
        case (.allowAlways, _): CardButton.busy(.allowAlways)
        case (.allow, .post), (.answer, _): sending
        case (.allow, .plan): "Starting"
        case (.deny, .post): "Denying"
        case (.deny, .plan): "Declining"
        }
    }

    /// An action of an Inbox row that settles what its item asks (`asks`).
    public static func busy(_ does: InboxAskAction.Does, asks: InboxAsk.Asks) -> String {
        switch (does, asks) {
        case (.resume, _): resuming
        case (.edit, _): sending
        case let (.answer(answer), .approval(facts)): busy(decision(of: answer), asks: facts.asks)
        case let (.answer(answer), .paused): CardButton.busy(decision(of: answer))
        }
    }

    /// An act of an Inbox row: Marking done, Reopening, Snoozing.
    public static func busy(_ act: InboxAct) -> String {
        switch act {
        case .done: "Marking done"
        case .reopen: "Reopening"
        case .snooze: snoozing
        }
    }

    private static func decision(of answer: ChatAnswer) -> ChatDecision {
        switch answer {
        case .allow, .allowEdited: .allow
        case .allowAlways: .allowAlways
        case .deny: .deny
        case .answer: .answer
        }
    }
}

/// One answer to an ask, as the ask's card in a thread and its row in the Inbox draw it: a card's button, the one to do in ink and
/// the rest outlined (``CardButtonStyle``). While the answer it sent is on its way it is busy in place (``BusyLabel``), its spinner
/// before its "-ing" word (``AnswerWords``) at the width it had. Whether it may be pressed is its caller's: every answer of an ask is
/// off while one of them is on its way, and on again once the server refused it.
public struct AnswerButton: View {
    let title: String
    let busy: String
    let primary: Bool
    let sending: Bool
    let fills: Bool
    let action: () -> Void
    @Environment(\.look) private var look

    /// `busy`: its words while what it sent is on its way (``AnswerWords``). `fills`: as wide as it is offered, as the card's answers
    /// share its width; else as wide as its words.
    public init(_ title: String, busy: String, primary: Bool, sending: Bool, fills: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.busy = busy
        self.primary = primary
        self.sending = sending
        self.fills = fills
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            BusyLabel(title, busy: sending, saying: busy)
                .frame(maxWidth: fills ? .infinity : nil)
        }
        .buttonStyle(CardButtonStyle(kind: primary ? .primary : .quiet, look: look, outlined: !primary))
    }
}

/// The ⋯ that holds an ask's answers that do not stand side by side, a finger's square: edged where it stands among a card's
/// answers. While one of the answers it holds is on its way, the spinner stands in its place (``TouchBusyMark``).
public struct MoreAnswersLabel: View {
    let busy: Bool
    let edged: Bool
    @Environment(\.look) private var look

    public init(busy: Bool, edged: Bool) {
        self.busy = busy
        self.edged = edged
    }

    public var body: some View {
        ZStack {
            if busy {
                TouchBusyMark(side: ButtonSize.mark) { dots }
            } else {
                dots
            }
        }
        .frame(width: Look.Size.bar, height: Look.Size.bar)
        .overlay {
            if edged { RoundedRectangle(cornerRadius: Look.Corner.box).stroke(Color(look.separatorStrong), lineWidth: Look.hairline) }
        }
        .contentShape(Rectangle())
    }

    private var dots: some View {
        Image(systemName: "ellipsis")
            .sailSymbol(.l, weight: .semibold)
            .foregroundStyle(Color(edged ? look.text : look.textSecondary))
    }
}
