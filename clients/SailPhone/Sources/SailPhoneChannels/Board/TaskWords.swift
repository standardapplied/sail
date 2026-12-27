import SailAPI
import SailDesign
import SailSession

/// How the people and threads a task names are said, read once for a board or a sheet from what the store holds: who the person is,
/// each person's or agent's name (the store's word for someone where the channel's members do not name them), whether an id is an
/// agent's, and a thread's title where it is held (nil where it is not).
struct TaskSaid {
    let me: String
    let name: (String) -> String
    let isAgent: (String) -> Bool
    let title: (String) -> String?

    func named(_ id: String) -> String {
        name(id)
    }

    /// `id`'s first name, as a row's short line says them ("Waiting on Ada"); "you" for the person.
    func short(_ id: String) -> String {
        guard id != me else { return TaskWords.you }
        let whole = named(id)
        return whole.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? whole
    }

    /// The mark beside `id`: an agent's square or a person's disc, by their name.
    func mark(_ id: String) -> BoardRowFacts.Mark {
        isAgent(id) ? .agent(named(id)) : .person(named(id))
    }

    /// What the tasks of `ids` are called, the first's title and how many more, or how many where the first's title is not held.
    func waited(_ ids: [String]) -> String? {
        guard let first = ids.first else { return nil }
        guard let title = title(first) else { return TaskWords.tasks(ids.count) }
        return ids.count == 1 ? title : TaskWords.andMore(title, ids.count - 1)
    }
}

/// The phone's words for a channel's board and a thread's task, each once. A stage is said as the kit says it (``TaskStage/said``).
enum TaskWords {
    static let you = "you", youTitle = "You"
    static let board = "Board"
    /// The fold of Done: "Show 14 done", or with no count while pages are left.
    static func showDone(_ count: Int?) -> String {
        count.map { "Show \($0) done" } ?? "Show done"
    }

    /// How many tasks, where their titles are not held: "1 task", "3 tasks".
    static func tasks(_ count: Int) -> String {
        count == 1 ? "1 task" : "\(count) tasks"
    }

    /// A title and how many more: "Price the tiers and 2 more".
    static func andMore(_ title: String, _ more: Int) -> String {
        "\(title) and \(more) more"
    }

    /// A row's line of whom the task waits on: "Waiting on you", "Waiting on Ada".
    static func waitingOn(_ who: String) -> String {
        "Waiting on \(who)"
    }

    /// The thread's task line's words of whom it waits on: "waiting on you".
    static func waitingOnInLine(_ who: String) -> String {
        "waiting on \(who)"
    }

    /// A row's line of what the task waits for: "Waits for Price the tiers".
    static func waitsFor(_ what: String) -> String {
        "Waits for \(what)"
    }

    /// The stage line of a claimed task: "you took it 2 h ago", "Ada took it 2 h ago".
    static func took(_ who: String, ago: String) -> String {
        "\(who) took it \(ago)"
    }

    /// What VoiceOver adds to a row that waits on the person.
    static let needsYou = "needs you"

    /// What VoiceOver says of who holds a row's task: "Codex holds it", "you hold it"; and of whom it is in review with.
    static func holds(_ who: String, me: Bool) -> String {
        me ? "\(who) hold it" : "\(who) holds it"
    }

    static func reviews(_ who: String, me: Bool) -> String {
        me ? "\(who) review it" : "\(who) reviews it"
    }

    /// The question before taking a task off the board, and what it does.
    static let takeOffAsk = "Take this off the board?", takeOffSaid = "Its stage and who holds it are let go. Anyone can put it back."

    /// The sheet's rows' labels.
    static let accountable = "Accountable", waitingOnLabel = "Waiting on", waitsForLabel = "Waits for"
    /// More's items that set a field with no value yet, which no row stands for.
    static let waitOnSomeone = "Wait on someone", waitForTask = "Wait for a task"
    /// The sheet's More, and the question before dropping.
    static let more = "More", dropAsk = "Drop this task?", dropSaid = "It leaves the board. The accountable person can reopen it."
    /// The pickers: whom it waits on and who is accountable, cleared; what it waits for.
    static let clear = "Clear", nobodyToPick = "No one else is in this channel.", noTasksToPick = "No other task is on this board."

    /// The board with no task on it, and what to do about it.
    static let empty = "No tasks yet", emptyBody = "Open a thread and choose Add to board from its menu."
    /// What VoiceOver hears while the board is first read.
    static let reading = "Reading the board"

    /// What a person's write of a task is said as on the phone.
    static func title(_ offer: TaskOffer) -> String {
        switch offer {
        case .addToBoard: "Add to board"
        case .claim: "Take it"
        case .moveToReview: "Send for review"
        case .moveToDone: "Done"
        case .release: "Give it back"
        case .takeOver: "Take it over"
        case .sendBack: "Back to ready"
        case .reopen: "Reopen"
        case .drop: "Drop"
        case .takeOff: "Take off the board"
        }
    }

    /// What the thread's menu offers of its task: putting it on the board, or taking it off, where the person may.
    static func menuOffers(_ task: ChannelThread.BoardTask?, me: String) -> [TaskOffer] {
        TaskOffer.offered(task, me: me, blocked: false, waitedOn: false).filter { $0 == .addToBoard || $0 == .takeOff }
    }
}
