import Foundation
import SailAPI

/// The demo company's board, which the recorded wire is too thin to show (one board of one channel's threads none of the demo's
/// channels hold): tasks on the first channel's own threads, answered as the server answers them (WIRE.md 4g). What it adds, and says
/// so:
///
/// - `full`: two ready tasks (one waiting for a task in progress, which a claim is refused for in the server's words), two in
///   progress (one the person holds, waiting on Ada; one Ada holds, waiting on the person, which they are accountable for), one in
///   review the person is accountable for, and fourteen done.
/// - none by default: the demo's other screens show its threads as they were, off the board.
/// - `raced`: the `full` board, every claim refused as one Ada made first ("Ada Lovelace holds this task."), a refusal the app cannot
///   foresee.
/// - `one`: the two ready tasks alone; `needs`: three tasks of three stages waiting on the person; `empty`: no task; `loading`: a
///   board never answered; `failed`: a board the server cannot be reached for.
///
/// A write of a task is answered as the server answers it, with the thread and its task as the write leaves it, and held from then on;
/// the moves the server refuses are refused in its words, in its shape (`refusal-task-move`). No event is told: the store places a
/// write's answer as it does the server's.
public enum DemoBoard {
    public enum Mode: String, Sendable {
        case full, one, needs, empty, loading, failed, raced
    }

    static let me = DemoThreads.me, ada = DemoThreads.bob
    /// The threads the board's tasks are on: the first channel's.
    static let ready = DemoThreads.Known.launchChecklist, readyMine = DemoThreads.Known.signedOutElsewhere
    static let held = DemoThreads.id(715), theirs = DemoThreads.Known.shipHeader, review = DemoThreads.Known.release
    static let done = (0 ..< 14).map { DemoThreads.id(800 + $0) }

    /// The tasks the demo starts with, by thread, as of `now`.
    static func seed(_ mode: Mode, now: Date) -> [String: ChannelThread.BoardTask] {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        func task(_ stage: TaskStage, _ minutes: Double, needs: String = ChannelThread.BoardTask.nobody, accountable: String = ada, claimant: String? = nil, waits: [String] = []) -> ChannelThread.BoardTask {
            ChannelThread.BoardTask(stage: .known(stage), stageAt: ago(minutes), needs: needs, accountable: accountable, claimant: claimant, claimedAt: claimant.map { _ in ago(minutes) }, waitsFor: waits)
        }
        switch mode {
        case .empty, .loading, .failed:
            return [:]
        case .one:
            return [ready: task(.ready, 40, waits: [theirs]), readyMine: task(.ready, 90, accountable: me)]
        case .needs:
            return [
                ready: task(.ready, 40, needs: me), theirs: task(.inProgress, 25, needs: me, accountable: me, claimant: ada),
                review: task(.inReview, 15, needs: me),
            ]
        case .full, .raced:
            var tasks: [String: ChannelThread.BoardTask] = [
                ready: task(.ready, 40, waits: [theirs]), readyMine: task(.ready, 90, accountable: me),
                held: task(.inProgress, 120, needs: ada, claimant: me), theirs: task(.inProgress, 25, needs: me, accountable: me, claimant: ada),
                review: task(.inReview, 15, accountable: me),
            ]
            for (index, id) in done.enumerated() { tasks[id] = task(.done, 600 + Double(index) * 1_440) }
            return tasks
        }
    }

    /// A page of `channel`'s board as the server answers it: its tasks but dropped ones in the board's order, each with the tasks it
    /// waits for that are not done, paged by an offset as the demo's tokens are.
    static func page(of channel: String, threads: [ChannelThread], query: String) -> BoardPage {
        let stages: [TaskStage] = [.ready, .inProgress, .inReview, .done]
        let tasks = Dictionary(threads.compactMap { thread in thread.task.map { (thread.id, $0) } }, uniquingKeysWith: { first, _ in first })
        let on = threads.filter { thread in
            guard thread.channelID == channel, case let .known(stage)? = thread.task?.stage else { return false }
            return stages.contains(stage)
        }
        let sorted = on.sorted { one, other in
            let a = knownStage(of: one.task).flatMap { stages.firstIndex(of: $0) } ?? 0, b = knownStage(of: other.task).flatMap { stages.firstIndex(of: $0) } ?? 0
            if a != b { return a < b }
            let at = one.task?.stageAt ?? .distantPast, otherAt = other.task?.stageAt ?? .distantPast
            if at != otherAt { return at > otherAt }
            return other.id.utf8.lexicographicallyPrecedes(one.id.utf8)
        }
        let limit = value("limit", in: query).flatMap(Int.init) ?? 50
        let from = value("before", in: query).flatMap(Int.init) ?? 0
        let cards = sorted.dropFirst(from).prefix(limit).map { thread in
            BoardCard(thread: thread, blockedBy: (thread.task?.waitsFor ?? []).filter { tasks[$0]?.stage != .known(.done) })
        }
        return BoardPage(cards: Array(cards), next: from + limit < sorted.count ? String(from + limit) : nil)
    }

