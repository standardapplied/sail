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

    @Test func aPulledPageIsAnsweredOnceItFailsAgainOrItsTokenMovesOn() {
        #expect(PulledRead.pageAnswered(failedBefore: false, nextBefore: "p2", failed: false, next: "p2"), "nothing had failed: nothing was asked")
        #expect(!PulledRead.pageAnswered(failedBefore: true, nextBefore: "p2", failed: false, next: "p2"), "asked again, on its way")
        #expect(PulledRead.pageAnswered(failedBefore: true, nextBefore: "p2", failed: true, next: "p2"), "failed again")
        #expect(PulledRead.pageAnswered(failedBefore: true, nextBefore: "p2", failed: false, next: nil), "the page was read")
    }
}

/// A pull to refresh holds until the store says the read it asked has answered.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct PulledReadTests {
    @Test func aPulledBoardWaitsUntilItsFirstPageIsHeldAgain() async {
        let (session, _) = await Support.session(flaky: Flaky(DemoServer(goldens: Support.goldens, board: .full)))
        let store = session.store
        store.open(board: .channel(Support.app))
        #expect(await Support.eventually { store.board?.isRead == true })
        var asked = false
        await PulledRead.wait(on: session, for: [.board, .connection], ask: {
            store.readBoardAgain()
            asked = store.board?.isRead == false
        }, answered: { store.board?.isRead == true })
        #expect(asked, "the pull asked: the board was no longer held at a cursor")
        #expect(store.board?.isRead == true, "and it ended only once the page was held again")
    }

    @Test func aPullThatAsksNothingEndsAtOnce() async {
        let (session, _) = await Support.session()
        var looked = 0
        await PulledRead.wait(on: session, for: [.threads], ask: {}, answered: {
            looked += 1
            return true
        })
        #expect(looked == 1)
    }
}
