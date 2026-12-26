import Foundation
import SailAPI
import SailFiles
import SailPanels
@testable import SailPhoneComputer
import SailPhoneSessionDemo
import SailPhoneShell
import SailPhoneShellDemo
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
        shell.push(.computer(thread: Self.thread))
        let points = hub.points(Self.thread)
        let diffs = hub.diffs(Self.thread)
        shell.push(.kept(thread: Self.thread))
        #expect(hub.points(Self.thread) === points && hub.diffs(Self.thread) === diffs)
        hub.leave(Self.thread)
        #expect(hub.points(Self.thread) === points, "a page under another is still on the path")
        shell.pop(.kept(thread: Self.thread))
        shell.pop(.computer(thread: Self.thread))
        hub.leave(Self.thread)
        #expect(hub.points(Self.thread) !== points && hub.diffs(Self.thread) !== diffs, "the next visit reads them again")
    }

    @Test func aPointsSheetEasesToAnAgentWorkingAndToItsDeleteAskedAgain() {
        #expect(PointStep(restore: nil, delete: nil, confirming: false) == .point)
        #expect(PointStep(restore: .refused("No."), delete: nil, confirming: false) == .point)
        #expect(PointStep(restore: nil, delete: .underWay, confirming: true) == .confirming)
        #expect(PointStep(restore: .turnOpen("An agent turn is currently running in this thread."), delete: nil, confirming: true) == .working)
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
        #expect(DiffScreen.facts(DocumentDiffRead.Held(base: nil, state: .tooLarge("Too large.")), path: "data/huge.txt", since: nil)?.body == .tooLarge("Too large."))
        #expect(DiffScreen.facts(DocumentDiffRead.Held(base: nil, state: .failed("No.")), path: "a.md", since: nil) == nil)
        #expect(DiffScreen.absolute("docs/a.md") == FileName("/home/dev/workspace/docs/a.md"))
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
}
