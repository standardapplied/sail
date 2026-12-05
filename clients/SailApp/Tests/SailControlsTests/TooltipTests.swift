import AppKit
import Foundation
import SailKitTestSupport
@testable import SailControls
import SailLook
import Testing

/// The app's tooltip as a person meets it, in a real window with AppKit's own pointer events and
/// the tooltips' clock stepped by hand: when it shows and goes, where it stands, that it never
/// takes a key or a click, and the card as drawn at 1x and 2x in both looks; one of the controls.
extension ControlsTests {
    /// An anchor 40 by 24 pt at `at` in a window 400 by 200 pt whose origin is `origin` on screen.
    @MainActor struct Stage {
        let window: TestWindow
        let anchor: NSView
        let tooltip: Tooltip
        let hover: Hover

        init(_ tip: String = "Up One Level", at: NSPoint = NSPoint(x: 180, y: 88), origin: (NSRect) -> NSPoint = { NSPoint(x: $0.midX - 200, y: $0.midY - 100) }) throws {
            anchor = NSView(frame: NSRect(x: at.x, y: at.y, width: 40, height: 24))
            let holder = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
            holder.addSubview(anchor)
            window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = holder
            let screen = try #require(window.screen ?? NSScreen.main).visibleFrame
            window.setFrameOrigin(origin(screen))
            window.orderFront(nil)
            anchor.tip = tip
            tooltip = try #require(anchor.tooltip)
            hover = try #require(tooltip.hover)
        }

        func pointer(_ type: NSEvent.EventType, at point: NSPoint? = nil) throws -> NSEvent {
            try ControlsTests.pointer(type, at: point ?? NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), in: anchor)
        }

        func enter() throws {
            hover.mouseEntered(with: try pointer(.mouseEntered))
        }

        func leave() throws {
            hover.mouseExited(with: try pointer(.mouseExited, at: NSPoint(x: -20, y: -20)))
        }

        /// Shown after a full rest.
        func shown(_ clock: TipClock) throws {
            try enter()
            clock.now += Look.Timing.tooltipDelay
            tooltip.wake?.fire()
            try #require(tooltip.isShown, "the tooltip did not show after a rest")
        }

        var onScreen: NSRect {
            window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        }

