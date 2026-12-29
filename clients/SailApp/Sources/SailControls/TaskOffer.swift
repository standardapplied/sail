import AppKit
import SailAPI
import SailLook

/// The Mac's words and menus for what a person may do with a thread's task (``TaskOffer``, the kit's, which the phone shares).
extension TaskOffer {
    /// Its menu item's words.
    public var title: String {
        switch self {
        case .addToBoard: "Add to Board"
        case .claim: "Claim"
        case .moveToReview: "Move to In review"
        case .moveToDone: "Move to Done"
        case .release: "Release"
        case .takeOver: "Take over"
        case .sendBack: "Send back to Ready"
        case .reopen: "Reopen"
        case .drop: "Drop"
        case .takeOff: "Take off the Board"
        }
    }

    /// The groups of a menu: moving the task along, who holds it, and taking it away.
    private enum Group {
        case moves, holds, away
    }

    private var group: Group {
        switch self {
        case .addToBoard, .claim, .moveToReview, .moveToDone: .moves
        case .release, .takeOver, .sendBack, .reopen: .holds
        case .drop, .takeOff: .away
        }
    }

    /// The id its row in a kit menu goes by.
    public var id: String {
        "task.\(self)"
    }

    /// `offers` as the kit menu's rows, each group under a separator, those that take the task away in the danger's ink.
    public static func items(_ offers: [TaskOffer]) -> [MenuItem] {
        offers.enumerated().flatMap { index, offer in
            let starts = index > 0 && offers[index - 1].group != offer.group
            return (starts ? [MenuItem.separator] : []) + [.row(MenuChoice(offer.id, offer.title, destructive: offer.group == .away))]
        }
    }

    /// `offers` as a menu's actions, each group under a separator, those that take the task away in the error's ink; each runs
    /// `run`.
    public static func actions(_ offers: [TaskOffer], run: @escaping @MainActor (TaskOffer) -> Void) -> [SailList.Action] {
        offers.enumerated().map { index, offer in
            let starts = index > 0 && offers[index - 1].group != offer.group
            return SailList.Action(offer.title, onRow: false, startsGroup: starts, destructive: offer.group == .away) { run(offer) }
        }
    }
}

/// The words of a channel's board, of the board of every channel (Tasks) and of a thread's task in its header, each once.
public enum BoardWords {
    /// The destination whose board is every channel's; a card's ⋯.
    public static let tasks = "Tasks", taskActions = "Task actions"
    /// What VoiceOver hears of a board while its cards are first read, skeleton cards in their place; and the one line a slow
    /// read adds under them.
    public static let reading = "Reading tasks", waitingOn = "Waiting for the server"

    /// The board across channels' quiet line, once every card of it is read: "11 across 4 channels".
    public static func across(_ cards: Int, channels: Int) -> String {
        "\(cards) across \(channels) \(channels == 1 ? "channel" : "channels")"
    }
    /// A card's channel on the board of every channel.
    public static func channel(_ name: String) -> String {
        "# \(name)"
    }

    /// The column of the tasks that wait on the person.
    public static let needsYou = "Needs you"
    /// The board with no task on it, and what to do about it.
    public static let empty = "No tasks yet", emptyBody = "Open a thread and choose Add to Board from More in its header."
    /// The board's first read failed; a later read failed while its cards are held.
    public static let failed = "Sail can’t read the board", readFailed = "The board could not be read."
    /// What a column says at its foot: that it holds or may hold more, which pressed or scrolled into sight it shows; that the
    /// pages read reach none of it yet.
    public static let showMore = "Show more", notLoadedYet = "Not loaded yet"
    /// A write to a task whose answer never came.
    public static let notConfirmed = "Not confirmed", notKnown = "Not known whether the task changed."
    /// What a card says at its foot in place of its claim: under Needs you, its stage; in Ready, the tasks it waits for that are
    /// not done.
    public static func waitsFor(_ count: Int) -> String {
        count == 1 ? "Waits for 1 task" : "Waits for \(count) tasks"
    }

    /// A task's stage, and who claimed it: its words in its thread's header, and its card's foot under Needs you.
    public static func staged(_ stage: TaskStage, claimant: String?) -> String {
        claimant.map { "\(stage.said) · \($0)" } ?? stage.said
    }
}
