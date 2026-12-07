import Foundation
import SailAPI
@testable import SailChat
import SailKitTestSupport
import Testing

/// A run of a turn's steps folds to one line by kind and count; a step that failed or waits for the
/// person stays in sight; an answered permission is said on its call's row.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ChatRunsTests {
    typealias Place = ChatRuns.Place
    /// An item to log: its type and the fields it is given in place of the server's own item's.
    typealias Item = (String, [String: any Sendable])

    /// A model that read the items of `parts`, in order, from a chat.
    static func model(_ parts: [Item]...) async throws -> ChatModel {
        let desk = try ChatDesk()
        for (type, fields) in parts.joined() {
            try desk.append(type, to: five, fields)
        }
        var model = ChatModel()
        try await model.read(five, from: desk)
        return model
    }

    static let go: [Item] = [("message", ["text": "go"])]

    static func text(_ words: String) -> [Item] {
        [("text", ["text": words])]
    }

    /// A command step `id` that came back, failed where `failed`.
    static func ran(_ id: String, failed: Bool = false) -> [Item] {
        [("tool", ["id": id, "words": "Run \(id)"]), ("tool_done", ["id": id, "failed": failed])]
    }

    static func detail(_ fields: [String: any Sendable]) -> [String: any Sendable] {
        fields.merging(["clipped": false]) { $1 }
    }

    static func read(_ id: String, _ path: String) -> [Item] {
        [("tool", ["id": id, "kind": "read", "words": "Read \(path)", "detail": detail(["type": "read", "path": path])]), ("tool_done", ["id": id])]
    }

    static func call(_ detail: [String: any Sendable], kind: String = "command", words: String = "", clipped: Bool = false) throws -> ChatItem.Tool {
        let json: [String: Any] = ["id": "t", "kind": kind, "words": words, "clipped": clipped, "detail": Self.detail(detail)]
        return try JSONDecoder().decode(ChatItem.Tool.self, from: JSONSerialization.data(withJSONObject: json))
    }

    static func command(_ line: String, words: String, clipped: Bool = false) throws -> ChatItem.Tool {
        try call(["type": "command", "line": line, "background": false], words: words, clipped: clipped)
    }

    static func command(_ call: CommandCall) throws -> ChatItem.Tool {
        try command(call.line, words: call.words, clipped: call.clipped)
    }

    static func edit(_ paths: String...) throws -> ChatItem.Tool {
        try call(["type": "edit", "changes": paths.map { ["kind": "change", "path": $0, "everywhere": false, "clipped": false] as [String: any Sendable] }], kind: "edit")
    }

    /// The run a place begins, under the line of its turn's work where it stands there.
    static func run(_ place: Place) -> ChatRuns.Run? {
        switch place {
        case let .run(run): run
        case let .worked(worked): run(worked.first)
        default: nil
        }
    }

    static func worked(_ place: Place) -> ChatRuns.Worked? {
        if case let .worked(worked) = place { worked } else { nil }
    }

    static func places(_ model: ChatModel, holding held: Int? = nil) -> [Place] {
        ChatRuns.places(model, holding: held, open: [])
    }

    /// Steps one after another fold to one line, each step but the first taking no room; words
    /// between them end a run, and a run of one is its step's own row.
    @Test func stepsOneAfterAnotherFoldToOneLineAndWordsEndARun() async throws {
        let model = try await Self.model(Self.go, Self.ran("a"), Self.ran("b"), Self.ran("c"), Self.text("Now the README."), Self.ran("d"), Self.text("And the docs."), Self.ran("e"), Self.read("f", "docs/README.md"), Self.read("g", "docs/README.md"))
        let places = Self.places(model)
        let first = try #require(Self.run(places[1]), "\(places)")
        #expect(first.rows == [1, 2, 3] && !first.open && first.live == nil)
        #expect(first.summary == "Ran 3 commands")
        #expect(first.kind == Open<ChatToolKind>.known(.command))
        #expect(places[2 ... 3].allSatisfy { $0 == Place.folded && !$0.takesRoom }, "\(places)")
        #expect(Array(places[4 ... 6]) == [Place.row, .row, .row], "\(places)")
        #expect(Self.run(places[7])?.summary == "Ran a command, read README.md", "a file read twice is counted twice")
        #expect(Array(places[8 ... 9]) == [Place.folded, .folded], "\(places)")
        #expect(places.count == model.rows.count)
    }

    /// A step that failed, or whose permission waits for the person, is never folded: it stays its
    /// own row and ends the run before it, and the card that asks stays a card.
    @Test func aStepThatFailedOrWaitsForThePersonStaysInSight() async throws {
        let asking: [Item] = [("tool", ["id": "toolu_cmd", "words": "Run the tests"]), ("permission", [:])]
        let model = try await Self.model(Self.go, Self.ran("a"), Self.ran("b", failed: true), Self.ran("c"), Self.ran("d"), asking)
        let places = Self.places(model)
        #expect(Array(places[1 ... 2]) == [Place.row, .row], "a run of one, then the failed step: \(places)")
        #expect(Self.run(places[3])?.rows == [3, 4])
        #expect(places[4] == Place.folded)
        #expect(Array(places[5 ... 6]) == [Place.row, .row], "the step waiting for the person or its card folded: \(places)")
        #expect(model.rows[6].kind.asks)
        #expect(Self.places(model, holding: 5)[6] == Place.row, "the card hid while its step was held")
    }

    /// The open step the working line speaks for is no step of a run, its line said once there;
    /// another still running is said live on the run's line while the turn is open, and as one
    /// counted once it has ended.
    @Test func theOpenStepIsTheWorkingLinesAndAnotherRunningIsSaidLive() async throws {
        let running: [Item] = [("tool", ["id": "b", "words": "Run b"]), ("tool", ["id": "c", "words": "Run c"])]
        let model = try await Self.model(Self.go, Self.ran("a"), running)
        let places = Self.places(model, holding: 3)
        let run = try #require(Self.run(places[1]), "\(places)")
        #expect(run.rows == [1, 2] && run.live?.id == "b")
        #expect(run.summary == "Ran 2 commands" && places[3] == Place.row)
        let ended = try await Self.model(Self.go, Self.ran("a"), running, [("turn_ended", [:])])
        let counted = try #require(Self.run(Self.places(ended)[1]))
        #expect(counted.rows == [1, 2, 3] && counted.live == nil, "a step of a turn that ended is said live")
        #expect(counted.summary == "Ran 3 commands")
    }

    /// A run opens by any of its rows: its steps then take room, each drawn as its own row; shut,
    /// they fold again. The conversation opens and shuts the run its person clicks.
    @Test func aRunOpensToShowItsStepsAndShutsToFoldThem() async throws {
        let desk = try ChatDesk(), readers = ChatReaders()
        let watched = Watched(conversation(desk, chat: five, readers: readers))
        let steps: [Item] = Self.ran("a") + Self.ran("b") + Self.ran("c")
        for (type, fields) in steps + [("turn_ended", [:])] {
            try desk.append(type, to: five, fields)
        }
        watched.conversation.follow(readers)
        await watched.until { $0.model.state == .yourTurn }
        let conversation = watched.conversation
        conversation.toggle(try #require(Self.worked(conversation.places[0])))
        let shut = try #require(Self.run(conversation.places[0]))
        #expect(!shut.open && conversation.places.dropFirst().allSatisfy { $0 == Place.folded })
        conversation.toggle(shut)
        let open = try #require(Self.run(conversation.places[0]))
        #expect(open.open && open.rows == shut.rows)
        #expect(conversation.places.dropFirst().allSatisfy { $0 == Place.row && $0.takesRoom })
        let byItsLast = ChatRuns.places(conversation.model, holding: nil, open: [conversation.model.rows[2].id])
        #expect(Self.run(byItsLast[0])?.open == true, "its last row did not open the run")
        conversation.toggle(open)
        #expect(conversation.places == ChatRuns.places(conversation.model, holding: nil, open: [], turnsOpen: conversation.turnsOpened) && conversation.opened.isEmpty)
        conversation.stopFollowing()
    }

    /// An answered permission is said on its call's row, asked before the call or after it, its own
    /// row taking no room; one open stays a card, one withdrawn its own line, and a sub-agent's,
    /// whose call's row is under the sub-agent's, too.
    @Test func anAnsweredPermissionIsSaidOnItsCallsRow() async throws {
        let tool: [Item] = [("tool", [:])], asked: [Item] = [("permission", [:])]
        let allowed: [Item] = [("answered", ["request": "req-2", "decision": "allow"])]
        let after = try await Self.model(Self.go, tool, asked, allowed, [("tool_done", [:])])
        let afterTool = try #require(after.rows[1].tool)
        #expect(afterTool.permission?.id == "req-2" && afterTool.permission?.closed != nil)
        #expect(Self.places(after) == [Place.row, .row, .folded])
        #expect(ChatWords.outcome(afterTool, harness: "Codex", person: "dana", on: .mac) == "Allowed")
        let denied = try await Self.model(Self.go, tool, asked, [("answered", ["request": "req-2", "decision": "deny", "by": "uday"]), ("tool_done", ["failed": true])])
        let refused = try #require(denied.rows[1].tool)
        #expect(ChatWords.outcome(refused, harness: "Codex", person: "dana", on: .mac) == "Not allowed · uday · failed")
        #expect(Self.places(denied) == [Place.row, .row, .folded])
        let before = try await Self.model(Self.go, asked, allowed, tool)
        #expect(before.rows[2].tool?.permission?.id == "req-2")
        #expect(Self.places(before) == [Place.row, .folded, .row])
        let open = try await Self.model(Self.go, tool, asked)
        #expect(open.rows[1].tool?.permission == nil && open.rows[2].kind.asks)
        #expect(Self.places(open) == [Place.row, .row, .row])
        let withdrawn = try await Self.model(Self.go, tool, asked, [("withdrawn", ["id": "req-2"])])
        #expect(withdrawn.rows[1].tool?.permission == nil && Self.places(withdrawn)[2] == Place.row)
        let sub = try await Self.model(Self.go, [("tool", ["id": "toolu_sub"]), ("tool", ["id": "toolu_cmd", "under": "toolu_sub"])], asked, allowed)
        #expect(Self.places(sub).last == Place.row, "a sub-agent's permission, whose call's row the conversation does not draw, left its line")
    }

    /// A call asked about again after its row took the first answer keeps the second asking a card:
    /// only the answered permission its row says is folded.
    @Test func aCallAskedAboutAgainKeepsItsSecondCard() async throws {
        let answered: [Item] = [("permission", ["id": "1"]), ("answered", ["request": "1", "decision": "allow"])]
        let model = try await Self.model(Self.go, [("tool", [:])], answered, [("permission", ["id": "2"])])
        #expect(model.rows[1].tool?.permission?.id == "1" && model.rows[3].kind.asks)
        #expect(Self.places(model)[3] == Place.row, "the second asking was folded away")
    }

    static let ended: [Item] = [("turn_ended", [:])]

    /// Once a turn with steps has ended, what it did before its last words, its words before them
    /// included, is one line, the first such row drawing it; its last words stay in sight under it.
    /// Opened, its rows are as they were, a run still folded; while the turn runs, nothing is.
    @Test func anEndedTurnsWorkIsOneLineAboveItsLastWords() async throws {
        let work = Self.go + Self.text("I'll check the clock.") + Self.ran("a") + Self.ran("b") + Self.text("Done.")
        let running = try await Self.model(work)
        #expect(Self.places(running) == [Place.row, .row, Self.places(running)[2], .folded, .row] && Self.run(Self.places(running)[2]) != nil)
        let model = try await Self.model(work, Self.ended)
        let shut = Self.places(model), line = try #require(Self.worked(shut[1]), "\(shut)")
        #expect(line.rows == [1, 2, 3] && !line.open && line.first == .row && line.id == model.rows[1].id)
        #expect(Array(shut[2...]) == [Place.folded, .folded, .row], "the last words or a step: \(shut)")
        let opened = ChatRuns.places(model, holding: nil, open: [], turnsOpen: [line.id])
        #expect(Self.worked(opened[1])?.open == true && Self.run(opened[2])?.rows == [2, 3] && Array(opened[3...]) == [Place.folded, .row])
        let wordless = try await Self.model(Self.go, Self.text("Hi!"), Self.ended)
        #expect(Self.places(wordless) == [Place.row, .row], "a turn with no steps took a line")
        let stepsLast = try await Self.model(Self.go, Self.text("On it."), Self.ran("a"), Self.ended)
        #expect(Self.places(stepsLast) == [Place.row, Self.places(stepsLast)[1], .folded] && Self.worked(Self.places(stepsLast)[1])?.rows == [1, 2])
    }

    /// A run never reaches across a turn's end: the steps of a turn the agent began by itself are
    /// a run of their own, the ended turn's step under its line.
    @Test func aRunEndsWithItsTurn() async throws {
        let model = try await Self.model(Self.go, Self.ran("a"), Self.ended, [("self_started", [:])], Self.ran("b"), Self.ran("c"))
        let places = Self.places(model)
        #expect(Self.worked(places[1])?.rows == [1] && Self.run(places[2])?.rows == [2, 3], "\(places)")
    }

    /// A step that failed, a stop, a refusal, Sail's words and a turn's failure stay in sight after
    /// the line; a card still waiting has no line over it, its turn not ended.
    @Test func whatWentWrongOrWaitsStaysInSight() async throws {
        let stopped = try await Self.model(Self.go, Self.ran("a"), Self.ran("b", failed: true), [("refused", [:]), ("told", [:])], Self.text("Done."), [("interrupted", [:])])
        let places = Self.places(stopped)
        #expect(Self.worked(places[1])?.rows == [1], "\(places)")
        #expect(Array(places[2...]) == [Place.row, .row, .row, .row, .row], "\(places)")
        let failed = try await Self.model(Self.go, Self.ran("a"), Self.text("Trying."), [("failed", ["words": "The model stopped."])], Self.ended)
        #expect(Self.worked(Self.places(failed)[1]) != nil && Self.places(failed)[2...] == [Place.row, .row])
        let waiting = try await Self.model(Self.go, Self.ran("a"), [("tool", ["id": "toolu_cmd", "words": "Run the tests"]), ("permission", [:])])
        #expect(Self.places(waiting).allSatisfy { Self.worked($0) == nil } && Self.places(waiting).last == Place.row)
    }

    /// The line says the time from the person's message to the turn's end, as the ChatGPT app does.
    @Test func theLineSaysHowLongTheTurnWorked() async throws {
        let model = try await Self.model([("message", ["text": "go", "at": "2026-11-11T09:00:00.900Z"])], Self.ran("a"), Self.text("Done."), [("turn_ended", ["at": "2026-11-11T09:01:12.950Z", "duration_ms": 0])])
        #expect(Self.worked(Self.places(model)[1])?.words == "Worked for 1m 12s")
        let start = Date(timeIntervalSince1970: 0)
        let said = [0, 39, 60, 72, 3599, 3600, 3780, 7322].map { ChatWords.worked(start, to: start.addingTimeInterval(Double($0))) }
        #expect(said == ["Worked for 0s", "Worked for 39s", "Worked for 1m", "Worked for 1m 12s", "Worked for 59m 59s", "Worked for 1h", "Worked for 1h 3m", "Worked for 2h 2m"])
        #expect(ChatWords.worked(start, to: start.addingTimeInterval(-5)) == "Worked for 0s")
    }

    /// A run's words: each kind in the order it first came, counted, a file once however often it
    /// was edited or read, and named where there is one.
    @Test func aRunSaysItsStepsByKindAndCount() throws {
        let line = try Self.command("ls", words: "ls")
        let search = try Self.call(["type": "search", "what": "TODO"], kind: "search")
        let fetch = try Self.call(["type": "fetch", "address": "https://example.com"], kind: "web")
        let other = try Self.call(["type": "other", "name": "tracker_lookup", "input": "{}"], kind: "mcp")
        let reads = try ["a.swift", "b.swift", "src/c.swift", "d.swift"].map { try Self.call(["type": "read", "path": $0], kind: "read") }
        #expect(ChatWords.steps([line, line, line]) == "Ran 3 commands")
        let json: [String: Any] = ["id": "t", "kind": "command", "clipped": false, "detail": Self.detail(["type": "command", "line": "ls", "background": false])]
        let wordless = try JSONDecoder().decode(ChatItem.Tool.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(wordless.words == nil)
        #expect(ChatWords.steps([wordless, wordless]) == "Ran 2 commands", "a call with no words")
        #expect(ChatWords.target(of: wordless) == "ls")
        let hello = try Self.edit("/home/dev/workspace/hello.md"), a = try Self.edit("a.txt"), b = try Self.edit("b.txt")
        #expect(ChatWords.steps([hello, hello]) == "Edited hello.md")
        #expect(ChatWords.steps([a, line, b]) == "Edited 2 files, ran a command")
        #expect(ChatWords.steps(reads) == "Read 4 files")
        #expect(ChatWords.steps([search, fetch, other, search, fetch, other]) == "Searched 2 times, fetched 2 pages, used 2 tools")
        let unnamed = try Self.call(["type": "edit", "changes": [[String: any Sendable]]()], kind: "edit")
        #expect(ChatWords.steps([line, search, fetch, other, unnamed]) == "Ran a command, searched, fetched a page, used a tool, edited a file")
    }

    /// A row says what its call acted on only where that says more than its words: a command run
    /// by a shell around the same words (the screenshot's printf, the heredocs of 5 and 7 December,
    /// the last cut for length, the sed whose line closes its quotes around each `$`, two lines,
    /// one line of 2,000 characters), or the same words again, says nothing more. A line that runs
    /// more than the words, cut for length or not, is said.
    @Test func aRowSaysItsTargetOnlyWhereItSaysMoreThanItsWords() throws {
        let said: [CommandCall] = [
            .appended, .heredoc, .clippedHeredoc, .requoted, .twoLines, .long, CommandCall(words: "ls -la", line: "ls -la"),
            CommandCall(words: "make test", line: "sh -c 'make test'"), CommandCall(words: "make", line: "/usr/bin/zsh -l -c make"),
        ]
        for repeated in said {
            #expect(ChatWords.target(of: try Self.command(repeated)).isEmpty, "\(repeated.line.prefix(40)) is said again")
        }
        let saying: [CommandCall] = [
            .pixelColors, .cornerPixel, CommandCall(words: "git status", line: "/bin/bash -lc 'cd /home/dev/workspace && git status'"),
            CommandCall(words: "git status", line: "/bin/bash -lc 'cd /home/dev/workspace && git status'", clipped: true), CommandCall(words: "List the files", line: "ls -la"),
            CommandCall(words: "bash", line: "bash -lc 'make'"), CommandCall(words: "make", line: "bash -lc 'make' all"), CommandCall(words: "make", line: "bash -lc 'make'; rm -r out"),
        ]
        for more in saying {
            #expect(ChatWords.target(of: try Self.command(more)) == more.line, "\(more.line.prefix(40)) is not said")
        }
        #expect(ChatWords.target(of: try Self.call(["type": "read", "path": "README.md"], kind: "read", words: "README.md")).isEmpty)
        let change: [String: any Sendable] = ["kind": "change", "path": "/home/dev/workspace/hello.md", "everywhere": false, "clipped": false]
        let file = try Self.call(["type": "edit", "changes": [change]], kind: "edit", words: "File hello.md")
        #expect(ChatWords.target(of: file) == "/home/dev/workspace/hello.md")
    }

    /// A row opens to show what its call did whole: the target it says, or where it says none the
    /// whole target where the words were cut for length, else the words.
    @Test func aRowOpensToTheWholeCommand() throws {
        let (clipped, heredoc, cornerPixel) = (try Self.command(.clippedHeredoc), try Self.command(.heredoc), try Self.command(.cornerPixel))
        #expect(CommandCall.clippedHeredoc.words.unicodeScalars.count == 120)
        #expect(ChatWords.whole(of: clipped) == CommandCall.clippedHeredoc.line)
        #expect(ChatWords.whole(of: heredoc) == CommandCall.heredoc.words && ChatWords.whole(of: cornerPixel) == CommandCall.cornerPixel.line)
        #expect(ChatWords.whole(of: try Self.call(["type": "command", "background": false], words: CommandCall.twoLines.words)) == CommandCall.twoLines.words)
    }
}