        func close() {
            Tooltip.putAway()
            window.orderOut(nil)
        }
    }

    @Test func itShowsOnlyOnceThePointerHasRestedAndGoesWhenItLeaves() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage()
        defer { stage.close() }
        try stage.enter()
        #expect(!stage.tooltip.isShown && stage.tooltip.wake != nil, "it showed at once, or no rest began")
        clock.now += Look.Timing.tooltipDelay - 0.05
        stage.tooltip.wake?.fire()
        #expect(!stage.tooltip.isShown, "it showed before the rest ran its time")
        stage.hover.mouseMoved(with: try stage.pointer(.mouseMoved, at: NSPoint(x: 4, y: 4)))
        clock.now += 0.1
        stage.tooltip.wake?.fire()
        #expect(stage.tooltip.isShown, "it did not show once the rest ran its time")
        #expect(stage.tooltip.chip.text == "Up One Level" && stage.anchor.accessibilityHelp() == "Up One Level" && stage.anchor.toolTip == nil)
        try stage.leave()
        #expect(!stage.tooltip.isShown && stage.tooltip.wake == nil, "it stayed after the pointer left")
    }

    /// Within a second of one going, the next shows at once; past it, after a rest again.
    @Test func theNextShowsAtOnceRightAfterAnother() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage()
        defer { stage.close() }
        try stage.shown(clock)
        try stage.leave()
        clock.now += Look.Timing.tooltipWarm - 0.1
        try stage.enter()
        #expect(stage.tooltip.isShown, "it waited again right after it went")
        try stage.leave()
        clock.now += Look.Timing.tooltipWarm
        try stage.enter()
        #expect(!stage.tooltip.isShown, "it showed at once long after the last went")
    }

    /// A press, a key or a scroll anywhere puts it away, resting or shown, and a move over the same
    /// control does not bring it back: only leaving and coming back does.
    @Test(arguments: ["press", "right press", "key", "scroll"])
    func aPressAKeyOrAScrollPutsItAway(_ kind: String) throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage()
        defer { stage.close() }
        let at = stage.anchor.convert(NSPoint(x: 4, y: 4), to: nil), number = stage.window.windowNumber
        func event() throws -> NSEvent {
            switch kind {
            case "press":
                return try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: at, modifierFlags: [], timestamp: 0, windowNumber: number, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            case "right press":
                return try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [], timestamp: 0, windowNumber: number, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            case "key":
                return try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: number, context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
            default:
                return try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -3, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)))
            }
        }
        try stage.enter()
        NSApp.sendEvent(try event())
        #expect(stage.tooltip.wake == nil, "\(kind): the rest went on")
        try stage.leave()
        try stage.shown(clock)
        NSApp.sendEvent(try event())
        #expect(!stage.tooltip.isShown, "\(kind): it stayed")
        stage.hover.mouseMoved(with: try stage.pointer(.mouseMoved, at: NSPoint(x: 6, y: 6)))
        clock.now += Look.Timing.tooltipDelay + Look.Timing.tooltipWarm
        stage.tooltip.wake?.fire()
        #expect(!stage.tooltip.isShown && stage.tooltip.wake == nil, "\(kind): a move over the same control brought it back")
        try stage.leave()
        try stage.shown(clock)
    }

    /// Its window giving up the keys, or the app stopping being active, puts it away.
    @Test(arguments: [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification])
    func itGoesWithItsWindowOrTheApp(_ notice: Notification.Name) throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage()
        defer { stage.close() }
        try stage.shown(clock)
        NotificationCenter.default.post(name: notice, object: notice == NSWindow.didResignKeyNotification ? stage.window : NSApp)
        #expect(!stage.tooltip.isShown, "\(notice.rawValue): it stayed")
    }

    /// Another window giving up the keys leaves it up.
    @Test func anotherWindowGivingUpTheKeysLeavesIt() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage()
        defer { stage.close() }
        try stage.shown(clock)
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50), styleMask: [.borderless], backing: .buffered, defer: true)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: other)
        #expect(stage.tooltip.isShown)
    }

    /// Its control hiding, or leaving its window, puts it away, shown or resting: no timer outlives it.
    @Test(arguments: [false, true])
    func itGoesWithItsControl(_ removed: Bool) throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage()
        defer { stage.close() }
        func away() {
            if removed { stage.anchor.removeFromSuperview() } else { stage.anchor.isHidden = true }
        }
        try stage.enter()
        let holder = stage.anchor.superview
        away()
        #expect(stage.tooltip.wake == nil, "removed \(removed): the rest went on")
        if removed { holder?.addSubview(stage.anchor) } else { stage.anchor.isHidden = false }
        try stage.leave()
        try stage.shown(clock)
        away()
        #expect(!stage.tooltip.isShown && stage.tooltip.wake == nil, "removed \(removed): it stayed")
    }

    /// One that says words whole only while they are cut stays away over words shown whole, and
    /// shows once they are cut.
    @Test func aCutOnlyTooltipShowsOnlyOverCutWords() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage()
        defer { stage.close() }
        let label = NSTextField(labelWithString: "dock")
        label.frame = stage.anchor.frame
        stage.anchor.superview?.addSubview(label)
        label.tipWhenCut("dock")
        let tooltip = try #require(label.tooltip), hover = try #require(tooltip.hover)
        func enter() throws {
            hover.mouseEntered(with: try ControlsTests.pointer(.mouseEntered, at: NSPoint(x: 5, y: 5), in: label))
        }
        try enter()
        #expect(tooltip.wake == nil && !tooltip.isShown, "whole words began a rest")
        hover.mouseExited(with: try ControlsTests.pointer(.mouseExited, at: NSPoint(x: -20, y: -20), in: label))
        label.stringValue = "a name far longer than its forty points"
        label.tipWhenCut(label.stringValue)
        try enter()
        clock.now += Look.Timing.tooltipDelay
        tooltip.wake?.fire()
        #expect(tooltip.isShown, "cut words did not show whole")
    }

    /// It never shows over a popover or a panel up over its window, as one the same click opened.
    @Test func itNeverShowsOverAPopover() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage()
        defer { stage.close() }
        let popover = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        stage.window.addChildWindow(popover, ordered: .above)
        popover.orderFront(nil)
        try stage.enter()
        clock.now += Look.Timing.tooltipDelay
        stage.tooltip.wake?.fire()
        #expect(!stage.tooltip.isShown, "it showed over the popover")
        stage.window.removeChildWindow(popover)
        popover.orderOut(nil)
        try stage.leave()
        try stage.shown(clock)
    }

    /// Its panel takes no key and no click, so a click on it reaches what is under it.
    @Test func itTakesNoKeyAndNoClick() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage()
        defer { stage.close() }
        try stage.shown(clock)
        let panel = try #require(stage.tooltip.chip.window as? NSPanel)
        #expect(panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.canBecomeMain && panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.parent === stage.window, "it does not move with its window")
    }

    /// Under its control, centred, 4 pt off; above it where the screen has no room under it; past
    /// its window's foot near its edge; shifted in from the window's and the screen's side.
    @Test func itStandsUnderItsControlOrAboveWhereTheScreenEnds() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let middle = try Stage()
        defer { middle.close() }
        try middle.shown(clock)
        let anchor = middle.onScreen, under = try #require(middle.tooltip.placed)
        #expect(under.side == .below && abs(Double(under.frame.maxY) - (Double(anchor.minY) - TooltipStyle.gap)) < 0.5 && abs(Double(under.frame.midX - anchor.midX)) < 0.5, "\(under.frame) under \(anchor)")
        let shown = try #require(middle.tooltip.chip.window).frame.insetBy(dx: TooltipChip.room, dy: TooltipChip.room)
        #expect(abs(Double(shown.minX - under.frame.minX)) < 0.5, "the panel stands at \(shown), not \(under.frame)")
        middle.close()
        let foot = try Stage(at: NSPoint(x: 180, y: 2))
        defer { foot.close() }
        clock.now += Look.Timing.tooltipWarm
        try foot.shown(clock)
        let past = try #require(foot.tooltip.placed)
        #expect(past.side == .below && past.frame.minY < foot.window.frame.minY, "near its window's foot it stays inside at \(past.frame)")
        foot.close()
        let low = try Stage(at: NSPoint(x: 356, y: 2)) { NSPoint(x: $0.maxX - 400, y: $0.minY) }
        defer { low.close() }
        clock.now += Look.Timing.tooltipWarm
        try low.shown(clock)
        let over = try #require(low.tooltip.placed), screen = try #require(low.window.screen).visibleFrame
        #expect(over.side == .above && abs(Double(over.frame.minY) - (Double(low.onScreen.maxY) + TooltipStyle.gap)) < 0.5, "at the screen's foot it is at \(over.frame)")
        #expect(over.frame.maxX <= low.window.frame.maxX - TooltipPlacement.windowInset + 0.5 && over.frame.maxX <= screen.maxX && over.frame.minX < low.onScreen.minX, "at the side it stands at \(over.frame)")
    }

    /// Right to left a rail item's tooltip stands to its left; left to right, to its right.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aBesideTooltipFollowsTheReadingDirection(_ direction: NSUserInterfaceLayoutDirection) throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage("Workspaces")
        defer { stage.close() }
        stage.tooltip.beside = true
        stage.anchor.userInterfaceLayoutDirection = direction
        try stage.shown(clock)
        let place = try #require(stage.tooltip.placed), anchor = stage.onScreen
        #expect(direction == .leftToRight ? place.side == .right && place.frame.minX >= anchor.maxX : place.side == .left && place.frame.maxX <= anchor.minX, "\(direction.rawValue): \(place.frame) beside \(anchor)")
        #expect(stage.tooltip.chip.userInterfaceLayoutDirection == direction)
    }

    /// It takes the look of its control's appearance as it shows, so a change of look while it is
    /// away is never missed.
    @Test func itTakesItsControlsLook() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage()
        defer { stage.close() }
        for (appearance, dark) in [(NSAppearance.Name.darkAqua, true), (.aqua, false)] {
            stage.window.appearance = NSAppearance(named: appearance)
            try stage.shown(clock)
            #expect(stage.tooltip.chip.look.palette.isDark == dark, "\(appearance.rawValue): it drew in \(stage.tooltip.chip.look.palette)")
            try stage.leave()
            clock.now += Look.Timing.tooltipWarm
        }
    }

    /// A view that says different words over its parts (a message's links) says each over its own
    /// box, from that part's rest, and nothing between them.
    @Test func aViewWithPartsSaysEachOverItsOwn() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage()
        defer { stage.close() }
        stage.anchor.frame.size.width = 200
        stage.anchor.tip(parts: { point -> (words: String, box: NSRect)? in
            if point.x < 60 { return (words: "https://one.example", box: NSRect(x: 0, y: 0, width: 60, height: 24)) }
            if point.x > 140 { return (words: "https://two.example", box: NSRect(x: 140, y: 0, width: 60, height: 24)) }
            return nil
        })
        stage.hover.mouseEntered(with: try stage.pointer(.mouseEntered, at: NSPoint(x: 10, y: 10)))
        clock.now += Look.Timing.tooltipDelay
        stage.tooltip.wake?.fire()
        #expect(stage.tooltip.isShown && stage.tooltip.chip.text == "https://one.example")
        let first = try #require(stage.tooltip.placed).frame
        stage.hover.mouseMoved(with: try stage.pointer(.mouseMoved, at: NSPoint(x: 100, y: 10)))
        #expect(!stage.tooltip.isShown, "between the parts it still said \(stage.tooltip.chip.text)")
        stage.hover.mouseMoved(with: try stage.pointer(.mouseMoved, at: NSPoint(x: 150, y: 10)))
        #expect(stage.tooltip.isShown && stage.tooltip.chip.text == "https://two.example", "the next part did not show at once")
        #expect(try #require(stage.tooltip.placed).frame.midX - first.midX > 100, "the second part's tooltip stands where the first's did")
    }

    /// Its panel stands in place at once; its chip fades in as it rises, and with Reduce Motion
    /// on it is simply there.
    @Test(arguments: [false, true])
    func itFadesInUnlessMotionIsReduced(_ reduced: Bool) throws {
        let clock = TipClock()
        defer { clock.restore() }
        let motion = Motion.shared, was = motion.reduced
        motion.reduced = reduced
        defer { motion.reduced = was }
        let stage = try Stage()
        defer { stage.close() }
        try stage.shown(clock)
        let panel = try #require(stage.tooltip.chip.window), place = try #require(stage.tooltip.placed)
        #expect(panel.alphaValue == 1 && panel.frame == place.frame.insetBy(dx: -TooltipChip.room, dy: -TooltipChip.room), "\(panel.alphaValue) at \(panel.frame)")
        let fades = stage.tooltip.chip.layer?.animation(forKey: Tooltip.appearKey) != nil
        #expect(fades != reduced, "reduced \(reduced): it fades in \(fades)")
    }

    /// Shown, it fades in no more: its words told again leave it where it stands; new words are said
    /// in place, the card placed again for their size; the next tooltip shown at once in a sweep
    /// takes its place without fading in.
    @Test func itFadesInOnlyWhereNoneWasUp() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let motion = Motion.shared, was = motion.reduced
        motion.reduced = false
        defer { motion.reduced = was }
        let stage = try Stage()
        defer { stage.close() }
        try stage.shown(clock)
        let card = stage.tooltip.chip
        func fadesIn() -> Bool {
            card.layer?.animation(forKey: Tooltip.appearKey) != nil
        }
        #expect(fadesIn(), "it did not fade in where none was up")
        card.layer?.removeAnimation(forKey: Tooltip.appearKey)
        let first = try #require(stage.tooltip.placed)
        stage.anchor.frame.origin.x += 40
        stage.anchor.tip = "Up One Level"
        #expect(stage.tooltip.isShown && !fadesIn() && stage.tooltip.placed == first, "the same words told again faded it in or moved it")
        stage.anchor.tip = "Up One Level to the Workspace"
        let moved = try #require(stage.tooltip.placed), panel = try #require(card.window)
        #expect(stage.tooltip.isShown && card.text == "Up One Level to the Workspace" && !fadesIn(), "new words faded it in")
        #expect(abs(Double(moved.frame.width - card.chip.width)) < 0.5 && abs(Double(moved.frame.midX - first.frame.midX) - 40) < 0.5, "new words were not placed again: \(moved.frame) after \(first.frame)")
        let stands = panel.frame.insetBy(dx: TooltipChip.room, dy: TooltipChip.room)
        #expect(stands.size == moved.frame.size && abs(Double(stands.midX - moved.frame.midX)) <= 0.5, "the card stands at \(stands), not \(moved.frame)")
        try stage.leave()
        let next = try Stage("Workspaces", at: NSPoint(x: 20, y: 88))
        defer { next.close() }
        clock.now += 0.1
        try next.enter()
        #expect(next.tooltip.isShown && !fadesIn(), "the next in a sweep faded in")
    }

    /// However many views say something on hover, the app has one card in one panel: a thousand
    /// views' tooltips, shown in turn, make no window of their own.
    @Test func everyTooltipSharesOneCardAndOnePanel() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage()
        defer { stage.close() }
        try stage.shown(clock)
        let windows = NSApplication.shared.windows.count
        let views = (0 ..< 1000).map { index in
            let view = NSView(frame: NSRect(x: Double(index % 40) * 10, y: Double(index / 40) * 8, width: 10, height: 8))
            stage.anchor.superview?.addSubview(view)
            view.tip = "Line \(index)"
            return view
        }
        let tooltips = views.compactMap { $0.tooltip }
        try #require(tooltips.count == 1000)
        for index in stride(from: 0, to: 1000, by: 10) {
            tooltips[index].show()
        }
        let made = NSApplication.shared.windows.count - windows
        #expect(made == 0 && tooltips.allSatisfy { $0.chip === stage.tooltip.chip }, "a thousand views' tooltips made \(made) windows")
        #expect(tooltips[990].isShown && !tooltips[0].isShown && tooltips[990].chip.text == "Line 990")
    }

    /// A view's tooltip goes with its view: nothing else keeps it.
    @Test func aTooltipGoesWithItsView() {
        weak var gone: Tooltip?
        autoreleasepool {
            let view = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 24))
            view.tip = "Up One Level"
            gone = view.tooltip
        }
        #expect(gone == nil, "a view's tooltip outlived it")
    }

    /// A tooltip put away by its button's press warms no other: the next waits for its rest.
    @Test func aPressWarmsNoOtherTooltip() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage()
        defer { stage.close() }
        let button = ControlsTests.sized(SailButton(icon: .plus, label: "New Session", look: .light, target: nil, action: nil))
        button.setFrameOrigin(NSPoint(x: 20, y: 120))
        stage.anchor.superview?.addSubview(button)
        let tooltip = try #require(button.tooltip)
        tooltip.show()
        try #require(tooltip.isShown)
        _ = button.sendAction(button.action, to: button.target)
        #expect(!tooltip.isShown, "a press left its tooltip up")
        try stage.enter()
        #expect(!stage.tooltip.isShown, "after a press the next tooltip showed at once")
    }

    /// The card on the look's pop surface inside its hairline, nothing past its shadow, at 1x and
    /// 2x in both looks; the room around it is its shadow's.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)], [1.0, 2.0])
    func theCardIsItsStyle(_ name: (String, Look), _ scale: Double) throws {
        let look = name.1, canvas = NSColor(Tint(look.canvas))
        let chip = TooltipChip("Up One Level", hint: "⌘↑", look: look, mono: try ControlsTests.mono())
        let room = TooltipChip.room, card = chip.chip, middle = room + Double(card.height) / 2
        let ground = ControlsTests.swatch(canvas, [NSColor(TooltipStyle.ground(look))], scale: scale)
        let edged = ControlsTests.swatch(canvas, [NSColor(TooltipStyle.ground(look)), NSColor(TooltipStyle.edge(look))], scale: scale)
        let inside = ControlsTests.colour(chip, on: canvas, at: NSPoint(x: room + 4, y: middle), scale: scale)
        let edge = ControlsTests.colour(chip, on: canvas, at: NSPoint(x: room + 0.25, y: middle), scale: scale)
        let past = ControlsTests.colour(chip, on: canvas, at: NSPoint(x: 0.5, y: 0.5), scale: scale)
        #expect(ControlsTests.tells(inside, ground, from: edged), "\(name.0) \(scale)x: the card is \(inside)")
        #expect(ControlsTests.tells(edge, edged, from: ground), "\(name.0) \(scale)x: the edge is \(edge)")
        #expect(past.near(ControlsTests.swatch(canvas, [], scale: scale)), "\(name.0) \(scale)x: \(past) past the shadow's room")
    }

    /// The card's lower edge casts a shadow that shows on the look's canvas, the dark look's too,
    /// at 1x and 2x.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)], [1.0, 2.0])
    func theCardCastsAShadowInEachLook(_ name: (String, Look), _ scale: Double) throws {
        let look = name.1, canvas = NSColor(Tint(look.canvas))
        let chip = TooltipChip("Up One Level", hint: "⌘↑", look: look, mono: try ControlsTests.mono())
        let under = ControlsTests.colour(chip, on: canvas, at: NSPoint(x: TooltipChip.room + Double(chip.chip.width) / 2, y: TooltipChip.room + Double(chip.chip.height) + 1), scale: scale)
        let bare = ControlsTests.swatch(canvas, [], scale: scale)
        #expect(!under.near(bare) && under.reduce(0, +) < bare.reduce(0, +), "\(name.0) \(scale)x: under the card \(under), the canvas \(bare)")
    }

    /// The words' capitals, and the key's beside them, stand on the card's middle: as much card over
    /// their ink as under it, within half a pixel, at 1x and 2x in both looks, with a key and without.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)], [1.0, 2.0])
    func theWordsStandMidCard(_ name: (String, Look), _ scale: Double) throws {
        let was = TooltipChip.serif
        TooltipChip.serif = try TitleFont(directory: ControlsTests.fonts)
        defer { TooltipChip.serif = was }
        for hint in [nil, "R"] {
            try standsMidCard(name, scale, hint: hint)
        }
    }

    private func standsMidCard(_ name: (String, Look), _ scale: Double, hint: String?) throws {
        let look = name.1
        let chip = TooltipChip("HELIX", hint: hint, look: look, mono: try ControlsTests.mono())
        let image = try #require(Backdrop(NSColor(Tint(look.canvas)), holding: chip).drawn(scale: scale))
        let ground = try #require(NSColor(TooltipStyle.ground(look)).usingColorSpace(.sRGB))
        let top = TooltipChip.room * scale, bottom = (TooltipChip.room + Double(chip.chip.height)) * scale
        let columns = Int((TooltipChip.room + 2) * scale) ..< Int((TooltipChip.room + Double(chip.chip.width) - 2) * scale)
        let rows = Int(top) + Int(2 * scale) ..< Int(bottom) - Int(2 * scale)
        func away(_ x: Int, _ y: Int) -> Double {
            guard let found = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return 0 }
            return abs(found.redComponent - ground.redComponent) + abs(found.greenComponent - ground.greenComponent) + abs(found.blueComponent - ground.blueComponent)
        }
        let strongest = columns.map { x in rows.map { away(x, $0) }.max() ?? 0 }, inked = strongest.max() ?? 0
        let covered = rows.map { y in
            zip(columns, strongest).filter { $0.1 > inked / 2 }.map { min(1, away($0.0, y) / $0.1) }.max() ?? 0
        }
        let first = try #require(covered.firstIndex { $0 > 0.1 }), last = try #require(covered.lastIndex { $0 > 0.1 })
        let over = Double(rows.lowerBound + first) + 1 - covered[first] - top, under = bottom - Double(rows.lowerBound + last) - covered[last]
        #expect(abs(over - under) <= 0.5, "\(name.0) \(scale)x key \(hint ?? "none"): \(over) px over the ink, \(under) under")
    }

    /// The key trails the words, and leads them right to left: the words' ink starts where it
    /// would without a key at the reading side.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func theKeyFollowsTheReadingDirection(_ direction: NSUserInterfaceLayoutDirection) throws {
        let look = Look.light, canvas = NSColor(Tint(look.canvas)), mono = try ControlsTests.mono()
        func inked(_ hint: String?) -> (first: Int, fromEnd: Int) {
            let chip = TooltipChip("Up One Level", hint: hint, look: look, mono: mono)
            chip.userInterfaceLayoutDirection = direction
            let image = Backdrop(canvas, holding: chip).drawn(scale: 2)
            let ground = NSColor(TooltipStyle.ground(look)).usingColorSpace(.sRGB)
            let room = Int(TooltipChip.room * 2), row = Int((TooltipChip.room + Double(chip.chip.height) / 2) * 2)
            var columns: [Int] = []
            for x in (room + 4) ..< (room + Int(chip.chip.width * 2) - 4) {
                guard let found = image?.colorAt(x: x, y: row)?.usingColorSpace(.sRGB), let ground else { continue }
                if abs(found.redComponent - ground.redComponent) + abs(found.greenComponent - ground.greenComponent) > 0.3 { columns.append(x) }
            }
            return (columns.first ?? 0, Int(chip.bounds.width * 2) - (columns.last ?? 0))
        }
        let plain = inked(nil), keyed = inked("⌘↑")
        let moved = direction == .leftToRight ? keyed.first - plain.first : keyed.fromEnd - plain.fromEnd
        #expect(abs(moved) <= 1, "\(direction.rawValue): the words moved \(moved) px for the key: \(plain) → \(keyed)")
    }

    /// Words of many lines, or one line too long for the window, wrap within the window's inside
    /// from the card's top: a heredoc's every line inked from the top to the foot of a card that
    /// holds them, 2,000 characters on a card no wider or taller than the window's inside, across
    /// it and on the screen; words of one line that fit stand as they did.
    @Test func wordsTooLongForTheWindowWrapInsideIt() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let stage = try Stage(CommandCall.heredoc.line)
        defer { stage.close() }
        try stage.shown(clock)
        let inside = stage.window.frame.insetBy(dx: TooltipPlacement.windowInset, dy: TooltipPlacement.windowInset), screen = try #require(stage.window.screen).visibleFrame
        func holds(_ card: NSRect) -> Bool {
            card.minX >= inside.minX && card.maxX <= inside.maxX && card.height <= inside.height && screen.contains(card)
        }
        let heredoc = try #require(stage.tooltip.placed).frame, line = NSFont.interface(TooltipStyle.words).boundingRectForFont.height
        #expect(holds(heredoc) && Double(heredoc.height) >= 9 * Double(line) * 0.8, "a heredoc's card at \(heredoc) inside \(inside) on \(screen)")
        let chip = TooltipChip(CommandCall.heredoc.line, look: .light, mono: nil)
        chip.within = inside.size
        let image = try #require(Backdrop(NSColor(Tint(Look.light.canvas)), holding: chip).drawn(scale: 1))
        let ground = try #require(NSColor(TooltipStyle.ground(.light)).usingColorSpace(.sRGB))
        let top = Int(TooltipChip.room), foot = Int(TooltipChip.room + Double(chip.chip.height))
        let inked = (top + 2 ..< foot - 2).filter { y in
            (Int(TooltipChip.room) + 2 ..< Int(TooltipChip.room + Double(chip.chip.width)) - 2).contains { x in
                guard let found = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return abs(found.redComponent - ground.redComponent) + abs(found.greenComponent - ground.greenComponent) + abs(found.blueComponent - ground.blueComponent) > 0.3
            }
        }
        let first = try #require(inked.first), last = try #require(inked.last)
        #expect(Double(first - top) <= TooltipStyle.vertical + Double(line) && Double(foot - last) <= TooltipStyle.vertical + Double(line), "ink from \(first) to \(last) on a card from \(top) to \(foot)")
        stage.anchor.tip = CommandCall.long.line
        let long = try #require(stage.tooltip.placed).frame
        #expect(holds(long), "2,000 characters on a card at \(long) inside \(inside) on \(screen)")
        let plain = TooltipChip("Up One Level", hint: "⌘↑", look: .light, mono: try ControlsTests.mono()), alone = plain.chip
        plain.within = inside.size
        #expect(plain.chip == alone, "a short tip's card is \(plain.chip), was \(alone)")
    }
}

/// The tooltips' clock, stepped by hand from a time no other test's reaches, until restored.
@MainActor
final class TipClock {
    private static var epoch = 0.0
    var now: Double

    init() {
        Self.epoch += 1000
        now = Self.epoch
        Tooltip.clock = { [unowned self] in now }
    }

    func restore() {
        Tooltip.clock = { CACurrentMediaTime() }
    }
}
