import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import Testing

/// What Kept and a file's diff say, from the recorded wire (WIRE.md 4q, 4zr W6): the person's points apart from Sail's, each named
/// and aged; Sail's folded past a few; a diff's summary, its hunks' heads and each line's kind, numbers and words to VoiceOver; and
/// the states with no lines to show.
@Suite struct KeptFactsTests {
    private static let utc = TimeZone(identifier: "UTC") ?? .current
    private static let kept = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-12-14T22:00:00.000Z")) ?? .distantPast

    private func recorded<Response>(_ name: String, _ endpoint: Endpoint<Response>) throws -> Response {
        let exchange = try Goldens.object("wire/\(name).json")
        let response = try #require(exchange["response"] as? [String: Any])
        let body = try JSONSerialization.data(withJSONObject: try #require(response["body"]))
        return try endpoint.decode(HTTPResponse(status: response["status"] as? Int ?? 200, body: body))
    }

    private func point(_ id: String, _ kind: Checkpoint.Kind, label: String? = nil, minutesAgo: Double) -> Checkpoint {
        Checkpoint(id: id, snapshotName: id, kind: .known(kind), label: label, createdAt: Self.kept.addingTimeInterval(-minutesAgo * 60))
    }

    @Test func theRecordedPointIsTheirsNamedByItsLabelAndAgedAsOfNow() throws {
        let read = try recorded("thread-checkpoints", .checkpoints(thread: "t"))
        let list = CheckpointList(read.checkpoints, now: Self.kept.addingTimeInterval(40 * 60), timeZone: Self.utc)
        #expect(list.yours.map(\.title) == ["Before widget refactor"] && list.yours.map(\.when) == ["40 min ago"])
        #expect(list.automatic.isEmpty && list.hidden == 0 && !list.isEmpty)
    }

    /// A point kept before an agent's turn names that agent where the server does (WIRE.md 4zt Y3); one it names no agent of says
    /// the words it said before.
    @Test func anAutomaticPointNamesTheAgentWhoseTurnItCameBefore() throws {
        let read = try recorded("thread-checkpoints-auto-agent", .checkpoints(thread: "t"))
        let list = CheckpointList(read.checkpoints, now: Self.kept.addingTimeInterval(60), timeZone: Self.utc)
        #expect(list.automatic.map(\.title) == ["Before Claude Code’s turn"] && list.yours.map(\.title) == ["Before refactor"])
        let auto = try #require(read.checkpoints.first)
        #expect(auto.agent == "claude-code" && auto.turnID == "00000000-0000-7000-8000-000000000177.1")
        #expect(CheckpointWords.before(turnOf: nil) == "Before a turn" && CheckpointWords.before(turnOf: "  ") == "Before a turn")
    }

    /// What changed since a point, as the recorded answer says it (WIRE.md 4zt Y1): each file by its name over its folder, marked as
    /// Files' Changed marks it; the server's count; the line under a point's title.
    @Test func theFilesChangedSinceAPointAreMarkedAsFilesMarksThemAndCounted() throws {
        let since = ChangedSince(try recorded("thread-documents-base-checkpoint", .documents(thread: "t", changedSince: "cp")))
        #expect(since.files.map(\.name) == ["release-notes.md", "App.swift", "Legacy.swift"] && since.files.map(\.folder) == ["docs", "src", "src"])
        #expect(since.files.map(\.mark) == ["A", "M", "D"] && since.files.map(\.said) == ["Added", "Modified", "Deleted"])
        #expect(since.files.map(\.path) == ["docs/release-notes.md", "src/App.swift", "src/Legacy.swift"])
        #expect(since.count == 3 && !since.partial && !since.isEmpty)
        let cut = ChangedSince(ThreadDocuments(documents: [], truncated: true, changedCount: 1_240))
        #expect(cut.count == 1_240 && cut.partial && !cut.isEmpty && ChangedSince(ThreadDocuments(documents: [], changedCount: 0)).isEmpty)
        #expect(cut.said == "1,240+ files changed since" && cut.counted == "1,240+", "a partial count is a floor")
        #expect(since.said == "3 files changed since" && since.counted == "3")
        #expect(CheckpointWords.changed(0) == "Nothing changed since" && CheckpointWords.changed(1) == "1 file changed since")
        #expect(CheckpointWords.changed(1_240) == "1,240 files changed since")
    }

    /// A computer on a person's own Mac keeps no points (WIRE.md 4zt Y4), as the thread's computer says of itself (W8).
    @Test func aComputerOnAPersonsOwnMacKeepsNoPoints() throws {
        let remote = try #require(try Goldens.object("wire/stream-computer-changed-remote-runner.json")["data"] as? [String: Any])
        let object = try JSONSerialization.data(withJSONObject: try #require(remote["object"]))
        let mac = try SailJSON.decode(ChannelThread.Computer.self, from: object, route: "computer.changed")
        #expect(!mac.keepsPoints)
        #expect(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running)).keepsPoints, "the server's own computer")
        let cloud = ChannelThread.Computer(kind: .known(.workspace), state: .known(.running), runnerID: "r", runnerName: "box", runnerKind: "cloud_incus")
        #expect(cloud.keepsPoints)
    }

    /// A partial scan that counted nothing never says nothing changed: its count covers only what the server looked through.
    @Test func aPartialListThatCountedNoneIsNotNothingChanged() {
        let scanned = ChangedSince(ThreadDocuments(documents: [], truncated: true, changedCount: 0))
        #expect(!scanned.isEmpty, "a partial scan said nothing changed")
        #expect(scanned.said == nil)
    }

    @Test func sailsPointsAreNamedByTheirKindNewestFirstAndFoldedPastAFew() {
        let points = [
            point("a", .autoPreTurn, minutesAgo: 60), point("b", .manual, minutesAgo: 5), point("c", .preRestore, minutesAgo: 2),
            point("d", .autoPreTurn, minutesAgo: 90), point("e", .autoPreTurn, minutesAgo: 120), point("f", .manual, label: " ", minutesAgo: 30),
        ]
        let list = CheckpointList(points, now: Self.kept, timeZone: Self.utc)
        #expect(list.yours.map(\.id) == ["b", "f"] && list.yours.map(\.title) == ["Restore point", "Restore point"])
        #expect(list.automatic.map(\.id) == ["c", "a", "d"] && list.automatic.map(\.title) == ["Before a restore", "Before a turn", "Before a turn"])
        #expect(list.hidden == 1 && CheckpointWords.showMore(list.hidden) == "Show 1 more")
        let all = CheckpointList(points, showsAll: true, now: Self.kept, timeZone: Self.utc)
        #expect(all.automatic.map(\.id) == ["c", "a", "d", "e"] && all.hidden == 0)
        #expect(CheckpointList([], now: Self.kept).isEmpty)
    }

    @Test func aPointOfAnEarlierDayIsSaidByItsDayAndTime() {
        let now = Self.kept.addingTimeInterval(24 * 3600)
        #expect(CheckpointWords.when(Self.kept, now: now, timeZone: Self.utc) == "Yesterday at 22:00")
        #expect(CheckpointWords.kept("40 min ago") == "Saved 40 min ago")
    }

    @Test func theRecordedDiffSaysHowTheFileChangedLineByLine() throws {
        let facts = DiffFacts(try recorded("thread-document-diff", .documentDiff(thread: "t", path: "src/App.swift")))
        #expect(facts.name == "App.swift" && facts.folder == "src")
        #expect(facts.summary == "Modified · 2 added · 1 removed · since the last commit")
        guard case let .hunks(hunks) = facts.body else { Issue.record("no hunks"); return }
        #expect(hunks.map(\.head) == ["Lines 1–4"])
        let lines = try #require(hunks.first).lines
        #expect(lines.map(\.kind) == [.kept, .deleted, .added, .kept, .added])
        #expect(lines.map(\.old) == [1, 2, nil, 3, nil] && lines.map(\.new) == [1, nil, 2, 3, 4])
        #expect(lines.map(\.id) == [0, 1, 2, 3, 4])
        #expect(lines.map(\.said) == [
            "Unchanged, line 1: import Foundation", "Removed, line 2: let version = 1", "Added, line 2: let version = 2",
            "Unchanged, line 3: let appName = \"Sail\"", "Added, line 4: let interactive = true",
        ])
    }

