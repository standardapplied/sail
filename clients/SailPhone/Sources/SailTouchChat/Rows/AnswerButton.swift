import SailChat
import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// What an answer's button says while it is on its way, the work in an "-ing" word: Allowing, Denying, Sending. Every answer an ask's
/// card in a thread and a row of the Inbox offer has its own; one this does not know says it is sending.
public enum AnswerWords {
    static let busy: [String: String] = [
        ChatWords.allow: "Allowing", ChatWords.alwaysAllow: "Allowing", ChatWords.dontAllow: "Denying",
        ChatWords.answer: "Sending", ChatWords.approve: "Approving", ChatWords.keepPlanning: "Sending",
        ApprovalWords.approveAndSend: "Sending", ApprovalWords.editFirst: "Sending", ApprovalWords.deny: "Denying",
        ApprovalWords.start: "Starting", ApprovalWords.notNow: "Declining",
        InboxWords.resume: "Resuming", InboxWords.markDone: "Marking done", InboxWords.reopen: "Reopening", InboxWords.snooze: "Snoozing",
    ]

    /// The words of `title`'s button while what it sent is on its way.
    public static func busy(_ title: String) -> String {
        if let words = busy[title] { return words }
        return title.hasPrefix(ChatWords.alwaysAllow) ? "Allowing" : "Sending"
    }
}

/// One answer to an ask, as the ask's card in a thread and its row in the Inbox draw it: a card's button, the one to do in ink and
/// the rest outlined (``CardButtonStyle``). While the answer it sent is on its way it is busy in place (``BusyLabel``), its spinner
/// before its "-ing" word (``AnswerWords``) at the width it had. Whether it may be pressed is its caller's: every answer of an ask is
/// off while one of them is on its way, and on again once the server refused it.
public struct AnswerButton: View {
    let title: String
    let primary: Bool
    let sending: Bool
    let fills: Bool
    let action: () -> Void
    @Environment(\.look) private var look

    /// `fills`: as wide as it is offered, as the card's answers share its width; else as wide as its words.
    public init(_ title: String, primary: Bool, sending: Bool, fills: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.primary = primary
        self.sending = sending
        self.fills = fills
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            BusyLabel(title, busy: sending, saying: AnswerWords.busy(title))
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
