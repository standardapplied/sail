import Foundation
import SailAPI

/// A conversation's rows once its tool steps are folded, the same on every device: a run of two or
/// more steps one after another, nothing said between them, is one line that says them by kind and
/// count, its first row drawing it and the others taking no room until the person opens it. A step
/// that failed, or whose permission waits for the person, is never folded, and ends the run before
/// it; the open step the working line speaks for is no step of a run. A permission answered is said
/// on its call's row (``ChatModel/Tool/permission``), so its own row takes no room. Once a turn with
/// steps has ended, what the agent did before its last words folds into one line that says how long
/// it worked, those words staying in sight under it.
public enum ChatRuns {
    /// A run of steps: their rows, oldest first; whether the person opened it; the step it says is
    /// running, while the turn is open; and its words.
    public struct Run: Equatable, Sendable {
        public let rows: [Int]
        public let open: Bool
        public let live: ChatItem.Tool?
        public let summary: String
        /// What its line's icon names: its first step's kind, the kind its words name first.
        public let kind: Open<ChatToolKind>
    }

    /// What an ended turn did before its last words, folded to one line: the row that draws it,
    /// the rows it folds, oldest first, whether the person opened it, its words ("Worked for 39s"),
    /// and the place its first row has again while it is open.
    public struct Worked: Equatable, Sendable {
        public let id: ChatModel.Row.ID
        public let rows: [Int]
        public let open: Bool
        public let words: String
        public let first: Place
    }

    /// How a row is drawn: as itself; as the run it begins, and itself under it while open; as the
    /// line of the turn's work it begins, and its own place under it while open; or taking no room,
    /// a step of a run shut, a row of a turn's work shut or a permission its call's row says.
    public indirect enum Place: Equatable, Sendable {
        case row
        case run(Run)
        case worked(Worked)
        case folded

        public var takesRoom: Bool {
            self != .folded
        }
    }

    /// Each of `model`'s rows' place, `held` the row the working line speaks for, `open` the rows
    /// whose runs the person opened (any row of a run opens it), `turnsOpen` the lines of the turns'
    /// work the person opened.
    public static func places(_ model: ChatModel, holding held: Int?, open: Set<ChatModel.Row.ID>, turnsOpen: Set<ChatModel.Row.ID> = []) -> [Place] {
        let rows = model.rows
        var said = Set<Int>(), waiting = Set<String>()
        for row in rows {
            if case let .tool(tool) = row.kind, let asked = model.permissionRow(of: tool) { said.insert(asked) }
            if case let .request(request) = row.kind, request.closed == nil, case let .permission(permission) = request.asked, let call = permission.call { waiting.insert(call) }
        }
        let turnsBegin = Set(model.turns.flatMap { [$0.rows.lowerBound, $0.rows.upperBound] })
        var places = [Place](repeating: .row, count: rows.count), run: [Int] = []
        func end() {
            defer { run = [] }
            guard run.count > 1 else { return }
            let opened = run.contains { open.contains(rows[$0].id) }, tools = run.compactMap { rows[$0].tool }
            let live = model.turnOpen && !model.ended ? tools.last { $0.state == .running }?.call : nil
            places[run[0]] = .run(Run(rows: run, open: opened, live: live, summary: ChatWords.steps(tools.map(\.call)), kind: tools[0].call.kind))
            if !opened { run.dropFirst().forEach { places[$0] = .folded } }
        }
        for (index, row) in rows.enumerated() {
            if turnsBegin.contains(index) { end() }
            guard index != held else { continue }
            switch row.kind {
            case let .tool(tool) where tool.state != .failed && !waiting.contains(tool.call.id): run.append(index)
            case .request where said.contains(index): places[index] = .folded
            default: end()
            }
        }
        end()
        for turn in model.turns {
            fold(turn, of: rows, in: &places, open: turnsOpen)
        }
        return places
    }

