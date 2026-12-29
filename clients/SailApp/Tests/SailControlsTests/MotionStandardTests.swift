import AppKit
import Observation
import QuartzCore
@testable import SailControls
import SailDesign
import SailLook
import SwiftUI
import Testing

/// The motion and loading standard as the kit holds it (DESIGN-SYSTEM.md sections 3.6 and 3.7): what each curve answers under
/// Reduce Motion, read in one place by both kits; loops that stop where they cannot be seen; a loader's stages by the loading
/// rules; a menu's and a tooltip's way out; a hover's fill leaving. In `ControlsTests`, which runs serialized, since these set
/// `Motion.shared`.
extension ControlsTests {
    /// What only fades plays the same with motion reduced; what travels, turns or loops answers nothing there, so a view that
    /// asks stands at its new place, or still, at once.
    @Test func eachCurveAnswersForReduceMotion() {
        let motion = Motion.shared, was = motion.reduced
        defer { motion.reduced = was }
        let mechanical = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.18)
        for reduced in [false, true] {
            motion.reduced = reduced
            #expect(KitMotion.reduced == reduced)
            #expect(KitMotion.enter(0.18) == mechanical && KitMotion.leave(0.12) == .linear(duration: 0.12), "a fade changes with Reduce Motion \(reduced)")
            #expect(KitMotion.leaving(true) == nil && KitMotion.leaving(false) == .linear(duration: Look.Timing.fade), "a hover's fill is not there at once, or does not leave over fast")
            #expect((KitMotion.move(0.18) == nil) == reduced && (KitMotion.turn == nil) == reduced && (KitMotion.loop(Look.Timing.pulse) == nil) == reduced)
        }
        motion.reduced = false
        #expect(KitMotion.move(0.18) == mechanical)
        #expect(KitMotion.turn == Animation.linear(duration: Look.Timing.turn).repeatForever(autoreverses: false))
        let leaves = Leg(duration: 0.16, fade: Leg.Fade(from: 1, to: 0, curve: .linear)), comes = Leg(duration: 0.2, travel: Leg.Travel(from: 16, to: 0))
        #expect(KitMotion.of(leaves) == .linear(duration: 0.16) && KitMotion.of(comes) == .timingCurve(0.16, 1, 0.3, 1, duration: 0.2) && KitMotion.of(nil) == nil)
    }

    /// A SwiftUI view that read the setting is told as it changes, as an AppKit control is: both read the one `Motion`.
    @Test func aChangeOfReduceMotionReachesBothKits() {
        let motion = Motion(reduced: false)
        nonisolated(unsafe) var redrawn = 0, heard = 0
        let watch = NotificationCenter.default.addObserver(forName: Motion.changed, object: motion, queue: nil) { _ in heard += 1 }
        defer { NotificationCenter.default.removeObserver(watch) }
        withObservationTracking { _ = motion.reduced } onChange: { redrawn += 1 }
        motion.reduced = true
        #expect(redrawn == 1 && heard == 1, "Reduce Motion turned on told \(redrawn) views and \(heard) controls")
        motion.reduced = true
        #expect(heard == 1, "the same setting again was told as a change")
    }

    /// The curves Core Animation takes are the tokens': the mechanical curve, linear, and the mark's step.
    @Test func coreAnimationsCurvesAreTheTokens() {
        func points(_ function: CAMediaTimingFunction) -> [Float] {
            (1 ... 2).flatMap { index in
                var point: [Float] = [0, 0]
                function.getControlPoint(at: index, values: &point)
                return point
            }
        }
        let mechanical = Look.Ease.mechanical, draw = BrandCycle.ease
        #expect(points(Motion.mechanical) == [mechanical.x1, mechanical.y1, mechanical.x2, mechanical.y2].map { Float($0) })
        #expect(points(Motion.draw) == [draw.x1, draw.y1, draw.x2, draw.y2].map { Float($0) })
        #expect(points(Motion.linear) == [0, 0, 1, 1] && Motion.timing(.linear) === Motion.linear && Motion.timing(.mechanical) === Motion.mechanical)
    }

    /// A spinner is one arc and no track, turning linear; it and the mark stop as their window is covered whole and go on as it
    /// is seen again, the spinner without waiting its delay a second time.
    @Test func loopsStopWhileTheirWindowIsCovered() async throws {
        let motion = Motion.shared, was = motion.reduced
        defer { motion.reduced = was }
        motion.reduced = false
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let (window, _) = Self.window(holding: holder, on: .white)
        defer { window.orderOut(nil) }
        let spinner = Spinner(look: .light), mark = BrandMark(.drawing(label: nil), look: .light), bar = Skeleton(width: 64, look: .light)
        [spinner, mark, bar].forEach(holder.addSubview)
        #expect(spinner.ring.layer.sublayers?.count == 1, "the spinner draws more than its arc")
        let turn = try #require(spinner.ring.arc.animation(forKey: SpinnerRing.turnKey) as? CABasicAnimation)
        #expect(turn.timingFunction === Motion.linear && turn.duration == Look.Timing.turn)
        try #require(await Self.until(2) { !spinner.ring.waiting && bar.shown })
        func moving() -> [Bool] {
            [spinner.ring.isTurning, mark.isDrawing, bar.layer?.animation(forKey: Motion.pulseKey) != nil]
        }
        #expect(moving() == [true, true, true])
        [spinner.watch, mark.watch, bar.watch].forEach { $0.occluded(true) }
        #expect(moving() == [false, false, false], "a loop runs in a window covered whole")
        [spinner.watch, mark.watch, bar.watch].forEach { $0.occluded(false) }
        #expect(moving() == [true, true, true] && !spinner.ring.waiting, "seen again, a loop stands still or waits again")
    }

    /// The mark as the loader of a wait that owns a surface: nothing while quiet, then the mark at 44 with the line saying what
    /// is starting, then the line saying what it waits on under it, which VoiceOver hears with the first.
    @Test func theMarkLoaderFollowsTheLoadingRules() {
        let loader = MarkLoader(starting: "Starting this thread's computer", waitsOn: "Waiting for the server", look: .light)
        #expect(!loader.shown && loader.alphaValue == 0 && loader.mark.markSide == 44 && loader.mark.presentation == .drawing(label: nil))
        for (waited, shown, lines) in [(0.0, false, 1), (0.1, false, 1), (0.2, true, 1), (2.9, true, 1), (3.1, true, 2)] {
            loader.stand(Loading.stage(waited: waited))
            #expect(loader.shown == shown && loader.alphaValue == (shown ? 1 : 0) && loader.lines.count == lines, "\(waited) s in: \(loader.lines)")
        }
        #expect(loader.lines == ["Starting this thread's computer", "Waiting for the server"])
        #expect(loader.accessibilityLabel() == "Starting this thread's computer, Waiting for the server" && loader.accessibilityRole() == .progressIndicator)
        #expect(!loader.mark.isAccessibilityElement(), "VoiceOver hears the mark beside its loader")
    }

    /// A skeleton's slow line says nothing until its wait is slow; content takes a loader's place by fading in on the mechanical
    /// curve while the loader fades out linear over the same time, only where the loader showed.
    @Test func contentTakesALoadersPlaceByTheLoadingRules() throws {
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let (window, _) = Self.window(holding: holder, on: .white)
        defer { window.orderOut(nil) }
        let line = SlowLine("Waiting for harbor's files", look: .light)
        holder.addSubview(line)
        for stage in [LoadingStage.quiet, .skeleton] {
            line.stand(stage)
            #expect(!line.said && line.alphaValue == 0, "the line is said while \(stage)")
        }
        line.stand(.slow)
        #expect(line.said && line.intrinsicContentSize.height == SkeletonMeasure.slowLine)

        for shown in [false, true] {
            let loader = MarkLoader(starting: "Opening", waitsOn: "Waiting", look: .light), content = NSView(frame: holder.bounds)
            loader.frame = holder.bounds
            [content, loader].forEach(holder.addSubview)
            if shown { loader.stand(.skeleton) }
            Motion.arrive(content, after: loader, shown: loader.shown)
            let arrives = content.layer?.animation(forKey: Motion.fadeKey) as? CABasicAnimation, leaves = loader.layer?.animation(forKey: Motion.fadeKey) as? CABasicAnimation
            guard shown else {
                #expect(arrives == nil && loader.superview == nil, "a fast answer faded")
                continue
            }
            let fade = try #require(Loading.arrival(loaderShown: true))
            #expect(arrives?.duration == fade && arrives?.timingFunction === Motion.mechanical && arrives?.toValue as? Double == 1)
            #expect(leaves?.duration == fade && leaves?.timingFunction === Motion.linear && leaves?.toValue as? Double == 0 && loader.superview != nil)
        }
    }

    /// The old picker moves as a menu does: it grows from the corner nearest its opener as it fades in on the mechanical curve,
    /// only fading where motion is reduced; closed, it is closed at once, its keys given back, while its box fades out linear
    /// and takes no click; opened again mid-fade, it stays.
    @Test(arguments: [false, true])
    func thePickerComesAndGoesAsAMenu(_ reduced: Bool) throws {
        let motion = Motion.shared, was = motion.reduced
        defer { motion.reduced = was }
        motion.reduced = reduced
        let stage = try PickerStage()
        defer { stage.shut() }
        let panel = stage.picker.popover.panel, layer = try #require(panel.contentView?.layer)
        stage.picker.open(Self.modes, from: stage.anchor, withKeys: true) { _ in }
        let appear = try #require(layer.animation(forKey: Popover.appearKey) as? CAAnimationGroup, "the picker cuts in")
        #expect(appear.duration == Look.Timing.menuIn && appear.timingFunction === Motion.mechanical)
        #expect(appear.animations?.compactMap { ($0 as? CABasicAnimation)?.keyPath } == (reduced ? ["opacity"] : ["opacity", "transform"]))
        stage.picker.close()
        let leave = try #require(layer.animation(forKey: Popover.leaveKey) as? CABasicAnimation, "the picker cuts out")
        #expect(leave.keyPath == "opacity" && leave.duration == Look.Timing.menuOut && leave.timingFunction === Motion.linear)
        #expect(!stage.picker.isOpen && stage.fieldHoldsKeys && panel.isVisible && panel.ignoresMouseEvents, "closing waits for its fade")
        stage.picker.open(Self.modes, from: stage.anchor, withKeys: false) { _ in }
        #expect(stage.picker.isOpen && layer.animation(forKey: Popover.leaveKey) == nil && panel.isVisible && !panel.ignoresMouseEvents, "opened again mid-fade it goes on leaving")
    }

    /// A submenu comes in over its own, shorter time; a menu over the menu's.
    @Test func aSubmenuComesInOverItsOwnTime() throws {
        let stage = try PickerStage()
        defer { stage.shut() }
        for (kind, seconds) in [(MenuPlacement.Trigger.header, Look.Timing.menuIn), (.submenu(parent: stage.anchor.frame), Look.Timing.submenuIn)] {
            let floating = Floating(Text("Account"), keys: NSView(), look: .light)
            floating.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
            floating.open(in: stage.window, anchor: stage.anchor, trigger: stage.anchor.frame, kind, byKeys: false)
            defer { floating.popover.close() }
            let appear = try #require(floating.popover.panel.contentView?.layer?.animation(forKey: Popover.appearKey))
            #expect(appear.duration == seconds, "\(kind) comes in over \(appear.duration) s")
        }
    }

    /// A tooltip going fades out linear over its own short time, and is not shown from the moment it goes; the next one shown
    /// mid-fade stands whole.
    @Test func aTooltipFadesOut() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage()
        defer { stage.close() }
        try stage.shown(clock)
        let layer = try #require(stage.tooltip.chip.layer)
        try stage.leave()
        let leave = try #require(layer.animation(forKey: Tooltip.leaveKey) as? CABasicAnimation, "the tooltip cuts out")
        #expect(leave.keyPath == "opacity" && leave.duration == Look.Timing.tooltipOut && leave.timingFunction === Motion.linear && !stage.tooltip.isShown)
        try stage.enter()
        #expect(stage.tooltip.isShown && layer.animation(forKey: Tooltip.leaveKey) == nil, "shown again mid-fade the card goes on leaving")
    }

    /// A button's hover and pressed fills come at once and leave over `fast`, linear; a fill that comes mid-fade ends the fade.
    @Test func aButtonsFillLeavesOverFast() throws {
        let button = SailButton("Open", kind: .secondary, look: .light, target: nil, action: nil)
        button.frame = NSRect(x: 20, y: 20, width: 120, height: 40)
        let (window, _) = Self.window(holding: button, on: .white)
        defer { window.orderOut(nil) }
        let layer = try #require(button.layer)
        Hover.put(over: button, true)
        #expect(button.hovered && layer.animation(forKey: Motion.leaveKey) == nil, "the hover fill fades in")
        Hover.put(over: button, false)
        let leave = try #require(layer.animation(forKey: Motion.leaveKey) as? CATransition, "the hover fill cuts out")
        #expect(leave.type == .fade && leave.duration == Look.Timing.fade && leave.timingFunction === Motion.linear)
        button.isHighlighted = true
        #expect(layer.animation(forKey: Motion.leaveKey) == nil, "a press waits for the hover's fade")
        button.isHighlighted = false
        #expect(layer.animation(forKey: Motion.leaveKey) is CATransition, "the pressed fill cuts out")
    }
    /// A view that comes fades in on its own layer, and one that goes leaves a still of itself fading in its place while it is
    /// gone at once; neither where its window is not seen, so nothing is left behind out of sight.
    @Test func aCardComesAndGoesByAFadeWhereItIsSeen() throws {
        let seen = Motion(reduced: false), unseen = Motion(reduced: false)
        seen.sees = { _ in true }
        unseen.sees = { _ in false }
        for (motion, moves) in [(seen, true), (unseen, false)] {
            let host = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
            let (window, _) = Self.window(holding: host, on: .white)
            defer { window.orderOut(nil) }
            let card = Card(look: .light, motion: motion), anchor = NSView()
            host.addSubview(anchor)
            card.stand(in: host, .above, anchor, held: [card.centerXAnchor.constraint(equalTo: host.centerXAnchor), card.topAnchor.constraint(equalTo: host.topAnchor)])
            card.show("Reconnecting to harbor")
            let coming = try #require(card.layer).animation(forKey: Motion.fadeKey) as? CABasicAnimation
            #expect((coming != nil) == moves, "a card \(moves ? "seen cuts in" : "out of sight fades in")")
            if let coming { #expect(coming.keyPath == "opacity" && coming.duration == Look.Timing.slide && coming.timingFunction === Motion.mechanical) }
            card.show("Still reconnecting to harbor", tone: .warning, button: "Reconnect now")
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            let before = host.subviews.count, stood = card.frame, standing = try #require(Motion.picture(of: host))
            card.hide()
            #expect(card.shown == nil && card.superview == nil, "the card itself waits on its fade")
            let left = host.subviews.filter { $0 !== anchor }
            #expect(left.count == (moves ? 1 : 0) && host.subviews.count == before - (moves ? 0 : 1), "\(left.count) views are left where the card stood")
            if let ghost = left.first {
                let layer = try #require(ghost.layer)
                let going = try #require(layer.animation(forKey: Motion.fadeKey) as? CABasicAnimation)
                #expect(going.duration == Look.Timing.baseOut && going.timingFunction === Motion.linear && ghost.hitTest(NSPoint(x: 1, y: 1)) == nil && !ghost.isAccessibilityElement())
                window.displayIfNeeded()
                CATransaction.flush()
                let was = NSBitmapImageRep(cgImage: standing), now = NSBitmapImageRep(cgImage: try #require(Motion.picture(of: host)))
                let scale = Double(was.pixelsWide) / Double(host.bounds.width)
                let differ = (1 ..< 20).flatMap { column in (1 ..< 10).map { row in (Double(stood.minX) + Double(stood.width) * Double(column) / 20, Double(stood.minY) + Double(stood.height) * Double(row) / 10) } }
                    .filter { x, y in
                        guard let one = was.colorAt(x: Int(x * scale), y: Int(y * scale)), let other = now.colorAt(x: Int(x * scale), y: Int(y * scale)) else { return true }
                        return abs(one.redComponent - other.redComponent) + abs(one.greenComponent - other.greenComponent) + abs(one.blueComponent - other.blueComponent) > 0.1
                    }
                #expect(ghost.frame == stood && differ.isEmpty, "the still differs from the card it stands for at \(differ.count) of 171 places: \(differ.prefix(4))")
            }
        }
    }

    /// The still a view leaves is upright whichever way its view counts its rows: its top is the picture's top.
    @Test(arguments: [false, true]) func aViewsPictureIsUpright(_ flipped: Bool) throws {
        let view: NSView = flipped ? FlippedBox() : NSView()
        view.frame = NSRect(x: 20, y: 20, width: 40, height: 40)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.blue.cgColor
        let top = NSView(frame: NSRect(x: 0, y: flipped ? 0 : 30, width: 40, height: 10))
        top.wantsLayer = true
        top.layer?.backgroundColor = NSColor.red.cgColor
        view.addSubview(top)
        let (window, _) = Self.window(holding: view, on: .white)
        defer { window.orderOut(nil) }
        window.displayIfNeeded()
        CATransaction.flush()
        let picture = NSBitmapImageRep(cgImage: try #require(Motion.picture(of: view)))
        let high = picture.pixelsHigh, first = try #require(picture.colorAt(x: picture.pixelsWide / 2, y: high / 16)), last = try #require(picture.colorAt(x: picture.pixelsWide / 2, y: high - 1 - high / 16))
        #expect(first.redComponent > 0.9 && first.blueComponent < 0.1 && last.blueComponent > 0.9 && last.redComponent < 0.1, "flipped \(flipped): the top reads \(first), the foot \(last)")
    }

    /// A segmented control's thumb slides the distance between its segments over `base`; it stands at once where it does not
    /// move, is not seen, or motion is reduced, and the control's choice never waits on it.
    @Test func theSegmentedThumbSlidesOnlyWhereItIsSeenAndMotionIsNotReduced() {
        let from = NSRect(x: 2, y: 2, width: 60, height: 18), to = NSRect(x: 62, y: 2, width: 60, height: 18)
        #expect(Segments<String>.slide(from: from, to: to, seen: true, reduced: false) == Leg(duration: Look.Timing.slide, travel: Leg.Travel(from: -60, to: 0)))
        #expect(Segments<String>.slide(from: to, to: from, seen: true, reduced: false)?.travel == Leg.Travel(from: 60, to: 0))
        #expect(Segments<String>.slide(from: from, to: to, seen: true, reduced: true) == nil && Segments<String>.slide(from: from, to: to, seen: false, reduced: false) == nil)
        #expect(Segments<String>.slide(from: from, to: from, seen: true, reduced: false) == nil)
    }
}

/// A view that counts its rows from its top.
private final class FlippedBox: NSView {
    override var isFlipped: Bool {
        true
    }
}
