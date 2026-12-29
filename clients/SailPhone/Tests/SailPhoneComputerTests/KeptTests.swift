import Foundation
import SailAPI
import SailFiles
import SailPanels
@testable import SailPhoneComputer
import SailPhoneSession
import SailPhoneSessionDemo
import SailPhoneShell
import SailPhoneShellDemo
import SailSession
import SailTerminalWire
import Testing

/// Kept and a file's changes on the phone: one visit of a thread's points and diffs while a page of them is on the shell's path; the
/// point's sheet's steps; the diff page's words, its base's menu and Open file; a changed row opening what changed in it.
@MainActor
@Suite struct KeptTests {
    private static let thread = "t1"

    @Test func everyPageOfAThreadsPointsSharesOneVisitLetGoOnceNoneIsOnThePath() {
        let shell = PhoneShellModel(phase: .signedIn(FakeShell.me))
        let hub = KeptHub(reach: { nil }, shell: shell)
        shell.push(.thread(Self.thread))
        shell.push(.sandbox(thread: Self.thread))
        let points = hub.points(Self.thread)
        let diffs = hub.diffs(Self.thread)
        shell.push(.kept(thread: Self.thread))
        #expect(hub.points(Self.thread) === points && hub.diffs(Self.thread) === diffs)
        hub.leave(Self.thread)
        #expect(hub.points(Self.thread) === points, "a page under another is still on the path")
        shell.pop(.kept(thread: Self.thread))
        shell.pop(.sandbox(thread: Self.thread))
        hub.leave(Self.thread)
        #expect(hub.points(Self.thread) !== points && hub.diffs(Self.thread) !== diffs, "the next visit reads them again")
    }

    @Test func aDiffIsLetGoWhenItsPageGoesAndEveryDiffOnceARestoreIsDone() {
        let shell = PhoneShellModel(phase: .signedIn(FakeShell.me))
        let hub = KeptHub(reach: { nil }, shell: shell)
        shell.push(.thread(Self.thread))
        shell.push(.sandbox(thread: Self.thread))
        shell.push(.threadDiff(thread: Self.thread, path: "a.md", base: nil))
        let diffs = hub.diffs(Self.thread)
        diffs.read("a.md")
        diffs.read("b.md")
        hub.leave(Self.thread, diff: "a.md")
        #expect(diffs.files["a.md"] != nil, "its page is still on the path")
        shell.pop(.threadDiff(thread: Self.thread, path: "a.md", base: nil))
        hub.leave(Self.thread, diff: "a.md")
        #expect(diffs.files["a.md"] == nil && diffs.files["b.md"] != nil && hub.diffs(Self.thread) === diffs, "one file let go, the visit kept")
        hub.restored(Self.thread)
        #expect(diffs.files.isEmpty, "a restore lets every diff go")
    }

    /// The computer's page takes the thread's points from the hub once it offers them, outside its drawing: one visit, read once.
    @Test func theComputersPageOffersKeptToItsOwnerOfAComputerThatKeepsPoints() {
        let now = Date(timeIntervalSince1970: 1_795_770_000)
        func page(_ state: ChannelThread.Computer.State, owner: String) -> SandboxPageModel {
            let computer = ChannelThread.Computer(kind: .known(.workspace), state: .known(state), since: now)
            let thread = ChannelThread(
                id: Self.thread, channelID: "c1", title: "Northwind renewal", visibility: .known(.channel), owner: owner, participants: [owner],
                last: .init(seq: 1, author: owner, text: "Hi", at: now), lastReadSeq: 1, computer: computer, createdAt: now
            )
            return SandboxPageModel(thread: thread, me: "fde_me", facts: nil, ending: nil, endOutcome: nil, deleted: false, ownerName: nil, terminals: nil, now: now)
        }
        #expect(SandboxScreen.offersKept(page(.running, owner: "fde_me")) && SandboxScreen.offersKept(page(.stopped, owner: "fde_me")))
        #expect(!SandboxScreen.offersKept(page(.running, owner: "fde_ada")) && !SandboxScreen.offersKept(page(.starting, owner: "fde_me")))
        #expect(!SandboxScreen.offersKept(page(.running, owner: "fde_me"), keepsPoints: false), "a Mac's own computer is offered no Kept")
        let hub = KeptHub(reach: { nil }, shell: PhoneShellModel(phase: .signedIn(FakeShell.me)))
        #expect(hub.points(Self.thread) === hub.points(Self.thread), "the page's second appearance takes the visit the hub holds")
    }

