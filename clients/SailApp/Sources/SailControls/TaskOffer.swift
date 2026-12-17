import AppKit
import SailAPI
import SailLook

/// What a person may do with a thread's task, offered only where the server takes it from them (WIRE.md section 4g): a thread off
/// the board goes on it; a ready task is claimed once everything it waits for is done; the claimant or the accountable person moves a
/// claimed one to review or done; the claimant gives the claim back, and the accountable person takes it over or sends it back to
/// ready; the accountable person alone closes a ready or reviewed task as done, sends a reviewed one back, reopens a done or dropped
/// one, drops it and takes it off the board, the last two never while another task not yet done waits for it. Moving a ready task to
/// review, or anything to in progress but a claim, is no one's. A read-only credential is refused every write in the server's words:
/// the app is not told which credential it holds, so it offers as to anyone.
public enum TaskOffer: CaseIterable, Equatable, Sendable {
    case addToBoard, claim, moveToReview, moveToDone, release, takeOver, sendBack, reopen, drop, takeOff

    /// The word a write of it is said with while it is under way.
    public var busy: String {
        switch self {
        case .addToBoard: "Adding"
        case .claim: "Claiming"
        case .moveToReview, .moveToDone, .sendBack, .reopen: "Moving"
        case .release: "Releasing"
        case .takeOver: "Taking over"
        case .drop: "Dropping"
        case .takeOff: "Taking off"
        }
    }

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

    /// What `me` is offered of `task` (none: the thread is not on the board), `blocked` while a task it waits for is not done and
    /// `waitedOn` while a task not yet done waits for it, in the order a menu lists them.
    public static func offered(_ task: ChannelThread.BoardTask?, me: String, blocked: Bool, waitedOn: Bool) -> [TaskOffer] {
        guard let task else { return [.addToBoard] }
        guard case let .known(stage) = task.stage else { return [] }
        let accountable = task.accountable == me, claimant = task.claimant == me
        var offers: [TaskOffer] = []
        switch stage {
        case .ready:
            if !blocked { offers.append(.claim) }
            if accountable { offers.append(.moveToDone) }
        case .inProgress:
            if claimant || accountable { offers += [.moveToReview, .moveToDone] }
            if claimant { offers.append(.release) } else if accountable { offers += [.takeOver, .sendBack] }
        case .inReview:
            if accountable { offers += [.moveToDone, .sendBack] }
        case .done, .dropped:
            if accountable { offers.append(.reopen) }
        }
        if accountable, !waitedOn { offers += stage == .dropped ? [.takeOff] : [.drop, .takeOff] }
        return offers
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
    /// What VoiceOver hears of a board while its cards are first read, skeleton cards in their place.
    public static let reading = "Reading tasks"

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
