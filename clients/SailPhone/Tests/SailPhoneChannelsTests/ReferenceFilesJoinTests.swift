import Observation
import SailAPI
import SailPanels
import SailSession
import Testing
@testable import SailPhoneChannels

/// A thread's files in its `@` list (WIRE.md 4zg): offered to its owner alone; while the computer runs, held only while the list is
/// open with words typed and found for them, found again as the connection opens; while it does not run, Start, the list filling by
/// itself once it runs; let go as the list closes or the computer stops.
@MainActor
@Suite struct ReferenceFilesJoinTests {
    private static let thread = "00000000-0000-7000-8000-000000000725"
    private static let pricing = ReferenceFile(path: "docs/northwind/pricing.md", changed: true)
    private static let terms = ReferenceFile(path: "docs/northwind/terms.md")

    /// A thread's files as a visit finds them: by any part of their path, nothing while its connection is not open.
    @MainActor @Observable
    final class Visit: ReferenceFilesVisit {
        var connection = ThreadFilesVisit.Connection.opening
        @ObservationIgnored private(set) var asked: [String] = []
        @ObservationIgnored private(set) var told = 0

        func findReferences(_ typed: String, cap _: Int) async -> [ReferenceFile] {
            asked.append(typed)
            guard connection == .open else { return [] }
            return [ReferenceFilesJoinTests.pricing, ReferenceFilesJoinTests.terms].filter { $0.path.contains(typed) }
        }

        func told(_: ChannelThread.Computer?) {
            told += 1
        }
    }

    /// The composition's reach of the thread's files: one visit, and how often it was held and let go.
    @MainActor
    private final class Hub {
        let visit = Visit()
        var holds = 0, letGos = 0
        /// The thread's computer as its owner's pages say it; nil, the person is not its owner.
        var facts: ThreadComputerFacts? = ThreadComputerFacts(state: .running)

        func join() -> ReferenceFilesJoin {
            let reach = ThreadFilesReach(
                hold: { [self] (_: String) -> any ReferenceFilesVisit in
                    holds += 1
                    return visit
                },
                letGo: { [self] (_: String) in letGos += 1 }
            )
            return ReferenceFilesJoin(thread: ReferenceFilesJoinTests.thread, reach: reach, facts: { [self] () -> ThreadComputerFacts? in facts })
        }
    }

    @Test func noneIsOfferedOrHeldForAnyoneButTheThreadsOwner() {
        let hub = Hub()
        hub.facts = nil
        let join = hub.join()
        join.typing("pricing")
        #expect(join.offer == .absent && hub.holds == 0)
    }

    @Test func aRunningComputersFilesAreHeldOnlyWhileTheListIsOpenWithWordsTyped() async {
        let hub = Hub()
        let join = hub.join()
        join.typing("")
        join.typing("  ")
        #expect(hub.holds == 0 && !join.holds, "nothing typed holds nothing")
        join.typing("pric")
        #expect(hub.holds == 1 && join.offer == .reading, "read while the connection opens")
        #expect(hub.visit.asked.isEmpty, "nothing is found over a connection not open")
        hub.visit.connection = .open
        #expect(await Support.eventually { join.offer == .found([Self.pricing]) }, "found as it opens")
        #expect(hub.visit.asked == ["pric"])
        join.typing("terms")
        #expect(join.offer == .found([Self.pricing]), "what was found shows while the next words are found")
        #expect(await Support.eventually { join.offer == .found([Self.terms]) })
        #expect(hub.holds == 1, "the words changing hold the same visit")
        join.typing(nil)
        #expect(hub.letGos == 1 && !join.holds && join.offer == .reading)
        join.typing(nil)
        #expect(hub.letGos == 1, "let go once")
    }

    @Test func aStoppedComputerOffersStartAndTheListFillsOnceItRuns() async {
        let hub = Hub()
        hub.facts = ThreadComputerFacts(state: .stopped)
        hub.visit.connection = .open
        let join = hub.join()
        join.typing("pric")
        #expect(join.offer == .stopped(starting: false) && hub.holds == 0)
        hub.facts = ThreadComputerFacts(state: .stopped, start: .underWay)
        join.computerMoved(nil)
        #expect(join.offer == .stopped(starting: true) && hub.holds == 0, "Start pressed is busy in place")
        hub.facts = ThreadComputerFacts(state: .running)
        join.computerMoved(nil)
        #expect(hub.holds == 1 && hub.visit.told == 0, "the visit is held once it runs, and told nothing before")
        #expect(await Support.eventually { join.offer == .found([Self.pricing]) })
        join.computerMoved(nil)
        #expect(hub.visit.told == 1, "the store's word of the computer is told to the visit held")
    }

    @Test func theFilesAreLetGoAsTheComputerStops() async {
        let hub = Hub()
        hub.visit.connection = .open
        let join = hub.join()
        join.typing("terms")
        #expect(await Support.eventually { join.offer == .found([Self.terms]) })
        hub.facts = ThreadComputerFacts(state: .stopped)
        join.computerMoved(nil)
        #expect(hub.letGos == 1 && !join.holds && join.offer == .stopped(starting: false))
    }
}
