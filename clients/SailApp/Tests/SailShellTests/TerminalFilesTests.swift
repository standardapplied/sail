import AppKit
import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailShell
import SailTerminal
import SailTerminalWire
import Testing

/// The Files beside this Mac's terminals in Terminals (DESIGN-SYSTEM.md section 6, "Files beside a terminal"), over a host the
/// fake door plays and a real folder, in a window never ordered in: shown and put away by the header's Files (⌥⌘F), rooted at the
/// folder of the terminal shown and following it as its shell says it changes, a folder opened by hand kept until the next change;
/// beside the terminal while it keeps its least, floating over it where it would not.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TerminalFilesTests {
    typealias Bench = TerminalsPlaceTests.Bench

    /// The tree's root of this Mac's Files, as its path: the one asked for while its listing is on its way.
    static func root(_ view: TerminalsView) -> String? {
        view.macFiles?.stage?.panel.map { ($0.tree.rooting ?? $0.tree.root).shown }
    }

    /// The names the tree shows now.
    static func names(_ view: TerminalsView) -> [String] {
        view.macFiles?.stage?.panel?.shown?.rows.map(\.name) ?? []
    }

    /// `pane`'s shell says it is in `folder`, as OSC 7 does.
    static func cd(_ pane: TerminalPane, _ folder: String) {
        pane.onEvent(pane, .screen(.workingDirectory("file://" + folder)))
    }

    /// Beside the terminal at the person's width, at most what leaves the terminal its least; floating over it, at most the room's
    /// width, where the room cannot hold both at their leasts.
    @Test func theFilesStandBesideOrFloatOverATerminal() {
        let files = ThreadDrawers.files, terminal = ThreadDrawers.terminal
        #expect(TerminalsView.filesLaid(width: 1200, chosen: 400) == .init(width: 400, floats: false))
        #expect(TerminalsView.filesLaid(width: 1200, chosen: 9000) == .init(width: files.most, floats: false))
        #expect(TerminalsView.filesLaid(width: terminal.least + files.least, chosen: 500) == .init(width: files.least, floats: false))
        #expect(TerminalsView.filesLaid(width: terminal.least + files.least - 1, chosen: 500) == .init(width: 500, floats: true))
        #expect(TerminalsView.filesLaid(width: 300, chosen: 500) == .init(width: 300, floats: true))
    }

    /// Files shown beside this Mac's terminal open at its folder and list it; its shell going to another folder roots the tree
    /// there, and a folder said on another machine (ssh) moves nothing; a folder the person opens by hand stays while the shell's
    /// folder does not change, through a title and the same folder said again; the next change roots it again; put away, they hide.
    @Test func theFilesFollowTheTerminalsFolder() async throws {
        let disk = Scratch(), bench = try Bench()
        let a = disk.folder("a"), b = disk.folder("b"), c = disk.folder("c")
        _ = disk.file("a/notes.txt", "a")
        _ = disk.file("b/plan.md", "b")
        let session = try await TerminalsLifeTests.opened(1, in: bench)[0]
        let pane = try #require(bench.view.panes[session])
        Self.cd(pane, a)
        if bench.view.filesShown { bench.view.toggleFiles() }
        bench.view.toggleFiles()
        #expect(bench.view.filesBeside && bench.view.shownFiles === bench.view.macFiles && bench.view.macFiles?.isHidden == false)
        #expect(bench.view.header.files == true && !bench.view.header.opensThread, "this Mac's terminal offers Open thread")
        #expect(await Support.until(10) { Self.names(bench.view) == ["notes.txt"] }, "listed \(Self.names(bench.view))")
        #expect(Self.root(bench.view) == a)
        Self.cd(pane, b)
        #expect(await Support.until(10) { Self.root(bench.view) == b && Self.names(bench.view) == ["plan.md"] }, "rooted at \(Self.root(bench.view) ?? "nothing")")
        pane.onEvent(pane, .screen(.workingDirectory("file://elsewhere/home/dev")))
        #expect(Self.root(bench.view) == b, "a shell on another machine moved the tree")
        try #require(bench.view.macFiles?.stage?.panel).goUp()
        #expect(await Support.until(10) { Self.root(bench.view) == disk.path })
        pane.onEvent(pane, .screen(.title("vim")))
        Self.cd(pane, b)
        #expect(Self.root(bench.view) == disk.path, "a folder opened by hand was left before the shell's folder changed")
        Self.cd(pane, c)
        #expect(await Support.until(10) { Self.root(bench.view) == c })
        bench.view.toggleFiles()
        #expect(!bench.view.filesBeside && bench.view.macFiles?.isHidden == true)
    }

    /// Another of this Mac's terminals chosen roots the Files at its folder.
    @Test func anotherTerminalChosenRootsTheFilesAtItsFolder() async throws {
        let disk = Scratch(), bench = try Bench()
        let a = disk.folder("a"), d = disk.folder("d")
        let sessions = try await TerminalsLifeTests.opened(2, in: bench)
        let first = try #require(bench.view.panes[sessions[0]]), second = try #require(bench.view.panes[sessions[1]])
        Self.cd(first, a)
        Self.cd(second, d)
        bench.view.choose(sessions[0])
        if !bench.view.filesShown { bench.view.toggleFiles() }
        #expect(await Support.until(10) { Self.root(bench.view) == a })
        bench.view.choose(sessions[1])
        #expect(await Support.until(10) { Self.root(bench.view) == d }, "rooted at \(Self.root(bench.view) ?? "nothing")")
    }

    /// A folder to follow told before the Files' stage is made (a thread's ticket on its way) is followed as it is made.
    @Test func aFolderToldBeforeTheStageIsFollowedAsItIsMade() throws {
        let disk = Scratch(), bench = try Bench()
        let a = disk.folder("a"), b = disk.folder("b")
        let files = MacFiles(
            root: FileName(a), host: bench.view.host.address, holder: bench.view, supply: { .standard }, look: .light, mono: try LabelFont(directory: LookTests.fonts),
            titleFont: try TitleFont(directory: LookTests.fonts)
        )
        files.follow(FileName(b))
        files.start()
        #expect(files.stage?.panel.map { ($0.tree.rooting ?? $0.tree.root).shown } == b)
        files.end()
    }

    /// A shell that says nothing of its folder is followed as the system says it, once output goes quiet after typing, rows and
    /// Files alike; once it says its folder itself (OSC 7), that wins.
    @Test func aShellThatSaysNothingIsFollowedAsTheSystemSays() async throws {
        let disk = Scratch(), bench = try Bench(), clock = HeldClock(), reader = ShellWatchTests.Reader()
        let a = disk.folder("a"), b = disk.folder("b"), c = disk.folder("c")
        bench.view.shells = reader
        bench.view.shellWait = { try await clock.sleep($0) }
        reader.folder = a
        let session = try await TerminalsLifeTests.opened(1, in: bench)[0]
        let pane = try #require(bench.view.panes[session])
        #expect(await Support.until(10) { bench.view.rows.first?.detail == a }, "the folder in sight was not read: \(bench.view.rows)")
        if !bench.view.filesShown { bench.view.toggleFiles() }
        #expect(Self.root(bench.view) == a)
        reader.folder = b
        pane.terminal.onInput()
        pane.terminal.onOutput()
        while await clock.sleeps.next() != ShellWatch.settle {}
        clock.advance(by: ShellWatch.settle)
        #expect(await Support.until(10) { Self.root(bench.view) == b && bench.view.rows.first?.detail == b })
        Self.cd(pane, c)
        #expect(await Support.until(10) { Self.root(bench.view) == c })
        reader.folder = a
        let asked = reader.asked
        pane.terminal.onInput()
        pane.terminal.onOutput()
        while await clock.sleeps.next() != ShellWatch.settle {}
        clock.advance(by: ShellWatch.settle)
        #expect(await Support.until(10) { reader.asked > asked }, "what runs in front was not read")
        #expect(Self.root(bench.view) == c && bench.view.rows.first?.detail == c, "the system's folder was taken after the shell said its own")
    }
}
