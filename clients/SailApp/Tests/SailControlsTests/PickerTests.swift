import AppKit
import Foundation
@testable import SailControls
import SailLook
import Testing

/// The picker as a person meets it, in a real window: where it hangs, what its rows draw, what the
/// keys and the pointer do, who holds the keys before and after; one of the controls.
extension ControlsTests {
    /// A field holding the keys and an anchor in a window, and a picker to open over the anchor.
    @MainActor struct PickerStage {
        let window: TestWindow
        let anchor: NSView
        let field = NSTextField(string: "")
        let picker: Picker

        init(look: Look = .light, anchor: NSView = NSView(), at: NSRect = NSRect(x: 40, y: 30, width: 80, height: 20), size: NSSize = NSSize(width: 480, height: 400), rightToLeft: Bool = false) throws {
            self.anchor = anchor
            anchor.frame = at
            anchor.userInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
            let holder = NSView(frame: NSRect(origin: .zero, size: size))
            field.frame = NSRect(x: 200, y: 4, width: 120, height: 22)
            holder.addSubview(anchor)
            holder.addSubview(field)
            window = TestWindow(contentRect: holder.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = holder
            let screen = try #require(window.screen ?? NSScreen.main).visibleFrame
            window.setFrameOrigin(NSPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2))
            window.orderFront(nil)
            window.makeFirstResponder(field)
            picker = Picker(look: look, mono: try ControlsTests.mono())
            picker.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        }

        /// The field holds the keys, itself or through its editor.
        var fieldHoldsKeys: Bool {
            KeyHolder.of(window.firstResponder) === field
        }

        /// The anchor's box on screen.
        var opener: NSRect {
            window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        }

        func shut() {
            picker.close()
            window.orderOut(nil)
        }
    }

    static let modes = [
        Picker.Item(MenuRow.Content("Asks first", detail: "default", about: "Asks before it edits a file or runs a command.", current: false)),
        Picker.Item(MenuRow.Content("Edits freely", detail: "acceptEdits", about: "Edits and deletes files without asking.", current: true)),
        Picker.Item(MenuRow.Content("Plans first", detail: "plan", about: "Reads and plans; changes nothing.", current: false)),
    ]

    static func commands(_ count: Int) -> [Picker.Item] {
        (0 ..< count).map { Picker.Item(MenuRow.Content("/command-\($0)"), head: $0 < 2 ? "Skills" : "Commands") }
    }

