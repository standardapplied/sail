import SailDesign
@testable import SailTouchLook
import Testing

/// How the kit's loaders follow a wait (DESIGN-SYSTEM.md sections 3.6 and 3.7, Loading): nothing for the quiet, then the loader,
/// then its slow line, each told once at its moment on the clock; what the mark loader shows; and where each of the phone's skeleton
/// rows stands its words, which the slow line lines up with. The clock is the test's own and moves only as the wait pauses on it.
@MainActor
struct TouchLoadingTests {
    /// A clock of seconds that moves by what is paused on it.
    @MainActor
    private final class Hours {
        var now = 0.0
        var paused: [Double] = []

        func pause(_ seconds: Double) {
            paused.append(seconds)
            now += seconds
        }
    }

    @Test func aWaitIsToldItsLoaderPastTheQuietAndItsSlowLinePastThreeSecondsAndThenNothingMore() async {
        let hours = Hours()
        var told: [LoadingStage] = []
        await TouchWait.follow(now: { hours.now }, pause: { hours.pause($0) }) { told.append($0) }
        #expect(told == [.skeleton, .slow])
        let first = Look.Timing.skeletonDelay + Look.Timing.past
        #expect(hours.paused == [first, Look.Timing.slowSaid - first + Look.Timing.past], "it wakes just past each moment, twice")
    }

    @Test func aWaitThatBeganLateOnItsClockIsFollowedFromWhereItBegan() async {
        let hours = Hours()
        hours.now = 40
        var told: [LoadingStage] = []
        await TouchWait.follow(now: { hours.now }, pause: { hours.pause($0) }) { told.append($0) }
        #expect(told == [.skeleton, .slow])
        #expect(Loading.stage(waited: hours.now - 40) == .slow)
    }

    @Test func aWaitWhoseContentCameIsToldNothingMore() async {
        let hours = Hours()
        var told: [LoadingStage] = []
        let wait = Task { await TouchWait.follow(now: { hours.now }, pause: { hours.pause($0) }) { told.append($0) } }
        wait.cancel()
        await wait.value
        #expect(told.isEmpty, "the loader left with its task: nothing shows after it")
    }

    @Test func theLoaderTellsItsContentToFadeInOnlyAsItsSkeletonFirstShows() {
        #expect(TouchLoader.firstShows(from: .quiet, to: .skeleton))
        #expect(TouchLoader.firstShows(from: .quiet, to: .slow), "a clock that jumped past both moments")
        #expect(!TouchLoader.firstShows(from: .skeleton, to: .slow), "told once")
        #expect(!TouchLoader.firstShows(from: .quiet, to: .quiet))
    }

    @Test func theMarkShowsPastTheQuietAndAtOnceWhereTheWaitFailedOrAFrameHoldsIt() {
        #expect(!TouchMarkLoader<Never>.shows(stage: .quiet, held: false, failed: false), "a fast start flashes no mark")
        #expect(TouchMarkLoader<Never>.shows(stage: .skeleton, held: false, failed: false))
        #expect(TouchMarkLoader<Never>.shows(stage: .slow, held: false, failed: false))
        #expect(TouchMarkLoader<Never>.shows(stage: .quiet, held: false, failed: true), "it stays where it stood")
        #expect(TouchMarkLoader<Never>.shows(stage: .quiet, held: true, failed: false))
    }

    @Test func eachSkeletonRowsWordsStartWhereItsRowsDo() {
        #expect(TouchSkeletonRow.line.words == TouchSkeletonRow.thread.words, "Home's rows are the thread row's, one line")
        #expect(TouchSkeletonRow.inbox.words == Look.Space.l + TouchIcon.inboxGlyph + Look.Space.m)
        #expect(TouchSkeletonRow.led.words == Look.Size.controlSmall + Look.Space.m)
        #expect(TouchSkeletonRow.words.words == 0, "it has no inset of its own")
        #expect(TouchSkeletonRow.card.words == TouchCard.lead + TouchCard.glyphBox + TouchCard.gap)
    }

    @Test func aTallSheetStopsAtHalfTheScreenAndAllOfIt() {
        #expect(SailSheetSize.stops == [.medium, .large])
    }
}
