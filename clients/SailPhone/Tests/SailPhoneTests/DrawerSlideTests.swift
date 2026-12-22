@testable import SailPhoneShell
import Testing

struct DrawerSlideTests {
    private let slide = DrawerSlide(width: 300)

    // MARK: Whose pan it is

    @Test func aSidewaysPanTowardOpeningOnATabsRootIsTheDrawers() {
        #expect(slide.owns(across: 12, down: 2, progress: 0, canOpen: true))
        #expect(slide.owns(across: 12, down: -7.9, progress: 0, canOpen: true))
    }

    @Test func aPanThatLeansDownIsTheScrollsWhicheverWayItGoes() {
        #expect(!slide.owns(across: 12, down: 8, progress: 0, canOpen: true))
        #expect(!slide.owns(across: 2, down: 12, progress: 0, canOpen: true))
        #expect(!slide.owns(across: -12, down: 8, progress: 1, canOpen: true))
        #expect(!slide.owns(across: 0, down: 0, progress: 0, canOpen: true))
    }

    @Test func aPanTowardShuttingDoesNotOpenAShutDrawer() {
        #expect(!slide.owns(across: -12, down: 0, progress: 0, canOpen: true))
    }

    @Test func aPanTowardOpeningDoesNotTakeAnOpenDrawer() {
        #expect(!slide.owns(across: 12, down: 0, progress: 1, canOpen: true))
    }

    @Test func aPanBackTakesTheDrawerWhereverItIsOut() {
        #expect(slide.owns(across: -12, down: 3, progress: 1, canOpen: true))
        #expect(slide.owns(across: -12, down: 3, progress: 0.4, canOpen: false))
    }

    @Test func aDrawerMidWayIsTakenEitherWay() {
        #expect(slide.owns(across: 12, down: 0, progress: 0.4, canOpen: true))
        #expect(slide.owns(across: -12, down: 0, progress: 0.4, canOpen: true))
    }

    @Test func aPushedPageRefusesThePanAndTheTouch() {
        #expect(!slide.owns(across: 40, down: 0, progress: 0, canOpen: false))
        #expect(!slide.receives(progress: 0, canOpen: false))
        #expect(slide.receives(progress: 0, canOpen: true))
        #expect(slide.receives(progress: 0.2, canOpen: false), "a drawer going away over a page just chosen can still be taken")
    }

    // MARK: Following the finger

    @Test func theDrawerFollowsTheFingerPointForPoint() {
        #expect(slide.progress(from: 0, across: 75) == 0.25)
        #expect(slide.progress(from: 1, across: -150) == 0.5)
        #expect(slide.progress(from: 0.5, across: 30) == 0.6)
    }

    @Test func theDrawerIsHeldBetweenShutAndOpen() {
        #expect(slide.progress(from: 0, across: 400) == 1)
        #expect(slide.progress(from: 1, across: -500) == 0)
        #expect(slide.progress(from: 0, across: -20) == 0)
    }

    @Test func aPanTakingHoldMidWayLeavesTheDrawerWhereItIs() {
        let start = slide.start(at: 0.6, across: -12)
        #expect(abs(slide.progress(from: start, across: -12) - 0.6) < 1e-12)
        #expect(abs(slide.progress(from: start, across: -42) - 0.5) < 1e-12)
    }

    // MARK: Where it rests

    @Test func aSlowLetGoRestsAtTheNearerEnd() {
        #expect(slide.opens(progress: 0.6, speed: 0))
        #expect(slide.opens(progress: 0.5, speed: 120))
        #expect(!slide.opens(progress: 0.4, speed: 0))
        #expect(!slide.opens(progress: 0.45, speed: -399))
        #expect(slide.opens(progress: 0.55, speed: -399))
    }

    @Test func aFlickGoesItsWayHoweverShort() {
        #expect(slide.opens(progress: 0.05, speed: 400))
        #expect(slide.opens(progress: 0.1, speed: 1500))
        #expect(!slide.opens(progress: 0.95, speed: -400))
        #expect(!slide.opens(progress: 0.9, speed: -1500))
    }

    @Test func theDrawerIsItsUsualWidthAndLeavesASliverOfThePage() {
        #expect(DrawerSlide.width(in: 440) == 340)
        #expect(DrawerSlide.width(in: 375) == 375 * 0.84)
    }

    // MARK: The settle

    @Test func aSettleStartsWhereItWasLetGoAndComesToRestAtItsEnd() {
        let settle = DrawerSettle(from: 0.3, speed: 0, to: 1)
        #expect(abs(settle.at(0).progress - 0.3) < 1e-12)
        #expect(!settle.at(0).done)
        let late = settle.at(1)
        #expect(late.done)
        #expect(abs(late.progress - 1) < DrawerSettle.near)
    }

    @Test func aSettleNeverPassesItsEndWhateverTheFingersSpeed() {
        for (from, speed, to) in [(0.4, 40.0, 1.0), (0.6, -40.0, 0.0), (0.9, 6.0, 1.0), (0.1, -3.0, 0.0)] {
            let settle = DrawerSettle(from: from, speed: speed, to: to)
            var last = from
            for frame in 0...120 {
                let now = settle.at(Double(frame) / 120)
                #expect(now.progress >= 0 && now.progress <= 1)
                #expect(abs(now.progress - to) <= abs(last - to) + 1e-12, "it only ever closes on its end, so it never bounces")
                last = now.progress
            }
            #expect(settle.at(1).done)
        }
    }

    @Test func aSettleCarriesTheFingersSpeed() {
        let carried = DrawerSettle(from: 0.5, speed: 3, to: 1).at(1.0 / 60).progress
        let still = DrawerSettle(from: 0.5, speed: 0, to: 1).at(1.0 / 60).progress
        #expect(carried > still)
    }
}

@MainActor
struct DrawerMotionTests {
    @Test func reduceMotionPutsTheDrawerAtItsEndAtOnce() {
        let motion = DrawerMotion()
        motion.follow(0.7)
        motion.settle(open: true, speed: 2, animated: false)
        #expect(motion.progress == 1)
        #expect(motion.isOpen)
        motion.settle(open: false, speed: 0, animated: false)
        #expect(motion.progress == 0)
        #expect(!motion.isOpen)
    }

    @Test func reduceMotionHasNoBearingOnWhereTheDrawerGoes() {
        let animated = DrawerMotion(), reduced = DrawerMotion()
        for motion in [animated, reduced] { motion.follow(0.3) }
        let open = DrawerSlide(width: 300).opens(progress: 0.3, speed: 900)
        animated.settle(open: open, speed: 3, animated: true)
        reduced.settle(open: open, speed: 3, animated: false)
        #expect(animated.isOpen == reduced.isOpen)
        #expect(animated.progress == 0.3, "an animated settle moves frame by frame from where it was let go")
        #expect(reduced.progress == 1)
        animated.follow(0.3)
    }

    @Test func aFingerTakingTheDrawerMidSettleHoldsItWhereItIs() {
        let motion = DrawerMotion()
        motion.follow(0.4)
        motion.settle(open: true, speed: 0, animated: true)
        motion.follow(motion.progress)
        #expect(motion.progress == 0.4)
        #expect(motion.isOpen, "where it was going stays the model's to say, when the finger lets go")
    }
}