    @Test func aDiffSinceAPointNamesItAndAFileWithNoLinesSaysWhy() {
        let added = DocumentDiff(
            path: "notes.md", base: "cp_1", kind: .known(.markdown), status: .known(.added), changed: true, additions: 1, deletions: 0,
            hunks: [DocumentDiff.Hunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 1, lines: [DocumentDiff.Line(op: .known(.add), text: "Hi", newLine: 1)])]
        )
        let facts = DiffFacts(added, since: "Before widget refactor")
        #expect(facts.summary == "Added · 1 added · since Before widget refactor" && facts.folder.isEmpty)
        if case let .hunks(hunks) = facts.body { #expect(hunks.map(\.head) == ["Line 1"]) } else { Issue.record("no hunks") }
        let removed = DocumentDiff(
            path: "a/b.md", base: "HEAD", kind: .known(.markdown), status: .known(.deleted), changed: true, additions: 0, deletions: 3,
            hunks: [DocumentDiff.Hunk(oldStart: 4, oldCount: 3, newStart: 0, newCount: 0, lines: [])]
        )
        if case let .hunks(hunks) = DiffFacts(removed).body { #expect(hunks.map(\.head) == ["Lines 4–6"]) } else { Issue.record("no hunks") }
        let binary = DocumentDiff(path: "logo.png", base: "HEAD", kind: .known(.other), status: .known(.modified), binary: true, changed: true, additions: 0, deletions: 0, hunks: [])
        #expect(DiffFacts(binary).body == .none(CheckpointWords.binary) && DiffFacts(binary).summary == "Modified · since the last commit")
        let same = DocumentDiff(path: "a.md", base: "HEAD", kind: .known(.markdown), status: .known(.unchanged), changed: false, additions: 0, deletions: 0, hunks: [])
        #expect(DiffFacts(same).body == .none("No changes since the last commit"))
        let large = DiffFacts(tooLarge: "data/huge.txt", words: "Document exceeds the 2 MiB diff size limit.")
        #expect(large.name == "huge.txt" && large.folder == "data" && large.summary == nil && large.body == .tooLarge("Document exceeds the 2 MiB diff size limit."))
    }
}
