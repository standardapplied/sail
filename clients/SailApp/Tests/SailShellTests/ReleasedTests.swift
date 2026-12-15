import AppKit
import Foundation
import SailTerminalWire
import SailKitTestSupport
@testable import SailShell
import SailTerminal
import Testing

/// What a person closes is let go: nothing keeps a closed terminal's pane or its session, a closed file's pane, or the files of a
/// stage put away, so an hour of opening and closing them costs no memory.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ReleasedTests {
    /// This Mac's terminal closed by its Close: its pane and its session go once the host ended it.
    @Test func aClosedTerminalOfThisMacAndItsSessionAreLetGo() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let (terminals, window) = try await TerminalsAtADoor.opened(1, at: door)
        weak var pane: TerminalPane?
        weak var session: TerminalSession?
        let name: String
        do {
            let opened = try #require(terminals.chosen)
            name = opened.name
            pane = opened
            session = opened.session
        }
        try #require(session != nil)
        TerminalsAtADoor.close(name, in: terminals, window: window)
        try #require(await Support.until(10) { terminals.panes.isEmpty && terminals.model.terminals.isEmpty })
        #expect(await Support.until(10) { pane == nil }, "a closed terminal's pane outlived it")
        #expect(await Support.until(10) { session == nil }, "a closed terminal's session outlived it")
    }

    /// The bench's files shown over `door`, holding README.md, its tree listing it.
    static func listed(_ door: FakeRunnerDoor) async throws -> (FilesBench, NSWindow) {
        door.setFolder(FilesPanelTests.root, [FilesPanelTests.file("README.md")])
        door.setFile(FilesPanelTests.root + "/README.md", Array("one\ntwo\n".utf8))
        let bench = try FilesBench(door: door)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = bench
        bench.toggleFiles(nil)
        let panel = try #require(bench.panel)
        try #require(await Support.until(10) { panel.list.numberOfRows == 1 && door.filesConnections == 1 }, "the tree never listed its root")
        return (bench, window)
    }

    /// A file closed by its ×: its pane goes.
    @Test func aClosedFileIsLetGo() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        defer { door.stop() }
        let (bench, window) = try await Self.listed(door)
        weak var pane: FilePane?
        do {
            try #require(try #require(bench.panel).openFile(FileName(FilesPanelTests.root + "/README.md")))
            let file = try #require(bench.pane)
            try #require(await Support.until(10) { file.editor.string == "one\ntwo\n" && file.editor.isEditable })
            pane = file
            file.closePressed()
        }
        try #require(await Support.until(10) { bench.pane == nil })
        #expect(await Support.until(10) { pane == nil }, "a closed file's pane outlived it")
        _ = window
    }

    /// A stage put away with a file open over its files, as a thread's Files are when the thread lets them go: the file pane and the
    /// files panel go.
    @Test func theFileAndFilesOfAStagePutAwayAreLetGo() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        defer { door.stop() }
        let (bench, window) = try await Self.listed(door)
        weak var pane: FilePane?
        weak var panel: FilesPanel?
        do {
            let files = try #require(bench.panel)
            try #require(files.openFile(FileName(FilesPanelTests.root + "/README.md")))
            let file = try #require(bench.pane)
            try #require(await Support.until(10) { file.editor.string == "one\ntwo\n" && file.editor.isEditable })
            pane = file
            panel = files
        }
        bench.stage.end()
        bench.stage.putAway()
        try #require(bench.panel == nil && bench.pane == nil)
        #expect(await Support.until(10) { pane == nil }, "a put-away stage's file pane outlived it")
        #expect(await Support.until(10) { panel == nil }, "a put-away stage's files panel outlived it")
        _ = window
    }

    /// A stage put away with its files shown: the panel goes with its rows, whose disclosure and download once held it, and its
    /// connection ends.
    @Test func theFilesOfAStagePutAwayAreLetGo() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        defer { door.stop() }
        let (bench, window) = try await Self.listed(door)
        weak var panel: FilesPanel?
        do {
            panel = bench.panel
        }
        bench.stage.end()
        bench.stage.putAway()
        try #require(await Support.until(10) { door.filesConnections == 0 })
        #expect(await Support.until(10) { panel == nil }, "a put-away stage's files panel outlived it")
        _ = window
    }
}
