import AppKit
import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailShell
import Testing

/// New terminal in folder… on the Terminals place, over a host ``FakeRunnerDoor`` plays, in a window never ordered in, the system's
/// folder chooser and the disk's look answered by the test: a folder chosen opens a terminal there, chosen, said by its row as
/// `~/name`, the next New terminal opening where it is; Cancel makes nothing; a folder refused makes nothing and is said until a
/// terminal is next asked for; the chooser is asked once while it asks; a terminal asked for in a folder before the host is listed
/// opens in that folder once it is, in the order asked.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TerminalInFolderTests {
    init() {
        ExitWatch.install()
    }

    typealias Bench = TerminalsPlaceTests.Bench

    static let home = TerminalsPlaceTests.home, app = TerminalsPlaceTests.home + "/src/app"

    /// The chooser on `bench` answering `folder` (nil for Cancel) at once, each folder it opened at noted in `starts`; the disk's
    /// look answering `checked`.
    static func choosing(_ folder: String?, on bench: Bench, checked: Result<String, ChosenFolder.Refusal>? = nil, starts: Starts = Starts()) -> Starts {
        bench.view.chooseFolder = { start, _, answer in
            starts.asked.append(start)
            answer(folder)
        }
        let answer = checked ?? folder.map { .success($0) } ?? .failure(.notFound("nothing"))
        bench.view.checkFolder = { _, _ in answer }
        return starts
    }

    @MainActor final class Starts {
        var asked: [String] = []
    }

    @Test func aFolderChosenOpensATerminalThereAndTheNextNewTerminalToo() async throws {
        let bench = try Bench()
        try await bench.listed()
        let starts = Self.choosing(Self.app, on: bench)
        bench.view.newTerminalInFolder()
        try #require(await Support.until(10) { bench.view.model.terminals.count == 1 }, "the folder chosen opened no terminal")
        let session = try #require(bench.view.model.chosen)
        #expect(starts.asked == [Self.home], "the chooser opened at \(starts.asked), not the home of a place with no terminal")
        #expect(bench.view.model.terminals == [LocalTerminals.Terminal(session: session, folder: Self.app)])
        #expect(bench.view.rows == [LocalTerminals.Row(session: session, title: "app", detail: "~/src/app", mark: "~/src/app")])
        #expect(bench.view.chosen === bench.view.panes[session] && !bench.view.choosingFolder && bench.view.refusedFolder == nil)
        let next = try await bench.opened()
        #expect(bench.view.model.terminals.last == LocalTerminals.Terminal(session: next, folder: Self.app), "New terminal opened elsewhere than the chosen one's folder")
        bench.view.newTerminalInFolder()
        try #require(await Support.until(10) { bench.view.model.terminals.count == 3 }, "the second folder chosen opened no terminal")
        #expect(starts.asked == [Self.home, Self.app], "the chooser did not open at the shown terminal's folder: \(starts.asked)")
    }

    /// Cancel makes nothing: the folder chosen next is the only terminal once it shows, where one Cancel had made would be listed
    /// before it.
    @Test func cancelMakesNothing() async throws {
        let bench = try Bench()
        try await bench.listed()
        let starts = Self.choosing(nil, on: bench)
        bench.view.newTerminalInFolder()
        #expect(starts.asked.count == 1)
        #expect(!bench.view.choosingFolder && bench.view.refusedFolder == nil)
        #expect(bench.view.model.terminals.isEmpty && bench.view.panes.isEmpty && bench.door.createsReceived == 0)
        _ = Self.choosing(Self.app, on: bench)
        bench.view.newTerminalInFolder()
        try #require(await Support.until(10) { bench.door.createsReceived == bench.view.model.terminals.count && bench.view.model.terminals.contains { $0.folder == Self.app } })
        #expect(bench.view.model.terminals.map(\.folder) == [Self.app] && bench.view.panes.count == 1, "Cancel made a terminal: \(bench.view.model.terminals)")
    }

    /// A folder the disk refuses makes nothing and says why, under This Mac's rows, until a terminal is next asked for.
    @Test func aRefusedFolderSaysWhyUntilATerminalIsNextAskedFor() async throws {
        let bench = try Bench()
        let sessions = try await TerminalsLifeTests.opened(1, in: bench)
        var told = 0
        bench.view.onChange = { told += 1 }
        _ = Self.choosing(Self.home + "/notes.txt", on: bench, checked: .failure(.notAFolder("~/notes.txt")))
        bench.view.newTerminalInFolder()
        try #require(await Support.until(10) { bench.view.refusedFolder != nil }, "the refusal was never said")
        #expect(bench.view.refusedFolder == "~/notes.txt is not a folder." && told >= 1)
        #expect(bench.view.model.terminals.map(\.session) == sessions && bench.view.model.chosen == sessions[0] && !bench.view.choosingFolder)
        try await bench.opened()
        #expect(bench.view.refusedFolder == nil)
    }

    /// While the chooser asks, or the folder chosen is looked at, New terminal in folder… asks nothing more.
    @Test func askedTwiceWhileTheChooserAsksItAsksOnce() async throws {
        let bench = try Bench()
        try await bench.listed()
        var answers: [@MainActor (String?) -> Void] = []
        bench.view.chooseFolder = { _, _, answer in answers.append(answer) }
        bench.view.checkFolder = { path, _ in .success(path) }
        bench.view.newTerminalInFolder()
        bench.view.newTerminalInFolder()
        #expect(answers.count == 1 && bench.view.choosingFolder)
        let answer = try #require(answers.first)
        answer(Self.app)
        try #require(await Support.until(10) { bench.view.model.terminals.count == 1 }, "the folder chosen opened no terminal")
        #expect(!bench.view.choosingFolder)
        bench.view.newTerminalInFolder()
        #expect(answers.count == 2, "the chooser was not asked again once the first answered")
    }

    /// Terminals asked for before the host is listed open once it is, in the order asked, each where it was asked for: one in a
    /// folder chosen there, a plain one where the chosen terminal is then; what the listing brought back stays first.
    @Test func terminalsAskedBeforeTheListingOpenWhereTheyWereAskedFor() async throws {
        let bench = try Bench()
        bench.door.hold("mac-kept")
        bench.door.holdSessionListings()
        bench.view.restore()
        _ = Self.choosing(Self.app, on: bench)
        bench.view.newTerminalInFolder()
        try #require(await Support.until(10) { !bench.view.choosingFolder }, "the folder chosen was never looked at")
        bench.view.newTerminal()
        #expect(bench.view.listing == .listing && bench.view.model.terminals.isEmpty)
        bench.door.releaseSessionListings()
        try #require(await Support.until(10) { bench.view.model.terminals.count == 3 }, "\(bench.view.model.terminals)")
        let terminals = bench.view.model.terminals
        #expect(terminals.map(\.session).first == "mac-kept")
        #expect(terminals.dropFirst().map(\.folder) == [Self.app, Self.app], "the folder chosen was lost, or the plain one did not open where it was chosen")
        #expect(bench.view.model.chosen == terminals.last?.session)
    }
}
