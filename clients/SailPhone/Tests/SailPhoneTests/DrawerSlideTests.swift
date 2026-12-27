import SailAPI
import SailDesign
@testable import SailPhoneShell
import Testing
import SailPhoneShellDemo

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

    @Test func theDrawerLeavesASliverOfThePageUpToItsWidest() {
        #expect(DrawerSlide.width(in: 402) == 356, "the reference's sliver on a 402 point phone")
        #expect(DrawerSlide.width(in: 375) == 329)
        #expect(DrawerSlide.width(in: 600) == DrawerSlide.widest)
        #expect(DrawerSlide.width(in: 30) == 0)
    }

    // MARK: The page set back

    @Test func thePageIsWashedAsTheDrawerComesOutAndClearShut() {
        #expect(DrawerSlide.veil(at: 0) == 0)
        #expect(abs(DrawerSlide.veil(at: 1) - (1 - Look.dim)) < 1e-12)
        #expect(abs(DrawerSlide.veil(at: 0.5) - DrawerSlide.veil(at: 1) / 2) < 1e-12)
        #expect(DrawerSlide.veil(at: 1.2) == DrawerSlide.veil(at: 1), "a progress past its end washes no more")
        #expect(DrawerSlide.veil(at: -0.1) == 0)
    }

    // MARK: The settle

    @Test func aSettleStartsWhereItWasLetGoAndComesToRestAtItsEnd() {
        let settle = DrawerSettle(from: 0.3, speed: 0, to: 1)
        #expect(abs(settle.at(0).progress - 0.3) < 1e-12)
        #expect(!settle.at(0).done)
        let late = settle.at(1)
        #expect(late.done)
        #expect(late.progress == 1)
    }

    @Test func aSettleComesToRestAtItsEndExactlyNeverAHairShort() {
        // A critically damped spring with no speed only ever nears its end: the page a hair out would stay shut to touch.
        for (from, speed, to) in [(1.0, 0.0, 0.0), (0.0, 0.0, 1.0), (0.7, -1.0, 0.0), (0.2, 0.5, 1.0)] {
            let settle = DrawerSettle(from: from, speed: speed, to: to)
            var frame = 0
            while !settle.at(Double(frame) / 120).done { frame += 1 }
            #expect(settle.at(Double(frame) / 120).progress == to)
            #expect(frame < 120, "it is at rest within a second")
            #expect(!settle.at(Double(frame - 1) / 120).done)
        }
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

@MainActor
struct DrawerRestTests {
    @Test func anAnimatedCloseRestsShutExactlyAndAtRest() {
        let motion = DrawerMotion()
        motion.settle(open: true, speed: 0, animated: false)
        motion.settle(open: false, speed: 0, animated: true)
        #expect(!motion.isResting)
        for frame in 1...240 { motion.advance(to: Double(frame) / 120) }
        #expect(motion.progress == 0, "a page a hair out stays shut to touch, and the menu button under it does nothing")
        #expect(motion.isResting)
        #expect(!motion.isOpen)
    }

    @Test func anAnimatedOpenRestsOpenExactly() {
        let motion = DrawerMotion()
        motion.follow(0.3)
        motion.settle(open: true, speed: 2, animated: true)
        for frame in 1...240 { motion.advance(to: Double(frame) / 120) }
        #expect(motion.progress == 1)
        #expect(motion.isResting)
    }

    @Test func aFingerHoldingTheDrawerIsNotAtRest() {
        let motion = DrawerMotion()
        motion.follow(0.4)
        #expect(!motion.isResting)
        motion.follow(0)
        #expect(motion.isResting, "a finger that put it back shut leaves it shut")
    }

    @Test func aStepAfterRestChangesNothing() {
        let motion = DrawerMotion()
        motion.settle(open: true, speed: 0, animated: true)
        motion.advance(to: 2)
        #expect(motion.progress == 1)
        motion.advance(to: 0.01)
        #expect(motion.progress == 1, "the settle is let go at rest, so a late frame does not move it back")
    }

    @Test func theModelAndTheMotionAgreeAtRestWhateverWayTheDrawerWent() {
        let model = PhoneShellModel(phase: .signedIn(FakeShell.me))
        let motion = DrawerMotion()
        // The menu button opens the drawer; the motion follows the model.
        model.openDrawer()
        motion.settle(open: model.isDrawerOpen, speed: 0, animated: true)
        motion.advance(to: 2)
        #expect(model.isDrawerOpen == motion.isOpen && motion.isResting && motion.progress == 1)
        // A tap on the page puts it away.
        model.closeDrawer()
        motion.settle(open: model.isDrawerOpen, speed: 0, animated: true)
        motion.advance(to: 2)
        #expect(model.isDrawerOpen == motion.isOpen && motion.isResting && motion.progress == 0)
        // A finger lets go of it a little way out: the model says where it rests and the motion goes there.
        motion.follow(0.2)
        model.setDrawer(open: DrawerSlide(width: 356).opens(progress: motion.progress, speed: 0))
        motion.settle(open: model.isDrawerOpen, speed: 0, animated: true)
        motion.advance(to: 2)
        #expect(!model.isDrawerOpen && !motion.isOpen && motion.progress == 0)
    }

    @Test func aSignedOutModelKeepsTheDrawerShutWhereverTheFingerLetGo() {
        let model = PhoneShellModel()
        let motion = DrawerMotion()
        motion.follow(0.8)
        model.setDrawer(open: DrawerSlide(width: 356).opens(progress: motion.progress, speed: 900))
        motion.settle(open: model.isDrawerOpen, speed: 0, animated: false)
        #expect(!model.isDrawerOpen && !motion.isOpen && motion.progress == 0)
    }
}

struct DrawerLineTests {
    @Test func aTerminalIsItsTitleAloneTrailedByTheTerminalGlyphAndSaysItsComputerToVoiceOver() {
        let line = DrawerLine(Recent(kind: .terminal, place: "c/s", title: "Agy Main", subtitle: "Terminal · build-ud"), working: false)
        #expect(line.title == "Agy Main")
        #expect(line.trail == .terminal)
        #expect(line.said == "Agy Main, build-ud, Terminal")
    }

    @Test func aThreadAtRestIsItsTitleAloneWithNothingTrailingAndSaysItsChannelToVoiceOver() {
        let line = DrawerLine(Recent(kind: .thread, place: "t", title: "Chief of Staff", subtitle: "# stead"), working: false)
        #expect(line.title == "Chief of Staff")
        #expect(line.trail == nil)
        #expect(line.said == "Chief of Staff, # stead")
    }

    @Test func aThreadWhoseTurnIsOpenTrailsTheWorkingMarkAndSaysSo() {
        let line = DrawerLine(Recent(kind: .thread, place: "t", title: "Release", subtitle: "# app"), working: true)
        #expect(line.trail == .working)
        #expect(line.said == "Release, # app, Working")
    }

    @Test func aTerminalIsATerminalWhateverIsSaidOfTurns() {
        #expect(DrawerLine(Recent(kind: .terminal, place: "c/s", title: "zsh", subtitle: ""), working: true).trail == .terminal)
    }

    @Test func aPlaceWithNoWhereIsItsTitleAlone() {
        let line = DrawerLine(Recent(kind: .thread, place: "t", title: "Release", subtitle: " "), working: false)
        #expect(line.title == "Release")
        #expect(line.said == "Release")
    }

    @Test func aPlaceWithNoTitleIsNamedByWhereItIsOrElseItsKind() {
        let named = DrawerLine(Recent(kind: .terminal, place: "c/s", title: "", subtitle: "Terminal · build-ud"), working: false)
        #expect(named.title == "build-ud")
        #expect(named.said == "build-ud, Terminal")
        let bare = DrawerLine(Recent(kind: .terminal, place: "c/s", title: "", subtitle: ""), working: false)
        #expect(bare.title == "Terminal")
        #expect(bare.said == "Terminal")
        #expect(DrawerLine(Recent(kind: .thread, place: "t", title: "", subtitle: ""), working: false).title == "Thread")
    }

    @Test func onlyATerminalsLineLosesTheTerminalLead() {
        let line = DrawerLine(Recent(kind: .thread, place: "t", title: "Notes", subtitle: "Terminal · talk"), working: false)
        #expect(line.said == "Notes, Terminal · talk")
    }
}

struct DrawerRecentsFoldTests {
    @Test func theFirstFiveShowAndTheRestWaitBehindShowMore() {
        #expect(DrawerRecents.Fold(count: 8, opened: false) == DrawerRecents.Fold(shown: 5, more: true))
        #expect(DrawerRecents.Fold(count: 6, opened: false) == DrawerRecents.Fold(shown: 5, more: true))
    }

    @Test func fiveOrFewerShowWithNoShowMore() {
        #expect(DrawerRecents.Fold(count: 5, opened: false) == DrawerRecents.Fold(shown: 5, more: false))
        #expect(DrawerRecents.Fold(count: 2, opened: false) == DrawerRecents.Fold(shown: 2, more: false))
        #expect(DrawerRecents.Fold(count: 0, opened: false) == DrawerRecents.Fold(shown: 0, more: false))
    }

    @Test func showMoreShowsEveryOneKept() {
        #expect(DrawerRecents.Fold(count: 8, opened: true) == DrawerRecents.Fold(shown: 8, more: false))
    }
}
