import Darwin
import Foundation
import SailKitTestSupport
@testable import SailShell
import Testing

/// Where a shell of this Mac's terminals is, read from the system when it reports nothing itself (``ShellFolderWatch``,
/// ``SystemShellFolders``), on a clock the test holds and a reader it plays: read as the terminal comes into sight and once output
/// goes quiet after typing, never out of sight, never once the shell reports its folder itself, and a folder told once.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ShellFolderTests {
    final class Reader: ShellFolderReading {
        var folder: String?
        var inFront = true
        var asked = 0

        func shell(of _: String) -> (folder: String, inFront: Bool)? {
            asked += 1
            return folder.map { ($0, inFront) }
        }
    }

    static func watch(_ reader: Reader, _ clock: HeldClock) -> (ShellFolderWatch, () -> [String]) {
        let watch = ShellFolderWatch(session: "mac-1", reader: reader)
        watch.wait = { try await clock.sleep($0) }
        var told: [String] = []
        watch.onFolder = { told.append($0) }
        return (watch, { told })
    }

    @Test func itReadsInSightAndOnceOutputGoesQuietAfterTyping() async throws {
        let reader = Reader(), clock = HeldClock()
        let (watch, told) = Self.watch(reader, clock)
        reader.folder = "/a"
        watch.typedIn()
        watch.output()
        #expect(reader.asked == 0 && !watch.waits, "out of sight, output was waited on")
        watch.shows(true)
        #expect(told() == ["/a"] && reader.asked == 1)
        watch.output()
        _ = await clock.sleeps.next()
        clock.advance(by: ShellFolderWatch.settle)
        #expect(await Support.until { !watch.waits })
        watch.output()
        #expect(reader.asked == 2 && !watch.waits, "output with nothing typed waited to read")
        reader.folder = "/b"
        watch.typedIn()
        watch.output()
        #expect(await clock.sleeps.next() == ShellFolderWatch.settle)
        watch.output()
        #expect(await clock.sleeps.next() == ShellFolderWatch.settle)
        #expect(await Support.until { clock.sleeping == 1 }, "more output did not wait again from it")
        clock.advance(by: ShellFolderWatch.settle)
        #expect(await Support.until { told() == ["/a", "/b"] })
        watch.typedIn()
        watch.output()
        _ = await clock.sleeps.next()
        clock.advance(by: ShellFolderWatch.settle)
        #expect(await Support.until { reader.asked == 4 } && told() == ["/a", "/b"], "the same folder was told again")
    }

    /// A shell still running what was typed (a command in front) is not taken, its folder or its command's; it is read again at
    /// its next quiet output, and taken once it is back in front.
    @Test func aShellRunningACommandIsReadAgainOnceItIsBackInFront() async throws {
        let reader = Reader(), clock = HeldClock()
        let (watch, told) = Self.watch(reader, clock)
        reader.folder = "/a"
        watch.shows(true)
        reader.folder = "/b"
        reader.inFront = false
        watch.typedIn()
        watch.output()
        _ = await clock.sleeps.next()
        clock.advance(by: ShellFolderWatch.settle)
        #expect(await Support.until { reader.asked == 2 && !watch.waits } && told() == ["/a"], "a shell running a command was taken")
        reader.inFront = true
        watch.output()
        #expect(watch.waits, "the next quiet output was not waited on")
        _ = await clock.sleeps.next()
        clock.advance(by: ShellFolderWatch.settle)
        #expect(await Support.until { told() == ["/a", "/b"] })
    }

    /// Out of sight nothing waits or reads; a shell that reports its folder itself is read no more.
    @Test func itReadsNothingOutOfSightOrOnceTheShellReports() async throws {
        let reader = Reader(), clock = HeldClock()
        let (watch, told) = Self.watch(reader, clock)
        reader.folder = "/a"
        watch.shows(true)
        watch.typedIn()
        watch.output()
        _ = await clock.sleeps.next()
        watch.shows(false)
        #expect(await Support.until { clock.sleeping == 0 }, "a wait outlived going out of sight")
        watch.output()
        #expect(clock.sleeping == 0 && reader.asked == 1)
        watch.reported()
        reader.folder = "/b"
        watch.shows(true)
        watch.typedIn()
        watch.output()
        #expect(reader.asked == 1 && clock.sleeping == 0 && told() == ["/a"])
    }

    /// The system's own answers for this process: its folder, its arguments, and the folder of none.
    @Test func theSystemSaysThisProcesssFolderAndArguments() throws {
        let here = try #require(SystemShellFolders.folder(of: getpid()))
        let expected = URL(filePath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path
        #expect(URL(filePath: here).resolvingSymlinksInPath().path == expected)
        let arguments = try #require(SystemShellFolders.arguments(of: getpid()))
        #expect(arguments == Array(CommandLine.arguments.dropFirst()))
        #expect(SystemShellFolders.processes().contains(getpid()))
        #expect(SystemShellFolders.folder(of: -1) == nil && SystemShellFolders.arguments(of: -1) == nil)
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
        let reader = SystemShellFolders()
        try #require(await Support.until(10) { reader.shell(of: session) != nil }, "the session's shell was not found")
        let shell = try #require(reader.shell(of: session))
        #expect(URL(filePath: shell.folder).resolvingSymlinksInPath().path == URL(filePath: folder).resolvingSymlinksInPath().path)
        #expect(reader.shell(of: "ac-" + session.dropFirst(4)) == nil && reader.shell(of: "mac-none") == nil)
    }
}