    /// `task`'s stage where this app knows it.
    private static func knownStage(of task: ChannelThread.BoardTask?) -> TaskStage? {
        if case let .known(stage)? = task?.stage { stage } else { nil }
    }

    private static func value(_ name: String, in query: String) -> String? {
        query.split(separator: "&").first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
    }

    /// What a write of a task asks: its thread, and what it does.
    enum Write {
        case change([String: Any])
        case takeOff
        case claim(takeOver: Bool)
        case release
    }

    /// The write `request` asks of a task, and its thread, if it asks one.
    static func write(_ request: HTTPRequest) -> (thread: String, write: Write)? {
        let parts = request.path.split(separator: "?").first.map { $0.split(separator: "/").map(String.init) } ?? []
        guard parts.count == 4, parts[0] == "v1", parts[1] == "threads" else { return nil }
        let body = request.body.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        switch (request.method, parts[3]) {
        case (.put, "task"): return (parts[2], .change(body))
        case (.delete, "task"): return (parts[2], .takeOff)
        case (.post, "task:claim"): return (parts[2], .claim(takeOver: body["take_over"] as? Bool == true))
        case (.post, "task:release"): return (parts[2], .release)
        default: return nil
        }
    }

    /// What a refused write says, the server's own `409`, `403` or `422`.
    struct Refusal: Error {
        let status: Int
        let code: String
        let message: String
    }

    /// `tasks` as `write` of thread `id` leaves them, by the person, at `now`; or the server's refusal of it.
    static func apply(_ write: Write, to id: String, in tasks: [String: ChannelThread.BoardTask], now: Date) -> Result<[String: ChannelThread.BoardTask], Refusal> {
        var tasks = tasks
        let task = tasks[id]
        func conflict(_ words: String) -> Result<[String: ChannelThread.BoardTask], Refusal> { .failure(Refusal(status: 409, code: "conflict", message: words)) }
        func refused(_ words: String) -> Result<[String: ChannelThread.BoardTask], Refusal> { .failure(Refusal(status: 403, code: "forbidden", message: words)) }
        switch write {
        case let .change(body):
            guard let task else {
                tasks[id] = ChannelThread.BoardTask(stage: .known(.ready), stageAt: now, accountable: body["accountable"] as? String ?? me)
                return .success(tasks)
            }
            return change(task, body, of: id, in: tasks, now: now)
        case .takeOff:
            guard let task else { return .success(tasks) }
            guard task.accountable == me else { return refused("Only the accountable person takes the task off the board.") }
            if waited(id, in: tasks) { return conflict("Other tasks wait for this one.") }
            tasks[id] = nil
            return .success(tasks)
        case let .claim(takeOver):
            guard let task, let stage = knownStage(of: task) else { return conflict("This thread is not on the board.") }
            if takeOver {
                guard task.accountable == me else { return refused("Only the accountable person takes a task over.") }
                guard stage == .inProgress else { return conflict("Nobody holds this task: claim it.") }
            } else {
                if stage == .inProgress { return conflict("\(name(task.claimant)) holds this task.") }
                guard stage == .ready else { return conflict("A task that is \(stage.rawValue) cannot be claimed.") }
                if task.waitsFor.contains(where: { tasks[$0]?.stage != .known(.done) }) { return conflict("This task waits for others that are not done.") }
            }
            tasks[id] = with(task, stage: .inProgress, stageAt: stage == .inProgress ? task.stageAt : now, claimant: me, claimedAt: now)
            return .success(tasks)
        case .release:
            guard let task, task.stage == .known(.inProgress), let claimant = task.claimant else { return conflict("Nobody holds this task.") }
            guard claimant == me else { return conflict("\(name(claimant)) holds this task.") }
            tasks[id] = with(task, stage: .ready, stageAt: now, claimant: nil, claimedAt: nil)
            return .success(tasks)
        }
    }

