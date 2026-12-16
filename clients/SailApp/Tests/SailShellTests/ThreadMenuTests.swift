import AppKit
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
import SailRenderer
import SailSession
@testable import SailShell
import Testing

/// View ▸ Show Terminal, Show Files and Expand Terminal, in the menu the shell makes, its window never ordered in: their keys, no
/// other item's, and off while no thread of the person's shows.
@MainActor @Suite struct ThreadMenuTests {
    init() {
        ExitWatch.install()
    }

    static func items(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) }
    }

    /// ⌥⌘T and ⌥⌘F are View's Show Terminal and Show Files, each the only item with its key; no View item switches to the
    /// conversation, which always shows.
    @Test func theirKeysAreTheirsAlone() throws {
        let shell = try Support.shell(.light)
        let all = Self.items(shell.menu())
        let view = try #require(shell.menu().items.first { $0.title == "View" }?.submenu)
        for (title, key) in [("Show Terminal", "t"), ("Show Files", "f")] {
            let item = try #require(view.items.first { $0.title == title }, "View has no \(title)")
            #expect(item.keyEquivalent == key && item.keyEquivalentModifierMask == [.command, .option] && item.target === shell)
            let same = all.filter { !$0.isHidden && $0.keyEquivalent == key && $0.keyEquivalentModifierMask == [.command, .option] }
            #expect(same.count == 1, "\(same.map(\.title)) share \(title)'s key")
        }
        #expect(!all.contains { $0.title.contains("Conversation") })
    }

    /// The View item of `title` in `menu`.
    static func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
        let view = try #require(menu.items.first { $0.title == "View" }?.submenu)
        return try #require(view.items.first { $0.title == title }, "View has no \(title)")
    }

    /// With no thread shown, even in a window shown, both are off, saying Show and no reason, and let go of their keys, so a chord
    /// pressed then goes on to whatever holds the keys.
    @Test func withNoThreadTheyAreOffAndLetGoOfTheirKeys() throws {
        let shell = try Support.shell(.light)
        shell.shown = { _ in true }
        let menu = shell.menu()
        for title in ["Show Terminal", "Show Files"] {
            let item = try Self.item(title, in: menu)
            #expect(!shell.validateMenuItem(item) && item.title == title && item.toolTip == nil && item.keyEquivalent.isEmpty)
        }
    }

    /// While Terminals shows a Cloud session, View ▸ Show Files (⌥⌘F) shows or hides the Files beside it, saying Hide while they
    /// show; with no Cloud session it is off and lets go of its key.
    @Test func inTerminalsShowFilesActsOnTheFilesBesideACloudSession() async throws {
        let shell = try Support.shell(.light)
        shell.shown = { _ in true }
        shell.showWork()
        let bench = try ChannelsViewTests.Bench(view: shell.channels)
        try await bench.launch()
        try await bench.answerChannel()
        let client = SailClient(transport: bench.desk, token: "tok")
        shell.terminals.machine = ThreadMachine(
            signedIn: { ("ada", client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts), reconnectWait: Support.unending
        )
        shell.channels.showTerminals()
        let files = try Self.item("Show Files", in: shell.menu())
        #expect(!shell.validateMenuItem(files) && files.keyEquivalent.isEmpty, "Show Files is on in Terminals with no Cloud session")
        shell.channels.openTerminal(CloudSession(thread: Wire.thread, channel: Wire.channel, session: "app-held"))
        #expect(shell.validateMenuItem(files) && files.keyEquivalent == "f" && files.title == "Show Files")
        shell.showThreadPart(files)
        #expect(shell.terminals.filesBeside && shell.validateMenuItem(files) && files.title == "Hide Files")
        shell.showThreadPart(files)
        #expect(!shell.terminals.filesBeside && shell.channels.terminalsChosen)
        shell.terminals.endCloud()
    }

    /// For the owner of a thread shown with its computer, in a window shown, each is on with its key, opens its drawer as its button
    /// in the band does and then says Hide, and closes it again; Terminal's item opens Terminal and Files' Files. Expand Terminal is
    /// on while Terminal's drawer shows, makes it fill the canvas and then says Collapse, and gives the canvas back. In a window not
    /// shown, or once Sail no longer asks the server, each is off and lets go of its key, saying why where it has a reason.
    @Test func forTheOwnerTheyOpenAndCloseAndSayHide() async throws {
        let shell = try Support.shell(.light)
        shell.shown = { _ in true }
        shell.channels.isHidden = false
        let (bench, _, _) = try await ThreadComputerTests.opened(width: ThreadComputerTests.wide, view: shell.channels)
        let pane = bench.view.pane, menu = shell.menu()
        let terminal = try Self.item("Show Terminal", in: menu), files = try Self.item("Show Files", in: menu)
        #expect(shell.validateMenuItem(terminal) && terminal.keyEquivalent == "t" && terminal.keyEquivalentModifierMask == [.command, .option])
        #expect(shell.validateMenuItem(files) && files.keyEquivalent == "f" && files.title == "Show Files")
        let expand = try Self.item("Expand Terminal", in: menu)
        #expect(!shell.validateMenuItem(expand) && expand.title == "Expand Terminal", "Expand Terminal is on with no Terminal")
        shell.showThreadPart(files)
        #expect(pane.front == .files && shell.validateMenuItem(files) && files.title == "Hide Files")
        #expect(shell.validateMenuItem(terminal) && terminal.title == "Show Terminal")
        shell.showThreadPart(files)
        #expect(pane.front == nil && shell.validateMenuItem(files) && files.title == "Show Files")
        shell.showThreadPart(terminal)
        #expect(pane.front == .terminal && shell.validateMenuItem(expand) && expand.title == "Expand Terminal")
        shell.expandTerminal(expand)
        #expect(pane.expanded && shell.validateMenuItem(expand) && expand.title == "Collapse Terminal")
        shell.expandTerminal(expand)
        #expect(!pane.expanded && shell.validateMenuItem(expand) && expand.title == "Expand Terminal")
        shell.showThreadPart(terminal)
        #expect(pane.front == nil && !shell.validateMenuItem(expand))
        shell.shown = { _ in false }
        #expect(!shell.validateMenuItem(files) && files.keyEquivalent.isEmpty)
        shell.shown = { _ in true }
        bench.store.stop()
        #expect(!shell.validateMenuItem(terminal) && terminal.toolTip == "Terminal: not connected" && terminal.keyEquivalent.isEmpty)
        shell.showThreadPart(terminal)
        #expect(pane.front == nil, "the item off opened Terminal")
    }
}
