import SailLook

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
    public static let showMore = BoardWords.showMore
    /// A write to an item whose answer never came, as a card's says it.
    public static let notConfirmed = BoardWords.notConfirmed, notKnown = "Not known whether the item changed."
    /// What a row offers.
    public static let markDone = "Mark done", reopen = "Reopen", snooze = "Snooze"
}
