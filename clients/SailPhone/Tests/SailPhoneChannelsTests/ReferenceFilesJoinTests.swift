import Foundation
import Observation
import SailAPI
import SailPanels
import SailSession
import Testing
@testable import SailPhoneChannels

/// A thread's files in its `@` list (WIRE.md 4zg, 4zr W5): offered to its owner alone; while the computer runs, found by the server for
/// the words typed, the newest words' answer alone taken, the server's refusal said in its words; while it does not run, Start, the list
/// filling by itself once it runs; let go as the list closes or the computer stops.
@MainActor
@Suite struct ReferenceFilesJoinTests {
    private static let thread = "00000000-0000-7000-8000-000000000725"
    private static let pricing = ReferenceFile(path: "docs/northwind/pricing.md", changed: true)
    private static let terms = ReferenceFile(path: "docs/northwind/terms.md")

    /// The server's find, as the composition reaches it: by any part of the path, each find counted, one refused where told, and any
    /// held until the test lets it go.
    @MainActor
    private final class Server {
        var asked: [String] = []
        var refusing: SailError?
        var holding = false
        private var held: [CheckedContinuation<Void, Never>] = []
        /// The thread's computer as its owner's pages say it; nil, the person is not its owner.
        var facts: ThreadComputerFacts? = ThreadComputerFacts(state: .running)

        func letGo() {
            holding = false
            for waiting in held { waiting.resume() }
            held = []
        }

        func find(_ words: String) async throws(SailError) -> ThreadDocuments {
            asked.append(words)
            if holding { await withCheckedContinuation { (wait: CheckedContinuation<Void, Never>) in held.append(wait) } }
            if let refusing { throw refusing }
            let at = Date(timeIntervalSince1970: 0)
            let files = [("docs/northwind/pricing.md", true), ("docs/northwind/terms.md", false), (".git/config", false)]
            return ThreadDocuments(documents: files.filter { $0.0.contains(words) }.map { (path: String, changed: Bool) -> ThreadDocument in
                ThreadDocument(path: path, name: path, kind: .known(.markdown), sizeBytes: 1, modifiedAt: at, changed: changed)
            })
        }

        func join() -> ReferenceFilesJoin {
            let reach = ThreadFilesReach { [self] (_: String, words: String, _: Int) async throws(SailError) -> ThreadDocuments in try await find(words) }
            return ReferenceFilesJoin(thread: ReferenceFilesJoinTests.thread, reach: reach, facts: { [self] () -> ThreadComputerFacts? in facts }, pause: {})
        }
    }

    @Test func noneIsOfferedOrAskedForAnyoneButTheThreadsOwner() async {
        let server = Server()
        server.facts = nil
        let join = server.join()
        join.typing("pricing")
        #expect(join.offer == .absent && !join.finds && server.asked.isEmpty)
    }

    @Test func aRunningComputersFilesAreFoundForTheWordsTypedAndTheNewestAnswerAloneIsTaken() async {
        let server = Server()
        let join = server.join()
        join.typing("")
        join.typing("  ")
        #expect(!join.finds && server.asked.isEmpty, "nothing typed asks nothing")
        join.typing(" pric ")
        #expect(join.offer == .reading)
        #expect(await Support.eventually { join.offer == .found([Self.pricing]) })
        server.holding = true
        join.typing("terms")
        #expect(join.offer == .found([Self.pricing]), "what was found shows while the next words are found")
        #expect(await Support.eventually { server.asked == ["pric", "terms"] })
        join.typing("config")
        server.letGo()
        #expect(await Support.eventually { server.asked == ["pric", "terms", "config"] && !join.finds })
        #expect(join.offer == .found([]), "a path the server would refuse to refer to is not offered, and the older words' answer is dropped")
        join.typing(nil)
        #expect(join.offer == .reading && !join.finds)
    }

    @Test func aRefusedFindIsSaidInTheServersWords() async {
        let server = Server()
        server.refusing = .refused(Refusal(code: .known(.conflict), message: "This thread's computer is not running."))
        let join = server.join()
        join.typing("pric")
        #expect(await Support.eventually { join.offer == .failed("This thread's computer is not running.") })
    }

    @Test func aFailedFindIsAskedAgainAtTheNextKeyOrMove() async {
        let server = Server()
        server.refusing = .refused(Refusal(code: .known(.conflict), message: "This thread's computer is not running."))
        let join = server.join()
        join.typing("pric")
        #expect(await Support.eventually { join.offer == .failed("This thread's computer is not running.") && !join.finds })
        server.refusing = nil
        join.computerMoved(nil)
        #expect(await Support.eventually { join.offer == .found([Self.pricing]) }, "the same words are asked again once they failed")
        #expect(server.asked == ["pric", "pric"])
        join.computerMoved(nil)
        #expect(server.asked == ["pric", "pric"], "found, the same words are not asked again")
    }

    @Test func theWordsAreCutToTheWiresLongestBeforeTheyAreSent() async {
        let server = Server()
        let join = server.join()
        join.typing(String(repeating: "a", count: 199) + "é" + "b")
        #expect(await Support.eventually { server.asked.count == 1 })
        #expect(server.asked.map(\.utf16.count) == [200] && ThreadDocuments.longestWords == 200)
        #expect(ThreadDocuments.findable(String(repeating: "a", count: 199) + "👍") == String(repeating: "a", count: 199), "never inside a character")
    }

    @Test func aStoppedComputerOffersStartAndTheListFillsOnceItRuns() async {
        let server = Server()
        server.facts = ThreadComputerFacts(state: .stopped)
        let join = server.join()
        join.typing("pric")
        #expect(join.offer == .stopped(starting: false) && server.asked.isEmpty)
        server.facts = ThreadComputerFacts(state: .stopped, start: .underWay)
        join.computerMoved(nil)
        #expect(join.offer == .stopped(starting: true) && server.asked.isEmpty, "Start pressed is busy in place")
        server.facts = ThreadComputerFacts(state: .running)
        join.computerMoved(nil)
        #expect(await Support.eventually { join.offer == .found([Self.pricing]) })
        join.computerMoved(nil)
        #expect(server.asked == ["pric"], "the same words are not asked again")
    }

    @Test func theFilesAreLetGoAsTheComputerStops() async {
        let server = Server()
        let join = server.join()
        join.typing("terms")
        #expect(await Support.eventually { join.offer == .found([Self.terms]) })
        server.facts = ThreadComputerFacts(state: .stopped)
        join.computerMoved(nil)
        #expect(join.offer == .stopped(starting: false))
        server.facts = ThreadComputerFacts(state: .running)
        join.computerMoved(nil)
        #expect(await Support.eventually { server.asked == ["terms", "terms"] }, "found again once it runs")
    }
}
