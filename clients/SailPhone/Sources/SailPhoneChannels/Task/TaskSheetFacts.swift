import Foundation
import SailAPI
import SailDesign
import SailSession

/// A thread's task as its sheet says it, a pure function of the thread and who the person is: its title; its stage line ("Ready",
/// "In progress · you took it 2 h ago"); a row for each field that holds a value (Accountable always, Waiting on while it waits on
/// someone, Waits for while it waits for any task), each with a way to change it only where the server lets the person
/// (``TaskEdit``); then what the person may do (``TaskOffer``), the one thing a state is for as the primary, its pair beside it, the
/// rare as a quiet button, and the rest in More, a field with no value yet among them and dropping last, asked first.
///
/// Take it is not offered where the app knows the task waits for others not done (`blocked`), which the server always refuses: the
/// Waits for row says why. Where the app does not know, it is offered, and a refusal is said in the server's words. Dropping and taking
/// it off are withheld only where the app knows a task not done waits for it (`waitedOn`), and each is asked first. On a restricted
/// thread the task waits for nothing (``TaskEdit``).
struct TaskSheetFacts: Equatable {
    struct Row: Equatable, Identifiable {
        let edit: TaskEdit
        let label: String
        let value: String
        let mark: BoardRowFacts.Mark?
        let editable: Bool

        var id: TaskEdit {
            edit
        }
    }

    enum Weight: Equatable {
        case primary, secondary, quiet
    }

    struct Action: Equatable, Identifiable {
        let offer: TaskOffer
        let weight: Weight

        var title: String {
            TaskWords.title(offer)
        }

        var id: TaskOffer {
            offer
        }
    }

    /// One item of More: a write of the task, or a field set for the first time.
    enum MoreItem: Equatable, Identifiable {
        case offer(TaskOffer)
        case edit(TaskEdit)

        var title: String {
            switch self {
            case let .offer(offer): TaskWords.title(offer)
            case .edit(.needs): TaskWords.waitOnSomeone
            case .edit(.waitsFor): TaskWords.waitForTask
            case .edit(.accountable): TaskWords.accountable
            }
        }

        /// It is asked first: what takes the task away.
        var confirms: Bool {
            if case let .offer(offer) = self { offer.takesAway } else { false }
        }

        var id: String {
            switch self {
            case let .offer(offer): "offer.\(offer)"
            case let .edit(edit): "edit.\(edit)"
            }
        }
    }

    let title: String
    let stage: TaskStage?
    let stageLine: String
    let rows: [Row]
    /// The row of buttons: the primary last, its pair before it.
    let buttons: [Action]
    /// The quiet buttons under them.
    let quiet: [Action]
    let more: [MoreItem]

    /// The sheet of `thread`'s task as `said.me` sees it at `now`; nil while the thread is off the board.
    init?(thread: ChannelThread, me: String, now: Date, waitedOn: Bool, blocked: Bool, said: TaskSaid) {
        guard let task = thread.task else { return nil }
        let stage: TaskStage? = if case let .known(stage) = task.stage { stage } else { nil }
        title = ThreadWords.title(thread.title)
        self.stage = stage
        stageLine = Self.stageLine(task, stage: stage, now: now, said: said)
        let edits = TaskEdit.allowed(task, me: me, restricted: thread.visibility == .known(.restricted))
        var rows = [Row(edit: .accountable, label: TaskWords.accountable, value: Self.who(task.accountable, said), mark: Self.mark(task.accountable, said), editable: edits.contains(.accountable))]
        if let waitsOn = task.waitsOn {
            rows.append(Row(edit: .needs, label: TaskWords.waitingOnLabel, value: Self.who(waitsOn, said), mark: Self.mark(waitsOn, said), editable: edits.contains(.needs)))
        }
        if let waited = Self.waited(task.waitsFor, said) {
            rows.append(Row(edit: .waitsFor, label: TaskWords.waitsForLabel, value: waited, mark: nil, editable: edits.contains(.waitsFor)))
        }
        self.rows = rows
        let offers = TaskOffer.offered(task, me: me, blocked: blocked, waitedOn: waitedOn)
        let (buttons, quiet) = Self.actions(offers, stage: stage, claimant: task.claimant == me)
        self.buttons = buttons
        self.quiet = quiet
        let shown = Set((buttons + quiet).map(\.offer))
        let rest = offers.filter { !shown.contains($0) }
        let moves: [MoreItem] = rest.filter { !$0.takesAway }.map { .offer($0) }
        let unset: [MoreItem] = edits.filter { edit in !rows.contains { $0.edit == edit } }.map { .edit($0) }
        let away: [MoreItem] = [TaskOffer.takeOff, .drop].filter(rest.contains).map { .offer($0) }
        more = moves + unset + away
    }

