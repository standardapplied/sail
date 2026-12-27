import SailAPI

/// What a person may do with a thread's task, offered only where the server takes it from them (WIRE.md section 4g): a thread off
/// the board goes on it; a ready task is claimed once everything it waits for is done; the claimant or the accountable person moves a
/// claimed one to review or done; the claimant gives the claim back, and the accountable person takes it over or sends it back to
/// ready; the accountable person alone closes a ready or reviewed task as done, sends a reviewed one back, reopens a done or dropped
/// one, drops it and takes it off the board, the last two never while another task not yet done waits for it. Moving a ready task to
/// review, or anything to in progress but a claim, is no one's. A read-only credential is refused every write in the server's words:
/// the app is not told which credential it holds, so it offers as to anyone. Each app says them in its own words.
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

    /// Whether it takes the task away: dropped, or off the board.
    public var takesAway: Bool {
        self == .drop || self == .takeOff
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

    /// The change of the task it asks, for those a change says (``TaskChange``); nil for a claim, a take-over, a release and taking it
    /// off, which are writes of their own.
    public var change: TaskChange? {
        switch self {
        case .addToBoard: TaskChange()
        case .moveToReview: TaskChange(stage: .inReview)
        case .moveToDone: TaskChange(stage: .done)
        case .sendBack, .reopen: TaskChange(stage: .ready)
        case .drop: TaskChange(stage: .dropped)
        case .claim, .release, .takeOver, .takeOff: nil
        }
    }
}

/// A field of a thread's task a person may change, where the server takes it from them (WIRE.md section 4g): who is accountable, the
/// accountable person's; whom it waits on, the claimant's or the accountable person's while it is neither done nor dropped; what it
/// waits for, the accountable person's, and no one's on a restricted thread, whose task waits for nothing. Handing the task on once
/// the accountable person has left the thread is anyone's who can post, which the app does not know of a thread: it offers it to the
/// accountable person alone, and the server says the rest.
public enum TaskEdit: CaseIterable, Equatable, Sendable {
    case accountable, needs, waitsFor

    /// What `me` may change of `task`, on a thread `restricted` to its participants or not, in the order a sheet lists them; none of a
    /// task of a stage this app does not know.
    public static func allowed(_ task: ChannelThread.BoardTask, me: String, restricted: Bool = false) -> [TaskEdit] {
        guard case let .known(stage) = task.stage else { return [] }
        let accountable = task.accountable == me, claimant = task.claimant == me
        var edits: [TaskEdit] = []
        if accountable { edits.append(.accountable) }
        if accountable || claimant, stage != .done, stage != .dropped { edits.append(.needs) }
        if accountable, !restricted { edits.append(.waitsFor) }
        return edits
    }
}
