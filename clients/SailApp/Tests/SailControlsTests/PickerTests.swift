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
        #expect(list.rows.count == 3 && list.rows.allSatisfy { near($0.frame.height, 52) && near($0.frame.minX, 4) && near($0.frame.width, box.width - 8) })
        #expect(list.layer.map { Double($0.cornerRadius) } == Look.Corner.panel && list.layer.map { Double($0.borderWidth) } == Look.hairline)
        #expect(list.layer?.backgroundColor == NSColor(Tint(Look.light.surfacePop)).cgColor && list.layer?.borderColor == NSColor(Look.light.separatorStrong).cgColor)
        #expect(list.rows.allSatisfy { $0.userInterfaceLayoutDirection == (rightToLeft ? .rightToLeft : .leftToRight) })
        stage.picker.open(Self.commands(3), from: stage.anchor, withKeys: false) { _ in }
        list.layoutSubtreeIfNeeded()
        #expect(list.words == ["SKILLS", "/command-0", "/command-1", "COMMANDS", "/command-2"] && list.rows.allSatisfy { near($0.frame.height, 28) })
        #expect(near(stage.picker.popover.frame.height, 3 * MenuRow.height + 2 * PickerList.head + 8) && near(stage.picker.popover.frame.width, Picker.least))
    }

    /// It never passes its window's edges, and is never taller than the room over its opener: past
    /// that its rows scroll, the keys bringing the highlighted one into sight.
    @Test func thePickerStaysInItsWindowAndScrolls() throws {
        let stage = try PickerStage(at: NSRect(x: 420, y: 200, width: 50, height: 20), size: NSSize(width: 480, height: 400))
        defer { stage.shut() }
        stage.picker.open(Self.commands(20), from: stage.anchor, withKeys: true, takingKeys: false) { _ in }
        let box = stage.picker.popover.frame, within = stage.window.frame.insetBy(dx: Picker.margin, dy: Picker.margin), list = stage.picker.list
        list.layoutSubtreeIfNeeded()
        #expect(near(box.maxX, within.maxX) && near(box.maxY, within.maxY) && near(box.minY, stage.opener.maxY + 4), "the box \(box) in \(within)")
        #expect(list.contentHeight > box.height && list.highlighted == 0 && near(list.scroll.documentVisibleRect.minY, 0))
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

    /// With no room for a row over its opener it opens under it; with none on either side it does
    /// not open, and one open closes as its room goes.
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
        stage.anchor.frame = NSRect(x: 40, y: 100, width: 80, height: 20)
        stage.picker.open(Self.commands(20), from: stage.anchor, withKeys: false) { _ in }
        #expect(stage.picker.isOpen && near(stage.picker.popover.frame.minY, stage.opener.maxY + Picker.gap) && near(stage.picker.popover.frame.height, Picker.leastHeight + 22), "the box \(stage.picker.popover.frame) is not over its opener")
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
}
