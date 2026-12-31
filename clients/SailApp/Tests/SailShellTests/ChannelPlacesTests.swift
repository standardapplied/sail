import AppKit
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
import SailSession
@testable import SailShell
import Testing

/// The places of Channels the window's band says and the jump field lists, over a store given
/// recorded answers, in a window never ordered in: a restricted thread's title said only while the
/// store holds the thread, a thread gone shown as its channel and listed nowhere, a channel's
/// name as it is now, and a Recent place gone to exactly.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ChannelPlacesTests {
    static let secret = "00000000-0000-7000-8000-000000000061", plan = "00000000-0000-7000-8000-000000000062"

    /// The shell signed in, its Channels section the bench's, the person read and app's first page
    /// answered: Secret (restricted) and Plan.
    static func shell() async throws -> (ShellApp, ChannelsViewTests.Bench) {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountModelTests.someone)
        shell.showWork()
        let bench = try ChannelsViewTests.Bench(view: shell.channels)
        try await bench.launch()
        var secret = try ChannelsViewTests.row(Self.secret, "Secret", activity: 9)
        secret["visibility"] = "restricted"
        let plan = try ChannelsViewTests.row(Self.plan, "Plan", activity: 8)
        try await bench.answerChannel { $0["threads"] = [secret, plan] }
        shell.settle()
        return (shell, bench)
    }

    static func place(_ thread: String?, part: ChannelPart = .threads) -> WindowPlace {
        .channel(Wire.channel, part: part, thread: thread)
    }

    /// A restricted thread visited says its title while the store holds it; a read of it refused
    /// as not found makes it gone: shown as its channel, its title said and listed nowhere, its words
    /// forgotten.
    @Test func aRestrictedThreadsTitleGoesWithTheThread() async throws {
        let (shell, bench) = try await Self.shell()
        shell.show(Self.place(Self.secret))
        shell.settle()
        #expect(shell.words(of: Self.place(Self.secret)) == ["# app", "Secret"] && shell.remembered.contains(Self.place(Self.secret)))
        try await bench.asked("GET /v1/threads/\(Self.secret)").answer(try Wire.answer("refusal-not-found", seq: 0))
        await bench.until { bench.store.failed[.thread(Self.secret)] != nil }
        shell.settle()
        #expect(shell.known(Self.secret, in: Wire.channel) == .gone)
        #expect(shell.restorable(Self.place(Self.secret)) == Self.place(nil), "a thread gone is not shown as itself")
        #expect(shell.words(of: Self.place(Self.secret)) == ["# app"], "its title outlived it")
        #expect(!shell.remembered.contains(Self.place(Self.secret)))
        #expect(!(shell.jumpTargets() + shell.recentTargets()).contains { $0.title == "Secret" }, "the jump field lists it still")
    }

    /// A thread its channel's list was read without is gone; one of a channel the list holds is
    /// said by the list's title, the channel's name as it is now.
    @Test func aThreadTheListLacksIsGone() async throws {
        let (shell, _) = try await Self.shell()
        let lost = Self.place("00000000-0000-7000-8000-000000000069")
        #expect(shell.known("00000000-0000-7000-8000-000000000069", in: Wire.channel) == .gone && shell.restorable(lost) == Self.place(nil))
        #expect(shell.words(of: Self.place(Self.plan)) == ["# app", "Plan"])
    }

    /// Recent's "# app" chosen from app's board shows app's threads, and Recent's Board chosen from
    /// app's threads shows the board: each place exactly, not the channel as it last was.
    @Test func aRecentPlaceIsGoneToExactly() async throws {
        let (shell, _) = try await Self.shell()
        shell.show(Self.place(nil, part: .board))
        shell.settle()
        let threads = try #require(shell.recentTargets().first { $0.place == Self.place(nil) }, "\(shell.recentTargets())")
        shell.jump(to: threads)
        shell.settle()
        #expect(shell.channels.part == .threads && shell.currentPlace == Self.place(nil))
        let board = try #require(shell.recentTargets().first { $0.place == Self.place(nil, part: .board) })
        shell.jump(to: board)
        shell.settle()
        #expect(shell.channels.part == .board && shell.currentPlace == Self.place(nil, part: .board))
    }

    /// Back, Forward and a jump to another thread meet the question a click on its row meets while
    /// the thread shown holds an unsaved file: Cancel keeps the thread, the place unvisited; Discard
    /// goes on, and the place it lands on is visited.
    @Test func goingElsewhereAsksAboutAnUnsavedFileAsAClickDoes() async throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountModelTests.someone)
        shell.showWork()
        let (bench, _, _, _, pane) = try await ThreadFilesTests.unsaved(view: shell.channels)
        shell.settle()
        let asking = WindowPlace.channel(ThreadPaneTests.agents, part: .threads, thread: ThreadPaneTests.asking)
        let turn = WindowPlace.channel(ThreadPaneTests.agents, part: .threads, thread: ThreadPaneTests.turn)
        #expect(shell.currentPlace == asking)
        try ThreadComputerTests.close(bench)
        shell.show(turn)
        try ThreadFilesTests.answer("Cancel", in: bench)
        #expect(await Support.until { bench.store.openThread == ThreadPaneTests.asking && bench.window.attachedSheet == nil })
        shell.settle()
        #expect(shell.currentPlace == asking && pane.unsaved && !shell.history.entries.contains(turn), "Cancel moved the window or visited the place")
        shell.show(turn)
        try ThreadFilesTests.answer("Discard", in: bench)
        _ = try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)")
        shell.settle()
        #expect(shell.currentPlace == turn && shell.history.current == turn)
    }

    /// Back kept by the question an unsaved file asks moves nothing and goes nowhere later: the place it was going to, visited after
    /// by a click's path, is pushed as any visit is.
    @Test func backKeptByTheQuestionIsGoneToNoLonger() async throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountModelTests.someone)
        shell.showWork()
        let (bench, _, _, _, pane) = try await ThreadFilesTests.unsaved(view: shell.channels)
        shell.settle()
        let channel = WindowPlace.channel(ThreadPaneTests.agents, part: .threads, thread: nil)
        let asking = WindowPlace.channel(ThreadPaneTests.agents, part: .threads, thread: ThreadPaneTests.asking)
        try #require(shell.history.entries.suffix(2) == [channel, asking], "\(shell.history.entries)")
        shell.goBack(nil)
        try ThreadFilesTests.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil })
        shell.settle()
        #expect(shell.currentPlace == asking && pane.unsaved && shell.history.pending == nil, "Cancel left Back going to \(String(describing: shell.history.pending))")
        shell.show(channel)
        try ThreadFilesTests.answer("Discard", in: bench)
        #expect(await Support.until { bench.store.openThread == nil })
        shell.settle()
        #expect(shell.history.entries.suffix(3) == [channel, asking, channel] && shell.history.current == channel, "\(shell.history.entries)")
    }

    /// A second Back while the first's Save is under way goes nowhere and leaves the first going where it went: the save landed,
    /// the window is back where Back went, nothing pushed. Back and Forward are off meanwhile.
    @Test func aSecondBackDuringASaveLeavesTheFirstGoing() async throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountModelTests.someone)
        shell.showWork()
        let (bench, door, _, _, pane) = try await ThreadFilesTests.unsaved(view: shell.channels)
        shell.settle()
        let channel = WindowPlace.channel(ThreadPaneTests.agents, part: .threads, thread: nil)
        let asking = WindowPlace.channel(ThreadPaneTests.agents, part: .threads, thread: ThreadPaneTests.asking)
        try #require(shell.history.entries.suffix(2) == [channel, asking], "\(shell.history.entries)")
        shell.goBack(nil)
        try ThreadFilesTests.answer("Save", in: bench)
        shell.settle()
        #expect(!shell.model.canGoBack && !shell.model.canGoForward, "Back or Forward is on while the save is under way")
        shell.goBack(nil)
        #expect(await Support.until(10) { door.file(ThreadFilesTests.readme) == Array("Mine. # Tide\n".utf8) && !pane.unsaved }, "the save never landed")
        #expect(await Support.until { bench.store.openThread == nil })
        shell.settle()
        #expect(shell.history.entries.suffix(2) == [channel, asking] && shell.history.current == channel && shell.history.pending == nil, "\(shell.history.entries) at \(String(describing: shell.history.cursor))")
    }

    /// A question about the thread's unsaved file asked from the board shows the thread to ask, which is no visit, and Cancel shows
    /// the board again, where the window was.
    @Test func theThreadShownToAskIsNoVisit() async throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountModelTests.someone)
        shell.showWork()
        let (bench, _, _, files, _) = try await ThreadFilesTests.unsaved(view: shell.channels)
        let board = WindowPlace.channel(ThreadPaneTests.agents, part: .board, thread: nil)
        shell.show(board)
        shell.settle()
        let visited = shell.history.entries
        shell.show(.channel(ThreadPaneTests.agents, part: .threads, thread: ThreadPaneTests.turn))
        shell.settle()
        #expect(bench.window.attachedSheet != nil && !files.isHiddenOrHasHiddenAncestor && shell.history.entries == visited, "\(shell.history.entries)")
        try ThreadFilesTests.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil })
        shell.settle()
        #expect(shell.currentPlace == board && shell.history.entries == visited, "\(shell.history.entries)")
    }

    /// Quitting from Tasks with the thread's file unsaved shows it in its thread to ask, and Cancel shows Tasks again.
    @Test func quittingShowsTheThreadsFileThenThePlaceAgain() async throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountModelTests.someone)
        shell.showWork()
        let (bench, _, _, files, pane) = try await ThreadFilesTests.unsaved(view: shell.channels)
        shell.answerTerminate = { _ in }
        shell.show(.tasks)
        #expect(shell.applicationShouldTerminate(NSApp) == .terminateLater)
        #expect(!shell.channels.tasksChosen && !files.isHiddenOrHasHiddenAncestor, "the file asked about is not in sight")
        try ThreadFilesTests.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil } && shell.channels.tasksChosen && pane.unsaved)
    }

    /// The Environment is a place: the line names it, Back from it returns to the thread, Forward and
    /// a Recent row go to it again.
    @Test func theEnvironmentIsAPlace() async throws {
        let (shell, _) = try await Self.shell()
        shell.show(Self.place(Self.plan))
        shell.settle()
        shell.show(Self.place(nil, part: .environment))
        shell.settle()
        #expect(shell.channels.part == .environment && shell.words(of: shell.currentPlace ?? .tasks) == ["# app", ChannelPart.environment.said])
        shell.goBack(nil)
        shell.settle()
        #expect(shell.currentPlace == Self.place(Self.plan) && shell.channels.part == .threads)
        shell.goForward(nil)
        shell.settle()
        #expect(shell.currentPlace == Self.place(nil, part: .environment))
        shell.goBack(nil)
        shell.settle()
        let environment = try #require(shell.recentTargets().first { $0.place == Self.place(nil, part: .environment) }, "\(shell.recentTargets())")
        #expect(environment.title == ChannelPart.environment.said)
        shell.jump(to: environment)
        shell.settle()
        #expect(shell.currentPlace == Self.place(nil, part: .environment))
    }

    /// The members' menu open over a channel's header goes as what holds the header is hidden, and showing the work puts the header
    /// back with it closed: what the drive's `membersListLetGo` does in the real window.
    @Test func theMembersMenuGoesWithWhatHoldsItsHeader() async throws {
        let (shell, _) = try await Self.shell()
        let header = try #require(shell.channels.header)
        header.model.membersOpen = true
        shell.channels.isHidden = true
        #expect(!header.model.membersOpen)
        shell.showWork()
        #expect(!shell.channels.isHidden && !header.model.membersOpen)
    }

    /// Closing the window, which only hides it, lets the board go and stops saying the rows' times, as hiding the section does; the
    /// window back opens the board again and says them again.
    @Test func closingTheWindowLetsTheBoardGoUntilItIsBack() async throws {
        let (shell, bench) = try await Self.shell()
        shell.show(Self.place(nil, part: .board))
        try await bench.asked(BoardPaneTests.board).answer(try Wire.answer("board", seq: 5) { $0["cards"] = [] })
        await bench.until { shell.channels.board.board.said != ["reading"] }
        try #require(bench.store.board?.scope == .channel(Wire.channel) && shell.channels.ages != nil)
        #expect(!shell.windowShouldClose(shell.window))
        try #require(bench.store.board == nil && shell.channels.ages == nil, "the closed window kept the board or its times")
        shell.windowDidDeminiaturize(Notification(name: NSWindow.didDeminiaturizeNotification))
        _ = try await bench.asked(BoardPaneTests.board)
        #expect(bench.store.board?.scope == .channel(Wire.channel) && shell.channels.ages != nil && shell.channels.part == .board)
    }

    /// The closed window back as the key window, however it came back (a sheet's tell, the Window menu, ⌘-Tab), opens the board
    /// again and says the times again, as the Dock's reopen does.
    @Test func theWindowKeyAgainHoldsTheBoardAgain() async throws {
        let (shell, bench) = try await Self.shell()
        shell.show(Self.place(nil, part: .board))
        try await bench.asked(BoardPaneTests.board).answer(try Wire.answer("board", seq: 5) { $0["cards"] = [] })
        await bench.until { shell.channels.board.board.said != ["reading"] }
        #expect(!shell.windowShouldClose(shell.window))
        try #require(bench.store.board == nil && shell.offScreen)
        shell.shown = { _ in false }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: shell.window)
        try #require(shell.offScreen, "a key notice told late, the window not showing, brought Channels back")
        shell.shown = { _ in true }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: shell.window)
        try #require(!shell.offScreen && shell.channels.ages != nil, "the window key again left Channels off screen")
        _ = try await bench.asked(BoardPaneTests.board)
        #expect(bench.store.board?.scope == .channel(Wire.channel))
    }

    /// The closed window shown again but not key (the app in the background, its window showing) holds Channels again: showing
    /// counts, not being key; wholly covered, or the app hidden, it is off screen, and unhidden it is back.
    @Test func aWindowThatShowsHoldsChannelsKeyOrNot() async throws {
        let (shell, bench) = try await Self.shell()
        shell.show(Self.place(nil, part: .board))
        try await bench.asked(BoardPaneTests.board).answer(try Wire.answer("board", seq: 5) { $0["cards"] = [] })
        await bench.until { shell.channels.board.board.said != ["reading"] }
        var shows = false
        shell.onScreen = { _ in shows }
        shell.shown = { _ in shows }
        #expect(!shell.windowShouldClose(shell.window))
        shell.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification))
        try #require(shell.offScreen && bench.store.board == nil)
        shows = true
        shell.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification))
        try #require(!shell.offScreen && shell.channels.ages != nil && !shell.window.isKeyWindow, "a window showing but not key left Channels off screen")
        try await bench.asked(BoardPaneTests.board).answer(try Wire.answer("board", seq: 6) { $0["cards"] = [] })
        await bench.until { bench.store.board != nil && shell.channels.board.board.said != ["reading"] }
        shell.applicationDidHide(Notification(name: NSApplication.didHideNotification))
        try #require(shell.offScreen && bench.store.board == nil)
        shell.applicationDidUnhide(Notification(name: NSApplication.didUnhideNotification))
        try #require(!shell.offScreen && shell.channels.ages != nil, "unhidden, Channels stayed off screen")
        try await bench.asked(BoardPaneTests.board).answer(try Wire.answer("board", seq: 7) { $0["cards"] = [] })
        await bench.until { bench.store.board != nil && shell.channels.board.board.said != ["reading"] }
        shows = false
        shell.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification))
        #expect(shell.offScreen && bench.store.board == nil, "wholly covered, the board was held")
    }

    /// Quitting from the Dock with the window closed and a thread's file unsaved brings the window forward to ask, on screen.
    @Test func quittingWithTheWindowClosedBringsItForwardToAsk() async throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountModelTests.someone)
        shell.showWork()
        let (bench, _, _, _, pane) = try await ThreadFilesTests.unsaved(view: shell.channels)
        var brought = 0
        shell.bringForward = { _ in brought += 1 }
        shell.answerTerminate = { _ in }
        #expect(!shell.windowShouldClose(shell.window))
        #expect(shell.applicationShouldTerminate(NSApp) == .terminateLater)
        #expect(brought == 1 && !shell.offScreen && !shell.channels.offScreen, "the question was asked over a window off screen")
        try ThreadFilesTests.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil } && pane.unsaved)
    }

    /// Signing out forgets the words of every place.
    @Test func signingOutForgetsTheWords() async throws {
        let (shell, _) = try await Self.shell()
        #expect(!shell.remembered.isEmpty)
        shell.flow.show(nil)
        #expect(shell.remembered.isEmpty)
    }
}
