import AppKit
import SailAPI
import SailLook

/// An inbox item's row: a two-line row (``TwoLineRowCell``, `TwoLineRow.inbox`) with what the item
/// lets the person do.
@MainActor
public enum InboxRow {
    /// On the row, its ask's first answer, the one primary while the row is chosen, or Mark Done
    /// where it offers none: one, so what its actions cover of the row's end while they show is
    /// little. In its menu, the other answers, each way to snooze it of `snoozes` (every way by
    /// default), and Mark Done where the row holds an answer. With no `done`, as for an agent's
    /// question or approval, which is answered in its thread or snoozed, there is no Mark Done, and
    /// a row with no answer offers its snoozes in its menu alone.
    public static func actions(
        answers: [CardButton], snoozes: [Snooze] = Snooze.allCases, answer: @escaping @MainActor (ChatDecision) -> Void, snooze: @escaping @MainActor (Snooze) -> Void,
        done: (@MainActor () -> Void)?
    ) -> [SailList.Action] {
        let answered = answers.enumerated().map { at, button in
            SailList.Action(button.title, onRow: at == 0) { answer(button.decision) }
        }
        let snoozed = snoozes.enumerated().map { at, way in
            SailList.Action(way.title, onRow: false, startsGroup: at == 0 && !answers.isEmpty) { snooze(way) }
        }
        guard let done else { return answered + snoozed }
        let markDone = SailList.Action(markDoneTitle, onRow: answers.isEmpty, startsGroup: !answers.isEmpty) { done() }
        return answers.isEmpty ? [markDone] + snoozed : answered + snoozed + [markDone]
    }

    public static let markDoneTitle = "Mark Done"
}

/// The words of the person's inbox, each once: its row in the sidebar, its screen's heads and what it says in place of rows, and
/// what became of a write of an item.
public enum InboxWords {
    /// The inbox's name, its row's in the sidebar and its first head's, and its row's icon.
    public static let inbox = "Inbox", icon = LineIcon.inbox
    /// The head over the items snoozed.
    public static let snoozed = "Snoozed"
    /// An item's channel as its row names it while the person's channels do not hold it yet.
    public static let someChannel = "a channel"
    /// The inbox with no item in it, and what comes to it.
    public static let empty = "Nothing needs you", emptyBody = "An agent’s question, a review, a task that waits on you or a mention of you shows here."
    /// The inbox's first read failed; a later read failed while its items are held.
    public static let failed = "Sail can’t read the inbox", readFailed = "The inbox could not be read."
    /// The row at the items' end that reads the next page, as a board's column says it.
    public static let showMore = BoardWords.showMore
    /// A write to an item whose answer never came, as a card's says it.
    public static let notConfirmed = BoardWords.notConfirmed, notKnown = "Not known whether the item changed."

    /// How many items are open, as VoiceOver hears the inbox's row.
    public static func open(_ count: Int) -> String {
        "\(count) open"
    }
}
