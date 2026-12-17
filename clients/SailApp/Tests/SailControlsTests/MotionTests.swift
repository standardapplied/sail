import AppKit
import QuartzCore
@testable import SailControls
import SailLook
import Testing

/// How panes move (DESIGN-SYSTEM.md section 3.6): each pane's tokens as the contract's table says them, and the one decision every
/// pane's motion takes, coming or going, moving or beside, with motion as the person set it.
@MainActor
struct MotionTests {
    /// Each pane's enter and exit, in milliseconds, its travel and its fades, as section 3.6's table and its "Panels" rows give them.
    @Test func eachPaneTakesTheContractsTokens() {
        func ms(_ seconds: Double) -> Int {
            Int((seconds * 1000).rounded())
        }
        let table: [(Look.Pane, enter: Int, exit: Int, travelIn: Double?, travelOut: Double?, fades: (Bool, Bool))] = [
            (.sidePanel, 200, 160, nil, nil, (false, false)),
            (.drawer, 220, 160, 16, 8, (true, true)),
            (.file, 180, 140, nil, nil, (false, false)),
            (.sheet, 200, 140, 0, 0, (true, true)),
        ]
        for row in table {
            #expect(ms(row.0.enter) == row.enter && ms(row.0.exit) == row.exit, "\(row.0)")
            #expect(row.0.travelIn == row.travelIn && row.0.travelOut == row.travelOut && row.0.fadesIn == row.fades.0 && row.0.fadesOut == row.fades.1)
        }
        #expect([Look.Timing.baseOut, Look.Timing.paneOut, Look.Timing.sheetOut, Look.Timing.drawerOut].map(ms) == [140, 160, 140, 160])
        #expect([Look.Timing.slide, Look.Timing.panel, Look.Timing.drawer, Look.Timing.fade].map(ms) == [180, 200, 220, 120])
    }

    /// A pane travels its own width (or its fixed travel) from its side and back, fading where it fades, mechanical coming and
    /// linear going; a block beside it glides back from where it stood, never fading. With motion reduced every travel goes, every
    /// fade stays at the same time, a pane that only slides fades in its slide's place, and a block beside stands at once.
    @Test func theLegOfEveryPaneComingAndGoing() {
        let mechanicalIn = Leg.Fade(from: 0, to: 1, curve: .mechanical), linearOut = Leg.Fade(from: 1, to: 0, curve: .linear)
        #expect(Leg.of(.sidePanel, .pane, entering: true, toward: -1, width: 232, reduced: false) == Leg(duration: 0.2, travel: .init(from: -232, to: 0)))
        #expect(Leg.of(.sidePanel, .pane, entering: false, toward: -1, width: 232, reduced: false) == Leg(duration: 0.16, travel: .init(from: 0, to: -232)))
        #expect(Leg.of(.sidePanel, .pane, entering: true, toward: -1, width: 232, reduced: true) == Leg(duration: 0.2, fade: mechanicalIn))
        #expect(Leg.of(.sidePanel, .pane, entering: false, toward: -1, width: 232, reduced: true) == Leg(duration: 0.16, fade: linearOut))
        #expect(Leg.of(.sidePanel, .beside, entering: true, width: -232, reduced: false) == Leg(duration: 0.2, travel: .init(from: -232, to: 0)))
        #expect(Leg.of(.sidePanel, .beside, entering: false, width: 232, reduced: false) == Leg(duration: 0.16, travel: .init(from: 232, to: 0)))
        #expect(Leg.of(.sidePanel, .beside, entering: true, width: -232, reduced: true) == nil)
        #expect(Leg.of(.sidePanel, .beside, entering: true, width: 0, reduced: false) == nil)

        #expect(Leg.of(.drawer, .pane, entering: true, width: 300, reduced: false) == Leg(duration: 0.22, travel: .init(from: 16, to: 0), fade: mechanicalIn))
        #expect(Leg.of(.drawer, .pane, entering: false, toward: -1, width: 300, reduced: false) == Leg(duration: 0.16, travel: .init(from: 0, to: -8), fade: linearOut))
        #expect(Leg.of(.drawer, .pane, entering: true, width: 300, reduced: true) == Leg(duration: 0.22, fade: mechanicalIn))
        #expect(Leg.of(.drawer, .pane, entering: false, width: 300, reduced: true) == Leg(duration: 0.16, fade: linearOut))
        #expect(Leg.of(.drawer, .beside, entering: true, width: 120, reduced: false) == Leg(duration: 0.22, travel: .init(from: 120, to: 0)))

        #expect(Leg.of(.file, .pane, entering: true, width: 400, reduced: false) == Leg(duration: 0.18, travel: .init(from: 400, to: 0)))
        #expect(Leg.of(.file, .pane, entering: false, toward: -1, width: 400, reduced: false) == Leg(duration: 0.14, travel: .init(from: 0, to: -400)))
        #expect(Leg.of(.file, .pane, entering: false, width: 400, reduced: true) == Leg(duration: 0.14, fade: linearOut))

        #expect(Leg.of(.sheet, .pane, entering: true, width: 0, reduced: false) == Leg(duration: 0.2, fade: mechanicalIn))
        #expect(Leg.of(.sheet, .pane, entering: false, width: 0, reduced: true) == Leg(duration: 0.14, fade: linearOut))
    }

    /// The mechanical curve runs from rest to rest, most of its way early; a header's lead glides back from where an earlier glide
    /// had it, so a second press mid-motion starts from where it stands.
    @Test func aGlideStartsFromWhereTheLastOneStood() {
        #expect(Motion.progress(0) == 0 && abs(Motion.progress(1) - 1) < 1e-6)
        #expect(Motion.progress(0.25) > 0.6 && Motion.progress(0.5) > Motion.progress(0.25))
        let lead = LeadGlide()
        lead.play(Leg.of(.sidePanel, .beside, entering: true, width: -200, reduced: false), now: 10)
        #expect(lead.turn == 1 && lead.from == -200 && lead.at(10) == -200 && lead.at(10.2) == 0)
        let halfway = lead.at(10.05)
        #expect(halfway > -200 && halfway < 0)
        lead.play(Leg.of(.sidePanel, .beside, entering: false, width: 200, reduced: false), now: 10.05)
        #expect(lead.turn == 2 && abs(lead.from - (200 + halfway)) < 1e-9 && abs(lead.at(10.05) - lead.from) < 1e-9)
        lead.play(nil, now: 10.1)
        #expect(lead.turn == 3 && lead.from == 0)
    }

    /// A pane put away with its leg stays drawn, lifted over its neighbours, until the leg ends; shown again mid-leaving it is no
    /// longer leaving and stays shown; with no leg it hides at once.
    @Test func aLeavingPaneStaysDrawnUntilItsLegEnds() {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        view.wantsLayer = true
        Motion.show(view, false)
        #expect(view.isHidden && !Motion.isLeaving(view))
        Motion.show(view, true)
        Motion.show(view, false, leaving: Leg.of(.drawer, .pane, entering: false, width: 0, reduced: false))
        #expect(!view.isHidden && Motion.isLeaving(view) && view.layer?.zPosition == Motion.lifted)
        #expect(view.layer?.animation(forKey: Motion.fadeKey) != nil && view.layer?.animation(forKey: Motion.slideKey) != nil)
        Motion.show(view, true)
        #expect(!view.isHidden && !Motion.isLeaving(view) && view.layer?.zPosition == 0)
        #expect((view.layer?.animation(forKey: Motion.fadeKey) as? CABasicAnimation)?.toValue as? Double == 1, "it turned back")
    }
}
