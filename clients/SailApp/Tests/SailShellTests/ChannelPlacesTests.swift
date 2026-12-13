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
        let (shell, _, _) = try ChannelsViewTests.shell(channels: true)
        shell.flow.show(AccountPaneTests.someone)
        shell.select(.channels)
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
        let (shell, _, _) = try ChannelsViewTests.shell(channels: true)
        shell.flow.show(AccountPaneTests.someone)
        shell.select(.channels)
        let (bench, _, _, _, pane) = try await ThreadFilesTests.unsaved(view: shell.channels)
        shell.settle()
        let asking = WindowPlace.channel(ThreadPaneTests.agents, part: .threads, thread: ThreadPaneTests.asking)
        let turn = WindowPlace.channel(ThreadPaneTests.agents, part: .threads, thread: ThreadPaneTests.turn)
        #expect(shell.currentPlace == asking)
        try ThreadComputerTests.close(bench)
        shell.show(turn)
        try ThreadFilesTests.answer("Cancel", in: bench)
        #expect(await RunnerTabTests.until { bench.store.openThread == ThreadPaneTests.asking && bench.window.attachedSheet == nil })
        shell.settle()
        #expect(shell.currentPlace == asking && pane.unsaved && !shell.history.entries.contains(turn), "Cancel moved the window or visited the place")
        shell.show(turn)
        try ThreadFilesTests.answer("Discard", in: bench)
        _ = try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)")
        shell.settle()
        #expect(shell.currentPlace == turn && shell.history.current == turn)
    }

    /// The Environment is a place: the line names it, Back from it returns to the thread, Forward and
    /// a Recent row go to it again.
    @Test func theEnvironmentIsAPlace() async throws {
        let (shell, _) = try await Self.shell()
        shell.show(Self.place(Self.plan))
        shell.settle()
        shell.show(Self.place(nil, part: .environment))
        shell.settle()
        #expect(shell.channels.part == .environment && shell.band.line.parts == ["# app", ChannelPart.environment.said])
        shell.goBack(shell.band.back)
        shell.settle()
        #expect(shell.currentPlace == Self.place(Self.plan) && shell.channels.part == .threads)
        shell.goForward(shell.band.forward)
        shell.settle()
        #expect(shell.currentPlace == Self.place(nil, part: .environment))
        shell.goBack(shell.band.back)
        shell.settle()
        let environment = try #require(shell.recentTargets().first { $0.place == Self.place(nil, part: .environment) }, "\(shell.recentTargets())")
        #expect(environment.title == ChannelPart.environment.said)
        shell.jump(to: environment)
        shell.settle()
        #expect(shell.currentPlace == Self.place(nil, part: .environment))
    }

    /// Signing out forgets the words of every place.
    @Test func signingOutForgetsTheWords() async throws {
        let (shell, _) = try await Self.shell()
        #expect(!shell.remembered.isEmpty)
        shell.flow.show(nil)
        #expect(shell.remembered.isEmpty)
    }
}
