import SailSession
import SailTouchLook
import Testing
@testable import SailPhoneChannels
@testable import SailPhoneSessionDemo

/// What a list's motion and a page's haptics follow (DESIGN-SYSTEM.md section 3.7): a list eases only where a row moves or a fold
/// turns, never for rows read on at its foot or a first read arriving; an act is done as the server takes it and refused as its
/// words appear; a pull waits for the read it asked.
struct MotionScopeTests {
    @Test func aListMovesForARowThatComesGoesOrChangesPlace() {
        let held = ListPlaces(folds: [false], rows: ["a", "b", "c"])
        #expect(held != ListPlaces(folds: [false], rows: ["n", "a", "b", "c"]), "a row came in over the others")
        #expect(held != ListPlaces(folds: [false], rows: ["a", "c"]), "a row left from among them")
        #expect(held != ListPlaces(folds: [false], rows: ["b", "a", "c"]), "a row changed place")
        #expect(held != ListPlaces(folds: [true], rows: ["a", "b", "c"]), "a fold turned")
    }

    @Test func aListDoesNotMoveForRowsReadOnAtItsFootOrAFirstRead() {
        let held = ListPlaces(folds: [true], rows: ["a", "b"])
        #expect(held == ListPlaces(folds: [true], rows: ["a", "b"]), "a row's words changing is no move")
        #expect(held == ListPlaces(folds: [true], rows: ["a", "b", "c", "d"]), "a page read at the foot")
        #expect(ListPlaces(rows: []) == ListPlaces(rows: ["a", "b"]), "the first read taking its loader's place")
    }

    @Test func anActIsDoneAsTheServerTakesItAndRefusedAsItsWordsAppear() {
        let resting = WritesStanding([nil, .made("x")])
        let sent = WritesStanding([.underWay, nil])
        let refused = WritesStanding([.refused("No."), nil])
        #expect(!WritesStanding.took(resting, sent) && !WritesStanding.refused(resting, sent), "sending is neither")
        #expect(WritesStanding.took(sent, resting) && !WritesStanding.refused(sent, resting))
        #expect(!WritesStanding.took(sent, refused) && WritesStanding.refused(sent, refused))
        #expect(WritesStanding.refused(sent, WritesStanding([.unconfirmed("No answer.")])), "an answer that never came is said too")
        #expect(!WritesStanding.took(refused, resting) && !WritesStanding.refused(refused, resting), "a refusal let go is neither")
    }
}

/// A pull to refresh waits on the store's own read (``SessionStore/refreshBoard()``), which ends as it lands.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct PulledReadTests {
    @Test func aPulledBoardEndsWithItsFirstPageHeldInPlace() async throws {
        let (session, _) = await Support.session(flaky: Flaky(DemoServer(goldens: Support.goldens, board: .full)))
        let store = session.store
        store.open(board: .channel(Support.app))
        #expect(await Support.eventually { store.board?.isRead == true })
        let cards = store.board?.cards.map(\.thread.id)
        try #require(cards?.isEmpty == false)
        await store.refreshBoard()
        #expect(store.board?.isRead == true && store.board?.cards.map(\.thread.id) == cards, "the pull ended, the page read standing in place of the one held")
    }
}