    /// A change of a task on the board: its stage moved as the server's table lets the person, whom it waits on, who is accountable,
    /// what it waits for.
    private static func change(
        _ task: ChannelThread.BoardTask, _ body: [String: Any], of id: String, in tasks: [String: ChannelThread.BoardTask], now: Date
    ) -> Result<[String: ChannelThread.BoardTask], Refusal> {
        var tasks = tasks
        var next = task
        let accountable = task.accountable == me, claimant = task.claimant == me
        if let asked = (body["stage"] as? String).flatMap(TaskStage.init(rawValue:)), let stage = knownStage(of: task), asked != stage {
            if asked == .inProgress { return .failure(Refusal(status: 409, code: "conflict", message: "A task is taken by claiming it.")) }
            if asked == .inReview, stage != .inProgress {
                return .failure(Refusal(status: 409, code: "conflict", message: "A task that is \(stage.rawValue) cannot be moved to in_review."))
            }
            let claimantMove = stage == .inProgress && claimant && (asked == .inReview || asked == .done)
            guard accountable || claimantMove else {
                if stage == .inProgress, !claimant, task.claimant != nil, asked != .ready { return .failure(Refusal(status: 409, code: "conflict", message: "\(name(task.claimant)) holds this task.")) }
                return .failure(Refusal(status: 403, code: "forbidden", message: "Only the accountable person moves this task to \(asked.rawValue)."))
            }
            if asked == .dropped, waited(id, in: tasks) { return .failure(Refusal(status: 409, code: "conflict", message: "Other tasks wait for this one.")) }
            let clears = asked == .done || asked == .dropped
            next = ChannelThread.BoardTask(
                stage: .known(asked), stageAt: now, needs: clears ? ChannelThread.BoardTask.nobody : task.needs, accountable: task.accountable,
                waitsFor: task.waitsFor, limit: task.limit
            )
        }
        if let needs = body["needs"] as? String {
            guard accountable || claimant else { return .failure(Refusal(status: 403, code: "forbidden", message: "Only the claimant or the accountable person says who the task waits on.")) }
            next = ChannelThread.BoardTask(
                stage: next.stage, stageAt: next.stageAt, needs: needs, accountable: next.accountable, claimant: next.claimant, claimedAt: next.claimedAt,
                waitsFor: next.waitsFor, limit: next.limit
            )
        }
        if let named = body["accountable"] as? String {
            guard accountable else { return .failure(Refusal(status: 403, code: "forbidden", message: "Only the accountable person hands the task to someone else.")) }
            next = ChannelThread.BoardTask(
                stage: next.stage, stageAt: next.stageAt, needs: next.needs, accountable: named, claimant: next.claimant, claimedAt: next.claimedAt,
                waitsFor: next.waitsFor, limit: next.limit
            )
        }
        if let waits = body["waits_for"] as? [String] {
            guard accountable else { return .failure(Refusal(status: 403, code: "forbidden", message: "Only the accountable person changes what the task waits for.")) }
            next = ChannelThread.BoardTask(
                stage: next.stage, stageAt: next.stageAt, needs: next.needs, accountable: next.accountable, claimant: next.claimant, claimedAt: next.claimedAt,
                waitsFor: waits.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }, limit: next.limit
            )
        }
        tasks[id] = next
        return .success(tasks)
    }

    private static func with(_ task: ChannelThread.BoardTask, stage: TaskStage, stageAt: Date, claimant: String?, claimedAt: Date?) -> ChannelThread.BoardTask {
        ChannelThread.BoardTask(
            stage: .known(stage), stageAt: stageAt, needs: task.needs, accountable: task.accountable, claimant: claimant, claimedAt: claimedAt,
            waitsFor: task.waitsFor, limit: task.limit
        )
    }

    /// Whether a task neither done nor dropped waits for thread `id`'s.
    private static func waited(_ id: String, in tasks: [String: ChannelThread.BoardTask]) -> Bool {
        tasks.values.contains { $0.waitsFor.contains(id) && $0.stage != .known(.done) && $0.stage != .known(.dropped) }
    }

    /// A person as the server's refusals name them.
    private static func name(_ id: String?) -> String {
        id == ada ? "Ada Lovelace" : "Uday"
    }

    /// The refusal of a claim Ada made first (`raced`).
    static let raced = Refusal(status: 409, code: "conflict", message: "Ada Lovelace holds this task.")

    /// `refusal` as the server answers it.
    static func response(_ refusal: Refusal) -> HTTPResponse {
        let body: [String: Any] = ["error": ["code": refusal.code, "field_errors": [] as [Any], "message": refusal.message], "schema_version": 1]
        return HTTPResponse(status: refusal.status, headers: ["content-type": "application/json"], body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }
}