    /// Folds what `turn` did before its last words into its line: its steps, the agent's words
    /// before its last and the requests closed on a line, never a step that failed, a card, a note
    /// (a stop, a refusal, Sail's words) or a failure; nothing where none of those is a step. Its
    /// time runs from the person's message, else its first row, to its end.
    private static func fold(_ turn: ChatModel.Turn, of rows: [ChatModel.Row], in places: inout [Place], open: Set<ChatModel.Row.ID>) {
        let range = turn.rows
        let lastWords = range.last { if case .text = rows[$0].kind { true } else { false } }
        let last = lastWords.flatMap { words in range.contains { $0 > words && rows[$0].tool != nil } ? nil : words }
        let folded = range.filter { $0 != last && folds(rows[$0].kind) }
        guard let first = folded.first, folded.contains(where: { rows[$0].tool != nil }) else { return }
        let since = range.first { if case .said = rows[$0].kind { true } else { false } } ?? range.lowerBound
        let id = rows[first].id, opened = open.contains(id)
        let worked = Worked(id: id, rows: folded, open: opened, words: ChatWords.worked(rows[since].at, to: turn.ended), first: places[first])
        if !opened { folded.forEach { places[$0] = .folded } }
        places[first] = .worked(worked)
    }

    /// Whether a row of an ended turn's work folds into its line.
    private static func folds(_ kind: ChatModel.Kind) -> Bool {
        switch kind {
        case let .tool(tool): tool.state != .failed
        case .text: true
        case let .request(request): request.closed != nil && !request.asksOnACard
        default: false
        }
    }
}

extension ChatModel.Row {
    var tool: ChatModel.Tool? {
        if case let .tool(tool) = kind { tool } else { nil }
    }
}

extension ChatWords {
    /// What a run's line says of its steps while one runs, after that step's words.
    public static let running = "running"

    /// What the line of a turn's work says of the time from `since` to `end`, as the ChatGPT app
    /// says it: "Worked for 39s", "Worked for 1m 12s", "Worked for 1h 3m"; a second part of
    /// nought is left out.
    public static func worked(_ since: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(since)))
        let said = switch seconds {
        case ..<60: "\(seconds)s"
        case ..<3600: both(seconds / 60, "m", seconds % 60, "s")
        default: both(seconds / 3600, "h", seconds % 3600 / 60, "m")
        }
        return "Worked for \(said)"
    }

    private static func both(_ first: Int, _ unit: String, _ second: Int, _ secondUnit: String) -> String {
        second == 0 ? "\(first)\(unit)" : "\(first)\(unit) \(second)\(secondUnit)"
    }

    /// How a call went, after its target: the answer to the permission it was made under, where
    /// one was asked, then ``outcome(_:)``.
    public static func outcome(_ tool: ChatModel.Tool, harness: String, person: String?, on device: Device) -> String {
        let answer = tool.permission.map { folded($0, harness: harness, person: person, on: device).outcome } ?? ""
        return [answer, outcome(tool)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// A run of steps in a line, by kind and count, each kind in the order it first came: "Ran 3
    /// commands", "Edited hello.md", "Edited 2 files, ran a command", "Read 4 files". Files are
    /// counted once however often they were edited or read, and named where there is one.
    public static func steps(_ calls: [ChatItem.Tool]) -> String {
        var kinds: [ChatDetailType] = [], acted: [ChatDetailType: [String?]] = [:]
        for call in calls {
            let (kind, on) = subject(call.detail)
            if acted[kind] == nil { kinds.append(kind) }
            acted[kind, default: []] += on
        }
        let line = kinds.map { said($0, acted[$0] ?? []) }.joined(separator: ", ")
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    /// What a call is counted as: its kind, and what it acted on, a file's path where it names one.
    private static func subject(_ detail: ChatDetail) -> (ChatDetailType, [String?]) {
        switch detail {
        case .command: (.command, [nil])
        case let .edit(changes): (.edit, changes.isEmpty ? [nil] : changes.map(\.path))
        case let .read(read): (.read, [read.path])
        case .search: (.search, [nil])
        case .fetch: (.fetch, [nil])
        case .other, .unknown: (.other, [nil])
        }
    }

    private static func said(_ kind: ChatDetailType, _ acted: [String?]) -> String {
        let paths = Set(acted.compactMap(\.self)), count = paths.count + acted.filter { $0 == nil }.count
        func counted(_ verb: String, _ one: String, _ many: String) -> String {
            count == 1 ? "\(verb) \(one)" : "\(verb) \(count) \(many)"
        }
        let file = count == 1 ? paths.first.map { $0.split(separator: "/").last.map(String.init) ?? $0 } ?? "a file" : ""
        return switch kind {
        case .command: counted("ran", "a command", "commands")
        case .edit: counted("edited", file, "files")
        case .read: counted("read", file, "files")
        case .search: count == 1 ? "searched" : "searched \(count) times"
        case .fetch: counted("fetched", "a page", "pages")
        case .other: counted("used", "a tool", "tools")
        }
    }
}
