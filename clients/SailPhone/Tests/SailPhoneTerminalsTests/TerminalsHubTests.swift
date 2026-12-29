import SailKitTestSupport
import Foundation
import SailAPI
import SailPanels
import SailSurface
import SailTerminal
import SailTouchTerminal
import Testing
@testable import SailPhoneTerminals

/// The Terminals' hub alone, over a server that lists sessions and links a test plays: what opening, leaving, closing and the app's
/// coming and going do to the sessions held, which are let go past the cap, and what the screen is told of each.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalsHubTests {
    static let id = Bench.id

    @Test func theListIsReadAndTheDrawersCountIsTold() async {
        let asking = ["a": Asks(kind: "bell"), "b": Asks(kind: "done", body: "Built"), "c": Asks(kind: "blocked", why: "question", body: "Which branch?")]
        let (bench, _) = await Bench.make(["a", "b", "c", "d"], asking: asking)
        #expect(bench.hub.list.rows.count == 4)
        #expect(bench.wanting.counts.last == 2, "a bell and a blocked program want the person; a finished one does not")
    }

    @Test func noOneSignedInHoldsNothingAndTellsNoCount() async {
        let (bench, _) = await Bench.make(["a"], signedIn: false)
        #expect(bench.hub.list.state == .signedOut && bench.hub.entries.isEmpty)
        #expect(bench.hub.list.rows.isEmpty && bench.hub.list.wanting == 0)
    }

    @Test func openingASessionAttachesItShownAndTakesWhatItAskedAsSeen() async throws {
        let asking = ["a": Asks(kind: "bell")]
        let (bench, _) = await Bench.make(["a", "b"], asking: asking)
        #expect(bench.wanting.counts.last == 1)
        bench.hub.open(Self.id("a"))
        #expect(bench.hub.entries[Self.id("a")] == .connecting && bench.hub.phase(of: Self.id("a")) == .connecting)
        #expect(bench.wanting.counts.last == 0, "opened, it asks no more")
        #expect(await Wait.until { bench.hub.entries[Self.id("a")] == .held })
        let link = try #require(bench.links.link("a"))
        #expect(link.calls == ["shown:true", "start"] && bench.hub.selected == Self.id("a"))
        #expect(bench.hub.link(of: Self.id("a")) != nil)
    }

    @Test func aSessionAlreadyHeldIsShownAgainAndNotAttachedTwice() async throws {
        let (bench, _) = await Bench.make(["a", "b"])
        await bench.open("a")
        bench.hub.leave()
        let link = try #require(bench.links.link("a"))
        #expect(link.calls.suffix(1) == ["shown:false"] && bench.hub.selected == nil && bench.hub.entries[Self.id("a")] == .held, "left, it stays held, parked")
        bench.hub.open(Self.id("a"))
        #expect(link.calls.suffix(1) == ["shown:true"] && bench.links.attached == ["a"])
    }

    /// What the session says reaches its gate whichever screen shows it, so the screen that comes back to a session already shown has
    /// nothing to cover: the gate is the session's, and what the session does after (a reconnect and its replay) does not cover it.
    @Test func aSessionsGateIsTheSessionsAndStaysShownForTheScreenThatComesBack() async throws {
        let (bench, _) = await Bench.make(["a"])
        #expect(bench.hub.firstShow(of: Self.id("a")) == nil)
        await bench.open("a")
        let link = try #require(bench.links.link("a"))
        let gate = try #require(bench.hub.firstShow(of: Self.id("a")))
        #expect(!gate.shown)
        gate.wantsFrame = {}
        link.phase(is: .attached)
        link.took()
        link.said(.writerChanged("grace", yours: false))
        #expect(await Wait.until { gate.drawn() }, "the keyboard held elsewhere decides the show, whatever screen is or is not drawing")
        bench.hub.leave()
        bench.hub.open(Self.id("a"))
        link.phase(is: .reconnecting(attempt: 1))
        link.phase(is: .attached)
        #expect(bench.hub.firstShow(of: Self.id("a")) === gate && gate.shown)
    }

    @Test func aSessionTheServerRefusedSaysWhyAndTriesAgain() async throws {
        let (bench, _) = await Bench.make(["a"])
        bench.links.refuse = .refused(Refusal(code: .known(.notFound), message: "No such session.", action: nil))
        bench.hub.open(Self.id("a"))
        #expect(await Wait.until { bench.hub.entries[Self.id("a")] != .connecting })
        #expect(bench.hub.phase(of: Self.id("a")) == .failed("This session ended."))
        bench.links.refuse = nil
        bench.hub.retry(Self.id("a"))
        #expect(await Wait.until { bench.hub.entries[Self.id("a")] == .held })
        #expect(bench.hub.phase(of: Self.id("a")) == .connecting, "the link's own phase, connecting until it is attached")
        #expect(bench.links.attached == ["a", "a"])
    }

    @Test func theLinksPhasesAreWhatTheScreenSays() async throws {
        let (bench, _) = await Bench.make(["a"])
        await bench.open("a")
        let link = try #require(bench.links.link("a"))
        let phases: [(SessionPhase, TerminalLife)] = [
            (.attached, .live), (.reconnecting(attempt: 2), .reconnecting), (.parked(reason: "no route to the host"), .parked("no route to the host")),
            (.detached, .closed),
        ]
        for (session, shown) in phases {
            link.phase(is: session)
            #expect(await Wait.until { bench.hub.phase(of: Self.id("a")) == shown }, "the session's own event, with no polling")
        }
    }

    @Test func aScreenThatReturnsToAKeptSessionKnowsWhereItsConnectionStands() async throws {
        let (bench, _) = await Bench.make(["a"])
        await bench.open("a")
        bench.hub.leave()
        bench.links.link("a")?.phase(is: .reconnecting(attempt: 1))
        #expect(await Wait.until { bench.hub.phase(of: Self.id("a")) == .reconnecting }, "while no screen showed it")
        bench.links.link("a")?.phase(is: .attached)
        #expect(await Wait.until { bench.hub.phase(of: Self.id("a")) == .live })
    }

    @Test func tryAgainOnATerminalWhoseSessionEndedTakesThePersonBackToTheList() async throws {
        let (bench, server) = await Bench.make(["a", "b"])
        await bench.open("a")
        bench.links.link("a")?.phase(is: .ended(.ended("exited")))
        await server.list(["b"])
        #expect(await Wait.until { bench.hub.list.row(Self.id("a")) == nil }, "the end reads the list again, which no longer has it")
        bench.hub.retry(Self.id("a"))
        #expect(bench.hub.selected == nil && bench.hub.entries[Self.id("a")] == nil && bench.links.attached == ["a"], "nothing is attached for it, nothing spins")
    }

    @Test func aSessionLetGoWhileItsPageIsNotOnTopStaysLetGoUntilItsPageIsOnTopAgain() async throws {
        let (bench, _) = await Bench.make(["a"], awayFor: .milliseconds(30))
        let viewer = UUID()
        bench.hub.show(Self.id("a"), to: viewer)
        #expect(await Wait.until { bench.hub.entries[Self.id("a")] == .held })
        bench.hub.hide(Self.id("a"), from: viewer)
        bench.hub.appLeftTheFront()
        #expect(await Wait.until { bench.hub.entries[Self.id("a")] == nil })
        bench.hub.resume(Self.id("a"))
        #expect(bench.hub.entries[Self.id("a")] == nil && bench.links.attached == ["a"], "no page shows it: nothing is attached again")
        bench.hub.show(Self.id("a"), to: viewer)
        #expect(await Wait.until { bench.hub.entries[Self.id("a")] == .held })
    }

    @Test func aTerminalShownByTwoPagesIsParkedOnlyWhenNeitherShowsIt() async throws {
        let (bench, _) = await Bench.make(["a"])
        let (first, second) = (UUID(), UUID())
        bench.hub.show(Self.id("a"), to: first)
        bench.hub.show(Self.id("a"), to: second)
        bench.hub.hide(Self.id("a"), from: first)
        #expect(bench.hub.selected == Self.id("a"), "the page that replaced it still shows it")
        bench.hub.hide(Self.id("a"), from: second)
        #expect(bench.hub.selected == nil)
    }

    @Test func aTerminalClosedOrGoneAtTryAgainIsOverAndOneMerelyListedLateIsNot() async throws {
        let (bench, _) = await Bench.make(["a"])
        await bench.open("a")
        #expect(await bench.hub.close(Self.id("a")) == .closed)
        #expect(bench.hub.over.contains(Self.id("a")) && !bench.hub.over.contains(Self.id("b")))
    }

    @Test func aRowTheListNoLongerHasSaysItEndedWhenOpened() async throws {
        let (bench, _) = await Bench.make(["a"])
        bench.hub.open(Self.id("gone"))
        #expect(bench.hub.phase(of: Self.id("gone")) == .failed("This session ended."))
    }

    @Test func anOpenCancelledByALongAbsenceCannotSpoilTheOneThatReplacedIt() async throws {
        let (bench, _) = await Bench.make(["a"], awayFor: .milliseconds(30))
        bench.links.gated = true
        bench.hub.open(Self.id("a"))
        #expect(await Wait.until { bench.links.waits == 1 })
        bench.hub.appLeftTheFront()
        #expect(await Wait.until { bench.hub.entries[Self.id("a")] == nil })
        bench.hub.open(Self.id("a"))
        #expect(await Wait.until { bench.links.waits == 2 })
        bench.links.answer(0, .refused(Refusal(code: .known(.notFound), message: "gone", action: nil)))
        // The old attach resumes on the main actor, on a job queued before this turn of it.
        await Turns.one()
        #expect(bench.hub.entries[Self.id("a")] == .connecting, "the old attach's failure is not the new one's")
        bench.links.answer(1, nil)
        #expect(await Wait.until { bench.hub.entries[Self.id("a")] == .held })
        #expect(bench.links.link("a")?.calls.contains("detach") == false, "and the new link is not detached on arrival")
    }

    @Test func aSessionThatBecomesAttachedHereStopsSayingOpenElsewhere() async throws {
        let (bench, _) = await Bench.make(["a"], attached: ["a": 1])
        await bench.open("a")
        #expect(bench.hub.list.row(Self.id("a"))?.elsewhere == true, "not yet attached here, the host counts one other")
        bench.links.link("a")?.phase(is: .attached)
        #expect(await Wait.until { bench.hub.list.row(Self.id("a"))?.elsewhere == false })
    }

    @Test func aParkedConnectionTriesAgainAtOnceInsteadOfOpeningAnew() async throws {
        let (bench, _) = await Bench.make(["a"])
        await bench.open("a")
        let link = try #require(bench.links.link("a"))
        link.phase(is: .parked(reason: "gave up"))
        bench.hub.retry(Self.id("a"))
        #expect(link.calls.last == "reconnect" && bench.links.attached == ["a"])
    }

    @Test func pastTheCapTheLeastRecentlyShownIsLetGoAndTheOneShownNever() async throws {
        let names = ["a", "b", "c", "d", "e", "f"]
        let (bench, _) = await Bench.make(names)
        for name in names.prefix(TerminalsHub.keptCap + 1) { await bench.open(name) }
        let kept = names.prefix(TerminalsHub.keptCap + 1).filter { bench.hub.entries[Self.id($0)] == .held }
        #expect(TerminalsHub.keptCap == 4 && kept == ["b", "c", "d", "e"])
        #expect(bench.links.link("a")?.calls.last == "detach" && bench.hub.entries[Self.id("a")] == nil)
        #expect(bench.hub.selected == Self.id("e") && bench.links.link("e")?.calls.contains("detach") == false)
        bench.hub.open(Self.id("a"))
        #expect(await Wait.until { bench.hub.entries[Self.id("a")] == .held })
        #expect(bench.links.attached.filter { $0 == "a" }.count == 2, "attached again as it is opened again")
        #expect(bench.links.link("b")?.calls.last == "detach", "the least recent then")
    }

    @Test func aMemoryWarningLetsGoEveryOneNotShown() async throws {
        let (bench, _) = await Bench.make(["a", "b", "c"])
        for name in ["a", "b", "c"] { await bench.open(name) }
        bench.hub.memoryIsShort()
        #expect(bench.hub.entries[Self.id("c")] == .held)
        #expect(bench.hub.entries[Self.id("a")] == nil && bench.hub.entries[Self.id("b")] == nil)
        #expect(bench.links.link("a")?.calls.last == "detach" && bench.links.link("c")?.calls.contains("detach") == false)
    }

    @Test func theAppLeavingParksEverySessionAndComingBackShowsTheOneShown() async throws {
        let (bench, _) = await Bench.make(["a", "b"])
        await bench.open("a")
        await bench.open("b")
        bench.hub.appLeftTheFront()
        #expect(bench.links.link("a")?.calls.last == "shown:false" && bench.links.link("b")?.calls.last == "shown:false")
        bench.hub.appCameBack()
        #expect(bench.links.link("a")?.calls.suffix(1) == ["reconnect"])
        #expect(bench.links.link("b")?.calls.suffix(2) == ["reconnect", "shown:true"])
        #expect(bench.hub.entries[Self.id("a")] == .held, "back in time, nothing is let go")
    }

    @Test func aLongAbsenceLetsEverySessionGoAndTheScreenOpensItAgain() async throws {
        let (bench, _) = await Bench.make(["a", "b"], awayFor: .milliseconds(30))
        await bench.open("a")
        bench.hub.appLeftTheFront()
        #expect(await Wait.until { bench.hub.entries[Self.id("a")] == nil })
        #expect(bench.links.link("a")?.calls.last == "detach" && bench.hub.selected == Self.id("a"))
        bench.hub.open(Self.id("a"))
        #expect(await Wait.until { bench.hub.entries[Self.id("a")] == .held })
    }

    @Test func aTerminalClosedEndsAtItsHostAndLeavesTheList() async throws {
        let (bench, _) = await Bench.make(["a", "b"])
        await bench.open("a")
        let result = await bench.hub.close(Self.id("a"))
        #expect(result == .closed && bench.links.link("a")?.calls.suffix(2) == ["end", "detach"])
        #expect(bench.hub.entries[Self.id("a")] == nil && bench.hub.selected == nil && bench.hub.list.row(Self.id("a")) == nil)
    }

    @Test func aTerminalNotHeldIsAttachedToForItsEnd() async throws {
        let (bench, _) = await Bench.make(["a", "b"])
        let result = await bench.hub.close(Self.id("b"))
        #expect(result == .closed && bench.links.attached == ["b"] && bench.links.link("b")?.calls == ["end", "detach"], "the link made only to end it is let go")
        #expect(bench.hub.list.rows.map(\.session) == ["a"])
    }

    @Test func aTerminalTheHostDidNotConfirmEndedStaysAndSaysItMayStillRun() async throws {
        let (bench, _) = await Bench.make(["a"])
        await bench.open("a")
        bench.links.link("a")?.ends(as: .unconfirmed(["The runner did not answer."]))
        let result = await bench.hub.close(Self.id("a"))
        guard case let .unconfirmed(words) = result else { Issue.record("expected an unconfirmed end"); return }
        #expect(words.contains("This terminal may still be running on the runner.") && words.contains("The runner did not answer."))
        #expect(bench.hub.list.row(Self.id("a")) != nil && bench.hub.entries[Self.id("a")] == .held)
    }

    @Test func aTerminalAlreadyGoneIsNotAnError() async throws {
        let (bench, _) = await Bench.make(["a"])
        bench.links.refuse = .refused(Refusal(code: .known(.notFound), message: "No such session.", action: nil))
        #expect(await bench.hub.close(Self.id("a")) == .closed)
        #expect(bench.hub.list.rows.isEmpty)
    }

    @Test func aNewSessionIsStartedHeldParkedAndListedAgain() async throws {
        let (bench, server) = await Bench.make(["a"])
        var told: [String] = []
        bench.hub.startSession(in: Bench.thread) { told.append($0) }
        #expect(bench.hub.creating == Bench.thread)
        let id = Self.id("app-new")
        #expect(await Wait.until { bench.hub.entries[id] == .held })
        #expect(bench.hub.selected == nil && bench.hub.creating == nil && told == [id], "its page asks for it shown, so one started on a tab not in sight is not")
        #expect(bench.links.link("app-new")?.calls == ["start"])
        bench.hub.open(id)
        #expect(bench.hub.selected == id && bench.links.link("app-new")?.calls == ["start", "shown:true"])
        var reads = 0
        for _ in 0 ..< 1_000_000 where reads < 2 {
            reads = await server.reads
            await Turns.one()
        }
        #expect(reads >= 2, "the list is read again for the new session")
    }

    @Test func aNewSessionTheServerRefusedSaysWhy() async throws {
        let (bench, _) = await Bench.make(["a"])
        bench.links.refuse = .refused(Refusal(code: .known(.forbidden), message: "Only its owner may start a terminal.", action: nil))
        bench.hub.startSession(in: Bench.thread)
        #expect(await Wait.until { bench.hub.creationFailure != nil })
        #expect(bench.hub.creationFailure?.contains("Only its owner may start a terminal.") == true && bench.hub.selected == nil)
    }

    @Test func aProgramAndAFolderTheSessionReportsGoToItsRow() async throws {
        let (bench, _) = await Bench.make(["a"])
        await bench.open("a")
        let link = try #require(bench.links.link("a"))
        link.said(.program(argv0: "node", argv1: "codex"))
        link.said(.cwd("/home/sam/app"))
        #expect(await Wait.until { bench.hub.list.row(Self.id("a"))?.folder == "app" }, "heard whether or not a screen shows it")
        let row = try #require(bench.hub.list.row(Self.id("a")))
        #expect(row.program.family == .codex)
    }

    @Test func aComputerNewlyRunningRingsTheSessionsOfItsThread() async throws {
        let (bench, _) = await Bench.make(["a"])
        await bench.open("a")
        bench.links.woken = [Bench.thread]
        await bench.hub.list.refresh()?.value
        #expect(bench.links.running == [Bench.thread] && bench.links.link("a")?.calls.last == "reconnect")
    }
}