    /// The one thing each state is for: Take it on a ready task; the claimant's Send for review and Done, Give it back quiet; the
    /// accountable person's Back to ready and Done in review; their Take it over, quiet, on another's claim; Reopen, quiet, once done
    /// or dropped. Only what `offers` holds.
    private static func actions(_ offers: [TaskOffer], stage: TaskStage?, claimant: Bool) -> (buttons: [Action], quiet: [Action]) {
        func pick(_ wanted: [(TaskOffer, Weight)]) -> [Action] {
            wanted.filter { offers.contains($0.0) }.map { Action(offer: $0.0, weight: $0.1) }
        }
        switch stage {
        case .ready?: return (pick([(.claim, .primary)]), [])
        case .inProgress? where claimant: return (pick([(.moveToReview, .secondary), (.moveToDone, .primary)]), pick([(.release, .quiet)]))
        case .inProgress?: return ([], pick([(.takeOver, .quiet)]))
        case .inReview?: return (pick([(.sendBack, .secondary), (.moveToDone, .primary)]), [])
        case .done?, .dropped?: return ([], pick([(.reopen, .quiet)]))
        case nil: return ([], [])
        }
    }

    /// "Ready"; "In progress · you took it 2 h ago".
    private static func stageLine(_ task: ChannelThread.BoardTask, stage: TaskStage?, now: Date, said: TaskSaid) -> String {
        guard let stage else { return "" }
        guard stage == .inProgress, let claimant = task.claimant else { return stage.said }
        let who = said.short(claimant)
        guard let at = task.claimedAt else { return stage.said + " · " + who }
        return stage.said + " · " + TaskWords.took(who, ago: Ago.said(now.timeIntervalSince(at)))
    }

    private static func who(_ id: String, _ said: TaskSaid) -> String {
        id == said.me ? TaskWords.youTitle : said.named(id)
    }

    /// The mark beside a person in a row: none beside the person, who is "You".
    private static func mark(_ id: String, _ said: TaskSaid) -> BoardRowFacts.Mark? {
        id == said.me ? nil : said.mark(id)
    }

    /// What it waits for, each title where it is held: "Price the tiers, Q4 board model", or how many where none is.
    private static func waited(_ ids: [String], _ said: TaskSaid) -> String? {
        guard !ids.isEmpty else { return nil }
        let titles = ids.compactMap(said.title)
        guard !titles.isEmpty else { return TaskWords.tasks(ids.count) }
        let unheld = ids.count - titles.count
        let named = titles.joined(separator: ", ")
        return unheld > 0 ? TaskWords.andMore(named, unheld) : named
    }
}

/// The one quiet line under a thread's bar while it is on the board: its stage, who holds it, whom it waits on ("In progress", then
/// "Codex · waiting on you"); nothing said of a field with no value. VoiceOver hears the parts apart, by commas.
struct TaskLineFacts: Equatable {
    let stage: TaskStage
    let lead: String
    let parts: [String]

    init(stage: TaskStage, lead: String, parts: [String]) {
        self.stage = stage
        self.lead = lead
        self.parts = parts
    }

    /// The parts after the stage as the line draws them; nil where there are none.
    var trail: String? {
        parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var spoken: String {
        ([lead] + parts).joined(separator: ", ")
    }

    /// The line of `task` as `me` reads it; nil for a thread off the board or a stage this app does not know.
    init?(_ task: ChannelThread.BoardTask?, me: String, said: TaskSaid) {
        guard let task, case let .known(stage) = task.stage else { return nil }
        self.stage = stage
        lead = stage.said
        let holder = stage == .inProgress ? task.claimant.map(said.short) : nil
        let waits = task.waitsOn.map { TaskWords.waitingOnInLine(said.short($0)) }
        parts = [holder, waits].compactMap(\.self)
    }
}
