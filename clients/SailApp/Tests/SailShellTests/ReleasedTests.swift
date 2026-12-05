import AppKit
import Foundation
import SailChat
import SailKitTestSupport
@testable import SailShell
import SailTerminal
import SailWorkbench
import Testing

/// What a person closes is let go: nothing keeps a closed tab's pane, its session, its files or
/// its chat, so an hour of opening and closing tabs costs no memory.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ReleasedTests {
    /// A runner's terminal closed by ⌘W: its pane and its session go once the runner ended it.
    @Test func aClosedTerminalOfARunnerAndItsSessionAreLetGo() async throws {
        let (local, runner) = (try FakeRunnerDoor(thisMac: true), try FakeRunnerDoor(person: "uday"))
        defer { local.stop(); runner.stop() }
        let bench = try await ReattachTests.workbench(local: local, runner: runner, who: Who("uday"))
        weak var pane: TerminalPane?
        weak var session: TerminalSession?
        do {
            bench.openWorkspace(project: "harbor", name: "dock")
            try #require(await RunnerTabTests.until(10) { ReattachTests.runnerSessions(bench).count == 1 })
            try #require(await ReattachTests.attached(bench))
            let opened = try #require(bench.panes.values.first { $0.place.onRunner })
            pane = opened
            session = opened.session
            bench.model.focus(opened.id)
        }
        try #require(session != nil)
        bench.closePane(nil)
        try #require(await RunnerTabTests.until(10) { runner.sessions.isEmpty && !bench.panes.values.contains { $0.place.onRunner } })
        #expect(await RunnerTabTests.until(10) { pane == nil }, "a closed terminal's pane outlived it")
        #expect(await RunnerTabTests.until(10) { session == nil }, "a closed terminal's session outlived it")
    }

    /// This Mac's terminal closed by ⌘W: its pane and its session go once the host ended it.
    @Test func aClosedTerminalOfThisMacAndItsSessionAreLetGo() async throws {
        let (local, runner) = (try FakeRunnerDoor(thisMac: true), try FakeRunnerDoor(person: "uday"))
        defer { local.stop(); runner.stop() }
        let bench = try await ReattachTests.workbench(local: local, runner: runner, who: Who("uday"))
        weak var pane: TerminalPane?
        weak var session: TerminalSession?
        do {
            let opened = try #require(bench.panes.values.first { !$0.place.onRunner })
            try #require(await RunnerTabTests.until(10) { opened.attachedOnce })
            pane = opened
            session = opened.session
            bench.model.focus(opened.id)
        }
        bench.closePane(nil)
        try #require(await RunnerTabTests.until(10) { bench.panes.isEmpty })
        #expect(await RunnerTabTests.until(10) { pane == nil }, "a closed terminal's pane outlived it")
        #expect(await RunnerTabTests.until(10) { session == nil }, "a closed terminal's session outlived it")
    }

    /// A chat closed between turns: its pane and its conversation, with what it read, go.
    @Test func aClosedChatAndItsConversationAreLetGo() async throws {
        let desk = try ChatDesk("chat-items")
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        weak var pane: ChatPane?
        weak var conversation: ChatConversation?
        let tab: TabID
        do {
            bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
            let chat = try #require(WorkbenchChatTests.chat(bench))
            tab = try #require(bench.model.selectedTab).id
            chat.composer.text = "Fix the berths"
            chat.composer.sendPressed()
            try #require(await RunnerTabTests.until { bench.model.focusedPane?.form == .chat })
            let session = try #require(bench.model.focusedPane?.session)
            try desk.append("text", to: session)
            try desk.append("turn_ended", to: session)
            try #require(await RunnerTabTests.until { chat.conversation.model.turnOpen == false && !chat.conversation.model.rows.isEmpty })
            pane = chat
            conversation = chat.conversation
        }
        bench.closePane(nil)
        try #require(await RunnerTabTests.until { !WorkbenchChatTests.holds(bench, tab) })
        #expect(await RunnerTabTests.until { pane == nil }, "a closed chat's pane outlived it")
        #expect(await RunnerTabTests.until { conversation == nil }, "a closed chat's conversation outlived it")
    }

    /// A file closed by its ×: its pane goes.
    @Test func aClosedFileIsLetGo() async throws {
        weak var pane: FilePane?
        let bench: WorkbenchView
        do {
            let (_, _, opened, _, file) = try await FilePaneTests.opened(Array("one\ntwo\n".utf8))
            try #require(await RunnerTabTests.until(10) { file.editor.string == "one\ntwo\n" && file.editor.isEditable })
            bench = opened
            pane = file
        }
        try #require(bench.closeFile())
        try #require(await RunnerTabTests.until(10) { bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.filePane } == nil })
        #expect(await RunnerTabTests.until(10) { pane == nil }, "a closed file's pane outlived it")
    }

    /// A tab closed with a file open beside its files: the file pane and the files panel go.
    @Test func theFileAndFilesOfAClosedTabAreLetGo() async throws {
        weak var pane: FilePane?
        weak var panel: FilesPanel?
        let bench: WorkbenchView, tab: TabID
        do {
            let (_, _, opened, files, file) = try await FilePaneTests.opened(Array("one\ntwo\n".utf8))
            try #require(await RunnerTabTests.until(10) { file.editor.string == "one\ntwo\n" && file.editor.isEditable })
            bench = opened
            tab = try #require(opened.model.selectedTab).id
            pane = file
            panel = files
        }
        bench.closeTab(nil)
        try #require(await RunnerTabTests.until(10) { !bench.model.tabs.contains { $0.id == tab } })
        #expect(await RunnerTabTests.until(10) { pane == nil }, "a closed tab's file pane outlived it")
        #expect(await RunnerTabTests.until(10) { panel == nil }, "a closed tab's files panel outlived it")
    }

    /// A tab closed with its files shown: the panel goes with its rows, whose disclosure and
    /// download once held it.
    @Test func theFilesOfAClosedTabAreLetGo() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        defer { door.stop() }
        door.setFolder(FilesPanelTests.root, [FilesPanelTests.file("README.md")])
        let (_, bench) = try FilesPanelTests.shell(door)
        weak var panel: FilesPanel?
        let tab: TabID
        do {
            bench.toggleFiles(nil)
            let shown = try #require(FilesPanelTests.panel(bench))
            try #require(await RunnerTabTests.until(10) { shown.list.numberOfRows == 1 && door.filesConnections == 1 })
            tab = try #require(bench.model.selectedTab).id
            panel = shown
        }
        bench.closeTab(nil)
        try #require(await RunnerTabTests.until(10) { !bench.model.tabs.contains { $0.id == tab } && door.filesConnections == 0 })
        #expect(await RunnerTabTests.until(10) { panel == nil }, "a closed tab's files panel outlived it")
    }
}
