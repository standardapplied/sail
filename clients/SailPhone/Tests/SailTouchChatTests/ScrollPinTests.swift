import SailAPI
import SailSession
import Testing
@testable import SailTouchChat

@Suite("Pinning to the bottom")
struct ScrollPinTests {
    @Test("follows from the start and through growth")
    func follows() {
        var pin = ScrollPin()
        pin.moved(distance: 300, byPerson: false)
        #expect(pin.following)
    }

    @Test("the person's scroll away lets go; reaching the end takes hold")
    func lets() {
        var pin = ScrollPin()
        pin.moved(distance: 400, byPerson: true)
        #expect(!pin.following)
        pin.arrived(2)
        pin.arrived(1)
        #expect(pin.behind == 3)
        pin.moved(distance: 10, byPerson: true)
        #expect(pin.following && pin.behind == 0)
    }

    @Test("jumping takes hold")
    func jumps() {
        var pin = ScrollPin()
        pin.moved(distance: 900, byPerson: true)
        pin.arrived(4)
        pin.jumped()
        #expect(pin.following && pin.behind == 0)
    }

    @Test("a conversation opened at its first line does not follow")
    func opensFirst() {
        var pin = ScrollPin(following: false)
        pin.moved(distance: 900, byPerson: false)
        #expect(!pin.following)
    }
}

@Suite("Older lines")
struct OlderAnchorTests {
    private func keys(_ ids: String...) -> [ThreadLine.Key] {
        ids.map { .message($0) }
    }

    @Test("lines that came in over the first leave it where it stood")
    func keeps() {
        #expect(OlderAnchor.keep(first: .message("c"), in: keys("a", "b", "c", "d")) == .message("c"))
    }

    @Test("nothing came in over it, or it is gone, or there was nothing")
    func nothing() {
        #expect(OlderAnchor.keep(first: .message("a"), in: keys("a", "b")) == nil)
        #expect(OlderAnchor.keep(first: .message("z"), in: keys("a", "b")) == nil)
        #expect(OlderAnchor.keep(first: nil, in: keys("a", "b")) == nil)
        #expect(OlderAnchor.keep(first: .message("a"), in: []) == nil)
    }
}

@Suite("Arrivals and older loads")
struct ArrivalTests {
    private func keys(_ ids: String...) -> [ThreadLine.Key] {
        ids.map { .message($0) }
    }

    @Test func linesAfterTheOldLastAreTheArrivals() {
        #expect(Arrival.count(afterLast: .message("b"), in: keys("a", "b", "c", "d")) == 2)
        #expect(Arrival.count(afterLast: .message("d"), in: keys("a", "b", "c", "d")) == 0)
    }

    @Test func aPendingPostTakingTheServersIdIsNoArrival() {
        let mine = ThreadLine.Key.mine(ClientID(rawValue: "c1"))
        #expect(Arrival.count(afterLast: mine, in: keys("a", "b", "mine-now-sent")) == 0)
        #expect(Arrival.count(afterLast: .message("gone"), in: keys("a", "b", "c")) == 1)
        #expect(Arrival.count(afterLast: nil, in: keys("a", "b")) == 2)
    }

    @Test func aConversationShowsOnceItIsLaidOutAndStandsWhereItOpens() {
        #expect(FirstStand.next(room: 0, content: 0, rows: true, latest: true) == .wait)
        #expect(FirstStand.next(room: 700, content: 0, rows: true, latest: true) == .wait, "its rows are not laid out yet")
        #expect(FirstStand.next(room: 700, content: 0, rows: false, latest: true) == .show, "it has no rows to wait for")
        #expect(FirstStand.next(room: 700, content: 9000, rows: true, latest: true) == .toEnd)
        #expect(FirstStand.next(room: 700, content: 300, rows: true, latest: true) == .toEnd, "rows guessed to fit their room may not: it is taken to its end all the same")
        #expect(FirstStand.next(room: 700, content: 9000, rows: true, latest: false) == .show, "at its first line it stands where it opens")
    }

    @Test func aConversationOpenedAtItsEndIsTakenThereAgainUntilThePersonActs() {
        var opening = OpeningPin()
        let short = ScrollPin.slack + 1
        #expect(opening.repins(following: true, distance: short, idle: true), "its rows took their heights and it landed short")
        #expect(!opening.repins(following: true, distance: ScrollPin.slack, idle: true), "at its end")
        #expect(!opening.repins(following: true, distance: short, idle: false), "a scroll under way is left to end")
        #expect(!opening.repins(following: false, distance: short, idle: true), "the person scrolled up: it follows nothing")
        opening.personActed()
        #expect(!opening.repins(following: true, distance: short, idle: true), "a fold opened or a scroll made: where it stands is theirs")
    }

    @Test func olderLinesAreAskedForOnceUntilAnsweredOrTriedAgain() {
        var load = OlderLoad()
        let closed = load.ask(opened: false)
        let first = load.ask(opened: true)
        let again = load.ask(opened: true)
        load.retry()
        let retried = load.ask(opened: true)
        load.answered()
        let answered = load.ask(opened: true)
        #expect(!closed && first && !again && retried && answered)
    }
}