    static func press(_ code: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = [], in window: NSWindow) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ))
        window.firstResponder?.keyDown(with: event)
    }

    static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in view: NSView) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1
        ))
    }

    /// The picker hangs 4 pt over what opened it, its leading edge on the opener's (its trailing
    /// one right to left), on the floating box's surface, hairline and corners, its rows 4 pt in;
    /// a row is 28 pt, 52 with a line under its title; each group is under its eyebrow.
    @Test(arguments: [false, true])
    func thePickerHangsOverItsOpener(_ rightToLeft: Bool) throws {
        let stage = try PickerStage(at: NSRect(x: 360, y: 30, width: 80, height: 20), size: NSSize(width: 800, height: 400), rightToLeft: rightToLeft)
        defer { stage.shut() }
        stage.picker.open(Self.modes, from: stage.anchor, withKeys: false) { _ in }
        let box = stage.picker.popover.frame, opener = stage.opener, list = stage.picker.list
        list.layoutSubtreeIfNeeded()
        #expect(stage.picker.isOpen && stage.window.childWindows?.contains(stage.picker.popover.panel) == true)
        #expect(near(box.minY, opener.maxY + 4) && near(rightToLeft ? box.maxX : box.minX, rightToLeft ? opener.maxX : opener.minX), "the box \(box) over \(opener)")
        #expect(box.width >= Picker.least && box.width <= Picker.most && near(box.height, 3 * MenuRow.twoLine + 8), "the box is \(box.size)")
        #expect(list.rows.count == 3 && list.rows.allSatisfy { near($0.frame.height, 52) && near($0.frame.minX, 0) && near($0.frame.width, box.width - 2 * Popover.padding) })
        let ground = stage.picker.popover.ground
        #expect(near(list.frame.minX, Popover.padding) && ground.corner == Look.Corner.panel && ground.fill == NSColor(Tint(Look.light.surfacePop)).cgColor && ground.edge == NSColor(Look.light.separatorStrong).cgColor, "the popover does not draw the box its list stands in: \(ground)")
        #expect(list.rows.allSatisfy { $0.userInterfaceLayoutDirection == (rightToLeft ? .rightToLeft : .leftToRight) })
        stage.picker.open(Self.commands(3), from: stage.anchor, withKeys: false) { _ in }
        list.layoutSubtreeIfNeeded()
        #expect(list.words == ["SKILLS", "/command-0", "/command-1", "COMMANDS", "/command-2"] && list.rows.allSatisfy { near($0.frame.height, 28) })
        #expect(near(stage.picker.popover.frame.height, 3 * MenuRow.height + 2 * PickerList.head + 8) && near(stage.picker.popover.frame.width, Picker.least))
    }

    /// It never passes its window's edges, and is never taller than the room on its roomier side: past
    /// that its rows scroll, the keys bringing the highlighted one into sight.
    @Test func thePickerStaysInItsWindowAndScrolls() throws {
        let stage = try PickerStage(at: NSRect(x: 420, y: 180, width: 50, height: 20), size: NSSize(width: 480, height: 400))
        defer { stage.shut() }
        stage.picker.open(Self.commands(20), from: stage.anchor, withKeys: true, takingKeys: false) { _ in }
        let box = stage.picker.popover.frame, within = stage.window.frame.insetBy(dx: Picker.margin, dy: Picker.margin), list = stage.picker.list
        list.layoutSubtreeIfNeeded()
        #expect(near(box.maxX, within.maxX) && near(box.maxY, within.maxY) && near(box.minY, stage.opener.maxY + 4), "the box \(box) in \(within)")
        #expect(list.contentHeight + 2 * Popover.padding > box.height && list.highlighted == 0 && near(list.scroll.documentVisibleRect.minY, 0))
        for _ in 1 ..< 20 {
            stage.picker.move(1)
        }
        #expect(list.highlighted == 19 && list.scroll.documentVisibleRect.contains(list.rows[19].frame), "the last row is out of sight at \(list.scroll.documentVisibleRect)")
        stage.picker.move(1)
        #expect(list.highlighted == 0 && near(list.scroll.documentVisibleRect.minY, 0), "↓ past the last row did not go round to the first")
        stage.picker.move(-1)
        #expect(list.highlighted == 19)
        stage.anchor.frame.origin.x = 0
        stage.picker.place()
        #expect(near(stage.picker.popover.frame.minX, within.minX), "the box left the window's leading edge: \(stage.picker.popover.frame)")
    }

    /// Opened by the keys it takes them and highlights the value in force; ↑ ↓ and Tab move, Return
    /// chooses and closes, and the keys are back where they were. Escape closes and chooses nothing.
    /// Opened by the pointer it highlights nothing, and Return then chooses nothing.
    @Test func thePickersKeysMoveChooseAndGoBack() throws {
        let stage = try PickerStage()
        defer { stage.shut() }
        var chosen: [Int] = [], closed = 0
        let views = stage.window.contentView?.subviews.count
        stage.picker.onClose = { closed += 1 }
        stage.picker.open(Self.modes, from: stage.anchor, withKeys: true) { chosen.append($0) }
        let list = stage.picker.list
        #expect(stage.window.contentView?.subviews.count == views.map { $0 + 1 }, "no view of its own holds the keys")
        #expect(list.highlighted == 1 && list.rows[1].highlighted && !stage.fieldHoldsKeys, "the keys stayed in the field, or the mode in force is not highlighted")
        try Self.press(125, in: stage.window)
        #expect(list.highlighted == 2)
        try Self.press(48, "\t", in: stage.window)
        #expect(list.highlighted == 0, "Tab did not move on, round to the first row")
        try Self.press(48, "\t", .shift, in: stage.window)
        try Self.press(126, in: stage.window)
        #expect(list.highlighted == 1 && stage.picker.isOpen)
        try Self.press(36, "\r", in: stage.window)
        #expect(chosen == [1] && !stage.picker.isOpen && closed == 1 && stage.fieldHoldsKeys, "Return chose \(chosen); the keys are with \(String(describing: stage.window.firstResponder))")
        #expect(stage.window.contentView?.subviews.count == views, "closed, it left its keys view in the window")
        stage.picker.open(Self.modes, from: stage.anchor, withKeys: true) { chosen.append($0) }
        try Self.press(125, in: stage.window)
        try Self.press(0, "a", in: stage.window)
        #expect(stage.picker.isOpen && list.highlighted == 2 && !stage.fieldHoldsKeys, "a letter moved, closed or left the modes")
        try Self.press(53, in: stage.window)
        #expect(chosen == [1] && !stage.picker.isOpen && closed == 2 && stage.fieldHoldsKeys, "Escape chose, stayed open or lost the keys")
        stage.picker.open(Self.modes, from: stage.anchor, withKeys: false) { chosen.append($0) }
        #expect(list.highlighted == nil && list.rows.allSatisfy { !$0.highlighted })
        try Self.press(36, "\r", in: stage.window)
        #expect(chosen == [1] && stage.picker.isOpen, "Return with no row highlighted chose \(chosen)")
        try Self.press(125, in: stage.window)
        try Self.press(49, " ", in: stage.window)
        #expect(chosen == [1, 0] && !stage.picker.isOpen)
    }

    /// A list a field opens leaves the keys with the field; a pointer at rest where it comes up
    /// takes no row from the keys, a moved one does, and a click chooses the row under it.
    @Test func aPickerAFieldOpensLeavesItTheKeys() throws {
        let stage = try PickerStage()
        defer { stage.shut() }
        var chosen: [Int] = []
        stage.picker.open(Self.commands(4), from: stage.anchor, withKeys: true, takingKeys: false) { chosen.append($0) }
        let list = stage.picker.list
        list.layoutSubtreeIfNeeded()
        #expect(stage.picker.isOpen && stage.fieldHoldsKeys && list.highlighted == 0, "the keys left the field")
        #expect(list.rows.allSatisfy { Hover.of($0) == nil }, "a row tracks the pointer beside its list")
        list.mouseMoved(with: try Self.mouse(.mouseMoved, at: NSPoint(x: list.rows[2].bounds.midX, y: list.rows[2].bounds.midY), in: list.rows[2]))
        #expect(list.highlighted == 2 && list.rows[2].fill == Look.light.fillChosen && list.rows[0].fill == nil)
        list.mouseMoved(with: try Self.mouse(.mouseMoved, at: NSPoint(x: 2, y: 2), in: list))
        #expect(list.highlighted == 2, "the highlight left with the pointer")
        stage.picker.open(Self.commands(3), from: stage.anchor, withKeys: true, takingKeys: false) { chosen.append($0 + 10) }
        list.layoutSubtreeIfNeeded()
        try #require(list.rows.count == 3 && list.highlighted == 0 && stage.picker.isOpen, "listing again in place did not start at the first row")
        let row = list.rows[1], middle = NSPoint(x: row.bounds.midX, y: row.bounds.midY)
        row.mouseDown(with: try Self.mouse(.leftMouseDown, at: middle, in: row))
        row.mouseUp(with: try Self.mouse(.leftMouseUp, at: middle, in: row))
        #expect(chosen == [11] && !stage.picker.isOpen && stage.fieldHoldsKeys)
        row.mouseUp(with: try Self.mouse(.leftMouseUp, at: middle, in: row))
        #expect(chosen == [11], "a press let go after it closed chose again")
        stage.picker.open([], from: stage.anchor, withKeys: true, takingKeys: false) { _ in }
        #expect(!stage.picker.isOpen, "a list of nothing opened")
    }

    /// Where a list hangs is geometry alone: on its preferred side where all of it shows there,
    /// on the other where only that one shows it whole (never a cut row while a side fits it), on
    /// the roomier, as tall as the room, where neither does (the preferred when they are level),
    /// and nowhere where neither shows a row.
    @Test(arguments: [Picker.Side.over, .under])
    func aPickerHangsOnTheSideThatShowsAllOfIt(_ preferred: Picker.Side) throws {
        let other = preferred == .over ? Picker.Side.under : .over, needed = 204.0
        func hung(preferred room: Double, other otherRoom: Double) -> (side: Picker.Side, height: Double)? {
            Picker.hang(needed, preferring: preferred, over: preferred == .over ? room : otherRoom, under: preferred == .over ? otherRoom : room)
        }
        let both = try #require(hung(preferred: 300, other: 430)), mine = try #require(hung(preferred: 204, other: 120))
        #expect(both.side == preferred && both.height == needed && mine.side == preferred && mine.height == needed, "all of it fits on its own side and it hangs \(both), \(mine)")
        let whole = try #require(hung(preferred: 196, other: 430))
        #expect(whole.side == other && whole.height == needed, "seven rows fit only on the other side and it hangs \(whole)")
        let roomier = try #require(hung(preferred: 120, other: 196)), level = try #require(hung(preferred: 150, other: 150)), own = try #require(hung(preferred: 196, other: 120))
        #expect(roomier.side == other && roomier.height == 196 && level.side == preferred && level.height == 150 && own.side == preferred && own.height == 196, "neither side fits it and it hangs \(roomier), \(level), \(own)")
        let least = try #require(hung(preferred: 20, other: Picker.leastHeight))
        #expect(least.side == other && least.height == Picker.leastHeight)
        #expect(hung(preferred: Picker.leastHeight - 1, other: 20) == nil, "it hangs where no row shows")
    }

    /// However much room there is, a list shows its first ten rows at most and scrolls past that:
    /// 29 skills show ten whole rows, 4 pt over the field they were typed in, which keeps the
    /// keys; ↓ through them all keeps the highlighted one in sight, and round to the first. Six
    /// rows show all six. Listed anew it starts at its top; opened by the keys with a value in
    /// force far down, that row is in sight.
    @Test func aPickerIsNeverTallerThanTenRows() throws {
        let stage = try PickerStage(size: NSSize(width: 480, height: 600))
        defer { stage.shut() }
        func skills(_ count: Int, inForce: Int? = nil) -> [Picker.Item] {
            (0 ..< count).map { index in Picker.Item(MenuRow.Content("/skill-\(index)", current: inForce.map { $0 == index })) }
        }
        let list = stage.picker.list, sight = { list.scroll.documentVisibleRect.insetBy(dx: 0, dy: -0.5) }
        stage.picker.open(skills(29), from: stage.anchor, withKeys: true, takingKeys: false) { _ in }
        let box = stage.picker.popover.frame
        #expect(near(box.height, 10 * MenuRow.height + 2 * Popover.padding) && near(box.minY, stage.opener.maxY + Picker.gap), "29 rows hang in \(box) over \(stage.opener)")
        try #require(list.rows.count == 29)
        #expect(list.rows.filter { sight().contains($0.frame) }.count == 10 && near(list.scroll.documentVisibleRect.minY, 0) && near(list.scroll.documentVisibleRect.maxY, list.rows[9].frame.maxY), "ten whole rows do not show: \(sight())")
        #expect(stage.fieldHoldsKeys && list.highlighted == 0)
        for row in 1 ..< 29 {
            stage.picker.move(1)
            #expect(list.highlighted == row && sight().contains(list.rows[row].frame), "row \(row) is highlighted out of sight: \(list.rows[row].frame) in \(sight())")
        }
        #expect(near(list.scroll.documentVisibleRect.maxY, list.contentHeight) && near(list.scroll.documentVisibleRect.minY, list.rows[19].frame.minY) && stage.fieldHoldsKeys, "at its foot it does not show its last ten rows whole: \(sight())")
        stage.picker.move(1)
        #expect(list.highlighted == 0 && near(list.scroll.documentVisibleRect.minY, 0), "↓ past the last row did not go round to the first")
        stage.picker.move(-1)
        stage.picker.open(skills(28), from: stage.anchor, withKeys: true, takingKeys: false) { _ in }
        #expect(list.highlighted == 0 && near(list.scroll.documentVisibleRect.minY, 0), "listed anew it starts \(list.scroll.documentVisibleRect.minY) pt down")
        stage.picker.open(skills(6), from: stage.anchor, withKeys: true, takingKeys: false) { _ in }
        #expect(near(stage.picker.popover.frame.height, 6 * MenuRow.height + 2 * Popover.padding) && list.rows.allSatisfy { sight().contains($0.frame) }, "six rows hang in \(stage.picker.popover.frame)")
        stage.picker.close()
        stage.picker.open(skills(29, inForce: 20), from: stage.anchor, withKeys: true) { _ in }
        #expect(list.highlighted == 20 && sight().contains(list.rows[20].frame) && near(stage.picker.popover.frame.height, 10 * MenuRow.height + 2 * Popover.padding), "the row in force opens out of sight: \(list.rows[20].frame) in \(sight())")
        stage.picker.close()
        stage.picker.open(skills(29, inForce: 20), from: stage.anchor, withKeys: false) { _ in }
        #expect(list.highlighted == nil && near(list.scroll.documentVisibleRect.minY, 0), "opened by the pointer it starts \(list.scroll.documentVisibleRect.minY) pt down")
    }

    /// The ten rows are rows of choices, whatever their height, and what stands over them is
    /// added: at rest a list ends on its tenth row's foot, under two eyebrows or with a line
    /// under each title, never part way down a row.
    @Test func aPickerAtRestEndsOnItsTenthRowsFoot() throws {
        let stage = try PickerStage(size: NSSize(width: 480, height: 600))
        defer { stage.shut() }
        let list = stage.picker.list
        stage.picker.open(Self.commands(29), from: stage.anchor, withKeys: true, takingKeys: false) { _ in }
        try #require(list.rows.count == 29)
        let shown = list.scroll.documentVisibleRect
        #expect(near(stage.picker.popover.frame.height, 2 * PickerList.head + 10 * MenuRow.height + 2 * Popover.padding) && near(shown.minY, 0) && near(shown.maxY, list.rows[9].frame.maxY), "under its eyebrows it shows \(shown), its tenth row at \(list.rows[9].frame)")
        let twoLine = (0 ..< 12).map { Picker.Item(MenuRow.Content("Mode \($0)", about: "What it does.")) }
        stage.picker.open(twoLine, from: stage.anchor, withKeys: true, takingKeys: false) { _ in }
        try #require(list.rows.count == 12)
        let lines = list.scroll.documentVisibleRect
        #expect(near(stage.picker.popover.frame.height, 10 * MenuRow.twoLine + 2 * Popover.padding) && near(lines.maxY, list.rows[9].frame.maxY), "ten two-line rows show \(lines), the tenth at \(list.rows[9].frame)")
    }

    /// The ten rows are what a side has to show: with less room over its opener and room for
    /// them under it, a long list hangs under, ten rows tall.
    @Test func aLongPickerHangsWhereItsTenRowsShow() throws {
        let stage = try PickerStage(at: NSRect(x: 40, y: 380, width: 80, height: 20), size: NSSize(width: 480, height: 600))
        defer { stage.shut() }
        stage.picker.open(Self.commands(29), from: stage.anchor, withKeys: false) { _ in }
        let box = stage.picker.popover.frame
        #expect(near(box.maxY, stage.opener.minY - Picker.gap) && near(box.height, 2 * PickerList.head + 10 * MenuRow.height + 2 * Popover.padding), "the box \(box) is not ten rows under \(stage.opener)")
    }

    /// In a list that stays on its page the value in force is the place: on the chosen fill, its
    /// tile and check in ink, whatever the pointer is over. Another row under the pointer is on
    /// the hover fill, its tile quiet and with no check. By pixels the two differ from each other
    /// and from a row at rest, in both looks.
    @Test(arguments: [Look.light, .dark])
    func aStandingRowInForceIsOnTheChosenFillAndThePointersOnTheHoverFill(_ look: Look) throws {
        let ground = NSColor(Tint(look.surfacePop)), scale = 2.0
        func kind(current: Bool, highlighted: Bool) throws -> MenuRow {
            let row = try Self.row(MenuRow.Content("Pi", lead: .monogram("pi"), about: "Your Pi account", current: current), look: look)
            row.standing = true
            row.highlighted = highlighted
            return row
        }
        let rest = try kind(current: false, highlighted: false), pointed = try kind(current: false, highlighted: true)
        let chosen = try kind(current: true, highlighted: false), both = try kind(current: true, highlighted: true)
        #expect(rest.fill == nil && pointed.fill == look.fillHover && chosen.fill == look.fillChosen && both.fill == look.fillChosen)
        #expect(pointed.checkInk == nil && chosen.checkInk == look.text && pointed.tilePaint == TilePaint(look: look) && chosen.tilePaint == TilePaint(look: look, chosen: true))
        #expect(chosen.drawnMarks == [.chosenTile] && pointed.drawnMarks != chosen.drawnMarks && rest.drawnMarks.isEmpty)
        let drawn = [rest, pointed, chosen].map { Self.colour($0, on: ground, at: NSPoint(x: 250, y: 45), scale: scale) }
        let bare = Self.swatch(ground, [], scale: scale), hover = Self.swatch(ground, [NSColor(look.fillHover)], scale: scale), place = Self.swatch(ground, [NSColor(look.fillChosen)], scale: scale)
        #expect(Self.tells(drawn[0], bare, from: hover) && Self.tells(drawn[1], hover, from: place) && Self.tells(drawn[2], place, from: hover), "at rest \(drawn[0]), under the pointer \(drawn[1]), in force \(drawn[2]); bare \(bare), hover \(hover), chosen \(place)")
        let menu = try Self.row(MenuRow.Content("Pi", lead: .monogram("pi"), about: "Your Pi account", current: false), look: look)
        menu.highlighted = true
        #expect(menu.fill == look.fillChosen && menu.tilePaint == TilePaint(look: look, chosen: true), "a menu's highlight is no longer the chosen fill")
    }

    /// With no room for all of it on either side it opens on the roomier; with no room for a row
    /// on either it does not open, and one open closes as its room goes.
    @Test func thePickerOpensWhereARowShows() throws {
        let stage = try PickerStage(at: NSRect(x: 40, y: 150, width: 80, height: 20), size: NSSize(width: 480, height: 190))
        defer { stage.shut() }
        stage.picker.open(Self.commands(20), from: stage.anchor, withKeys: false) { _ in }
        let box = stage.picker.popover.frame, within = stage.window.frame.insetBy(dx: Picker.margin, dy: Picker.margin)
        #expect(stage.picker.isOpen && near(box.maxY, stage.opener.minY - Picker.gap) && near(box.minY, within.minY), "the box \(box) is not under its opener \(stage.opener) in \(within)")
        stage.anchor.frame = NSRect(x: 40, y: 40, width: 80, height: 110)
        stage.picker.place()
        #expect(!stage.picker.isOpen, "it stayed open with no room for a row")
        stage.picker.open(Self.commands(20), from: stage.anchor, withKeys: false) { _ in }
        #expect(!stage.picker.isOpen && stage.picker.anchor == nil, "it opened with no room for a row")
        stage.anchor.frame = NSRect(x: 40, y: 70, width: 80, height: 20)
        stage.picker.open(Self.commands(20), from: stage.anchor, withKeys: false) { _ in }
        #expect(stage.picker.isOpen && near(stage.picker.popover.frame.minY, stage.opener.maxY + Picker.gap) && near(stage.picker.popover.frame.maxY, within.maxY), "the box \(stage.picker.popover.frame) is not over its opener, where there is more room")
    }

    /// One picker serves every opener: opened over another, it leaves the first without telling
    /// of a close. A button that opened it is shown pressed while it is open. A click outside it,
    /// its window giving up the keys or the opener pressed again closes it; a click on the opener
    /// is the opener's own.
    @Test func onePickerServesEveryOpenerAndClosesOnAClickElsewhere() throws {
        let button = SailButton("Asks first", kind: .quiet, size: .small, popUp: true, look: .light, target: nil, action: nil)
        let stage = try PickerStage(anchor: button)
        defer { stage.shut() }
        var closed = 0
        stage.picker.onClose = { closed += 1 }
        stage.picker.open(Self.modes, from: button, withKeys: false) { _ in }
        #expect(button.held && stage.picker.anchor === button)
        stage.picker.open(Self.commands(3), from: stage.field, withKeys: true, takingKeys: false) { _ in }
        #expect(!button.held && stage.picker.anchor === stage.field && stage.picker.isOpen && closed == 0 && stage.picker.list.words.first == "SKILLS")
        #expect(stage.fieldHoldsKeys, "the keys did not come back from the first list")
        stage.picker.popover.clickedAnywhere(try Self.mouse(.leftMouseDown, at: NSPoint(x: 4, y: 4), in: stage.field))
        #expect(stage.picker.isOpen, "a click on the opener closed it")
        stage.picker.popover.clickedAnywhere(try Self.mouse(.leftMouseDown, at: NSPoint(x: 2, y: 2), in: try #require(stage.window.contentView)))
        #expect(!stage.picker.isOpen && closed == 1 && stage.picker.anchor == nil, "a click outside left it open")
        stage.picker.open(Self.modes, from: button, withKeys: false) { _ in }
        NotificationCenter.default.post(name: stage.picker.popover.keysLeft, object: stage.window)
        #expect(!stage.picker.isOpen && !button.held && closed == 2, "the window giving up the keys left it open")
    }

    /// A floating box going away (its fade out under way, still shown) takes no click and swallows none: a click made at once after
    /// a menu's choice reaches what it is on. Opened again, it takes clicks and swallows its dismissing one as before.
    @Test func aBoxGoingAwayTakesNoClick() throws {
        let stage = try PickerStage()
        defer { stage.shut() }
        let popover = stage.picker.popover
        popover.swallowsDismissingClick = true
        stage.picker.open(Self.modes, from: stage.anchor, withKeys: false) { _ in }
        popover.leaving()
        let outside = try Self.mouse(.leftMouseDown, at: NSPoint(x: 2, y: 2), in: try #require(stage.window.contentView))
        #expect(!popover.swallows(outside), "a click elsewhere stopped at a box going away")
        #expect(popover.panel.ignoresMouseEvents, "a box going away still takes clicks")
        #expect(stage.picker.isOpen, "the click was taken as the box's to dismiss")
        stage.picker.close()
        stage.picker.open(Self.modes, from: stage.anchor, withKeys: false) { _ in }
        #expect(!popover.panel.ignoresMouseEvents, "opened again, it takes no click")
        #expect(popover.swallows(outside) && !stage.picker.isOpen, "opened again, a click elsewhere does not dismiss it and stop")
    }

    /// A row under the pointer or the keys sits on the neutral chosen fill and the value in force
    /// shows an ink check at its end, in both looks: no accent pixel anywhere in the list.
    @Test(arguments: [Look.light, .dark])
    func aPickersHighlightIsNeutralAndItsCheckIsInk(_ look: Look) throws {
        let stage = try PickerStage(look: look)
        defer { stage.shut() }
        stage.picker.open(Self.modes, from: stage.anchor, withKeys: true) { _ in }
        let list = stage.picker.list, scale = 2.0
        list.layoutSubtreeIfNeeded()
        let current = list.rows[1], other = list.rows[0]
        #expect(current.highlighted && current.fill == look.fillChosen && current.drawnMarks == [.chosenTile] && other.fill == nil && other.drawnMarks.isEmpty)
        #expect(current.checkInk == look.text && other.checkInk == nil && list.rows[2].checkInk == nil)
        let backdrop = Backdrop(NSColor(Tint(look.surfacePop)), holding: list), whole = NSRect(origin: .zero, size: list.frame.size)
        let accented = try RowsTests.accented(backdrop, in: whole, besides: NSRect.zero, scale: scale)
        #expect(accented == 0, "\(accented) accent pixels in the picker")
        let bare = backdrop.colour(at: NSPoint(x: other.frame.minX + 3, y: other.frame.midY), scale: scale)
        let chosen = Self.swatch(NSColor(Tint(look.surfacePop)), [NSColor(look.fillChosen)], scale: scale)
        let lit = backdrop.colour(at: NSPoint(x: current.frame.minX + 3, y: current.frame.midY), scale: scale)
        #expect(Self.tells(lit, chosen, from: bare), "the highlighted row is \(lit), the chosen fill \(chosen), the bare row \(bare)")
        func marked(_ row: MenuRow, on ground: [Double]) throws -> Int {
            let image = try #require(backdrop.drawn(scale: scale)), end = Double(row.frame.maxX) - MenuRow.leading
            var found = 0
            for x in Int((end - MenuRow.check) * scale) ..< Int(end * scale) {
                for y in Int((Double(row.frame.minY) + MenuRow.titleMiddle - MenuRow.check / 2) * scale) ..< Int((Double(row.frame.minY) + MenuRow.titleMiddle + MenuRow.check / 2) * scale) {
                    guard let colour = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if ![colour.redComponent, colour.greenComponent, colour.blueComponent].map({ (Double($0) * 255).rounded() }).near(ground) { found += 1 }
                }
            }
            return found
        }
        let checked = try marked(current, on: chosen), unchecked = try marked(other, on: bare)
        #expect(checked > 0 && unchecked == 0, "the check: \(checked) pixels on the mode in force, \(unchecked) on another")
        list.look = look == .light ? .dark : .light
        #expect(current.look == list.look && current.fill == list.look.fillChosen, "a change of look made the rows again or left them")
    }

    /// A menu row's words: its title, a quiet word and its key in a cap at its end, the line under
    /// its title; its width shows them all, and it says no more than it was given.
    @Test func aMenuRowFitsItsWords() throws {
        let mono = try Self.mono()
        let plain = MenuRow(MenuRow.Content("Account"), look: .light, mono: mono), keyed = MenuRow(MenuRow.Content("Account", key: ","), look: .light, mono: mono)
        let mode = MenuRow(MenuRow.Content("Edits freely", detail: "acceptEdits", about: "Edits and deletes files without asking.", current: true), look: .light, mono: mono)
        #expect(plain.height == 28 && keyed.height == 28 && mode.height == 52 && MenuRow.height == 28 && MenuRow.twoLine == 52)
        #expect(keyed.fittingWidth > plain.fittingWidth && plain.fittingWidth > 2 * MenuRow.leading)
        let titled = MenuRow(MenuRow.Content("Edits freely", detail: "acceptEdits", current: true), look: .light, mono: mono)
        #expect(mode.fittingWidth > titled.fittingWidth, "the line under the title is cut at the title's width")
        #expect(titled.fittingWidth > MenuRow(MenuRow.Content("Edits freely", detail: "acceptEdits"), look: .light, mono: mono).fittingWidth, "no room is kept for the check")
        #expect(plain.accessibilityLabel() == "Account" && plain.accessibilityRole() == .menuItem)
    }

    /// The most opaque pixel `row` draws in `band`, 0 to 1, and how many of its pixels there are red.
    static func ink(of row: MenuRow, in band: NSRect) throws -> (most: Double, red: Int) {
        let image = try #require(row.bitmapImageRepForCachingDisplay(in: row.bounds))
        row.cacheDisplay(in: row.bounds, to: image)
        let scale = Double(image.pixelsWide) / Double(row.bounds.width)
        var most = 0.0, red = 0
        for x in Int(Double(band.minX) * scale) ..< Int(Double(band.maxX) * scale) {
            for y in Int(Double(band.minY) * scale) ..< Int(Double(band.maxY) * scale) {
                guard let pixel = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                most = max(most, Double(pixel.alphaComponent))
                if pixel.alphaComponent > 0.3, pixel.redComponent - pixel.greenComponent > 0.25 { red += 1 }
            }
        }
        return (most, red)
    }

    static func row(_ content: MenuRow.Content, look: Look = .light, width: Double = 320) throws -> MenuRow {
        let row = MenuRow(content, look: look, mono: try Self.mono())
        row.frame = NSRect(x: 0, y: 0, width: width, height: row.height)
        return row
    }

    /// A two-line row leads with its tile, 28 pt square at the row's leading inset and its middle,
    /// its words after it (a one-line row's tile is the list tile's 20); the tile is in ink while
    /// the row is highlighted or the value in force, quiet at rest. Highlighted, the row is on the
    /// chosen fill in a control's corners: its corner bare, its middle filled.
    @Test func aRowLeadsWithItsTileInInkWhileHighlightedOrInForce() throws {
        let look = Look.light
        let rest = try Self.row(MenuRow.Content("Claude Code", lead: .monogram("cc"), about: "Your Claude account", current: false))
        let inForce = try Self.row(MenuRow.Content("Shell", lead: .icon(.terminal), about: "A terminal in dock, no agent", current: true))
        let box = try #require(rest.leadBox)
        #expect(box == NSRect(x: MenuRow.leading, y: (MenuRow.twoLine - MenuRow.tile) / 2, width: MenuRow.tile, height: MenuRow.tile) && MenuRow.tile == 28)
        #expect(try Self.row(MenuRow.Content("Rename", lead: .icon(.terminal))).leadBox?.size == NSSize(width: TilePaint.side, height: TilePaint.side))
        #expect(try Self.row(MenuRow.Content("Rename")).leadBox == nil)
        #expect(rest.tilePaint == TilePaint(look: look) && inForce.tilePaint == TilePaint(look: look, chosen: true))
        let plain = try Self.row(MenuRow.Content("Claude Code", about: "Your Claude account", current: false))
        #expect(rest.fittingWidth == plain.fittingWidth + MenuRow.tile + Look.Space.s, "the tile takes \(rest.fittingWidth - plain.fittingWidth) pt of the row")
        let tile = NSRect(x: box.minX, y: box.minY, width: box.width, height: box.height), words = NSRect(x: box.maxX + Look.Space.s, y: 8, width: 120, height: 18)
        #expect(try Self.ink(of: rest, in: tile).most > 0.2 && Self.ink(of: rest, in: NSRect(x: box.maxX + 1, y: 0, width: Look.Space.s - 2, height: MenuRow.twoLine)).most == 0, "the tile is not drawn in its box, or the words run into it")
        #expect(try Self.ink(of: rest, in: words).most > 0.5 && Self.ink(of: plain, in: NSRect(x: MenuRow.leading, y: 8, width: 120, height: 18)).most > 0.5)
        #expect(rest.fill == nil)
        rest.highlighted = true
        #expect(rest.fill == look.fillChosen && rest.tilePaint == TilePaint(look: look, chosen: true), "under the pointer the tile stayed quiet")
        let corner = try Self.ink(of: rest, in: NSRect(x: 0, y: 0, width: 1, height: 1)).most, middle = try Self.ink(of: rest, in: NSRect(x: 250, y: 25, width: 2, height: 2)).most
        #expect(corner == 0 && middle > 0, "the highlight's corner is \(corner) opaque, its middle \(middle)")
        rest.highlighted = false
        rest.userInterfaceLayoutDirection = .rightToLeft
        #expect(try Self.ink(of: rest, in: NSRect(x: 320 - box.maxX, y: box.minY, width: box.width, height: box.height)).most > 0.2 && Self.ink(of: rest, in: NSRect(x: 320 - box.maxX - Look.Space.s + 1, y: 0, width: Look.Space.s - 2, height: MenuRow.twoLine)).most == 0)
    }

    /// A row that does nothing now is dimmed by the one dim, its tile and title with it, and the
    /// line under its title, which says why, is not; it is still chosen by a click, to read that.
    @Test func aRowThatDoesNothingIsDimmedButForItsWhy() throws {
        let why = "Not installed in harbor"
        var content = MenuRow.Content("OpenCode", lead: .monogram("oc"), about: why, current: false)
        let plain = try Self.row(content)
        content.dimmed = true
        let dimmed = try Self.row(content)
        #expect(plain.strength == 1 && dimmed.strength == Look.dim && Look.dim == 0.45)
        let from = MenuRow.leading + MenuRow.tile + Look.Space.s
        let title = NSRect(x: from, y: 8, width: 120, height: 18), about = NSRect(x: from, y: MenuRow.aboutTop, width: 200, height: MenuRow.aboutHeight)
        let full = try Self.ink(of: plain, in: title).most, aboutFull = try Self.ink(of: plain, in: about).most
        for row in [dimmed] {
            let faint = try Self.ink(of: row, in: title).most, said = try Self.ink(of: row, in: about).most
            #expect(faint > 0.1 && faint < full * 0.6, "a dimmed title is \(faint) opaque, a plain one \(full)")
            #expect(abs(said - aboutFull) < 0.02 && said > 0.3, "the why is \(said) opaque, a plain row's line \(aboutFull)")
        }
        var chosen: [String] = []
        for (name, row) in [("plain", plain), ("dimmed", dimmed)] {
            row.onChoose = { chosen.append(name) }
            let middle = NSPoint(x: 100, y: 20)
            row.mouseDown(with: try Self.mouse(.leftMouseDown, at: middle, in: row))
            row.mouseUp(with: try Self.mouse(.leftMouseUp, at: middle, in: row))
        }
        #expect(chosen == ["plain", "dimmed"], "the clicks chose \(chosen)")
    }

    /// A group apart stands under a divider: a hairline in the separator's ink across the list,
    /// in the middle of 9 pt between the rows; the first row has none over it unless something
    /// stands over the rows.
    @Test(arguments: [Look.light, .dark])
    func aGroupApartStandsUnderADivider(_ look: Look) throws {
        let stage = try PickerStage(look: look)
        defer { stage.shut() }
        let items = [Picker.Item(MenuRow.Content("Rename"), divided: true), Picker.Item(MenuRow.Content("Copy Name")), Picker.Item(MenuRow.Content("Delete"), divided: true)]
        stage.picker.open(items, from: stage.anchor, withKeys: false) { _ in }
        let list = stage.picker.list, scale = 2.0
        list.layoutSubtreeIfNeeded()
        #expect(list.rows.map { Double($0.frame.minY) } == [0, 28, 56 + PickerList.divider] && PickerList.divider == 9)
        #expect(list.dividers == [56 + (PickerList.divider - Look.hairline) / 2] && list.contentHeight == 84 + PickerList.divider)
        let ground = NSColor(Tint(look.surfacePop)), backdrop = Backdrop(ground, holding: list)
        let line = backdrop.colour(at: NSPoint(x: 100, y: list.dividers[0] + 0.5), scale: scale), bare = backdrop.colour(at: NSPoint(x: 100, y: list.dividers[0] - 2), scale: scale)
        #expect(Self.tells(line, Self.swatch(ground, [NSColor(look.separator)], scale: scale), from: bare), "the divider is \(line), the surface \(bare)")
        let edge = backdrop.colour(at: NSPoint(x: 1, y: list.dividers[0] + 0.5), scale: scale)
        #expect(edge.near(line), "the divider stops short of the list's edge")
        let top = try Self.row(MenuRow.Content("Who it is for"))
        let under = PickerList(look: look, mono: try Self.mono())
        under.top = top
        under.show(items, highlightingOne: false)
        #expect(under.dividers.first == top.fittingSize.height + (PickerList.divider - Look.hairline) / 2 && under.dividers.count == 2, "what stands over the rows has no divider under it")
    }

    /// A control among the rows fills the list's width in equal segments, under a divider and its
    /// eyebrow; ↑ ↓ and Tab stop at each row and at the control in its place, round and round;
    /// ← → step the control while the keys are on it and do nothing on a row, mirrored right to left.
    @Test(arguments: [false, true])
    func aControlAmongTheRowsFillsTheWidthAndTheKeysStopAtIt(_ rightToLeft: Bool) throws {
        let stage = try PickerStage(rightToLeft: rightToLeft)
        defer { stage.shut() }
        let choices = ["Light", "Dark", "Auto"]
        let segments = Segments(choices, chosen: "Dark", height: ButtonSize.small.height, style: .menu, look: .light) { $0 }
        var stepped: [String] = []
        segments.onChoose = {
            segments.chosen = $0
            stepped.append($0)
        }
        stage.picker.width = 260
        stage.picker.list.control = PickerList.Control(segments, head: "Appearance", before: 2)
        let items = ["Account", "Keys", "Sign out"].map { Picker.Item(MenuRow.Content($0), divided: $0 == "Sign out") }
        stage.picker.open(items, from: stage.anchor, withKeys: false) { _ in }
        let list = stage.picker.list
        list.layoutSubtreeIfNeeded()
        segments.layoutSubtreeIfNeeded()
        let inside = 260 - 2 * Popover.padding
        #expect(PickerList.inset == 8 && Double(list.bounds.width) == inside && Double(segments.frame.width) == inside - 2 * MenuRow.leading && Double(segments.frame.minX) == MenuRow.leading, "the control is \(segments.frame) in a list \(inside) wide")
        let widths = segments.rects.map { Double($0.width) }
        #expect(widths.count == 3 && widths.allSatisfy { abs($0 - (inside - 2 * MenuRow.leading - 2 * Segments<String>.pad) / 3) < 0.01 }, "its segments are \(widths)")
        #expect(list.dividers.count == 2 && Double(segments.frame.minY) == 56 + PickerList.divider + PickerList.head && Double(list.rows[2].frame.minY) == Double(segments.frame.maxY) + PickerList.inset + PickerList.divider)
        #expect(list.highlighted == nil && !segments.highlighted)
        var walked: [Int?] = []
        for _ in 0 ..< 5 {
            try Self.press(125, in: stage.window)
            walked.append(list.highlighted)
        }
        #expect(walked == [0, 1, 3, 2, 0], "↓ stopped at \(walked)")
        try Self.press(124, in: stage.window)
        #expect(stepped.isEmpty, "→ on a row stepped the control")
        try Self.press(126, in: stage.window)
        try Self.press(48, "\t", .shift, in: stage.window)
        #expect(list.highlighted == 3 && segments.highlighted && list.rows.allSatisfy { !$0.highlighted })
        try Self.press(124, in: stage.window)
        try Self.press(123, in: stage.window)
        try Self.press(123, in: stage.window)
        #expect(stepped == (rightToLeft ? ["Light", "Dark", "Auto"] : ["Auto", "Dark", "Light"]), "→ ← ← chose \(stepped)")
        #expect(stage.picker.isOpen, "stepping the control closed its menu")
    }
}
