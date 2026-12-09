import AppKit
import SailAPI
import SailLook

/// An inbox item's row: a two-line row (``TwoLineRowCell``, `TwoLineRow.inbox`) with what the item
/// lets the person do.
@MainActor
public enum InboxRow {
    /// On the row, its ask's first answer, the one primary while the row is chosen, or Mark Done
    /// where it offers none: one, so what its actions cover of the row's end while they show is
    /// little. In its menu, the other answers, each way to snooze it, and Mark Done where the row
    /// holds an answer.
    public static func actions(
        answers: [CardButton], answer: @escaping @MainActor (ChatDecision) -> Void, snooze: @escaping @MainActor (Snooze) -> Void, done: @escaping @MainActor () -> Void
    ) -> [SailList.Action] {
        let answered = answers.enumerated().map { at, button in
            SailList.Action(button.title, onRow: at == 0) { answer(button.decision) }
        }
        let snoozes = Snooze.allCases.enumerated().map { at, way in
            SailList.Action(way.title, onRow: false, startsGroup: at == 0 && !answers.isEmpty) { snooze(way) }
        }
        let markDone = SailList.Action(markDoneTitle, onRow: answers.isEmpty, startsGroup: !answers.isEmpty) { done() }
        return answers.isEmpty ? [markDone] + snoozes : answered + snoozes + [markDone]
    }

    public static let markDoneTitle = "Mark Done"
}
