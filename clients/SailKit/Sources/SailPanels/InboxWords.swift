import SailDesign

/// The words of the person's inbox, each once: its destination's name and icon, its side panel's heads and what it says in place
/// of rows, what the main surface says while no item is open, and what became of a write of an item.
public enum InboxWords {
    /// The inbox's name, its destination's and its side panel's title, and its icon where the jump field lists it.
    public static let inbox = "Inbox", icon = LineIcon.inbox
    /// The lists the switch chooses between (DESIGN-SYSTEM.md section 4), and the heads on the Open list.
    public static let open = "Open", snoozed = "Snoozed", done = "Done", needsYou = "Needs you", forReview = "For review"
    /// The Snoozed and Done lists with no item on them, and what comes to each.
    public static let noneSnoozed = "Nothing snoozed", noneSnoozedBody = "An item snoozed waits here until its time or the next reply in its thread."
    public static let noneDone = "Nothing marked done", noneDoneBody = "An item marked done stays here for 30 days, to reopen."
    /// An item's channel as its row names it while the person's channels do not hold it yet.
    public static let someChannel = "a channel"
    /// The inbox with no item in it, and what comes to it.
    public static let empty = "Nothing needs you", emptyBody = "An agent’s question, a review, a task that waits on you or a mention of you shows here."
    /// The main surface while items are listed and none is open.
    public static let chooseAnItem = "Choose an item", chooseBody = "Its thread shows here, to answer without leaving the Inbox."
    /// The inbox's first read failed; a later read failed while its items are held.
    public static let failed = "Sail can’t read the inbox", readFailed = "The inbox could not be read."
    /// The row at the items' end that reads the next page, as a board's column says it.
    public static let showMore = PanelWords.showMore
    /// A write to an item whose answer never came, as a card's says it.
    public static let notConfirmed = "Not confirmed", notKnown = "Not known whether the item changed."
    /// Why Edit first's words did not go: the item left the inbox while they were edited, or an answer to it is on its way already.
    public static let editLeft = "This is no longer in your inbox.", editWaits = "An answer to this is already on its way."
    /// What a row offers.
    public static let markDone = "Mark done", reopen = "Reopen", snooze = "Snooze"
    /// What a row of a company agent the server paused offers; the ⋯ of a row's further actions, to VoiceOver.
    public static let resume = "Resume", more = "More"

    /// A paused company agent's row's title: "Eng Lead is paused".
    public static func paused(_ agent: String) -> String {
        "\(agent) is paused"
    }

    /// Why a company agent was paused, in its row: how many of its runs failed in a row, then the server's reason; nil where it sent
    /// neither.
    public static func failed(_ runs: Int?, reason: String?) -> String? {
        let failed = runs.map { $0 == 1 ? "A run failed." : "\($0) runs failed in a row." }
        let parts = [failed, reason.map(TwoLineRow.oneLine).flatMap { $0.isEmpty ? nil : $0 }].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// A post's words as its row quotes them.
    public static func quoted(_ text: String) -> String {
        "“" + text + "”"
    }
}
