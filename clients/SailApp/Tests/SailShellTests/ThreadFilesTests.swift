import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailFiles
import SailKitTestSupport
import SailLook
import SailPanels
import SailSession
@testable import SailShell
import SailTerminal
import SailTerminalWire
import SailRenderer
import Testing

/// The owner's Files in a thread's computer, in the pane beside the conversation (in its place where the thread is narrow), over
/// the store and a runner's door a test plays, in a window never ordered in: each ticket they ask, counted, by the thread alone;
/// the tree and a file over it; what holds the keys; what a stop, a refusal and another thread do to them.
///
/// One test at a time: each plays a runner's door whose files connection the main actor serves, and two dozen at once beside
/// each other's waits held a tree's listing back 9 s of the 10 a wait allows (0.15 s alone), past it on the VM.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct ThreadFilesTests {
    typealias Bench = ChannelsViewTests.Bench
    static let ticket = "POST /v1/threads/\(ThreadPaneTests.asking)/files:ticket"
    static let turnTicket = "POST /v1/threads/\(ThreadPaneTests.turn)/files:ticket"
    static let start = "POST /v1/threads/\(ThreadPaneTests.turn)/computer:start"
    static let root = FilesPanelTests.root, readme = FilesPanelTests.root + "/README.md"
    static let downloads = FileManager.default.temporaryDirectory.appendingPathComponent("sail-thread-files-\(UUID().uuidString)")

    /// Who is signed in, by handle, as a test changes it; nil, no one.
    final class Who: @unchecked Sendable {
        var handle: String? = "ada"
    }

    /// What the app gives a thread's stage in a test: waits that never end, nothing slides, downloads in a folder of the test's.
    static var supply: FilesSupply {
        FilesSupply(
            reconnectWait: Support.unending, dropWait: Support.unending, downloadsFolder: downloads.path, windowSeen: { _ in false },
            showInFinder: { _ in }, defaults: UserDefaults(suiteName: "sail.thread-files") ?? .standard, home: NSHomeDirectory()
        )
    }

    /// `asked`, a thread's files ticket, answered as the server answers it, with a files ticket of `door`'s in workspace `try` of
    /// `acme`.
    static func answer(_ asked: StreamDesk.Asked, at door: FakeRunnerDoor) {
        let issued = door.issue(for: .files(project: "acme", workspace: "try"))
        let body: [String: Any] = [
            "ticket": issued.ticket, "address": issued.address, "expires_at": "2030-01-01T00:00:00.000Z", "place": ["project": "acme", "workspace": "try"],
            "schema_version": 1,
        ]
        asked.answer(HTTPResponse(status: 201, headers: ["Seq": "23"], body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data()))
    }

    /// The door's workspace holding README.md at its root.
    static func holding(_ door: FakeRunnerDoor) {
        door.setFolder(root, [FilesPanelTests.file("README.md")])
        door.setFile(readme, Array("# Tide\n".utf8))
    }

    /// The asking thread's Files opened beside the conversation, its first ticket answered and its tree listing README.md.
    static func opened(
        width: Double = ThreadComputerTests.wide, view: ChannelsView? = nil, who: Who? = nil
    ) async throws -> (bench: Bench, door: FakeRunnerDoor, stream: StreamDesk.Opened, files: ThreadFiles) {
        let (bench, door, stream) = try await ThreadComputerTests.opened(width: width, view: view)
        if let who {
            let client = SailClient(transport: bench.desk, token: "tok")
            bench.view.pane.machine = ThreadMachine(
                signedIn: { who.handle.map { ($0, client) } }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts),
                files: { Self.supply }, reconnectWait: Support.unending
            )
        }
        holding(door)
        try ThreadComputerTests.press(bench, .files)
        answer(try await bench.asked(ticket), at: door)
        let files = try #require(bench.view.pane.files)
        try #require(await Support.until(10) { files.stage?.panel?.list.numberOfRows == 1 }, "the tree never listed its root")
        return (bench, door, stream, files)
    }

    static func tickets(_ bench: Bench) -> Int {
        ThreadComputerTests.requests(bench).filter { $0.hasSuffix("/files:ticket") }.count
    }

    /// Files, opened on a running computer, say they connect while one ticket is asked of the thread alone, with no body; the
    /// answer's place makes the tree, which takes the keys; closing their drawer, opening it again, or setting it aside for Terminal
    /// and bringing it forward asks no other files ticket while the thread stays open, and the connection holds.
    @Test func filesAskOneTicketAndChoosingThemAgainAsksNothing() async throws {
        let (bench, door, _) = try await ThreadComputerTests.opened(width: ThreadComputerTests.wide)
        Self.holding(door)
        try ThreadComputerTests.press(bench, .files)
        let asked = try await bench.asked(Self.ticket), files = try #require(bench.view.pane.files)
        let waiting = try #require(files.waiting, "no skeleton stands while the ticket is asked")
        #expect(asked.request.body == nil && files.said == nil && files.stage == nil)
        #expect(waiting.accessibilityLabel() == "Connecting to this thread’s sandbox on the runner" && waiting.superview === files)
        Self.answer(asked, at: door)
        #expect(await Support.until(10) { files.stage?.panel?.list.numberOfRows == 1 }, "the tree never listed its root")
        let panel = try #require(files.stage?.panel)
        #expect(files.waiting == nil && waiting.superview == nil && panel.skeleton == nil, "a skeleton outlived the ticket's answer or the tree's listing")
        #expect(panel.project == "acme" && panel.workspace == "try" && files.saidTitle == nil && !files.isHidden)
        #expect(bench.window.firstResponder === panel.list, "the keys went to \(String(describing: bench.window.firstResponder))")
        try ThreadComputerTests.close(bench)
        #expect(files.isHidden && !files.holdsKeys && KeyHolder.isFirst(bench.view.pane.composer.field))
        try ThreadComputerTests.press(bench, .files)
        #expect(!files.isHidden && bench.window.firstResponder === panel.list)
        try ThreadComputerTests.tab(bench, .terminal)
        _ = try await bench.asked(ThreadComputerTests.sessions)
        try ThreadComputerTests.tab(bench, .files)
        #expect(bench.view.pane.files === files && files.stage?.panel === panel && Self.tickets(bench) == 1 && door.filesConnections == 1)
    }

    /// A file opened from the tree stands over it with the keys; Show Files puts it behind, its text kept, the tree taking the
    /// keys; choosing the file again brings it forward; saved, it is written; closed, the tree comes back with the keys.
    @Test func aFileStandsOverTheTreeAndTheTreeStaysReachable() async throws {
        let (bench, door, _, files) = try await Self.opened()
        let stage = try #require(files.stage), panel = try #require(stage.panel)
        #expect(panel.openFile(FileName(Self.readme)))
        let pane = try #require(stage.pane)
        #expect(await Support.until(10) { pane.editor.isEditable }, "the file never opened")
        files.layoutSubtreeIfNeeded()
        #expect(!pane.isHidden && panel.isHidden && pane.covering && pane.frame == files.bounds && pane.header.showBehind.title == ThreadWords.showFiles)
        #expect(KeyHolder.isFirst(pane.keyView) || bench.window.firstResponder === pane.keyView)
        pane.editor.insertText("Mine. ", replacementRange: NSRange(location: 0, length: 0))
        Support.press(pane.header.showBehind)
        #expect(pane.isHidden && !panel.isHidden && bench.window.firstResponder === panel.list && pane.unsaved && stage.pane === pane)
        #expect(panel.openFile(FileName(Self.readme)))
        #expect(stage.pane === pane && !pane.isHidden && panel.isHidden && pane.unsaved)
        pane.saveDocument(nil)
        #expect(await Support.until(10) { door.file(Self.readme) == Array("Mine. # Tide\n".utf8) && !pane.unsaved }, "the save never landed")
        pane.closePressed()
        #expect(stage.pane == nil && !panel.isHidden && bench.window.firstResponder === panel.list)
        #expect(Self.tickets(bench) == 1)
    }

    /// A stopped computer's Files offer Start Computer and ask no ticket; Start Computer starts it, and the ticket is asked once it
    /// is told running, the keys kept for the tree that comes.
    @Test func aStoppedComputerOffersStartAndAsksNoTicket() async throws {
        let (bench, door, stream) = try await ThreadComputerTests.opened(width: ThreadComputerTests.wide)
        Self.holding(door)
        try await ThreadComputerTests.turn(bench, computer: ["kind": "workspace", "state": "stopped"])
        try ThreadComputerTests.press(bench, .files)
        #expect(try ThreadComputerTests.stated(bench) == ThreadWords.sandboxStopped && ThreadComputerTests.offered(bench).title == ThreadWords.startSandbox)
        #expect(bench.view.pane.files == nil && Self.tickets(bench) == 0)
        try ThreadComputerTests.offered(bench).press()
        try await bench.asked(Self.start).answer(try Wire.answer("thread-computer-start", seq: 24))
        await bench.until { ThreadComputerTests.stated(bench) == ThreadWords.startingSandbox }
        #expect(bench.view.pane.files == nil && Self.tickets(bench) == 0)
        #expect(bench.view.pane.loader(in: .files) is FilesSkeleton, "Files in a sandbox starting are not the tree's skeleton: the mark is Terminal's alone")
        stream.write(try ThreadComputerTests.changed("running", id: 25))
        Self.answer(try await bench.asked(Self.turnTicket), at: door)
        let files = try #require(bench.view.pane.files)
        #expect(await Support.until(10) { files.stage?.panel?.list.numberOfRows == 1 }, "the tree never listed its root")
        #expect(bench.window.firstResponder === files.stage?.panel?.list && Self.tickets(bench) == 1)
    }

    /// A computer that stops under an open file with unsaved text keeps the file and its text behind what is said in its place, the
    /// keys going to the composer; told running again, the Files show again and their connection, ended as the computer stopped,
    /// asks one ticket.
    @Test func aStopUnderAnOpenFileKeepsItsText() async throws {
        let (bench, door, stream, files) = try await Self.opened()
        let stage = try #require(files.stage), panel = try #require(stage.panel)
        #expect(panel.openFile(FileName(Self.readme)))
        let pane = try #require(stage.pane)
        #expect(await Support.until(10) { pane.editor.isEditable }, "the file never opened")
        pane.editor.insertText("Mine. ", replacementRange: NSRange(location: 0, length: 0))
        stream.write(try ThreadComputerTests.told("stopped", since: "2026-11-27T11:00:00.000Z", id: 24))
        await bench.until { bench.store.thread?.computer.state == .known(.stopped) }
        door.endFiles(saying: "dock is stopped.", code: ErrorCode.workspaceStopped.rawValue)
        #expect(await Support.until(10) { panel.phase == .stopped("dock is stopped.") }, "the connection says \(panel.phase)")
        #expect(files.isHidden && ThreadComputerTests.stated(bench) == ThreadWords.sandboxStopped && stage.pane === pane && pane.unsaved)
        #expect(KeyHolder.isFirst(bench.view.pane.composer.field) || !(bench.window.firstResponder is NSView))
        stream.write(try ThreadComputerTests.told("running", since: "2026-11-27T11:05:00.000Z", id: 25))
        Self.answer(try await bench.asked(Self.ticket), at: door)
        #expect(await Support.until(10) { panel.phase == .connected }, "the connection says \(panel.phase)")
        #expect(!files.isHidden && stage.pane === pane && pane.unsaved && Self.tickets(bench) == 2)
    }

    /// A first ticket refused opens nothing and says why with Try Again, which asks again.
    @Test func aRefusedFirstTicketSaysWhyAndTryAgainAsksAgain() async throws {
        let (bench, door, _) = try await ThreadComputerTests.opened(width: ThreadComputerTests.wide)
        try ThreadComputerTests.press(bench, .files)
        let files = try #require(bench.view.pane.files)
        try await bench.asked(Self.ticket).answer(try Wire.answer("refusal-thread-files-stopped", seq: 0))
        await files.asking?.value
        #expect(files.stage == nil && files.saidTitle == ThreadWords.filesRefused && files.said?.body == "This thread's computer is stopped: start it to open its files.")
        try #require(files.said?.action).press()
        Self.answer(try await bench.asked(Self.ticket), at: door)
        #expect(await Support.until(10) { files.stage != nil } && Self.tickets(bench) == 2)
    }

    /// Each upload and each download asks one ticket of the thread; the Files' toasts say the jobs their drops hold.
    @Test func eachUploadAndDownloadAsksOneTicket() async throws {
        let (bench, door, _, files) = try await Self.opened()
        let panel = try #require(files.stage?.panel)
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("sail-upload-\(UUID().uuidString).txt")
        try Data("up".utf8).write(to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        panel.drop(files: [local.path], into: "")
        Self.answer(try await bench.asked(Self.ticket), at: door)
        #expect(await Support.until(10) { door.file(Self.root + "/" + local.lastPathComponent) == Array("up".utf8) }, "the upload never landed")
        try FileManager.default.createDirectory(at: Self.downloads, withIntermediateDirectories: true)
        panel.onDownload([FileName(Self.readme)])
        Self.answer(try await bench.asked(Self.ticket), at: door)
        #expect(await Support.until(10) { FileManager.default.fileExists(atPath: Self.downloads.appendingPathComponent("README.md").path) }, "the download never came")
        let jobs = try #require(files.stage?.drops?.jobs)
        #expect(Self.tickets(bench) == 3 && files.toasts.items.map(\.id) == jobs.map(\.id))
    }

    /// Another thread chosen parks the Files with the app (``CloudFiles``): out of every view, their tree and connection kept for
    /// the thread's return; signing out ends them, their connection closed.
    @Test func anotherThreadParksTheFilesAndASignOutEndsThem() async throws {
        let (bench, door, _, files) = try await Self.opened()
        #expect(bench.view.pane.unsavedFile == nil)
        bench.view.channelsPanel.choose(ThreadPaneTests.turn)
        _ = try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)")
        #expect(bench.view.pane.files == nil && files.superview == nil && files.stage != nil && !files.ended && door.filesConnections == 1)
        bench.view.store = nil
        #expect(files.ended && files.stage == nil)
        #expect(await Support.until(10) { door.filesConnections == 0 }, "the connection outlived the sign-out")
    }

    /// An unsaved file holds the thread: choosing another asks first, and nothing changes until the question is answered.
    @Test func anUnsavedFileHoldsTheThreadUntilAnswered() async throws {
        let (bench, _, _, files) = try await Self.opened()
        let panel = try #require(files.stage?.panel)
        #expect(panel.openFile(FileName(Self.readme)))
        let pane = try #require(files.stage?.pane)
        #expect(await Support.until(10) { pane.editor.isEditable }, "the file never opened")
        pane.editor.insertText("Mine. ", replacementRange: NSRange(location: 0, length: 0))
        let before = ThreadComputerTests.requests(bench).count
        bench.view.channelsPanel.choose(ThreadPaneTests.turn)
        #expect(bench.view.pane.files === files && bench.store.openThread == ThreadPaneTests.asking && ThreadComputerTests.requests(bench).count == before)
        #expect(bench.view.pane.unsavedFile === pane)
        try Self.answer("Cancel", in: bench)
    }

    /// A computer gone (none) ends the Files: their workspace went with it.
    @Test func aComputerGoneEndsTheFiles() async throws {
        let (bench, _, stream, files) = try await Self.opened()
        stream.write(try Wire.frame("computer-changed-none", id: 24) { frame in (frame["thread_id"], frame["channel_id"]) = (ThreadPaneTests.asking, ThreadPaneTests.agents) })
        await bench.until { bench.store.thread?.computer.state == .known(.none) }
        #expect(bench.view.pane.files == nil && files.stage == nil && ThreadComputerTests.stated(bench) == ThreadWords.noSandbox)
    }

    /// Paste in Terminal from the tree has nothing to paste into while the thread has no attached terminal.
    @Test func pasteInTerminalWantsAnAttachedTerminal() async throws {
        let (bench, _, _, files) = try await Self.opened()
        let stage = try #require(files.stage)
        #expect(files.pasteTarget(beside: stage) == nil && bench.view.pane.pasteTarget() == nil)
    }

    /// The asking thread's Files with README.md open and unsaved.
    static func unsaved(view: ChannelsView? = nil, who: Who? = nil) async throws -> (bench: Bench, door: FakeRunnerDoor, stream: StreamDesk.Opened, files: ThreadFiles, pane: FilePane) {
        let (bench, door, stream, files) = try await Self.opened(view: view, who: who)
        let panel = try #require(files.stage?.panel)
        #expect(panel.openFile(FileName(Self.readme)))
        let pane = try #require(files.stage?.pane)
        try #require(await Support.until(10) { pane.editor.isEditable }, "the file never opened")
        pane.editor.insertText("Mine. ", replacementRange: NSRange(location: 0, length: 0))
        return (bench, door, stream, files, pane)
    }

    /// The button titled `title` of the question over the window.
    static func answer(_ title: String, in bench: Bench) throws {
        let sheet = try #require(bench.window.attachedSheet, "no question was asked")
        Support.press(try #require(Self.button(title, in: sheet.contentView)))
    }

    static func button(_ title: String, in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton, button.title == title { return button }
        return view.subviews.lazy.compactMap { button(title, in: $0) }.first
    }

    /// Cancel on the question keeps the thread, its row chosen in the list, its file and its text, and puts back the drawers the
    /// person had open: the question opened Files to ask about the file.
    @Test func cancelKeepsTheThreadItsRowAndThePart() async throws {
        let (bench, _, _, files, pane) = try await Self.unsaved()
        try ThreadComputerTests.close(bench)
        bench.view.channelsPanel.choose(ThreadPaneTests.turn)
        #expect(bench.view.pane.front == .files && !files.isHidden, "the file asked about is not in sight")
        try Self.answer("Cancel", in: bench)
        #expect(await Support.until { bench.view.channelsPanel.open == ThreadPaneTests.asking }, "the list chose \(bench.view.channelsPanel.open ?? "nothing")")
        #expect(bench.view.pane.front == nil && bench.view.pane.files === files && pane.unsaved && bench.store.openThread == ThreadPaneTests.asking)
    }

    /// Discard lets the thread go with its file, and the other thread opens.
    @Test func discardLetsTheThreadGo() async throws {
        let (bench, _, _, files, _) = try await Self.unsaved()
        bench.view.channelsPanel.choose(ThreadPaneTests.turn)
        try Self.answer("Discard", in: bench)
        _ = try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)")
        #expect(bench.view.pane.files == nil && files.superview == nil && files.stage?.pane == nil && bench.view.pane.unsavedFile == nil)
    }

    /// Whether the question over the window says `words` in one of its lines.
    static func says(_ words: String, in view: NSView?) -> Bool {
        guard let view else { return false }
        if let field = view as? NSTextField, field.stringValue == words { return true }
        return view.subviews.contains { says(words, in: $0) }
    }

    /// The window off screen and back leaves the thread's Files as they were: the file, its unsaved text and its connection, no
    /// ticket asked.
    @Test func offScreenAndBackKeepsTheUnsavedFile() async throws {
        let (bench, _, _, files, pane) = try await Self.unsaved()
        let stage = files.stage
        bench.view.away(true)
        bench.view.away(false)
        #expect(bench.view.pane.files === files && files.stage === stage && stage?.pane === pane && pane.unsaved && !files.isHidden && Self.tickets(bench) == 1)
    }

    /// Asked about with the computer stopped, the file shows in its drawer over what is said there, and the question offers Discard
    /// or Cancel, saying why it cannot be saved; Cancel puts back the computer's word in the drawer, the file kept.
    @Test func askedWhileTheComputerIsStoppedTheFileShowsAndCannotBeSaved() async throws {
        let (bench, _, stream, files, pane) = try await Self.unsaved()
        stream.write(try ThreadComputerTests.told("stopped", since: "2026-11-27T11:00:00.000Z", id: 24))
        await bench.until { bench.store.thread?.computer.state == .known(.stopped) }
        try #require(files.isHidden && ThreadComputerTests.stated(bench) == ThreadWords.sandboxStopped)
        bench.view.channelsPanel.choose(ThreadPaneTests.turn)
        let sheet = try #require(bench.window.attachedSheet, "no question was asked")
        #expect(!files.isHiddenOrHasHiddenAncestor && ThreadComputerTests.stated(bench) == nil, "the file asked about is hidden behind \(ThreadComputerTests.stated(bench) ?? "nothing")")
        #expect(Self.button("Save", in: sheet.contentView) == nil && Self.button("Discard", in: sheet.contentView) != nil, "Save was offered on a stopped computer")
        #expect(Self.says("They cannot be saved now. " + ThreadWords.unsaveableNotRunning, in: sheet.contentView))
        try Self.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil })
        #expect(files.isHidden && ThreadComputerTests.stated(bench) == ThreadWords.sandboxStopped && pane.unsaved && bench.store.openThread == ThreadPaneTests.asking)
    }

    /// Asked about while their connection is down on a running computer, the file offers Discard or Cancel, saying it is not
    /// connected.
    @Test func askedWhileNotConnectedTheFileCannotBeSaved() async throws {
        let (bench, door, _, files, _) = try await Self.unsaved()
        let panel = try #require(files.stage?.panel)
        door.dropFiles()
        #expect(await Support.until(10) { panel.phase != .connected }, "the connection never dropped")
        bench.view.channelsPanel.choose(ThreadPaneTests.turn)
        let sheet = try #require(bench.window.attachedSheet, "no question was asked")
        #expect(Self.button("Save", in: sheet.contentView) == nil && Self.says("They cannot be saved now. " + ThreadWords.unsaveableNotConnected, in: sheet.contentView))
        try Self.answer("Cancel", in: bench)
    }

    /// Asked about while Terminal is in front of the Files and Sail no longer asks the server, the file shows in Files, brought
    /// forward though the band's buttons are off, and Cancel puts Terminal back in front.
    @Test func cancelOfflinePutsTheTerminalBack() async throws {
        let (bench, _, _, files, pane) = try await Self.unsaved()
        try ThreadComputerTests.tab(bench, .terminal)
        _ = try await bench.asked(ThreadComputerTests.sessions)
        bench.store.stop()
        try #require(bench.view.pane.actions.off != nil && bench.view.pane.front == .terminal)
        bench.view.channelsPanel.choose(ThreadPaneTests.turn)
        #expect(bench.view.pane.front == .files && !files.isHiddenOrHasHiddenAncestor)
        try Self.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil })
        #expect(bench.view.pane.front == .terminal && bench.view.pane.drawers == [.files, .terminal] && files.isHidden && pane.unsaved, "Cancel left \(bench.view.pane.drawers) open")
    }

    /// Asked about while Terminal is in front on a computer that stopped (Terminal opened while it ran, which only listed its
    /// sessions), Cancel puts Terminal back in front and starts nothing: the drawers put back are no person's press.
    @Test func cancelOnAStoppedComputerStartsNothing() async throws {
        let (bench, _, stream, _, pane) = try await Self.unsaved()
        try ThreadComputerTests.tab(bench, .terminal)
        _ = try await bench.asked(ThreadComputerTests.sessions)
        stream.write(try ThreadComputerTests.told("stopped", since: "2026-11-27T11:00:00.000Z", id: 24))
        await bench.until { bench.store.thread?.computer.state == .known(.stopped) }
        bench.view.channelsPanel.choose(ThreadPaneTests.turn)
        try Self.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil })
        #expect(bench.view.pane.front == .terminal && pane.unsaved)
        #expect(bench.store.computerStarts[ThreadPaneTests.asking] == nil && !ThreadComputerTests.requests(bench).contains { $0.hasSuffix("/computer:start") }, "Cancel started the computer")
    }

    /// Asked about while Sail no longer asks the server, the band's buttons off, the file still shows in its drawer, over what is
    /// said there; Cancel puts back the drawers the person had: none.
    @Test func askedOfflineTheFileStillShows() async throws {
        let (bench, _, _, files, pane) = try await Self.unsaved()
        try ThreadComputerTests.close(bench)
        bench.store.stop()
        try #require(bench.view.pane.actions.off != nil && bench.view.pane.drawers.isEmpty)
        bench.view.channelsPanel.choose(ThreadPaneTests.turn)
        _ = try #require(bench.window.attachedSheet, "no question was asked")
        #expect(bench.view.pane.front == .files && !files.isHiddenOrHasHiddenAncestor, "the file asked about is hidden")
        try Self.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil })
        #expect(bench.view.pane.front == nil && files.isHidden && pane.unsaved)
    }

    /// Asked about from the board or the inbox, the thread's file shows in the channel's threads first, the place it was asked from
    /// no visit; Cancel shows the board or the inbox again.
    @Test(arguments: [false, true])
    func askedFromTheBoardOrTheInboxTheFileShowsThenTheyComeBack(_ inbox: Bool) async throws {
        let (bench, _, _, files, pane) = try await Self.unsaved()
        if inbox { bench.view.showInbox(movingKeys: false) } else { try #require(bench.view.pick(.board)) }
        try #require(files.isHiddenOrHasHiddenAncestor)
        bench.view.go(to: ThreadPaneTests.agents, part: .threads, thread: ThreadPaneTests.turn)
        _ = try #require(bench.window.attachedSheet, "no question was asked")
        #expect(!bench.view.inboxChosen && bench.view.part == .threads && !files.isHiddenOrHasHiddenAncestor, "the file asked about is hidden")
        try Self.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil })
        #expect(bench.view.inboxChosen == inbox && bench.view.part == (inbox ? .threads : .board) && files.isHiddenOrHasHiddenAncestor && pane.unsaved)
        #expect(bench.store.openThread == ThreadPaneTests.asking)
    }

    /// A first ticket refused while the computer was held running is asked again once it is told running anew, and keys kept for
    /// the tree settle on the composer when it is refused.
    @Test func aRefusedFirstTicketIsAskedAgainOnceTheComputerRuns() async throws {
        let (bench, door, stream) = try await ThreadComputerTests.opened(width: ThreadComputerTests.wide)
        Self.holding(door)
        try ThreadComputerTests.press(bench, .files)
        let files = try #require(bench.view.pane.files)
        try await bench.asked(Self.ticket).answer(try Wire.answer("refusal-thread-files-stopped", seq: 0))
        await files.asking?.value
        #expect(KeyHolder.isFirst(bench.view.pane.composer.field), "the keys kept for the tree are with \(String(describing: bench.window.firstResponder))")
        stream.write(try ThreadComputerTests.told("running", since: "2026-11-27T11:05:00.000Z", id: 24))
        Self.answer(try await bench.asked(Self.ticket), at: door)
        #expect(await Support.until(10) { files.stage?.panel?.list.numberOfRows == 1 } && Self.tickets(bench) == 2)
    }

    /// Quitting with the thread's file unsaved asks first and answers AppKit's deferred terminate on both answers: no on Cancel; no,
    /// then a quit asked again, on Discard.
    @Test(arguments: ["Cancel", "Discard"])
    func quittingAsksAboutTheThreadsUnsavedFile(_ answer: String) async throws {
        let shell = try Support.shell(.light)
        shell.channels.isHidden = false
        let (bench, _, _, _, pane) = try await Self.unsaved(view: shell.channels)
        var replies: [Bool] = [], again = 0
        shell.answerTerminate = { replies.append($0) }
        shell.terminateAgain = { again += 1 }
        #expect(shell.applicationShouldTerminate(NSApp) == .terminateLater)
        try Self.answer(answer, in: bench)
        #expect(await Support.until { replies == [false] && again == (answer == "Discard" ? 1 : 0) }, "replied \(replies), asked again \(again) times")
        #expect((bench.view.pane.unsavedFile === pane) == (answer == "Cancel"))
    }

    /// Sign Out, from the menu and from the account pane's button, asks about the thread's unsaved file first: Cancel keeps it,
    /// Discard lets it go and signs out.
    @Test func signingOutAsksAboutTheThreadsUnsavedFile() async throws {
        for (from, answer) in [("menu", "Cancel"), ("menu", "Discard"), ("account", "Cancel"), ("account", "Discard")] {
            let shell = try Support.shell(.light)
            shell.channels.isHidden = false
            let (bench, _, _, _, pane) = try await Self.unsaved(view: shell.channels)
            if from == "menu" { shell.signOut(nil) } else { shell.account.signOut() }
            #expect(bench.window.attachedSheet != nil, "\(from): no question was asked")
            try Self.answer(answer, in: bench)
            #expect(await Support.until { bench.window.attachedSheet == nil })
            #expect((bench.view.pane.unsavedFile === pane) == (answer == "Cancel"), "\(from), \(answer)")
        }
    }

    /// A thread opened from the board or the inbox asks about the open thread's unsaved file first; Cancel keeps the thread.
    @Test(arguments: ["board", "inbox"])
    func aThreadLinkAsksAboutTheUnsavedFile(_ from: String) async throws {
        let (bench, _, _, files, pane) = try await Self.unsaved()
        if from == "board" { bench.view.board.onOpen(ThreadPaneTests.turn) } else { bench.view.inboxPanel.onChoose(InboxThread(item: "item", channel: ThreadPaneTests.agents, thread: ThreadPaneTests.turn), false) }
        #expect(bench.view.pane.files === files && bench.store.openThread == ThreadPaneTests.asking)
        try Self.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil })
        #expect(bench.store.openThread == ThreadPaneTests.asking && pane.unsaved)
    }

    /// Files with unsaved text that no place holds are never let go unasked: given back by the place that held them, the thread
    /// pane keeps them for their owner over itself; while it cannot, they stay kept, through a memory warning and past the cap;
    /// their thread gone meanwhile, they are kept said gone as soon as it can.
    @Test func unsavedFilesNoPlaceHoldsAreKeptForTheirOwner() async throws {
        let (bench, _, _, files, _) = try await Self.unsaved()
        let pane = bench.view.pane, machine = try #require(pane.machine), spy = KeptTerminalsTests.FilesSpy()
        #expect(machine.keptFiles.borrow(files.thread, by: spy) === files && pane.files == nil, "the thread pane kept Files another place borrowed")
        machine.keptFiles.giveBack(files, by: spy)
        #expect(pane.files === files && pane.kept != nil && !files.ended && files.unsavedFile != nil, "unsaved Files given back were not kept for their owner")
        pane.closeKept()
        #expect(files.ended)
    }

    @Test func unsavedFilesWaitForTheKeeperThroughPressureThePastCapAndTheirThreadGone() async throws {
        let (bench, _, _, files, _) = try await Self.unsaved()
        let pane = bench.view.pane, machine = try #require(pane.machine), spy = KeptTerminalsTests.FilesSpy()
        #expect(machine.keptFiles.borrow(files.thread, by: spy) === files)
        machine.keptFiles.keeper = nil
        machine.keptFiles.giveBack(files, by: spy)
        machine.keptFiles.relieve()
        #expect(!files.ended && machine.keptFiles.borrow(files.thread, by: spy) === files, "a memory warning let unsaved Files go")
        machine.keptFiles.giveBack(files, by: spy)
        let others = (1 ... CloudFiles.cap).map { index in
            ThreadFiles(thread: "other-\(index)", machine: machine, holder: spy, current: { true }, look: .light, mono: pane.mono, titleFont: pane.titleFont)
        }
        others.forEach(machine.keptFiles.keep)
        #expect(!files.ended, "the cap let unsaved Files go")
        machine.keptFiles.end(thread: files.thread)
        #expect(!files.ended && pane.kept == nil, "a gone thread ended its unsaved Files")
        machine.keptFiles.keeper = pane
        machine.keptFiles.shelterNext()
        #expect(pane.files === files && pane.kept?.why == .gone, "the gone thread's unsaved Files were not kept said gone")
        others.forEach { machine.keptFiles.giveBack($0, by: spy) }
    }
}
