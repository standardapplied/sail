import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailFiles
import SailKitTestSupport
import SailLook
import SailSession
@testable import SailShell
import SailTerminal
import SailTerminalWire
import Testing

/// A thread's file with unsaved text outliving what would end its Files (``ThreadPane/letGoFiles(gone:)``): shown only to its owner,
/// signed in now, over all of the pane; closed unseen when another person signs in; following its thread again only for its owner
/// and only from the computer it was kept from; asking before it is closed, signed out of or quit.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ThreadKeptFilesTests {
    typealias Bench = ChannelsViewTests.Bench
    typealias Files = ThreadFilesTests

    /// A store as a new sign-in makes it, over the bench's desk.
    static func store(_ bench: Bench) -> SessionStore {
        let clock = bench.clock
        return SessionStore(client: SailClient(transport: bench.desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
    }

    /// The server signs the person out: no one is signed in, the store stops and the section lets go of it, as the app does.
    static func signedOut(_ bench: Bench, _ who: Files.Who) {
        who.handle = nil
        bench.store.stop()
        bench.view.store = nil
    }

    /// `store` taken by the section as a sign-in of `handle` gives it, started; nothing it asks is answered.
    static func swapped(to store: SessionStore, as handle: String, _ who: Files.Who, on bench: Bench) {
        who.handle = handle
        bench.view.store = store
        store.start()
    }

    /// The person read as `person` in the agents channel, the stream live.
    static func read(as person: String, on bench: Bench) async throws {
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 23) { me in
            me["person"] = ["id": person, "name": person == ThreadPaneTests.ada ? "Ada Lovelace" : "Bob"]
            me["channels"] = [["id": ThreadPaneTests.agents, "name": "agents", "agents_paused": false, "unread": false]]
        })
        try #require(await bench.desk.opened.next()).write(Wire.hello(), Wire.live(cursor: 23))
    }

    /// Each of `answers`' requests answered as it comes, in whatever order the app asks them.
    static func answering(_ bench: Bench, _ answers: [String: HTTPResponse]) async throws {
        var left = answers
        while !left.isEmpty {
            let asked = try #require(await bench.desk.asked.next(), "still unasked: \(left.keys.sorted())")
            let answer = left.removeValue(forKey: asked.line)
            try #require(answer != nil, "\(asked.line) was asked, not one of \(left.keys.sorted())")
            asked.answer(try #require(answer))
        }
    }

    /// The agents channel's threads and members, and the asking thread opened again with its computer since `since`.
    static func reread(since: String = "2026-11-27T09:00:11.000Z") throws -> [String: HTTPResponse] {
        [
            "GET /v1/channels/\(ThreadPaneTests.agents)/threads?limit=50": try Wire.answer("channel-threads-ask", seq: 23),
            "GET /v1/channels/\(ThreadPaneTests.agents)/members": try Wire.answer("channel-members-agents", in: "wire-next", seq: 23),
            "GET /v1/threads/\(ThreadPaneTests.asking)": try Wire.answer("thread-ask-open", seq: 23) { thread in
                thread["computer"] = ["kind": "workspace", "state": "running", "since": since]
            },
            "GET /v1/threads/\(ThreadPaneTests.asking)/messages?limit=50": try Wire.answer("thread-messages-ask", seq: 23, ThreadPaneTests.askOpen),
        ]
    }

    /// The kept file stands over the whole pane, seen, its line saying `words`.
    static func shown(_ bench: Bench, _ files: ThreadFiles, _ pane: FilePane, saying words: String) -> Bool {
        bench.view.layoutSubtreeIfNeeded()
        let thread = bench.view.pane
        return thread.keptShows && !files.isHiddenOrHasHiddenAncestor && files.frame == thread.bounds && !pane.isHiddenOrHasHiddenAncestor && pane.noteWords == words
            && thread.subviews.last === files && thread.state?.isHidden != false && thread.conversation.isHidden
    }

    /// Signed out by the server, the file is kept and shows nothing while no one is signed in; the same person signed in has it
    /// shown at once over the pane, their thread opened again once, the file following it with its text, and Save writes it once its
    /// connection is asked again, one ticket.
    @Test func signedOutTheFileIsHiddenThenTheSamePersonFollowsItAndSaves() async throws {
        let who = Files.Who(), (bench, door, _, files, pane) = try await Files.unsaved(who: who)
        let admitted = files.stage?.panel?.admittedAt
        Self.signedOut(bench, who)
        #expect(bench.view.pane.kept?.why == .signedOut && files.isHidden && !bench.view.pane.keptShows, "the kept file shows with no one signed in")
        let again = Self.store(bench)
        Self.swapped(to: again, as: "ada", who, on: bench)
        #expect(Self.shown(bench, files, pane, saying: ThreadWords.keptSignedOut), "the owner's kept file is not shown to them")
        try await Self.read(as: ThreadPaneTests.ada, on: bench)
        try await Self.answering(bench, try Self.reread())
        Files.answer(try await bench.asked(Files.ticket), at: door)
        #expect(await Support.until(10) { files.stage?.panel?.admittedAt != admitted && bench.view.pane.kept == nil }, "the file never followed its thread again")
        #expect(bench.view.pane.front == .files && pane.unsaved && files.keptBecause == nil && !files.isHidden)
        pane.saveDocument(nil)
        #expect(await Support.until(10) { door.file(Files.readme) == Array("Mine. # Tide\n".utf8) && !pane.unsaved }, "the save never landed")
    }

    /// Another person signing in closes the first person's kept file at the store's swap, before their person is read, unseen; it
    /// stays closed whether that read answers or fails.
    @Test(arguments: [false, true])
    func anotherPersonNeverSeesTheKeptFile(_ failing: Bool) async throws {
        let who = Files.Who(), (bench, _, _, files, _) = try await Files.unsaved(who: who)
        Self.signedOut(bench, who)
        Self.swapped(to: Self.store(bench), as: "bob", who, on: bench)
        #expect(bench.view.pane.files == nil && bench.view.pane.kept == nil && files.superview == nil && files.stage == nil, "the first person's file outlived the swap")
        let me = try await bench.asked("GET /v1/me")
        me.answer(failing ? HTTPResponse(status: 502, headers: [:], body: Data()) : try Wire.answer("me", seq: 23) { $0["person"] = ["id": ThreadPaneTests.bob, "name": "Bob"] })
        #expect(bench.view.pane.files == nil && files.superview == nil)
    }

    /// The owner signed in again with their person's read failing still sees their file, and nothing reopens it while that read
    /// has not answered.
    @Test func theOwnerWhoseReadFailsStillSeesTheirFile() async throws {
        let who = Files.Who(), (bench, _, _, files, pane) = try await Files.unsaved(who: who)
        Self.signedOut(bench, who)
        Self.swapped(to: Self.store(bench), as: "ada", who, on: bench)
        try await bench.asked("GET /v1/me").answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        #expect(Self.shown(bench, files, pane, saying: ThreadWords.keptSignedOut) && bench.view.pane.kept?.reopened == false)
    }

    /// Quitting while no one is signed in asks about the kept file, Discard or Cancel, without showing it.
    @Test func quittingSignedOutAsksWithoutShowingTheText() async throws {
        let shell = try Support.shell(.light)
        shell.channels.isHidden = false
        let who = Files.Who(), (bench, _, _, files, pane) = try await Files.unsaved(view: shell.channels, who: who)
        var replies: [Bool] = [], again = 0
        shell.answerTerminate = { replies.append($0) }
        shell.terminateAgain = { again += 1 }
        Self.signedOut(bench, who)
        #expect(shell.applicationShouldTerminate(NSApp) == .terminateLater)
        let sheet = try #require(bench.window.attachedSheet)
        #expect(files.isHidden && Files.button("Save", in: sheet.contentView) == nil, "the text showed, or Save was offered, while no one is signed in")
        #expect(shell.applicationShouldTerminate(NSApp) == .terminateCancel && bench.window.attachedSheet === sheet, "a second quit asked over the first")
        try Files.answer("Discard", in: bench)
        #expect(await Support.until { replies == [false] && again == 1 } && bench.view.pane.files == nil && pane.unsaved)
    }

    /// A file kept because its thread went is never opened again by a later change, and keeps saying the thread is gone.
    @Test func aGoneThreadIsNeverOpenedAgain() async throws {
        let (bench, _, stream, files, pane) = try await Files.unsaved()
        stream.write(try Wire.frame("thread-removed", id: 24) { data in
            var object = data["object"] as? [String: Any] ?? [:]
            object["id"] = ThreadPaneTests.asking
            data["object"] = object
            (data["thread_id"], data["channel_id"]) = (ThreadPaneTests.asking, ThreadPaneTests.agents)
        })
        await bench.until { bench.store.openThread == nil }
        let before = bench.desk.requests.withLock { $0 }
        stream.write(try Wire.frame("channel-changed", id: 25) { data in data["channel_id"] = ThreadPaneTests.agents })
        bench.view.changed([.thread, .connection])
        #expect(bench.desk.requests.withLock { $0 } == before, "the gone thread was asked again")
        #expect(Self.shown(bench, files, pane, saying: ThreadWords.keptGone))
    }

    /// Kept with the Files part closed or open, a gone thread's or a gone computer's file stands over the whole pane, seen, its
    /// line saying why, over whatever the pane says.
    @Test(arguments: [("thread", false), ("thread", true), ("computer", false), ("computer", true)])
    func aKeptFileIsAlwaysSeen(_ gone: String, _ filesOpen: Bool) async throws {
        let (bench, _, stream, files, pane) = try await Files.unsaved()
        if !filesOpen { try ThreadComputerTests.close(bench) }
        if gone == "thread" {
            stream.write(try Wire.frame("thread-removed", id: 24) { data in
                var object = data["object"] as? [String: Any] ?? [:]
                object["id"] = ThreadPaneTests.asking
                data["object"] = object
                (data["thread_id"], data["channel_id"]) = (ThreadPaneTests.asking, ThreadPaneTests.agents)
            })
            await bench.until { bench.store.openThread == nil }
        } else {
            stream.write(try Wire.frame("computer-changed-none", id: 24) { frame in (frame["thread_id"], frame["channel_id"]) = (ThreadPaneTests.asking, ThreadPaneTests.agents) })
            await bench.until { bench.store.thread?.computer.state == .known(.none) }
        }
        #expect(Self.shown(bench, files, pane, saying: ThreadWords.keptGone), "\(gone) gone, Files \(filesOpen ? "open" : "closed"): the kept file is not seen")
    }

    /// A file kept as gone asks Discard or Cancel on its close, naming that it cannot be saved; Discard closes it and leaves the
    /// pane as it was, asking no ticket.
    @Test func aGoneFilesCloseAsksDiscardOrCancel() async throws {
        let (bench, _, stream, files, pane) = try await Files.unsaved()
        stream.write(try Wire.frame("computer-changed-none", id: 24) { frame in (frame["thread_id"], frame["channel_id"]) = (ThreadPaneTests.asking, ThreadPaneTests.agents) })
        await bench.until { bench.store.thread?.computer.state == .known(.none) }
        pane.closePressed()
        let sheet = try #require(bench.window.attachedSheet)
        #expect(Files.button("Discard", in: sheet.contentView) != nil && Files.button("Save", in: sheet.contentView) == nil)
        try Files.answer("Discard", in: bench)
        #expect(await Support.until { bench.view.pane.files == nil } && files.stage == nil && bench.view.pane.kept == nil)
    }

    /// Leaving for another thread while a gone file is kept asks about it; Discard leaves that thread's part as it was, its Files
    /// not opened and no ticket asked.
    @Test func leavingAKeptFileOpensNoFilesOfTheNextThread() async throws {
        let (bench, _, stream, _, _) = try await Files.unsaved()
        try ThreadComputerTests.close(bench)
        stream.write(try Wire.frame("computer-changed-none", id: 24) { frame in (frame["thread_id"], frame["channel_id"]) = (ThreadPaneTests.asking, ThreadPaneTests.agents) })
        await bench.until { bench.store.thread?.computer.state == .known(.none) }
        bench.view.channelsPanel.choose(ThreadPaneTests.turn)
        try Files.answer("Discard", in: bench)
        _ = try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)")
        #expect(bench.view.pane.files == nil && bench.view.pane.front == nil && Files.tickets(bench) == 1)
    }

    /// The same person back to a computer that changed while they were away (made again under its name, or stopped and started):
    /// the file does not follow it, asks no ticket, and says the computer changed.
    @Test func aComputerChangedWhileAwayIsNotFollowed() async throws {
        let who = Files.Who(), (bench, _, _, files, pane) = try await Files.unsaved(who: who)
        Self.signedOut(bench, who)
        Self.swapped(to: Self.store(bench), as: "ada", who, on: bench)
        try await Self.read(as: ThreadPaneTests.ada, on: bench)
        try await Self.answering(bench, try Self.reread(since: "2026-11-27T12:00:00.000Z"))
        #expect(await Support.until { bench.view.pane.kept?.why == .changed })
        #expect(Self.shown(bench, files, pane, saying: ThreadWords.keptChanged) && Files.tickets(bench) == 1)
    }

    /// The computer in a state the app does not know: the file is kept, seen, saying it is not connected; told running after, it is a
    /// changed computer and the file does not follow it.
    @Test func aComputerInAStateNotKnownKeepsTheFile() async throws {
        let (bench, _, stream, files, pane) = try await Files.unsaved()
        stream.write(try ThreadComputerTests.told("rebooting", since: "2026-11-27T11:00:00.000Z", id: 24))
        await bench.until { bench.store.thread?.computer.state == .unknown("rebooting") }
        #expect(Self.shown(bench, files, pane, saying: ThreadWords.keptNotConnected))
        stream.write(try ThreadComputerTests.told("running", since: "2026-11-27T11:05:00.000Z", id: 25))
        await bench.until { bench.store.thread?.computer.state == .known(.running) }
        #expect(Self.shown(bench, files, pane, saying: ThreadWords.keptChanged) && Files.tickets(bench) == 1)
    }

    /// A closed file's edits leave the window's undo: nothing of it is undone or named in Edit ▸ Undo after it is gone.
    @Test func aClosedFilesEditsLeaveTheUndo() async throws {
        let (bench, _, _, files, pane) = try await Files.unsaved()
        let undo = try #require(pane.editor.undoManager)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        pane.editor.insertText("More. ", replacementRange: NSRange(location: 0, length: 0))
        undo.endUndoGrouping()
        try #require(undo.canUndo, "the edit registered no undo")
        bench.view.channelsPanel.choose(ThreadPaneTests.turn)
        try Files.answer("Discard", in: bench)
        _ = try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)")
        #expect(files.stage?.pane == nil && !undo.canUndo && !undo.canRedo, "Edit ▸ Undo still says \(undo.undoMenuItemTitle)")
    }

    /// Choosing the channel shown again from the inbox keeps the thread and asks nothing.
    @Test func backFromTheInboxToTheSameChannelAsksNothing() async throws {
        let (bench, _, _, files, _) = try await Files.unsaved()
        bench.view.showInbox(movingKeys: false)
        bench.view.channelsPanel.onChoose(ThreadPaneTests.agents)
        #expect(bench.window.attachedSheet == nil && bench.view.pane.files === files && bench.store.openThread == ThreadPaneTests.asking)
    }

    /// Back or a jump from the inbox to the thread it left keeps the thread and asks nothing, as choosing its channel again does.
    @Test func goingFromTheInboxToTheThreadItLeftAsksNothing() async throws {
        let (bench, _, _, files, _) = try await Files.unsaved()
        bench.view.showInbox(movingKeys: false)
        bench.view.go(to: ThreadPaneTests.agents, part: .threads, thread: ThreadPaneTests.asking)
        #expect(bench.window.attachedSheet == nil, "going back to the thread asked about its file")
        #expect(!bench.view.inboxChosen && bench.view.pane.files === files && bench.store.openThread == ThreadPaneTests.asking)
    }

    /// With its thread gone, a kept file asks before Back or a jump opens another thread under it, as a click on that thread's row
    /// does; Cancel keeps it, and nothing is opened.
    @Test func goingToAnotherThreadUnderAKeptFileAsks() async throws {
        let (bench, _, stream, files, pane) = try await Files.unsaved()
        stream.write(try Wire.frame("thread-removed", id: 24) { data in
            var object = data["object"] as? [String: Any] ?? [:]
            object["id"] = ThreadPaneTests.asking
            data["object"] = object
            (data["thread_id"], data["channel_id"]) = (ThreadPaneTests.asking, ThreadPaneTests.agents)
        })
        await bench.until { bench.store.openThread == nil }
        bench.view.go(to: ThreadPaneTests.agents, part: .threads, thread: ThreadPaneTests.turn)
        let sheet = try #require(bench.window.attachedSheet, "a thread was opened under the kept file unasked")
        #expect(Files.button("Save", in: sheet.contentView) == nil && bench.store.openThread == nil)
        try Files.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil } && bench.view.pane.files === files && pane.unsaved && bench.store.openThread == nil)
    }

    /// Leaving Configure for another thread under the open thread's unsaved file asks over that thread, and Cancel shows Configure
    /// again on its page, the file kept.
    @Test func leavingConfigureUnderAnUnsavedFileAsksAndCancelPutsItBack() async throws {
        let (bench, _, _, files, pane) = try await Files.unsaved()
        bench.view.showConfigure(.skills)
        try #require(bench.view.configureChosen && bench.view.place == .configure(.skills))
        bench.view.channelsPanel.choose(ThreadPaneTests.turn)
        _ = try #require(bench.window.attachedSheet, "leaving asked nothing")
        #expect(!bench.view.configureChosen && !bench.view.pane.isHidden, "the question was asked over Configure, not its thread")
        try Files.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil })
        #expect(bench.view.configureChosen && bench.view.place == .configure(.skills) && !bench.view.configurePane.isHidden && bench.view.pane.files === files && pane.unsaved)
    }

    /// Sign Out asks about the open thread's unsaved file as well, as quitting does: Cancel keeps it and signs nothing out.
    @Test func signingOutAsksAboutTheThreadsUnsavedFile() async throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountModelTests.someone)
        shell.showWork()
        let (bench, _, _, _, pane) = try await Files.unsaved(view: shell.channels)
        shell.signOut(nil)
        let window = bench.window
        #expect(await Support.until(5) { window.attachedSheet != nil }, "no question was asked")
        let sheet = try #require(window.attachedSheet)
        #expect(Files.button("Cancel", in: sheet.contentView) != nil)
        try #require(Files.button("Cancel", in: sheet.contentView)).performClick(nil)
        #expect(await Support.until { window.attachedSheet == nil } && pane.unsaved && shell.flow.standing != nil)
    }
}
