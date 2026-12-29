import CoreGraphics
import Foundation
import SailDesign
@testable import SailTouchLook
import SwiftUI
import Testing

/// The one press every list row answers the finger with (owner, 28 Dec, after Slack's rows): the design's pressed fill under the whole
/// row from the moment the finger lands, the row's words untouched; at rest nothing, or the quiet well where the row is the one shown
/// now; easing out as the finger lifts, at once under Reduce Motion; a row that cannot be pressed shows none. The touch that lands is
/// let go the moment it travels past a tap's reach (it has become a scroll, a swipe or the drawer's pan), and a touch that only stops
/// a moving list is no press at all.
struct RowPressTests {
    @Test func aRowUnderTheFingerTakesThePressedFillAndAtRestNone() {
        let look = Look.light
        #expect(RowPressLook.fill(shows: true, rest: .bare, in: look) == look.fillChosen)
        #expect(RowPressLook.fill(shows: false, rest: .bare, in: look) == nil, "at rest a row draws nothing under it")
    }

    @Test func theRowShownNowRestsOnTheWellAndIsPressedAsAnyOther() {
        let look = Look.dark
        #expect(RowPressLook.fill(shows: false, rest: .well, in: look) == look.fillWell)
        #expect(RowPressLook.fill(shows: true, rest: .well, in: look) == look.fillChosen)
    }

    @Test func theChosenRowRestsOnTheChosenFillAndPressedTakesThePressedFillInItsPlace() {
        let look = Look.light
        #expect(RowPressLook.fill(shows: false, rest: .chosen, in: look) == look.fillChosen)
        #expect(RowPressLook.fill(shows: true, rest: .chosen, in: look) == look.fillPressed, "one designed fill, not two tints stacked")
    }

    @Test func theFillComesAtOnceAndEasesOutButNeverEasesUnderReduceMotion() {
        #expect(RowPressLook.easing(shows: true, reduced: false) == nil, "the finger lands: the fill is there that frame")
        #expect(RowPressLook.easing(shows: false, reduced: false) == .easeOut(duration: Look.Timing.fade))
        #expect(RowPressLook.easing(shows: false, reduced: true) == nil)
        #expect(RowPressLook.easing(shows: true, reduced: true) == nil)
    }

    @Test func eitherTheTouchThatLandedOrTheButtonsOwnPressShowsTheFill() {
        #expect(RowPressLook.shows(down: true, pressed: false, held: false, enabled: true), "landed, before the button knows")
        #expect(RowPressLook.shows(down: false, pressed: true, held: false, enabled: true), "the button still holds it past a tap's reach")
        #expect(!RowPressLook.shows(down: false, pressed: false, held: false, enabled: true))
    }

    @Test func aRowThatCannotBePressedShowsNoFill() {
        #expect(!RowPressLook.shows(down: true, pressed: true, held: true, enabled: false))
    }

    @Test func aRowHeldForAFrameIsTheOneNamedAndNoOther() {
        #expect(RowPressLook.isHeld("home-channel-app", by: "home-channel-app"))
        #expect(!RowPressLook.isHeld("home-channel-ops", by: "home-channel-app"))
        #expect(!RowPressLook.isHeld(nil, by: "home-channel-app"), "a row with no name is never held")
        #expect(!RowPressLook.isHeld("home-channel-app", by: nil))
        #expect(RowPressLook.shows(down: false, pressed: false, held: true, enabled: true))
    }

    @Test func aFullWidthRowsFillStandsInFromTheEdgesWithTheMenuRowsCorner() {
        #expect(RowFit.list.margin == Look.Space.s && RowFit.list.margin == TouchMenu.rowInset)
        #expect(RowFit.list.corner == Look.Corner.box && RowFit.list.corner == TouchMenu.rowCorner)
        #expect(RowFit.card == RowFit(margin: 0, corner: 0), "inside a card the card's own shape clips it")
        #expect(RowFit.inPlace == RowFit(margin: 0, corner: Look.Corner.box))
        #expect(RowFit.reaching == RowFit(margin: -Look.Space.s, corner: Look.Corner.box), "past words already inset, by the same step")
    }

