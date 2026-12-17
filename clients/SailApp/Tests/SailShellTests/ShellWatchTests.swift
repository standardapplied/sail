import Darwin
import Foundation
import SailControls
import SailDesign
import SailKitTestSupport
@testable import SailShell
import Testing

/// A shell of this Mac's terminals read from the system (``ShellWatch``, ``SystemShells``), on a clock the test holds and a reader
/// it plays: its folder, where it reports none itself, as the terminal comes into sight and once output goes quiet after typing,
/// never out of sight, never once the shell reports its folder itself, and a folder told once; what runs in front on each of those
/// and once output goes quiet with nothing typed or out of sight, a burst once.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ShellWatchTests {
    typealias Bench = TerminalsPlaceTests.Bench

    final class Reader: ShellReading {
        var folder: String?
        var front: [String]?
        var asked = 0

        func shell(of _: String) -> ShellNow? {
            asked += 1
            return folder.map { ShellNow(folder: $0, front: front) }
        }
    }

    static func watch(_ reader: Reader, _ clock: HeldClock) -> (ShellWatch, () -> [String], () -> [[String]?]) {
        let watch = ShellWatch(session: "mac-1", reader: reader)
        watch.wait = { try await clock.sleep($0) }
        var told: [String] = []
        var ran: [[String]?] = []
        watch.onFolder = { told.append($0) }
        watch.onProgram = { ran.append($0) }
        return (watch, { told }, { ran })
    }

    @Test func itReadsInSightAndOnceOutputGoesQuietAfterTyping() async throws {
        let reader = Reader(), clock = HeldClock()
        let (watch, told, _) = Self.watch(reader, clock)
        reader.folder = "/a"
        watch.typedIn()
        watch.shows(true)
        #expect(told() == ["/a"] && reader.asked == 1)
        watch.output()
        #expect(await clock.sleeps.next() == ShellWatch.settle)
        clock.advance(by: ShellWatch.settle)
        #expect(await Support.until { !watch.waits })
        reader.folder = "/b"
        watch.output()
        #expect(await clock.sleeps.next() == ShellWatch.quiet, "output with nothing typed waited as after typing")
        clock.advance(by: ShellWatch.quiet)
        #expect(await Support.until { reader.asked == 3 && !watch.waits } && told() == ["/a"], "output with nothing typed read the folder")
        watch.typedIn()
        watch.output()
        #expect(await clock.sleeps.next() == ShellWatch.settle)
        watch.output()
        #expect(await clock.sleeps.next() == ShellWatch.settle)
        #expect(await Support.until { clock.sleeping == 1 }, "more output did not wait again from it")
        clock.advance(by: ShellWatch.settle)
        #expect(await Support.until { told() == ["/a", "/b"] })
        watch.typedIn()
        watch.output()
        _ = await clock.sleeps.next()
        clock.advance(by: ShellWatch.settle)
        #expect(await Support.until { reader.asked == 5 } && told() == ["/a", "/b"], "the same folder was told again")
    }

    /// A shell still running what was typed (a command in front) is not taken, its folder or its command's; it is read again at
    /// its next quiet output, and taken once it is back in front.
    @Test func aShellRunningACommandIsReadAgainOnceItIsBackInFront() async throws {
        let reader = Reader(), clock = HeldClock()
        let (watch, told, _) = Self.watch(reader, clock)
        reader.folder = "/a"
        watch.shows(true)
        reader.folder = "/b"
        reader.front = ["make"]
        watch.typedIn()
        watch.output()
        _ = await clock.sleeps.next()
        clock.advance(by: ShellWatch.settle)
        #expect(await Support.until { reader.asked == 2 && !watch.waits } && told() == ["/a"], "a shell running a command was taken")
        reader.front = nil
        watch.output()
        #expect(await clock.sleeps.next() == ShellWatch.settle, "the next quiet output was not waited on as after typing")
        clock.advance(by: ShellWatch.settle)
        #expect(await Support.until { told() == ["/a", "/b"] })
    }

    /// Out of sight its folder is never read, nor once the shell reports it itself: what runs in front still is, once output goes
    /// quiet, a wait going out of sight ends.
    @Test func itReadsNoFolderOutOfSightOrOnceTheShellReports() async throws {
        let reader = Reader(), clock = HeldClock()
        let (watch, told, ran) = Self.watch(reader, clock)
        reader.folder = "/a"
        watch.shows(true)
        watch.typedIn()
        watch.output()
        _ = await clock.sleeps.next()
        watch.shows(false)
        #expect(await Support.until { clock.sleeping == 0 }, "a wait outlived going out of sight")
        reader.folder = "/b"
        watch.output()
        #expect(await clock.sleeps.next() == ShellWatch.quiet)
        clock.advance(by: ShellWatch.quiet)
        #expect(await Support.until { reader.asked == 2 && !watch.waits } && told() == ["/a"] && ran().count == 2, "out of sight, its folder was read")
        watch.reported()
        watch.shows(true)
        watch.typedIn()
        watch.output()
        _ = await clock.sleeps.next()
        clock.advance(by: ShellWatch.settle)
        #expect(await Support.until { reader.asked == 4 && !watch.waits } && told() == ["/a"] && ran().count == 4, "a shell that reports its folder was read for it")
    }

    /// What runs in front is told each read, nil while the shell is: as it comes into sight, after a mark of the shell's as after
    /// typing, and once a burst of output with nothing typed has been quiet for a whole wait (more output waits again, once).
    /// Idle and out of sight, nothing is read.
    @Test func whatRunsInFrontIsReadOnceABurstGoesQuiet() async throws {
        let reader = Reader(), clock = HeldClock()
        let (watch, _, ran) = Self.watch(reader, clock)
        reader.folder = "/a"
        watch.shows(true)
        #expect(ran() == [nil])
        reader.front = ["claude"]
        watch.marked()
        #expect(await clock.sleeps.next() == ShellWatch.settle)
        clock.advance(by: ShellWatch.settle)
        #expect(await Support.until { ran() == [nil, ["claude"]] })
        watch.shows(false)
        watch.output()
        #expect(await clock.sleeps.next() == ShellWatch.quiet)
        watch.output()
        watch.output()
        #expect(clock.sleeping == 1, "more output began another wait")
        clock.advance(by: ShellWatch.quiet)
        #expect(await clock.sleeps.next() == ShellWatch.quiet, "output during the wait did not wait again")
        reader.front = nil
        clock.advance(by: ShellWatch.quiet)
        #expect(await Support.until { ran() == [nil, ["claude"], nil] && !watch.waits })
        #expect(reader.asked == 3, "read more than once a burst")
        watch.end()
        #expect(clock.sleeping == 0 && reader.asked == 3)
    }

    /// A terminal's row and the header beside it show what runs in it: the shell at first; a program read in front once output
    /// settles after typing; the name a program gives itself over that; the shell again once it is back in front.
    @Test func aRowAndItsHeaderShowWhatRunsInTheTerminal() async throws {
        let bench = try Bench(), clock = HeldClock(), reader = Reader()
        bench.view.shells = reader
        bench.view.shellWait = { try await clock.sleep($0) }
        reader.folder = "/tmp"
        let session = try await TerminalsLifeTests.opened(1, in: bench)[0]
        let pane = try #require(bench.view.panes[session])
        #expect(bench.view.rows.first?.program == .shell && bench.view.header.words?.glyph == .mark(.line(.terminal), said: nil))
        reader.front = ["/private/tmp/sail-marks/claude", "600"]
        pane.terminal.onInput()
        pane.terminal.onOutput()
        while await clock.sleeps.next() != ShellWatch.settle {}
        clock.advance(by: ShellWatch.settle)
        #expect(await Support.until(10) { bench.view.rows.first?.program.family == .claudeCode }, "\(bench.view.rows)")
        #expect(bench.view.header.words?.glyph == .mark(.line(.claudeCode), said: "Claude Code"))
        pane.onEvent(pane, .screen(.program("codex")))
        #expect(bench.view.rows.first?.program == ProgramMark(.codex, said: "Codex"), "the program's own name did not win")
        reader.front = nil
        pane.terminal.onInput()
        pane.terminal.onOutput()
        while await clock.sleeps.next() != ShellWatch.settle {}
        clock.advance(by: ShellWatch.settle)
        #expect(await Support.until(10) { bench.view.rows.first?.program == .shell }, "the shell back in front kept the program: \(bench.view.rows)")
    }

    /// `KERN_PROCARGS2` as the system lays it out: the count, the executable's path, its NULs, the arguments (one empty) and the
    /// environment, which is not read; cut short or empty, nothing.
    @Test func theArgumentsAreReadAsTheSystemLaysThemOut() {
        func laid(_ count: Int32, _ rest: String) -> [UInt8] {
            withUnsafeBytes(of: count.littleEndian) { Array($0) } + Array(rest.utf8)
        }
        let node = laid(2, "/opt/homebrew/bin/node\0\0\0\0node\0/usr/local/bin/claude\0PATH=/bin\0HOME=/Users/x\0")
        #expect(SystemShells.arguments(in: node) == ["node", "/usr/local/bin/claude"])
        #expect(SystemShells.arguments(in: laid(3, "/bin/sh\0\0sh\0\0x\0TERM=mast\0")) == ["sh", "", "x"])
        #expect(SystemShells.arguments(in: laid(1, "/bin/zsh\0-zsh\0")) == ["-zsh"])
        #expect(SystemShells.arguments(in: laid(3, "/bin/zsh\0\0zsh\0-l\0")) == nil, "a cut list was taken")
        #expect(SystemShells.arguments(in: laid(0, "/bin/zsh\0")) == nil && SystemShells.arguments(in: [1, 0]) == nil)
    }

    /// The system's own answers for this process: its folder, its arguments, and the folder of none.
    @Test func theSystemSaysThisProcesssFolderAndArguments() throws {
        let here = try #require(SystemShells.folder(of: getpid()))
        let expected = URL(filePath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path
        #expect(URL(filePath: here).resolvingSymlinksInPath().path == expected)
        let arguments = try #require(SystemShells.arguments(of: getpid()))
        #expect(arguments == CommandLine.arguments)
        #expect(SystemShells.processes().contains(getpid()))
        #expect(SystemShells.folder(of: -1) == nil && SystemShells.arguments(of: -1) == nil)
    }

    /// A session's shell is found under the process naming its exit file among its arguments, and read: its folder (whether it
    /// is in front depends on the terminal the suite runs under, so it is the fake reader's to test); a name that only ends the
    /// same, or a session not there, finds none.
    @Test func aSessionsShellIsFoundUnderItsHolder() async throws {
        let disk = Scratch()
        let folder = disk.folder("there"), session = "mac-\(UUID().uuidString.prefix(8).lowercased())"
        let holder = Process()
        holder.executableURL = URL(filePath: "/bin/sh")
        holder.arguments = ["-c", "cd \"$1\"; /bin/sleep 30; true", "holder", folder, disk.path + "/\(session).exit"]
        try holder.run()
        defer { holder.terminate() }
        let reader = SystemShells()
        try #require(await Support.until(10) { reader.shell(of: session) != nil }, "the session's shell was not found")
        let shell = try #require(reader.shell(of: session))
        #expect(URL(filePath: shell.folder ?? "").resolvingSymlinksInPath().path == URL(filePath: folder).resolvingSymlinksInPath().path)
        #expect(reader.shell(of: "ac-" + session.dropFirst(4)) == nil && reader.shell(of: "mac-none") == nil)
    }
}