    // MARK: What changed since a point, and Kept live (WIRE.md 4zt)

    private static let goldens = DemoGoldens(
        root: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "SailKit/Tests/Goldens")
    )

    /// A hub over the demo server answering the demo computer's thread as `changes` and `kept` say, and that server.
    private func served(_ changes: DemoComputer.Changes = .few, kept: DemoComputer.Kept = .loaded) -> (KeptHub, PhoneShellModel, DemoServer) {
        let server = DemoServer(goldens: Self.goldens, scripts: [DemoComputer(kept: kept, changes: changes)])
        let client = SailClient(transport: server, token: "demo")
        let shell = PhoneShellModel(phase: .signedIn(FakeShell.me))
        return (KeptHub(reach: { client }, shell: shell), shell, server)
    }

    /// How many times the demo server was asked `path` (its query aside).
    private func asked(_ server: DemoServer, _ path: String) async -> Int {
        await server.asked.filter { $0.path.split(separator: "?").first.map(String.init) == path }.count
    }

    /// Yields until `condition` holds, counted in turns.
    private func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0 ..< 5000 {
            if await condition() { return true }
            await Task.yield()
        }
        return await condition()
    }

    @Test func theDemosChangesSinceAPointAnswerEachCaseAsTheWireShapesIt() async throws {
        let path = "/v1/threads/\(DemoComputer.thread)/documents?base=cp_demo_1"
        let endpoint: Endpoint<ThreadDocuments> = .documents(thread: DemoComputer.thread, changedSince: "cp_demo_1")
        func since(_ changes: DemoComputer.Changes) async throws -> ChangedSince {
            let answer = await DemoComputer(changes: changes).answer(HTTPRequest(method: .get, path: path), goldens: Self.goldens)
            return ChangedSince(try endpoint.decode(try #require(answer)))
        }
        let few = try await since(.few)
        #expect(few.files.map(\.mark) == ["M", "A", "D"] && few.count == 3 && !few.partial)
        let many = try await since(.many), none = try await since(.none)
        #expect(many.count == 46 && none.isEmpty)
        let cut = try await since(.truncated)
        #expect(cut.partial && cut.files.count == 8)
        let refused = await DemoComputer(kept: .refused).answer(HTTPRequest(method: .get, path: "/v1/threads/\(DemoComputer.thread)/computer/checkpoints"), goldens: Self.goldens)
        #expect(throws: SailError.self) { _ = try Endpoint<ThreadCheckpoints>.checkpoints(thread: DemoComputer.thread).decode(try #require(refused)) }
    }

    /// What changed since a point is read once as its sheet shows, and let go as the sheet goes unless its page is on the path.
    @Test func whatChangedSinceAPointIsLetGoAsItsSheetGoesUnlessItsPageShows() async {
        let (hub, shell, server) = served()
        let thread = DemoComputer.thread
        shell.push(.thread(thread))
        shell.push(.sandbox(thread: thread))
        shell.push(.kept(thread: thread))
        let changes = hub.changes(thread)
        changes.read("cp_demo_1")
        #expect(await eventually { if case .read? = changes.points["cp_demo_1"] { true } else { false } })
        hub.leave(thread, changesSince: "cp_demo_1")
        #expect(changes.points["cp_demo_1"] == nil, "the sheet went and no page shows it")
        changes.read("cp_demo_1")
        shell.push(.keptChanges(thread: thread, checkpoint: "cp_demo_1"))
        hub.leave(thread, changesSince: "cp_demo_1")
        #expect(changes.points["cp_demo_1"] != nil && hub.changes(thread) === changes, "its page shows it: the sheet's read is the page's")
        shell.pop(.keptChanges(thread: thread, checkpoint: "cp_demo_1"))
        hub.leave(thread, changesSince: "cp_demo_1")
        #expect(changes.points["cp_demo_1"] == nil)
        #expect(await eventually { await asked(server, "/v1/threads/\(thread)/documents") == 2 })
    }

    /// A started session over `server`, live.
    private func session(_ server: DemoServer) async -> PhoneSession {
        let store = SessionStore(client: SailClient(transport: server, token: "demo"))
        let session = PhoneSession(store: store, drafts: SessionDrafts(defaults: nil) { nil })
        session.start()
        _ = await eventually { session.store.connection == .live }
        return session
    }

    /// `checkpoints.changed` of thread `thread`, as the server tells it, at event `id`.
    private func told(_ thread: String, id: Int) -> [UInt8] {
        DemoServer.sse("change", id: id, ["type": "checkpoints.changed", "channel_id": "", "object": ["thread_id": thread], "schema_version": 1])
    }

    /// Lets every read on its way answer: turns enough for an extra read to have been asked, which the counts after it would show.
    private func settle() async {
        for _ in 0 ..< 2000 { await Task.yield() }
    }

    /// The hub hears the session itself: a thread's checkpoints told changed read that thread's points and what changed since each
    /// held once, however many pages watch, and a later change of another thread's reads nothing of this one. Counted once every read
    /// on its way has answered.
    @Test func aChangeToldReadsItsThreadOnceHoweverManyPagesWatchAndNoOtherThread() async {
        let (hub, shell, server) = served(kept: .loaded)
        let thread = DemoComputer.thread
        let session = await session(server)
        hub.watch(session)
        hub.watch(session)
        shell.push(.sandbox(thread: thread))
        let points = hub.points(thread)
        hub.changes(thread).read("cp_demo_1")
        let route = "/v1/threads/\(thread)/computer/checkpoints", since = "/v1/threads/\(thread)/documents"
        #expect(await eventually { if case .listed = points.list { true } else { false } })
        #expect(await eventually { await asked(server, since) == 1 })
        await settle()
        await server.emit(told(thread, id: 1_001))
        #expect(await eventually { await asked(server, route) == 2 })
        #expect(await eventually { await asked(server, since) == 2 })
        await settle()
        await server.emit(told("t-other", id: 1_002))
        await settle()
        let reads = (await asked(server, route), await asked(server, since))
        #expect(reads.0 == 2 && reads.1 == 2, "one change of this thread's and one of another's were \(reads) reads")
        await server.emit(told(thread, id: 1_003))
        #expect(await eventually { await asked(server, route) == 3 })
        await settle()
        #expect(await asked(server, route) == 3)
        session.stop()
    }

    /// After a break in the stream every thread the hub holds is read again once; nothing is told of a thread it does not hold.
    @Test func afterABreakEveryThreadHeldIsReadAgainOnce() async {
        let (hub, shell, server) = served(kept: .loaded)
        let thread = DemoComputer.thread
        let session = await session(server)
        hub.watch(session)
        shell.push(.sandbox(thread: thread))
        let points = hub.points(thread)
        let route = "/v1/threads/\(thread)/computer/checkpoints"
        #expect(await eventually { if case .listed = points.list { true } else { false } })
        await settle()
        await server.dropStreams()
        _ = await eventually { session.store.connection == .reconnecting }
        session.store.reconnectNow()
        #expect(await eventually { await asked(server, route) == 2 }, "the break's changes were not read")
        await settle()
        #expect(await asked(server, route) == 2)
        session.stop()
    }

    /// A restore of the person's own lets go of the diffs and reads what changed since each point again.
    @Test func aRestoreReadsWhatChangedSinceAgain() async {
        let (hub, shell, server) = served()
        let thread = DemoComputer.thread
        shell.push(.kept(thread: thread))
        let changes = hub.changes(thread)
        changes.read("cp_demo_1")
        let since = "/v1/threads/\(thread)/documents"
        #expect(await eventually { await asked(server, since) == 1 })
        hub.restored(thread)
        #expect(await eventually { await asked(server, since) == 2 }, "a restore left what changed since as it was")
    }

    /// The page of what changed since a point goes once the point is gone: the server no longer has it, or the list no longer holds it.
    @Test func thePageOfWhatChangedSinceAPointGoesOnceThePointIsGone() {
        let now = Date(timeIntervalSince1970: 1_795_770_000)
        let held = Checkpoint(id: "cp_1", snapshotName: "s", kind: .known(.manual), createdAt: now)
        #expect(KeptChangesScreen.gone(.gone, from: nil, checkpoint: "cp_1"))
        #expect(!KeptChangesScreen.gone(.reading, from: .listed([held]), checkpoint: "cp_1"))
        #expect(KeptChangesScreen.gone(.reading, from: .listed([]), checkpoint: "cp_1"), "deleted elsewhere")
        #expect(!KeptChangesScreen.gone(nil, from: .reading, checkpoint: "cp_1"))
        #expect(PointSince(.gone) == PointSince(.gone) && !PointSince(.gone).offersChanges)
        let partial = PointSince(.read(ChangedSince(ThreadDocuments(documents: [], truncated: true, changedCount: 0))))
        #expect(partial.offersChanges && partial.words == nil, "a partial scan that counted none said nothing changed")
        let floor = PointSince(.read(ChangedSince(ThreadDocuments(documents: [], truncated: true, changedCount: 12))))
        #expect(floor.words == "12+ files changed since")
    }

    /// The point's sheet says how many files changed since, holding the count's shape while it is read; See what changed since stands
    /// unless the server said nothing changed.
    @Test func aPointsSheetSaysHowManyChangedSinceAndOffersThemUnlessNothingDid() {
        let reading = PointSince(.reading)
        #expect(reading.reading && reading.words == "12 files changed since" && reading.offersChanges)
        #expect(PointSince(nil) == reading)
        let none = PointSince(.read(ChangedSince(ThreadDocuments(documents: [], changedCount: 0))))
        #expect(none.words == "Nothing changed since" && !none.offersChanges && !none.reading)
        let some = PointSince(.read(ChangedSince(ThreadDocuments(documents: [], truncated: true, changedCount: 1_240))))
        #expect(some.words == "1,240+ files changed since" && some.offersChanges, "a cut count is a floor")
        let failed = PointSince(.failed("Checkpoint not found."))
        #expect(failed.words == nil && failed.offersChanges, "its page says why")
        #expect(KeptChangesScreen.step(nil) == KeptChangesScreen.step(.reading))
    }

    @Test func aPointsSheetEasesToAnAgentWorkingAndToItsDeleteAskedAgain() {
        #expect(PointStep(restore: nil, delete: nil, confirming: false) == .point)
        #expect(PointStep(restore: .refused("No."), delete: nil, confirming: false) == .point)
        #expect(PointStep(restore: nil, delete: .underWay, confirming: true) == .confirming)
        #expect(PointStep(restore: .turnOpen("An agent turn is currently running in this thread."), delete: nil, confirming: true) == .working)
        #expect(PointStep(restore: .underWay, delete: nil, confirming: false, interrupting: true) == .working, "Stop and restore stays busy in its step")
        #expect(PointStep(restore: .underWay, delete: nil, confirming: false) == .point, "a plain restore is busy on the point")
        #expect(PointStep(restore: .refused("No."), delete: nil, confirming: false, interrupting: true) == .point, "refused, the point says why")
        #expect(KeptWords.working("claude-code") == "Claude Code is working" && KeptWords.working(nil) == "An agent is working")
        #expect(KeptWords.refusal(.refused("Cap reached.")) == "Cap reached." && KeptWords.refusal(.turnOpen("Busy.")) == nil)
        #expect(KeptWords.refusal(.underWay) == nil && KeptWords.refusal(.unconfirmed("Lost.")) == "Lost.")
    }

    @Test func theDiffsSummaryLeavesItsBaseToTheMenuAndOpenFileStandsForAFileThatIsThere() throws {
        #expect(DiffWords.lead("Modified · 4 added · 2 removed · since the last commit") == "Modified · 4 added · 2 removed · since")
        #expect(DiffWords.lead(nil) == "since")
        let deleted = DocumentDiff(path: "docs/handbook.md", base: "HEAD", kind: .known(.markdown), status: .known(.deleted), changed: true, additions: 0, deletions: 1, hunks: [])
        let modified = DocumentDiff(path: "a.md", base: "HEAD", kind: .known(.markdown), status: .known(.modified), changed: true, additions: 1, deletions: 0, hunks: [])
        #expect(!DiffScreen.opens(DocumentDiffRead.Held(base: nil, state: .read(deleted))))
        #expect(DiffScreen.opens(DocumentDiffRead.Held(base: nil, state: .read(modified))))
        #expect(DiffScreen.opens(DocumentDiffRead.Held(base: nil, state: .tooLarge("Too large."))))
        #expect(!DiffScreen.opens(DocumentDiffRead.Held(base: nil, state: .reading)) && !DiffScreen.opens(nil))
        #expect(DiffScreen.shown(DocumentDiffRead.Held(base: nil, state: .tooLarge("Too large."))) == .tooLarge("Too large."))
        #expect(DiffScreen.shown(DocumentDiffRead.Held(base: nil, state: .failed("No."))) == nil)
        #expect(DiffScreen.absolute("docs/a.md", under: FileName("/srv/box/project")) == FileName("/srv/box/project/docs/a.md"), "under the files' own root")
    }

    @Test func aChangedFileUnderTheComputersFolderOpensWhatChangedInItEvenDeleted() {
        let root = FileName("/home/dev/workspace")
        let deleted = ChangedFile(path: FileName("/home/dev/workspace/docs/handbook.md"), state: .known(.deleted), under: root, home: "/home/dev")
        #expect(ChangedRow.relative(deleted, under: root) == "docs/handbook.md" && ChangedRow.opens(deleted, under: root))
        let outside = ChangedFile(path: FileName("/home/dev/notes.txt"), state: .known(.untracked), under: root, home: "/home/dev")
        #expect(ChangedRow.relative(outside, under: root) == nil && ChangedRow.opens(outside, under: root), "outside it, the reader")
        let gone = ChangedFile(path: FileName("/home/dev/old.txt"), state: .known(.deleted), under: root, home: "/home/dev")
        #expect(!ChangedRow.opens(gone, under: root), "deleted and outside: nothing to open")
    }

    @Test func theDemosDiffsAnswerEachCaseAsTheWireShapesIt() throws {
        let path = "/v1/threads/\(DemoComputer.thread)/documents/diff?path="
        let pricing = try Endpoint<DocumentDiff>.documentDiff(thread: DemoComputer.thread, path: "x").decode(DemoDiffs.answer(path + "docs/northwind/pricing.md"))
        #expect(DiffFacts(pricing).summary == "Modified · 4 added · 2 removed · since the last commit")
        let added = try Endpoint<DocumentDiff>.documentDiff(thread: DemoComputer.thread, path: "x").decode(DemoDiffs.answer(path + "docs/northwind/renewal-note.md"))
        #expect(added.status == .known(.added) && added.additions == 5)
        #expect(throws: SailError.self) { _ = try Endpoint<DocumentDiff>.documentDiff(thread: DemoComputer.thread, path: "x").decode(DemoDiffs.answer(path + "app/src/billing/quote.ts")) }
    }

    @Test func filesWaitUnderTheMarkOnlyWhileTheSandboxStartsWithNothingRefusedAndFindOnlyOnWords() {
        func computer(_ state: ChannelThread.Computer.State) -> ChannelThread.Computer {
            ChannelThread.Computer(kind: .known(.workspace), state: .known(state), since: nil)
        }
        #expect(NotRunning.starts(computer(.starting), facts: nil))
        #expect(NotRunning.starts(computer(.stopped), facts: ThreadComputerFacts(state: .stopped, start: .underWay)))
        #expect(!NotRunning.starts(computer(.stopped), facts: ThreadComputerFacts(state: .stopped)))
        #expect(!NotRunning.starts(computer(.starting), facts: ThreadComputerFacts(state: .starting, start: .refused("No machine has room."))), "its words stay on the page")
        #expect(!NotRunning.starts(computer(.starting), facts: ThreadComputerFacts(state: .starting, start: .unconfirmed("Not known."))))
        #expect(FilesScreen.finds("Look") && FilesScreen.finds(" a ") && !FilesScreen.finds("") && !FilesScreen.finds("   "))
    }
}