    @Test func aTouchHoldsWithinATapsReachAndIsLetGoPastIt() {
        let finger = NSObject()
        let track = TouchDownTrack(touch: ObjectIdentifier(finger), from: CGPoint(x: 100, y: 200))
        #expect(track.holds(at: CGPoint(x: 100, y: 200)))
        #expect(track.holds(at: CGPoint(x: 106, y: 208)), "ten points away, the slop of a tap")
        #expect(!track.holds(at: CGPoint(x: 100, y: 211)), "a scroll has begun")
        #expect(!track.holds(at: CGPoint(x: 89, y: 200)), "a swipe or the drawer's pan has begun")
        withExtendedLifetime(finger) {}
    }

    @Test func oneFingerOnAStillListIsAPressAndNothingElseIs() {
        #expect(RowTouch.takes(fingers: 1, listMoving: false))
        #expect(!RowTouch.takes(fingers: 2, listMoving: false), "a pinch or a second finger is no press")
        #expect(!RowTouch.takes(fingers: 1, listMoving: true), "a touch that stops a moving list stops it, and presses nothing")
    }

    /// What both watchers (the row's ``TouchDown`` and a control's ``TouchClaim``) do with a finger: follow one that lands alone on a
    /// still list, and let it go (the watcher fails, so nothing waits on it) once it travels past a tap's reach, once a second finger
    /// lands, or once it lifts or is cancelled; a touch it does not follow changes nothing.
    @Test func aFingerIsFollowedUntilItTravelsASecondLandsOrItEnds() {
        let first = NSObject(), second = NSObject()
        let one = ObjectIdentifier(first), two = ObjectIdentifier(second)
        let at = CGPoint(x: 40, y: 40)

        var travelled = Following()
        let landed = travelled.land(one, at: at, fingers: 1, listMoving: false)
        let near = travelled.move(one, to: CGPoint(x: 46, y: 46))
        let other = travelled.move(two, to: CGPoint(x: 300, y: 300))
        let far = travelled.move(one, to: CGPoint(x: 40, y: 60))
        #expect(landed && near, "one finger on a still list is followed, and still within reach")
        #expect(other, "a touch not followed changes nothing")
        #expect(!far && travelled.followed == nil, "past the reach: let go")

        var joined = Following()
        let alone = joined.land(one, at: at, fingers: 1, listMoving: false)
        let both = joined.land(two, at: at, fingers: 2, listMoving: false)
        #expect(alone && !both && joined.followed == nil, "a second finger lets the first go")

        var cancelled = Following()
        _ = cancelled.land(one, at: at, fingers: 1, listMoving: false)
        let given = cancelled.end(one)
        let again = cancelled.end(one)
        #expect(given == one && cancelled.followed == nil, "cancelled or lifted, the touch followed is given back")
        #expect(again == nil, "and only once")

        var stopping = Following()
        let stops = stopping.land(one, at: at, fingers: 1, listMoving: true)
        #expect(!stops && stopping.followed == nil, "a touch that stops a moving list is not followed")
        withExtendedLifetime((first, second)) {}
    }

    @MainActor
    @Test func aTouchAControlInsideTheRowClaimedIsItsOwnUntilGivenBack() {
        let finger = NSObject(), another = NSObject()
        let mine = ObjectIdentifier(finger), other = ObjectIdentifier(another)
        TouchClaims.claim(mine)
        #expect(TouchClaims.holds(mine), "the row under it shows no press")
        #expect(!TouchClaims.holds(other))
        TouchClaims.release(mine)
        #expect(!TouchClaims.holds(mine))
        withExtendedLifetime((finger, another)) {}
    }

    /// One file owns the pressed fill of a row (``RowPress``): no other source of the phone draws `fillPressed` in code, but the
    /// buttons' and the keys' own styles and the tile's (``TouchTilePress``), which press what is no row. A comment naming the token is no
    /// drawing of it.
    @Test func oneFileOwnsTheRowsPressedFill() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
        let walker = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var drawing: [String] = []
        for case let file as URL in walker where file.pathExtension == "swift" {
            let code = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").filter { line in
                !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
            }
            if code.contains(where: { $0.contains("fillPressed") }) {
                drawing.append(file.deletingLastPathComponent().lastPathComponent + "/" + file.lastPathComponent)
            }
        }
        let allowed = [
            "SailTouchLook/CardButtonStyle.swift", "SailTouchLook/RowButtonStyle.swift", "SailTouchLook/RowPress.swift", "SailTouchLook/TouchTile.swift",
            "SailTouchTerminal/KeyRow.swift",
        ]
        #expect(drawing.sorted() == allowed.sorted())
    }
}
