import SailDesign
@testable import SailTouchLook
import SwiftUI
import Testing

/// The phone's curves (DESIGN-SYSTEM.md section 3.7): each is the design's curve over the design's step, each answers nothing under
/// Reduce Motion where it moves something, a fade keeps its time, and nothing bounces.
struct TouchMotionTests {
    private static func mechanical(_ step: Double) -> Animation {
        .timingCurve(0.16, 1, 0.3, 1, duration: step)
    }

    @Test func whatArrivesTakesTheMechanicalCurveOverItsStepAndStandsAtOnceUnderReduceMotion() {
        #expect(TouchMotion.enter(reduced: false) == Self.mechanical(Look.Timing.fade), "a row put in is `fast`")
        #expect(TouchMotion.enter(Look.Timing.slide, reduced: false) == Self.mechanical(0.18))
        #expect(TouchMotion.enter(Look.Timing.slide, reduced: true) == nil)
    }

    @Test func whatLeavesFadesLinearlyAndAFadeIsKeptUnderReduceMotion() {
        #expect(TouchMotion.leave() == .linear(duration: Look.Timing.fade))
        #expect(TouchMotion.leave(Look.Timing.menuOut) == .linear(duration: 0.08))
    }

    @Test func whatAFingerLetGoOfSettlesOnASpringWithNoBounceFromTheFingersSpeed() {
        #expect(TouchMotion.settle(reduced: false) == .spring(duration: Look.Timing.drawer, bounce: 0))
        #expect(TouchMotion.settle(velocity: 3, reduced: false) == .interpolatingSpring(duration: Look.Timing.drawer, bounce: 0, initialVelocity: 3))
        #expect(TouchMotion.settle(velocity: 3, reduced: true) == nil)
        #expect(TouchMotion.settle(reduced: true) == nil)
    }

    @Test func aLoopBreathesThereAndBackInItsStepAndStandsStillUnderReduceMotion() {
        let there = Animation.timingCurve(0.45, 0, 0.55, 1, duration: Look.Timing.pulse / 2)
        #expect(TouchMotion.loop(reduced: false) == there.repeatForever(autoreverses: true))
        #expect(TouchMotion.loop(reduced: true) == nil)
    }

    @Test func aSpinnerTurnsLinearlyAndItsArcStandsStillUnderReduceMotion() {
        #expect(TouchMotion.turn(reduced: false) == Animation.linear(duration: Look.Timing.turn).repeatForever(autoreverses: false))
        #expect(TouchMotion.turn(reduced: true) == nil)
    }

    @Test func aStepOfAPlaceIsAnArrivalOverAFoldAndNeverSnappy() {
        #expect(TouchMotion.step(reduced: false) == Self.mechanical(Look.Timing.fold))
        #expect(TouchMotion.step(reduced: false) != .snappy(duration: Look.Timing.fold))
        #expect(TouchMotion.step(reduced: true) == nil)
    }

    @Test func aPressAnswersAtOnceAndLetsGoOverFastButNeverEasesUnderReduceMotion() {
        #expect(TouchMotion.release(pressed: true, reduced: false) == nil, "the finger lands: the answer is there that frame")
        #expect(TouchMotion.release(pressed: false, reduced: false) == .linear(duration: Look.Timing.fade))
        #expect(TouchMotion.release(pressed: false, reduced: true) == nil)
        #expect(TouchMotion.release(pressed: true, reduced: true) == nil)
    }

    @Test func eachPassageTakesTheDesignsTimesAndOnlyWhatRisesTravels() {
        #expect(TouchPassage.fade.timing == (Look.Timing.fade, Look.Timing.fade))
        #expect(TouchPassage.fold.timing == (Look.Timing.fold, Look.Timing.fold))
        #expect(TouchPassage.rise.timing == (Look.Timing.toastIn, Look.Timing.toastOut))
        #expect(TouchPassage.rise.travel(reduced: false) == Look.Ease.toastRise)
        #expect(TouchPassage.fade.travel(reduced: false) == 0 && TouchPassage.fold.travel(reduced: false) == 0)
    }

    @Test func underReduceMotionNoPassageTravelsOrGrows() {
        for passage in TouchPassage.allCases {
            #expect(passage.travel(reduced: true) == 0, "\(passage) only fades")
            #expect(passage.scale(reduced: true) == 1, "\(passage) only fades")
            #expect(passage.coming(reduced: true) == .linear(duration: passage.timing.enter), "\(passage) keeps its time as a fade")
        }
    }

    @Test func aMenuComesInOverFastGrowingFromTheDesignsScaleAndFadesOutOverFastOut() {
        #expect(TouchPassage.menu.timing == (Look.Timing.menuIn, Look.Timing.menuOut))
        #expect(TouchPassage.menu.scale(reduced: false) == Look.Ease.menuScale && TouchPassage.menu.travel(reduced: false) == 0)
        #expect(TouchPassage.menu.coming(reduced: false) == Self.mechanical(0.12))
        #expect(TouchPassage.menu.going == .linear(duration: 0.08))
        for passage in TouchPassage.allCases where passage != .menu {
            #expect(passage.scale(reduced: false) == 1, "only a menu grows")
        }
    }

    @Test func aTouchReachGrowsWhatIsSmallToAFingersRoomAboutItsMiddleAndLeavesWhatIsLargeAlone() {
        #expect(TouchReach.reach(CGRect(x: 10, y: 20, width: 60, height: 36)) == CGRect(x: 10, y: 16, width: 60, height: 44))
        #expect(TouchReach.reach(CGRect(x: 0, y: 0, width: 16, height: 16)) == CGRect(x: -14, y: -14, width: 44, height: 44))
        #expect(TouchReach.reach(CGRect(x: 0, y: 0, width: 80, height: 50)) == CGRect(x: 0, y: 0, width: 80, height: 50))
    }

    @Test func aLoopRunsOnlyAskedForOnScreenInFrontAndWithMotionNotReduced() {
        #expect(TouchLoop.runs(on: true, seen: true, active: true, reduced: false))
        #expect(!TouchLoop.runs(on: false, seen: true, active: true, reduced: false), "a skeleton not yet shown does not pulse")
        #expect(!TouchLoop.runs(on: true, seen: false, active: true, reduced: false), "scrolled away, or its page covered")
        #expect(!TouchLoop.runs(on: true, seen: true, active: false, reduced: false), "the app is not in front")
        #expect(!TouchLoop.runs(on: true, seen: true, active: true, reduced: true), "it stands still at full strength")
    }
}
