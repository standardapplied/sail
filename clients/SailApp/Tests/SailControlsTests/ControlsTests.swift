import AppKit
import Foundation
import SailKitTestSupport
@testable import SailControls
import SailLook
import SailRenderer
import Testing

/// Each control as AppKit draws it, at 1x and 2x, against swatches AppKit composes the same way:
/// fills, edges on pixel boundaries, a button's halo outside its box, the field's caret and
/// selection, the state squares; and how each behaves: in flight, focus, VoiceOver, Reduce Motion.
@MainActor @Suite(.serialized) struct ControlsTests {
    init() {
        ExitWatch.install()
    }

    static let fonts = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fonts")

    static func mono() throws -> LabelFont {
        try LabelFont(directory: fonts)
    }

    /// A menu hung from a button's trailing corner (the bar's ⋯, the strip's count): its edge 4 pt
    /// under the box (so its first item 9 pt under it, the system menu's own 5 pt of padding between), its trailing edge on the box's, both directions, the button's halo room left
    /// out.
    @Test func aMenuFromTheTrailingCornerEndsWhereTheBoxDoes() {
        let more = SailButton(icon: .more, label: "More", size: .small, look: .light, target: nil, action: nil)
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        more.frame = NSRect(x: 120, y: 40, width: 34, height: 34)
        holder.addSubview(more)
        let box = more.alignmentRect(forFrame: more.frame), top = Double(box.minY) - 9
        #expect(more.alignmentRectInsets.left > 0, "the button keeps no halo room, so the insets go untested")
        for (direction, edge) in [(NSUserInterfaceLayoutDirection.leftToRight, Double(box.maxX) - 88), (.rightToLeft, Double(box.minX) + 88)] {
            more.userInterfaceLayoutDirection = direction
            let at = more.convert(MenuOpener.trailingCorner(under: more, menuWidth: 88), to: holder)
            #expect(near(at, NSPoint(x: edge, y: top)), "\(direction == .rightToLeft ? "right to left" : "left to right"): an 88 pt menu goes at \(at), not \(edge) under the box \(box)")
        }
    }

    /// The controls' Medium face is apart from the terminal's: without it a terminal's fonts still
    /// load, and only the labels' face is missing.
    @Test func aMissingMediumNeverStopsATerminal() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-fonts-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for file in TerminalFonts.files.values {
            try FileManager.default.copyItem(at: Self.fonts.appending(path: file), to: folder.appending(path: file))
        }
        #expect((try? TerminalFonts(directory: folder)) != nil, "the terminal's fonts need the controls' Medium")
        #expect((try? LabelFont(directory: folder)) == nil, "the labels' faces were read without their Medium")
        #expect((try? LabelFont(directory: Self.fonts)) != nil)
    }

    static func entered() throws -> NSEvent {
        try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ))
    }

    static func sized(_ button: SailButton) -> SailButton {
        let size = button.intrinsicContentSize
        button.frame = NSRect(x: 0, y: 0, width: size.width + 2 * Look.controlRoom, height: size.height + 2 * Look.controlRoom)
        return button
    }

    /// The colour at `point` (points from the top left of `view`'s first subview's frame) when
    /// `view` is drawn on `base` by AppKit at `scale`.
    static func colour(_ view: NSView, on base: NSColor, at point: NSPoint, scale: Double) -> [Double] {
        let backdrop = Backdrop(base, holding: view)
        return backdrop.colour(at: point, scale: scale)
    }

    /// `found` is `right` and not `wrong`, and the two differ: a test of a colour that could not
    /// tell the right one from a wrong one proves nothing.
    static func tells(_ found: [Double], _ right: [Double], from wrong: [Double]) -> Bool {
        found.near(right) && !found.near(wrong) && !right.near(wrong)
    }

    static func swatch(_ base: NSColor, _ layers: [NSColor], opacity: Double = 1, scale: Double) -> [Double] {
        Swatch(base, layers, opacity: opacity).colour(at: NSPoint(x: 2, y: 2), scale: scale)
    }

    // MARK: Button

    static func state(_ button: SailButton, _ name: String) throws {
        switch name {
        case "hovered": Hover.put(over: button, true)
        case "pressed":
            Hover.put(over: button, true)
            button.highlight(true)
        case "disabled": button.isEnabled = false
        default: break
        }
    }

    /// Fill and edge of every kind at rest, hovered, pressed and disabled: the fill inside the
    /// box, the edge on its first pixel column and only there, at 1x and 2x, in both looks.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func eachKindFillsAndEdgesItsBox(_ name: String, _ look: Look) throws {
        let canvas = NSColor(Tint(look.canvas))
        for kind in ButtonKind.allCases {
            for state in ["rest", "hovered", "pressed", "disabled"] {
                for scale in [1.0, 2.0] {
                    let button = Self.sized(SailButton("Open", kind: kind, look: look, target: nil, action: nil))
                    try Self.state(button, state)
                    let paint = button.paint
                    let box = button.box
                    let fills = [paint.fill].compactMap { $0 }.map { NSColor($0) }
                    let edged = fills + [paint.edge].compactMap { $0 }.map { NSColor($0) }
                    let inside = Self.colour(button, on: canvas, at: NSPoint(x: box.minX + 1.5, y: box.midY), scale: scale)
                    let edge = Self.colour(button, on: canvas, at: NSPoint(x: box.minX + 0.5, y: box.midY), scale: scale)
                    let inked = Self.swatch(canvas, fills + [NSColor(paint.label)], opacity: paint.opacity, scale: scale)
                    let unedged = paint.edge == nil ? fills + [NSColor(paint.label)] : fills
                    #expect(Self.tells(inside, Self.swatch(canvas, fills, opacity: paint.opacity, scale: scale), from: inked), "\(name) \(kind) \(state) at \(scale)x: the fill is \(inside)")
                    #expect(Self.tells(edge, Self.swatch(canvas, edged, opacity: paint.opacity, scale: scale), from: Self.swatch(canvas, unedged, opacity: paint.opacity, scale: scale)),
                            "\(name) \(kind) \(state) at \(scale)x: the edge is \(edge)")
                }
            }
        }
    }

    /// A button's label is its size's style, in semibold where its paint is strong (the primary and
    /// the destructive) and regular everywhere else: the weights of `label-strong` and `label`.
    @Test func aButtonsLabelIsItsSizesStyleAtItsPaintsWeight() {
        func font(_ kind: ButtonKind, _ size: ButtonSize) -> NSFont {
            SailButton("Open", kind: kind, size: size, look: .light, target: nil, action: nil).labelFont
        }
        for kind in ButtonKind.allCases {
            #expect(font(kind, .regular) == NSFont.interface(.label), "\(kind) is not the label at 500")
        }
        #expect(font(.primary, .small) == NSFont.interface(.small.weighted(.medium)) && font(.secondary, .large) == NSFont.interface(.body.weighted(.medium)))
    }

    /// R2-8: a default that is not primary, a destructive sheet's Cancel, is drawn focused with no
    /// keyboard focus, as Full Keyboard Access off leaves it: the halo shows which button Return
    /// presses. A primary default is not, its fill says it, and neither is any button in a window not key.
    @Test func aDefaultNotPrimaryIsDrawnFocused() {
        for (kind, drawn) in [(ButtonKind.secondary, true), (.primary, false)] {
            let button = Self.sized(SailButton("Cancel", kind: kind, look: .light, target: nil, action: nil))
            let (window, _) = Self.window(holding: button, on: .white)
            defer { window.orderOut(nil) }
            #expect(!button.drawnState.focused, "\(kind) drawn focused before it was the default")
            button.isDefault = true
            #expect(button.drawnState.focused == drawn, "\(kind) as the default drawn focused: \(button.drawnState.focused)")
            window.key = false
            #expect(!button.drawnState.focused, "\(kind) drawn focused in a window not key")
        }
    }

    /// Focus: on the chrome (so the canvas gap differs from what is under it), the gap on the box's
    /// first point out, the halo on the next three and nothing on the fifth; gone when the focus goes,
    /// and never in a window that is not key.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aFocusedButtonHasTheGapAndTheHaloOutsideItsBox(_ name: String, _ look: Look) throws {
        let surface = NSColor(Tint(look.chrome))
        for kind in [ButtonKind.primary, .secondary, .quiet] {
            for scale in [1.0, 2.0] {
                let button = Self.sized(SailButton("Open", kind: kind, look: look, target: nil, action: nil))
                let holder = NSView(frame: button.frame.insetBy(dx: -4, dy: -4))
                holder.addSubview(button)
                button.setFrameOrigin(NSPoint(x: 4, y: 4))
                let (window, backdrop) = Self.window(holding: holder, on: surface)
                defer { window.orderOut(nil) }
                let focused = button.becomeFirstResponder()
                #expect(focused)
                let box = button.box.offsetBy(dx: 4, dy: 4)
                func at(_ out: Double) -> [Double] {
                    backdrop.colour(at: NSPoint(x: Double(box.minX) - out, y: Double(box.midY)), scale: scale)
                }
                let under = Self.swatch(surface, [], scale: scale), gap = Self.swatch(surface, [NSColor(Tint(look.canvas))], scale: scale)
                let halo = Self.swatch(surface, [NSColor(look.focus)], scale: scale)
                #expect(Self.tells(at(0.5), gap, from: under), "\(name) \(kind) at \(scale)x: the gap is \(at(0.5))")
                #expect(Self.tells(at(1.5), halo, from: gap) && Self.tells(at(2.5), halo, from: under), "\(name) \(kind) at \(scale)x: the ring is \(at(1.5)), \(at(2.5))")
                #expect(Self.tells(at(3.5), under, from: halo), "\(name) \(kind) at \(scale)x: the ring reaches past 3 pt: \(at(3.5))")
                window.key = false
                #expect(Self.tells(at(2.5), under, from: halo), "\(name) \(kind): the halo shows in a window that is not key")
                window.key = true
                let resigned = button.resignFirstResponder()
                #expect(resigned)
                #expect(Self.tells(at(2.5), under, from: halo), "\(name) \(kind): the halo stayed after the focus went")
            }
        }
    }

    @Test func aButtonTakesTheKeysOnlyWithKeyboardNavigationAndWhenEnabled() {
        let button = SailButton("Open", kind: .primary, look: .light, target: nil, action: nil)
        #expect(button.acceptsFirstResponder == NSApplication.shared.isFullKeyboardAccessEnabled)
        #expect(button.focusRingType == .none && !button.isBordered)
        button.isEnabled = false
        #expect(!button.acceptsFirstResponder)
    }

    /// In flight: the word and a spinner, the width never smaller, presses ignored (a click and
    /// VoiceOver's press), VoiceOver told it is busy; back again after.
    @Test func inFlightKeepsItsWidthAndIgnoresPresses() throws {
        let presses = Presses()
        let button = Self.sized(SailButton("Start and Open", kind: .secondary, look: .light, target: presses, action: #selector(Presses.press(_:))))
        let before = button.intrinsicContentSize.width
        button.fly("Starting")
        #expect(button.intrinsicContentSize.width >= before)
        #expect(button.accessibilityLabel() == "Starting, busy")
        button.layoutSubtreeIfNeeded()
        #expect(!button.spinner.layer.isHidden)
        ControlsTests.press(button)
        _ = button.accessibilityPerformPress()
        #expect(presses.count == 0, "a press reached the action in flight")
        button.fly(nil)
        button.layoutSubtreeIfNeeded()
        #expect(button.spinner.layer.isHidden && button.accessibilityLabel() == "Start and Open")
        ControlsTests.press(button)
        _ = button.accessibilityPerformPress()
        #expect(presses.count == 2)
    }

    @Test func aButtonReadsAsAButtonAndAnswersReturnOnlyAsTheDefault() {
        let button = SailButton("Open", kind: .primary, look: .light, target: nil, action: nil)
        #expect(button.accessibilityRole() == .button && button.accessibilityLabel() == "Open")
        #expect(button.keyEquivalent.isEmpty)
        button.isDefault = true
        #expect(button.keyEquivalent == "\r")
        let icon = SailButton(icon: .refresh, label: "List again", look: .light, target: nil, action: nil)
        #expect(icon.accessibilityLabel() == "List again" && icon.intrinsicContentSize == NSSize(width: 32, height: 32) && icon.tooltip != nil && icon.toolTip == nil)
        button.title = "Start and Open"
        #expect(button.accessibilityLabel() == "Start and Open", "VoiceOver reads the old title")
    }

    /// The icon leads the label by 6 pt and the hint trails it by 8, the three centred in the
    /// box; right to left they swap sides.
    @Test func theIconLeadsTheHintTrailsAndRightToLeftMirrors() throws {
        let button = SailButton("New Workspace", kind: .secondary, icon: .plus, look: .light, target: nil, action: nil)
        button.shortcut("n", modifiers: .command, mono: try Self.mono())
        _ = Self.sized(button)
        #expect(button.keyEquivalent == "n" && button.keyEquivalentModifierMask == .command && button.shortcutWords == "⌘N")
        button.keyEquivalent = "r"
        #expect(button.shortcutWords == "⌘R", "the hint does not follow the key equivalent")
        button.keyEquivalent = "n"
        let (mark, label, hint) = button.arrangement()
        let first = try #require(mark), last = try #require(hint)
        #expect(abs(Double(label.minX - first.maxX) - 6) < 0.5 && abs(Double(last.minX - label.maxX) - 8) < 0.5)
        let box = button.box
        #expect(abs(Double(first.minX - box.minX) - Double(box.maxX - last.maxX)) <= 1, "the content is not centred: \(first) \(last) in \(box)")
        button.userInterfaceLayoutDirection = .rightToLeft
        let (rtlMark, rtlLabel, rtlHint) = button.arrangement()
        #expect((rtlMark?.minX ?? 0) > rtlLabel.maxX && (rtlHint?.maxX ?? .infinity) < rtlLabel.minX)
    }

    /// A button names its key, after its label and in its tooltip, only while the key does what it
    /// says (``KeyHolder``): enabled, not in flight, and, for a key equivalent, its window key; for a
    /// key reached through another view (Create's ⏎, through its name field), that view holding the
    /// keys. In no window it names none. While it has a key its room is kept, named or not (disabled,
    /// the window not key), so the button keeps its width and its neighbours their place; with its
    /// key equivalent taken away (a row's Open on a row not chosen) it keeps no room and its label is
    /// centred. One watch tells it what holds its keys: each key change is told once, a hinted
    /// button's too.
    @Test func aButtonNamesItsKeyOnlyWhileItWorksAndKeepsItsWidth() throws {
        let mono = try Self.mono()
        let open = SailButton("Open", kind: .secondary, size: .small, look: .light, target: nil, action: nil)
        open.shortcut("\r", mono: mono)
        let field = NSTextField(string: "")
        let create = SailButton("Create", kind: .secondary, size: .small, look: .light, target: nil, action: nil)
        create.hint("\r", through: field, mono: mono)
        let icon = SailButton(icon: .plus, label: "New Workspace", kind: .secondary, look: .light, target: nil, action: nil)
        icon.shortcut("n", modifiers: .command, mono: mono)
        #expect(!open.namesKey && !create.namesKey && icon.tooltip?.chip.showsHint == false, "a button in no window names its key")
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        for (view, x) in [(open, 20.0), (create, 140), (icon, 260), (field, 300)] as [(NSView, Double)] {
            let size = view === field ? NSSize(width: 80, height: 22) : view.intrinsicContentSize
            view.frame = NSRect(x: x, y: 80, width: Double(size.width) + 2 * Look.controlRoom, height: Double(size.height) + 2 * Look.controlRoom)
            holder.addSubview(view)
        }
        let (window, backdrop) = Self.window(holding: holder, on: .white)
        defer { window.orderOut(nil) }
        let widths = [open, create].map(\.intrinsicContentSize.width)
        func drawsItsKey(_ button: SailButton) -> Bool {
            guard let hint = button.arrangement().hint else { return false }
            let at = backdrop.convert(hint, from: button)
            return Set(backdrop.colours(along: Double(at.midY), from: Double(at.minX), to: Double(at.maxX), scale: 2)).count > 1
        }
        func keptWidth() -> Bool {
            [open, create].map(\.intrinsicContentSize.width) == widths && [open, create].allSatisfy { $0.arrangement().hint != nil }
        }
        #expect(open.namesKey && drawsItsKey(open) && icon.tooltip?.chip.showsHint == true, "Open in a key window does not name ⏎, or New Workspace's tooltip ⌘N")
        #expect(window.makeFirstResponder(nil) && !create.namesKey && !drawsItsKey(create), "Create names ⏎ while its field does not hold the keys")
        let told = create.keyChanges
        #expect(window.makeFirstResponder(field) && create.keyChanges > told, "Create is not drawn again as its field takes the keys")
        #expect(create.namesKey && drawsItsKey(create), "Create does not name ⏎ while its field holds the keys")
        let before = [open.keyChanges, create.keyChanges]
        window.key = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect([open.keyChanges, create.keyChanges] == before.map { $0 + 1 }, "a key change was told other than once: Open \(open.keyChanges - before[0]), Create \(create.keyChanges - before[1])")
        #expect(!open.namesKey && !create.namesKey && !drawsItsKey(open) && icon.tooltip?.chip.showsHint == false, "a key is named in a window that is not key")
        #expect(keptWidth(), "a button changed width as its key stopped being named")
        window.key = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        #expect(open.namesKey && create.namesKey && icon.tooltip?.chip.showsHint == true, "the window key again, a key is not named")
        for button in [open, create, icon] {
            button.isEnabled = false
        }
        #expect(!open.namesKey && !create.namesKey && !drawsItsKey(open) && icon.tooltip?.chip.showsHint == false, "a disabled button names its key")
        #expect(keptWidth(), "a disabled button changed width")
        for button in [open, create, icon] {
            button.isEnabled = true
        }
        #expect(open.namesKey && keptWidth())
        open.fly("Opening")
        #expect(!open.namesKey, "a button in flight names its key")
        open.fly(nil)
        open.keyEquivalent = ""
        let (_, label, hint) = open.arrangement()
        #expect(!open.namesKey && hint == nil && open.intrinsicContentSize.width < widths[0], "Open with no key equivalent names one or keeps its room")
        #expect(abs(Double(label.midX - open.box.midX)) <= 1, "Open with no key equivalent is not centred: its label \(label) in \(open.box)")
        open.keyEquivalent = "\r"
        #expect(keptWidth(), "Open given its key again has not its room again")
        #expect(window.makeFirstResponder(nil) && !create.namesKey, "Create names ⏎ after its field gave up the keys")
    }

    /// A row's Open changes width as its key's room comes and goes and as it turns primary, its
    /// label bold: the row, which lays out by hand, is laid out again each time, its Open where a
    /// fresh row of that state puts it. A row on its own, in no table and no window, so nothing
    /// else lays it out.
    @Test func aRowIsLaidOutAgainAsItsOpenChangesWidth() throws {
        let mono = try Self.mono()
        func row() -> RowCell {
            let item = SailList.Item(id: "dock", name: "dock", voice: "dock", content: NSView(), actions: [SailList.Action("Start and Open") {}])
            let cell = RowCell(item, rowStyle: .list, actionsColumn: nil, look: .light, mono: mono)
            cell.frame = NSRect(x: 0, y: 0, width: 440, height: 53)
            return cell
        }
        func open(_ cell: RowCell) throws -> SailButton {
            try #require(cell.actions.views.first as? SailButton)
        }
        let shown = row()
        var widths: [CGFloat] = []
        for (state, chosen, keys) in [("hovered", false, false), ("chosen with the keys", true, true), ("chosen without them", true, false), ("hovered again", false, false)] {
            shown.show(true, chosen: chosen, keys: keys)
            shown.layoutSubtreeIfNeeded()
            let fresh = row()
            fresh.show(true, chosen: chosen, keys: keys)
            fresh.layoutSubtreeIfNeeded()
            let laid = try open(shown).frame, wanted = try open(fresh).frame
            widths.append(wanted.width)
            #expect(near(laid, wanted), "\(state): the Open is laid out at \(laid), a fresh row's at \(wanted)")
        }
        #expect(Set(widths).count > 1, "the Open's width does not change with each state: \(widths)")
    }

    /// `button` pressed as a click presses it, an enabled button's action sent, with none of AppKit's
    /// own click handling (`performClick`, a mouse-down's tracking). That asks AppKit for the next
    /// event, which starts its event thread pulling the window server's events, and from then on each
    /// one it pulls signals the main thread by stopping the main run loop: with no `NSApp.run` under a
    /// test, that ends Swift's asynchronous `main` and the suite's process mid-run (#499).
    static func press(_ button: NSButton) {
        guard button.isEnabled else { return }
        _ = button.sendAction(button.action, to: button.target)
    }

    /// A pointer event in the window at `point` of `view`.
    static func pointer(_ type: NSEvent.EventType, at point: NSPoint, in view: NSView) throws -> NSEvent {
        let at = view.convert(point, to: nil), number = view.window?.windowNumber ?? 0
        if type == .mouseMoved {
            return try #require(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: number, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        }
        return try #require(NSEvent.enterExitEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: number, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    }

    /// A button in a panel that never takes the keys (New Session's Start and pop-ups) answers the
    /// pointer over its box, and only there, not in its halo's room; the app giving up being active
    /// takes it off, as leaving does.
    @Test func aButtonAnswersThePointerInAPanelThatNeverTakesTheKeys() throws {
        let look = Look.light, button = Self.sized(SailButton("Start", kind: .quiet, look: look, target: nil, action: nil))
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        defer { panel.orderOut(nil) }
        panel.contentView?.addSubview(button)
        panel.orderFront(nil)
        try #require(!panel.isKeyWindow)
        let hover = try #require(Hover.of(button)), box = button.box
        hover.mouseEntered(with: try Self.pointer(.mouseEntered, at: NSPoint(x: box.midX, y: box.midY), in: button))
        #expect(button.hovered && button.paint.fill == look.fillHover, "a button in a panel without the keys did not answer the pointer: \(button.paint)")
        hover.mouseMoved(with: try Self.pointer(.mouseMoved, at: NSPoint(x: box.minX - 1, y: box.midY), in: button))
        #expect(!button.hovered && button.paint.fill == nil, "the halo's room answered the pointer")
        hover.mouseMoved(with: try Self.pointer(.mouseMoved, at: NSPoint(x: box.midX, y: box.midY), in: button))
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        #expect(!button.hovered, "the app gave up being active and the button kept its hover")
        hover.mouseEntered(with: try Self.pointer(.mouseEntered, at: NSPoint(x: box.midX, y: box.midY), in: button))
        hover.mouseExited(with: try Self.pointer(.mouseExited, at: .zero, in: button))
        #expect(!button.hovered)
    }

    /// The pointer put over a control by one that knows where it is (a list, the drive, a test)
    /// stays put as the control comes into a window and changes look: no reading of AppKit's own
    /// pointer, which may be anywhere, overrules it; only leaving the window does.
    @Test func aPointerPutOverAControlStaysThroughAWindowAndALook() {
        let button = Self.sized(SailButton("Open", kind: .quiet, look: .light, target: nil, action: nil))
        Hover.put(over: button, true)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView?.addSubview(button)
        window.orderFront(nil)
        #expect(button.hovered, "coming into a window, the button gave up the pointer put over it")
        for name in [NSAppearance.Name.darkAqua, .aqua] {
            button.appearance = NSAppearance(named: name)
            #expect(button.hovered, "a change of look to \(name.rawValue) gave up the pointer put over it")
        }
        button.removeFromSuperview()
        #expect(!button.hovered, "out of its window, it kept the pointer")
    }

    /// A control hidden under the pointer gives its hover up, and shown again does not come back
    /// already lit, where the pointer is elsewhere: a tab's ×, a row's +.
    @Test func aControlHiddenUnderThePointerComesBackAtRest() throws {
        let look = Look.light, window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        let button = Self.sized(SailButton(icon: .plus, label: "New Session", kind: .quiet, size: .row, look: look, target: nil, action: nil))
        let plain = PointerButton(frame: NSRect(x: 100, y: 0, width: 20, height: 20))
        window.contentView?.addSubview(button)
        window.contentView?.addSubview(plain)
        for control in [button, plain] as [NSView] {
            Hover.put(over: control, true)
            #expect(Hover.of(control)?.inside == true)
            control.isHidden = true
            #expect(Hover.of(control)?.inside == false, "\(type(of: control)) hidden kept its hover")
            control.isHidden = false
            #expect(Hover.of(control)?.inside == false, "\(type(of: control)) came back lit")
        }
        #expect(button.paint.fill == nil && plain.wash(look) == nil)
        Hover.put(over: plain, true)
        plain.removeFromSuperview()
        #expect(!plain.hovered, "a control taken out of its window kept its hover")
    }

    /// A control shown again under the pointer lights where a click there reaches it: in the
    /// content view and in the title bar's accessory, where the tab strip's × is; not under a view
    /// laid over it.
    @Test func aControlShownUnderThePointerLightsWhereItIsInSight() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .left
        accessory.view = NSView(frame: NSRect(x: 0, y: 0, width: 160, height: 28))
        window.addTitlebarAccessoryViewController(accessory)
        let content = try #require(window.contentView)
        let open = NSView(frame: NSRect(x: 10, y: 10, width: 40, height: 20)), covered = NSView(frame: NSRect(x: 60, y: 10, width: 40, height: 20))
        let titled = NSView(frame: NSRect(x: 100, y: 4, width: 20, height: 20))
        content.addSubview(open)
        content.addSubview(covered)
        content.addSubview(NSView(frame: covered.frame))
        accessory.view.addSubview(titled)
        window.orderFront(nil)
        content.superview?.layoutSubtreeIfNeeded()
        for (name, control, lights) in [("uncovered", open, true), ("under a view laid over it", covered, false), ("in the title bar", titled, true)] {
            let at = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
            let hover = Hover(over: control, pointer: { at }) {}
            control.isHidden = true
            control.isHidden = false
            #expect(hover.inside == lights, "a control \(name) shown again under the pointer is lit \(hover.inside)")
        }
    }

    /// The pointer is in a window only where that window is on top: under one laid over it, a
    /// popover, a menu or a sheet, nothing in it is under the pointer. The window server's answer
    /// is given, as a session without the screen has no windows on it to ask about.
    @Test func thePointerCountsOnlyInTheWindowOnTop() {
        let below = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        let above = NSRect(x: 250, y: 220, width: 60, height: 40), aboveNumber = below.windowNumber + 1
        let top = { (point: NSPoint) in above.contains(point) ? aboveNumber : below.frame.contains(point) ? below.windowNumber : 0 }
        let middle = NSPoint(x: 280, y: 240), clear = NSPoint(x: 220, y: 280)
        #expect(Hover.pointer(in: below, at: middle, top: top) == nil, "the pointer over a window laid over another is in the one under it")
        #expect(Hover.pointer(in: below, at: clear, top: top) == NSPoint(x: 20, y: 80), "the pointer beside the window laid over it is not in the one under")
    }

    /// The app becoming active again reads the pointer anew: a control it rests on lights though
    /// the pointer never moved.
    @Test func aControlUnderThePointerLightsWhenTheAppComesBack() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        let control = NSView(frame: NSRect(x: 10, y: 10, width: 40, height: 20))
        window.contentView?.addSubview(control)
        var at: NSPoint?
        let hover = Hover(over: control, pointer: { at }) {}
        #expect(!hover.inside)
        at = NSPoint(x: 30, y: 20)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(hover.inside, "coming back to the app, the control under the pointer stayed unlit")
    }

    /// AppKit's own enter and move count only where the control is what a click there reaches: on
    /// a view laid over it (Jump to Latest, the / list) the control is not under the pointer, and a
    /// move off that view onto the control lights it, as every control's area hears moves.
    @Test func onlyTheControlOnTopAnswersThePointer() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        let control = NSView(frame: NSRect(x: 10, y: 10, width: 120, height: 40))
        window.contentView?.addSubview(control)
        window.contentView?.addSubview(NSView(frame: NSRect(x: 70, y: 0, width: 80, height: 60)))
        let hover = Hover(over: control) {}
        let rules = control.trackingAreas.filter { $0.owner === hover }.map(\.options)
        #expect(rules.count == 1 && rules.allSatisfy { $0.contains(.mouseMoved) }, "the control's area hears no moves: \(rules)")
        let covered = NSPoint(x: 100, y: 20), clear = NSPoint(x: 30, y: 20)
        hover.mouseEntered(with: try Self.pointer(.mouseEntered, at: covered, in: control))
        #expect(!hover.inside, "the pointer on a view laid over the control lit it")
        hover.mouseMoved(with: try Self.pointer(.mouseMoved, at: clear, in: control))
        #expect(hover.inside, "moved off the view laid over it onto the control, it stayed dark")
        hover.mouseMoved(with: try Self.pointer(.mouseMoved, at: covered, in: control))
        #expect(!hover.inside, "moved onto the view laid over it, the control stayed lit")
    }

    /// A window with a sheet attached takes no click beside the sheet, so nothing in it is under
    /// the pointer there: AppKit's own enter does not light a control beside the sheet, and the
    /// pointer the window server places is in no part of the window; the sheet gone, both count.
    @Test func aControlBesideASheetDoesNotLight() async throws {
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        let control = NSView(frame: NSRect(x: 10, y: 10, width: 120, height: 40))
        window.contentView?.addSubview(control)
        let hover = Hover(over: control) {}
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        window.beginSheet(sheet) { _ in }
        try #require(await Self.until(5) { window.attachedSheet === sheet }, "no sheet was attached")
        let at = NSPoint(x: 30, y: 20), screen = window.convertPoint(toScreen: control.convert(at, to: nil)), top = { (_: NSPoint) in window.windowNumber }
        hover.mouseEntered(with: try Self.pointer(.mouseEntered, at: at, in: control))
        #expect(!hover.inside, "AppKit's enter lit a control beside a sheet")
        #expect(Hover.pointer(in: window, at: screen, top: top) == nil, "the pointer beside a sheet is in the sheet's window")
        window.endSheet(sheet)
        try #require(await Self.until(5) { window.attachedSheet == nil }, "the sheet did not end")
        hover.mouseEntered(with: try Self.pointer(.mouseEntered, at: at, in: control))
        #expect(hover.inside, "with the sheet gone, the control under the pointer stayed dark")
        #expect(Hover.pointer(in: window, at: screen, top: top) != nil, "with the sheet gone, the pointer is in no part of the window")
    }

    /// Coming back to the app only lights: a control AppKit's own enter lit stays lit though the
    /// window server, at that instant, still names the other app's window on top.
    @Test func comingBackToTheAppNeverPutsAControlOut() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        let control = NSView(frame: NSRect(x: 10, y: 10, width: 40, height: 20))
        window.contentView?.addSubview(control)
        let hover = Hover(over: control, pointer: { nil }) {}
        hover.mouseEntered(with: try Self.pointer(.mouseEntered, at: NSPoint(x: 20, y: 10), in: control))
        try #require(hover.inside)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(hover.inside, "coming back to the app put out the control AppKit's enter lit")
    }

    /// Under the drive the pointer is only where the drive says: AppKit's own enter, move and exit
    /// change no hover, and no reading takes the machine's pointer, which on a build Mac rests
    /// anywhere; with the drive's source gone, AppKit's events count again.
    @Test func underTheDriveOnlyTheDrivesPointerCounts() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        let control = NSView(frame: NSRect(x: 10, y: 10, width: 40, height: 20))
        window.contentView?.addSubview(control)
        window.orderFront(nil)
        let hover = Hover(over: control) {}
        let on = NSPoint(x: 20, y: 10), off = NSPoint(x: 60, y: 10), over = control.convert(on, to: nil)
        var driven: NSPoint?
        Hover.driven = { _ in driven }
        defer { Hover.driven = nil }
        hover.mouseEntered(with: try Self.pointer(.mouseEntered, at: on, in: control))
        #expect(!hover.inside, "AppKit's enter lit a control under the drive")
        hover.mouseMoved(with: try Self.pointer(.mouseMoved, at: on, in: control))
        #expect(!hover.inside, "AppKit's move lit a control under the drive")
        driven = over
        #expect(Hover.pointer(in: window) == over, "under the drive, the pointer read was not the drive's")
        control.isHidden = true
        control.isHidden = false
        #expect(hover.inside, "shown again under the drive's pointer, the control stayed dark")
        hover.mouseExited(with: try Self.pointer(.mouseExited, at: off, in: control))
        #expect(hover.inside, "AppKit's exit put out a control under the drive's pointer")
        hover.mouseMoved(with: try Self.pointer(.mouseMoved, at: off, in: control))
        #expect(hover.inside, "AppKit's move off the control put it out under the drive's pointer")
        Hover.driven = nil
        hover.mouseExited(with: try Self.pointer(.mouseExited, at: off, in: control))
        #expect(!hover.inside, "without the drive, AppKit's exit did not put the control out")
        hover.mouseEntered(with: try Self.pointer(.mouseEntered, at: on, in: control))
        #expect(hover.inside, "without the drive, AppKit's enter did not light the control")
    }

    /// A tooltip answers the pointer through its own ``Hover`` while the app is active, so in New
    /// Session's panel, which never takes the keys, Start's ⏎ hint shows; and it goes when the app
    /// stops being active.
    @Test func aTooltipFollowsTheActiveAppAsHoverDoes() throws {
        let clock = TipClock()
        defer { clock.restore() }
        let anchor = NSView(frame: NSRect(x: 40, y: 40, width: 40, height: 20))
        let panel = NSPanel(contentRect: NSRect(x: 300, y: 300, width: 200, height: 100), styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        defer {
            Tooltip.putAway()
            panel.orderOut(nil)
        }
        panel.contentView?.addSubview(anchor)
        panel.orderFront(nil)
        anchor.tip = "Start"
        let tooltip = try #require(anchor.tooltip), hover = try #require(tooltip.hover)
        let rules = anchor.trackingAreas.filter { $0.owner === hover }.map(\.options)
        #expect(rules.count == 1 && rules.allSatisfy { $0.contains(.activeInActiveApp) && !$0.contains(.activeInKeyWindow) }, "the tooltip tracks by \(rules)")
        hover.mouseEntered(with: try Self.pointer(.mouseEntered, at: NSPoint(x: 20, y: 10), in: anchor))
        let resting = tooltip.wake != nil
        clock.now += Look.Timing.tooltipDelay
        tooltip.wake?.fire()
        try #require(tooltip.isShown, "a panel that never takes the keys shows no tooltip: over \(hover.inside), resting \(resting), placed \(String(describing: tooltip.placed)), screen \(String(describing: panel.screen))")
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        #expect(!tooltip.isShown, "the app gave up being active and the tooltip stayed")
    }

    /// A head fails fast where it would draw wrongly: a sidebar's given a count (it would land on
    /// its action), a list's given an action (never placed).
    @Test func aHeadGivenWhatItCannotDrawStopsTheProcess() async {
        await #expect(processExitsWith: .failure) {
            try await MainActor.run {
                _ = HeadCell("Yours", count: 2, icon: nil, at: (RowStyle.sidebarHead, 12), look: .light, mono: try ControlsTests.mono(), hairline: false)
            }
        }
        await #expect(processExitsWith: .failure) {
            try await MainActor.run {
                _ = HeadCell("Yours", count: nil, icon: nil, at: (RowStyle.list.leading, nil), look: .light, mono: try ControlsTests.mono(), hairline: false, action: NSView())
            }
        }
    }

    /// A row under the pointer stands on the hover fill inside its margins, at its corners, in each
    /// list's style; a row that cannot be chosen, and a row at rest, stand on nothing.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aRowUnderThePointerStandsOnTheHoverFill(_ name: String, _ look: Look) {
        let surface = NSColor(Tint(look.surface))
        for style in [RowStyle.sidebar, .list, .tree] {
            for inert in [false, true] {
                let item = SailList.Item(id: "dock", name: "dock", voice: "dock", content: NSView(), inert: inert)
                let row = SailRowView(rowStyle: style, look: look, item: item, first: true)
                row.frame = NSRect(x: 0, y: 0, width: 200, height: style.height)
                let middle = NSPoint(x: 100, y: style.height / 2), margin = NSPoint(x: style.margin / 2, y: style.height / 2)
                let bare = Self.swatch(surface, [], scale: 2), washed = Self.swatch(surface, [NSColor(look.fillHover)], scale: 2)
                #expect(Self.tells(Self.colour(row, on: surface, at: middle, scale: 2), bare, from: washed), "\(name) \(style.height) pt row at rest is filled")
                row.hovered = true
                let inside = Self.colour(row, on: surface, at: middle, scale: 2)
                #expect(Self.tells(inside, inert ? bare : washed, from: inert ? washed : bare), "\(name) \(style.height) pt row, inert \(inert), hovered: \(inside)")
                if style.margin > 0 {
                    #expect(Self.tells(Self.colour(row, on: surface, at: margin, scale: 2), bare, from: washed), "\(name): the fill reaches into the row's margin")
                }
            }
        }
    }

    /// A button AppKit draws takes a quiet button's fills: the hover fill under the pointer, the
    /// pressed fill while held, neither while disabled.
    @Test func aPointerButtonTakesAQuietButtonsFills() throws {
        let look = Look.light, button = PointerButton(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        #expect(button.wash(look) == nil)
        Hover.put(over: button, true)
        #expect(button.wash(look) == look.fillHover)
        button.highlight(true)
        #expect(button.wash(look) == look.fillPressed)
        button.highlight(false)
        button.isEnabled = false
        #expect(button.wash(look) == nil, "a disabled button answers the pointer")
    }

    /// A click's own path, the cell highlighted by AppKit's tracking and let go when the pointer is
    /// dragged off, tells the button each time, which draws the pressed fill and then gives it up.
    @Test func aPointerButtonPressedByAClickLetsGoWhenDraggedOff() throws {
        final class Told: PointerButton {
            var washes: [Tint?] = []
            override func pointerChanged() {
                washes.append(wash(.light))
            }
        }
        let look = Look.light, button = Told(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        let cell = try #require(button.cell as? NSButtonCell)
        Hover.put(over: button, true)
        button.washes = []
        cell.highlight(true, withFrame: button.bounds, in: button)
        #expect(button.washes.last == look.fillPressed, "the click's highlight drew \(button.washes)")
        cell.highlight(false, withFrame: button.bounds, in: button)
        #expect(button.washes.last == look.fillHover && button.wash(look) == look.fillHover, "dragged off, the press stayed: \(button.washes)")
    }

    /// A spinner on its own turns in the working ink, the ink on the strong hairline, in each look
    /// and when the look changes.
    @Test func aSpinnerTurnsInTheInk() {
        let spinner = Spinner(look: .light)
        for look in [Look.light, .dark] {
            spinner.look = look
            #expect(spinner.ring.arc.strokeColor == NSColor(look.text).cgColor && spinner.ring.track.strokeColor == NSColor(look.separatorStrong).cgColor, "the spinner turns in \(String(describing: spinner.ring.arc.strokeColor))")
        }
    }

    /// The progress line along a creating row's foot is the wait's own ink in each look.
    @Test(arguments: [Look.light, .dark])
    func theProgressLineIsTheInk(_ look: Look) {
        let line = ProgressLine(look: look)
        #expect(line.ink == look.text && line.bar.backgroundColor == NSColor(look.text).cgColor, "the line is \(line.ink)")
    }

    /// A menu item keeps a plain title, its key held with ⌘ unless it says otherwise.
    @Test func aMenuItemKeepsAPlainTitleAndItsKey() {
        let opener = MenuOpener.shared
        let delete = SystemMenu.item("Delete", key: "\u{8}", action: #selector(MenuOpener.open(_:)), target: opener)
        #expect(delete.attributedTitle == nil && delete.title == "Delete" && delete.target === opener && delete.keyEquivalent == "\u{8}" && delete.keyEquivalentModifierMask == .command)
        #expect(SystemMenu.item("Rename", key: "r", modifiers: [.command, .option], action: #selector(MenuOpener.open(_:)), target: opener).keyEquivalentModifierMask == [.command, .option])
    }

    /// A menu of groups has a separator of its own between each two that hold an item: one
    /// separator given to a menu twice is refused by AppKit, and a tab's ⋯ then opened nothing.
    @Test func aMenuOfGroupsHasASeparatorBetweenEachTwo() {
        let groups = [["Rename"], [], ["Close", "Close Others"], ["New Tab"]].map { $0.map { SystemMenu.item($0, action: nil) } }
        let items = SystemMenu.menu(groups: groups).items
        #expect(items.map { $0.isSeparatorItem ? "-" : $0.title } == ["Rename", "-", "Close", "Close Others", "-", "New Tab"], "the menu holds \(items.map(\.title))")
        #expect(SystemMenu.menu(groups: [[], []]).items.isEmpty)
    }

    /// A destructive menu item (Delete, Remove) says its words at rest, in the error ink, and
    /// highlighted, in the highlight's own text colour, however often the pointer passes over it.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aDestructiveItemIsReadableAtRestAndHighlighted(_ name: String, _ look: Look) throws {
        let menu = RowMenu([SailList.Action("Copy Name") {}, SailList.Action("Delete", key: "\u{8}", modifiers: .command, destructive: true) {}], look: look)
        let copy = try #require(menu.item(withTitle: "Copy Name")), delete = try #require(menu.items.last)
        func said(_ item: NSMenuItem) -> (String, NSColor?) {
            let words = item.attributedTitle
            return (words?.string ?? item.title, words.flatMap { $0.length > 0 ? $0.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor : nil })
        }
        for round in 1 ... 2 {
            #expect(said(delete) == ("Delete", NSColor(Tint(look.error))), "\(name), round \(round): at rest Delete says \(said(delete))")
            menu.menu(menu, willHighlight: delete)
            #expect(said(delete) == ("Delete", NSColor.selectedMenuItemTextColor), "\(name), round \(round): highlighted Delete says \(said(delete))")
            menu.menu(menu, willHighlight: copy)
            #expect(delete.title == "Delete" && said(copy).0 == "Copy Name")
        }
        menu.menu(menu, willHighlight: delete)
        menu.menuWillOpen(menu)
        #expect(said(delete) == ("Delete", NSColor(Tint(look.error))), "\(name): closed while highlighted, Delete opens again as \(said(delete))")
        let account = RowMenu([SailList.Action("Remove", destructive: true, enabled: { false }) {}], look: look), remove = try #require(account.items.first)
        account.menuWillOpen(account)
        #expect(said(remove) == ("Remove", NSColor.disabledControlTextColor), "\(name): a Remove that cannot be done reads \(said(remove))")
    }

    /// The label is drawn, centred in the box within a point.
    @Test func theLabelsInkIsCentredInTheBox() {
        let button = Self.sized(SailButton("Start and Open", kind: .secondary, look: .light, target: nil, action: nil))
        let ink = Backdrop(NSColor(Tint(Look.light.surface)), holding: button).ink()
        let box = button.box
        #expect(ink != nil)
        if let ink {
            #expect(abs(Double(ink.midX - box.midX)) <= 1 && abs(Double(ink.midY - box.midY)) <= 2, "the label's ink \(ink) is not centred in \(box)")
        }
    }

    // MARK: Text field

    static func window(holding view: NSView, on base: NSColor) -> (TestWindow, Backdrop) {
        let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        let backdrop = Backdrop(base, holding: view)
        window.contentView = backdrop
        window.orderFront(nil)
        return (window, backdrop)
    }

    static func field(_ look: Look, size: FieldSize = .regular, secure: Bool = false) throws -> SailTextField {
        let field = SailTextField(label: "Name", placeholder: "name of a new workspace", help: "Lowercase letters, digits and dashes.", size: size, secure: secure, look: look, mono: try mono())
        field.frame = NSRect(x: 0, y: 0, width: 288, height: 100)
        field.frame.size.height = field.intrinsicContentSize.height + 2 * Look.controlRoom
        field.layoutSubtreeIfNeeded()
        return field
    }

    /// A field with the keys, each size, both looks, both directions, at 1x and 2x: a 1 pt edge in
    /// the accent, on the side away from the caret and along its top, the fill right inside it and
    /// nothing outside the box, on any side or corner, where a halo would be; the caret and the
    /// selection the look's. In a window that is not key, or once the keys go, the resting hairline.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aFieldBeingEditedHasTheAccentsThinEdgeAndNoHalo(_ name: String, _ look: Look) throws {
        let canvas = NSColor(Tint(look.canvas))
        for size in [FieldSize.regular, .small, .large, .row] {
            for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
                let scene = "\(name) \(size.height) pt\(direction == .rightToLeft ? " right to left" : "")"
                let field = try Self.field(look, size: size)
                field.userInterfaceLayoutDirection = direction
                let (window, backdrop) = Self.window(holding: field, on: canvas)
                defer { window.orderOut(nil) }
                let editing = window.makeFirstResponder(field.field)
                #expect(editing)
                let editor = try #require(field.field.currentEditor() as? NSTextView)
                #expect(field.paint.edge == look.focus && field.paint.halo == look.focusSoft, "\(scene): \(field.paint)")
                #expect(editor.insertionPointColor == NSColor(look.text))
                #expect(editor.selectedTextAttributes[.backgroundColor] as? NSColor == NSColor(look.textSelection))
                let box = field.box, fill = NSColor(field.paint.fill), side = direction == .rightToLeft ? box.minX : box.maxX
                let outward = direction == .rightToLeft ? -1.0 : 1.0, away = side - outward * 0.5
                func edges(_ scale: Double) -> [[Double]] {
                    [backdrop.colour(at: NSPoint(x: away, y: box.midY), scale: scale), backdrop.colour(at: NSPoint(x: box.midX, y: box.minY + 0.5), scale: scale)]
                }
                for scale in [1.0, 2.0] {
                    let focused = Self.swatch(canvas, [fill, NSColor(look.focus)], scale: scale), rest = Self.swatch(canvas, [fill, NSColor(look.separatorStrong)], scale: scale)
                    for edge in edges(scale) {
                        #expect(Self.tells(edge, focused, from: rest), "\(scene) at \(scale)x: the edge is \(edge), not \(focused)")
                    }
                    let inside = backdrop.colour(at: NSPoint(x: side - outward * 1.5, y: box.midY), scale: scale)
                    let outside = backdrop.colour(at: NSPoint(x: side + outward * 1.5, y: box.midY), scale: scale)
                    #expect(Self.tells(inside, Self.swatch(canvas, [fill], scale: scale), from: focused), "\(scene) at \(scale)x: 1.5 pt in is \(inside), not the fill")
                    #expect(Self.tells(outside, Self.swatch(canvas, [NSColor(look.focusSoft)], scale: scale), from: Self.swatch(canvas, [], scale: scale)), "\(scene) at \(scale)x: 1.5 pt out is \(outside), not the soft halo")
                    let bare = Self.swatch(canvas, [], scale: scale)
                    for point in Self.around(box) where !box.insetBy(dx: -FieldPaint.haloWidth - 0.5, dy: -FieldPaint.haloWidth - 0.5).contains(point) {
                        let colour = backdrop.colour(at: point, scale: scale)
                        #expect(colour.near(bare), "\(scene) at \(scale)x: \(colour) is drawn outside the box at \(point)")
                    }
                }
                let rest = Self.swatch(canvas, [fill, NSColor(look.separatorStrong)], scale: 2)
                window.key = false
                #expect(field.paint.edge == look.separatorStrong && edges(2).allSatisfy { $0.near(rest) }, "\(scene): the field shows the keys in a window that is not key")
                window.key = true
                let left = window.makeFirstResponder(nil)
                #expect(left)
                #expect(field.paint.edge == look.separatorStrong && edges(2).allSatisfy { $0.near(rest) }, "\(scene): the edge stayed strong after the keys went")
            }
        }
    }

    /// Points 1.5 and 3.5 pt outside a box, at the middle of each side and past each corner: where
    /// a halo or a ring drawn outside the box would show.
    static func around(_ box: NSRect) -> [NSPoint] {
        let xs: [CGFloat] = [box.minX, box.midX, box.maxX], ys: [CGFloat] = [box.minY, box.midY, box.maxY], directions: [CGFloat] = [-1, 0, 1]
        var points: [NSPoint] = []
        for out: CGFloat in [1.5, 3.5] {
            for (column, dx) in directions.enumerated() {
                for (line, dy) in directions.enumerated() where dx != 0 || dy != 0 {
                    points.append(NSPoint(x: xs[column] + dx * out, y: ys[line] + dy * out))
                }
            }
        }
        return points
    }

    /// A control moved to another window watches that window's key changes and no longer the old
    /// one's: when the window it is in stops being key, it is told (counted) and its focus is gone
    /// (read from its pixels: a button's halo, a field's focus edge); a key change of the window it
    /// left tells it nothing.
    @Test func aControlWatchesOnlyTheWindowItIsIn() throws {
        let look = Look.light, canvas = NSColor(Tint(look.canvas))
        let button = Self.sized(SailButton("Open", kind: .primary, look: look, target: nil, action: nil))
        let field = try Self.field(look)
        let halo = Self.swatch(canvas, [NSColor(look.focus)], scale: 2), bare = Self.swatch(canvas, [], scale: 2)
        let surface = NSColor(look.field)
        let strong = Self.swatch(canvas, [surface, NSColor(look.focus)], scale: 2), hairline = Self.swatch(canvas, [surface, NSColor(look.separatorStrong)], scale: 2)
        let cases: [(NSView, () -> Int, NSPoint, focused: [Double], rest: [Double])] = [
            (button, { button.keyChanges }, NSPoint(x: button.box.minX - 2.5, y: button.box.midY), halo, bare),
            (field, { field.keyChanges }, NSPoint(x: field.box.maxX - 0.5, y: field.box.midY), strong, hairline),
        ]
        for (view, count, at, halo, bare) in cases {
            let (first, _) = Self.window(holding: view, on: canvas)
            let (second, backdrop) = Self.window(holding: NSView(frame: view.frame), on: canvas)
            defer {
                first.orderOut(nil)
                second.orderOut(nil)
            }
            backdrop.addSubview(view)
            view.setFrameOrigin(.zero)
            let focused = view === field ? second.makeFirstResponder(field.field) : button.becomeFirstResponder()
            #expect(focused)
            #expect(Self.tells(backdrop.colour(at: at, scale: 2), halo, from: bare), "\(type(of: view)) shows no focus in its key window")
            let before = count()
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: first)
            #expect(count() == before, "\(type(of: view)) still watches the window it left")
            second.key = false
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: second)
            #expect(count() == before + 1, "\(type(of: view)) is not told its window stopped being key")
            #expect(Self.tells(backdrop.colour(at: at, scale: 2), bare, from: halo), "\(type(of: view)) keeps its focus in a window that is not key")
        }
    }

    /// The eyebrow's capitals stand on the design's baseline in a line as tall as its size, which
    /// stands higher than Core Text's own ascent would put them.
    @Test func theEyebrowStandsOnTheDesignsBaseline() throws {
        let field = try Self.field(.light), points = TextStyle.eyebrow.size
        let ink = try #require(Backdrop(NSColor(Tint(Look.light.canvas)), holding: field).ink(in: NSRect(x: 0, y: 0, width: 200, height: Look.controlRoom + points), darkerThan: 400))
        let baseline = TextLine.baseline(top: Look.controlRoom, points: points, lineHeight: points)
        #expect(abs(Double(ink.maxY) - baseline) <= 0.25, "the eyebrow's capitals end at \(ink.maxY), not on the baseline at \(baseline)")
    }

    /// An icon-only button's icon is the design's, 15 pt and centred on the box exactly: the ⋯'s
    /// middle dot is inked at the box's middle, and the canvas shows between the dots.
    @Test(arguments: [ButtonSize.small, .regular])
    func theIconIsCentredOnTheBox(_ size: ButtonSize) {
        let more = Self.sized(SailButton(icon: .more, label: "More", size: size, look: .light, target: nil, action: nil))
        let icon = more.arrangement().mark ?? .zero, box = more.box
        #expect(near(icon.width, ButtonSize.icon) && near(icon.midX, box.midX) && near(icon.midY, box.midY), "the icon is \(icon) in \(box)")
        let canvas = NSColor(Tint(Look.light.canvas)), ink = NSColor(ButtonPaint(.quiet, ButtonState(), look: .light).label)
        let middle = NSPoint(x: box.midX, y: box.midY), between = NSPoint(x: box.midX + 2, y: box.midY)
        let right = Self.swatch(canvas, [ink], scale: 2), wrong = Self.swatch(canvas, [], scale: 2)
        #expect(Self.tells(Self.colour(more, on: canvas, at: middle, scale: 2), right, from: wrong), "the middle dot is not at the box's middle")
        #expect(Self.tells(Self.colour(more, on: canvas, at: between, scale: 2), wrong, from: right), "ink between the dots")
    }

    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aHoveredFieldsEdgeIsTheDashedLine(_ name: String, _ look: Look) throws {
        let canvas = NSColor(Tint(look.canvas))
        let field = try Self.field(look)
        Hover.put(over: field, true)
        let edge = Self.colour(field, on: canvas, at: NSPoint(x: field.box.minX + 0.5, y: field.box.midY), scale: 2)
        let surface = NSColor(Tint(look.surface))
        #expect(Self.tells(edge, Self.swatch(canvas, [surface, NSColor(look.field), NSColor(look.separatorDashed)], scale: 2), from: Self.swatch(canvas, [surface, NSColor(look.field), NSColor(look.separatorStrong)], scale: 2)),
                "\(name): the hovered edge is \(edge)")
    }

    /// A refusal: the error colour on the edge and the eyebrow, the error in place of the help as
    /// VoiceOver's help, wrapped from the box's edge with no mark before it; the help back once it
    /// is gone.
    @Test func anErrorTakesTheHelpsPlace() throws {
        let field = try Self.field(.light)
        let helped = field.intrinsicContentSize.height
        #expect(field.field.accessibilityHelp() == "Lowercase letters, digits and dashes.")
        field.error = "Use lowercase letters, digits and dashes, starting with a letter or digit."
        #expect(field.paint.edge == Tint(Look.light.error) && field.paint.label == Look.light.textSecondary)
        #expect(field.field.accessibilityHelp() == "Use lowercase letters, digits and dashes, starting with a letter or digit.")
        #expect(field.intrinsicContentSize.height > helped, "the error did not wrap to a second line at 280 pt")
        let line = try #require(field.lineRect(width: Double(field.bounds.width)))
        #expect(abs(Double(line.minX) - Look.controlRoom) < 0.5)
        field.error = "   "
        let drawn = Backdrop(.white, holding: field).ink(in: line)
        #expect(drawn == nil, "a mark stands where the sentence goes: \(String(describing: drawn))")
        field.error = nil
        #expect(field.field.accessibilityHelp() == "Lowercase letters, digits and dashes." && near(field.intrinsicContentSize.height, helped))
    }

    /// A refusal's remedy stands under its sentence in the secondary ink, a line of its own from the
    /// box's edge as the sentence is, either direction; VoiceOver hears both; with no error the
    /// remedy says nothing.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aRemedyStandsUnderTheErrorFromTheBoxsEdge(_ direction: NSUserInterfaceLayoutDirection) throws {
        let field = try Self.field(.light)
        field.userInterfaceLayoutDirection = direction
        field.remedy = "Check the address."
        let helped = field.intrinsicContentSize.height
        field.error = "Sail cannot reach it."
        let alone = field.intrinsicContentSize.height
        field.remedy = nil
        #expect(field.intrinsicContentSize.height < alone && alone > helped, "the remedy took no line of its own")
        field.remedy = "Check the address."
        #expect(field.field.accessibilityHelp() == "Sail cannot reach it. Check the address.")
        let remedy = try #require(field.remedyText), sentence = try #require(field.lineText)
        #expect(remedy.string == "Check the address." && remedy.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor(Look.light.textSecondary))
        #expect(sentence.string == "Sail cannot reach it." && sentence.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor(Tint(Look.light.error)))
        let width = Double(field.bounds.width), box = field.box
        let line = try #require(field.lineRect(width: width)), under = try #require(field.remedyRect(width: width))
        #expect(under.minX == box.minX && under.maxX == box.maxX && under.minY >= line.maxY, "\(direction): the remedy stands at \(under) in the box \(box)")
        #expect(line.minX == box.minX && line.maxX == box.maxX, "\(direction): the sentence stands at \(line), not from the box's edge")
    }

    /// Waiting on what it started, a field is drawn as a disabled one is, its box dimmed, yet it
    /// still takes keys.
    @Test func aWaitingFieldDimsAndStillTakesKeys() throws {
        let field = try Self.field(.light)
        field.waits = true
        #expect(field.isEnabled && field.field.isEnabled && field.paint == FieldPaint(field.size, FieldState(enabled: false), look: .light))
        field.waits = false
        #expect(field.paint == FieldPaint(field.size, FieldState(), look: .light))
    }

    /// A banner of one calm sentence says it in regular weight, as the page draws the session's end;
    /// a banner's title is otherwise semibold.
    /// A banner's title and its line and a field's help stand in lines as tall as their styles say.
    @Test func aBannerAndAFieldsHelpSetTheirLinesByTheirStyles() throws {
        func line(_ said: NSAttributedString, at index: Int = 0) -> Double? {
            guard let lines = said.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle, lines.minimumLineHeight == lines.maximumLineHeight else { return nil }
            return Double(lines.minimumLineHeight)
        }
        let words = Banner(.error, title: "Sail could not reach dock.", line: "It is stopped.", look: .light).words
        #expect(line(words) == TextStyle.label.lineHeight && line(words, at: words.length - 1) == TextStyle.small.lineHeight)
        let field = SailTextField(label: "Name", placeholder: "", help: "Lowercase letters.", look: .light, mono: try LabelFont(directory: Self.fonts))
        #expect(field.lineText.flatMap { line($0) } == TextStyle.small.lineHeight)
    }

    @Test func aCalmBannerIsRegular() {
        func weight(_ banner: Banner) -> Double {
            let font = banner.words.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            return Double((font?.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat ?? -1)
        }
        let calm = Banner(.info, title: "Your sign-in ended on 25 November.", bold: false, look: .light)
        let titled = Banner(.info, title: "Your sign-in ended on 25 November.", look: .light)
        #expect(abs(weight(calm) - Double(NSFont.Weight.medium.rawValue)) < 0.01 && weight(titled) > weight(calm), "regular at \(weight(calm)), the title at \(weight(titled))")
    }

    /// `view` in a window shown, `holder` holding the keys, for a click in its words.
    static func shown(_ view: NSView, beside holder: NSView? = nil) throws -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        let content = try #require(window.contentView)
        content.addSubview(view)
        if let holder { content.addSubview(holder) }
        view.layoutSubtreeIfNeeded()
        window.orderFront(nil)
        if let holder { try #require(window.makeFirstResponder(holder)) }
        return window
    }

    /// A press in `said`'s words, as its mouse-down takes the keys (AppKit's own tracking of the press
    /// needs the app's event queue, which only the drive has: a unit test posts no event), dragged
    /// from the start of its `from` text to the start of its `to` text: the selection a drag makes.
    static func drag(in said: SaidText, from: String, to: String) throws {
        let words = said.text.string as NSString, start = words.range(of: from), end = words.range(of: to)
        try #require(start.location != NSNotFound && end.location != NSNotFound, "the words hold no \(from) or \(to)")
        said.text.takeKeys()
        said.text.setSelectedRange(NSRange(location: start.location, length: end.location - start.location))
    }

    /// What ⌘C copies of `said` in `view` once a press and a drag select from `from` to `to`: the menu's
    /// Copy, sent to whoever holds the keys.
    static func copied(_ said: SaidText, in view: NSView, from: String, to: String) throws -> String? {
        let window = try shown(view)
        defer { window.orderOut(nil) }
        said.pasteboard = NSPasteboard(name: NSPasteboard.Name("said-copy-\(UUID())"))
        try drag(in: said, from: from, to: to)
        try #require(window.firstResponder === said.text, "a press in the words did not give them the keys")
        try #require(NSApp.sendAction(#selector(NSText.copy(_:)), to: window.firstResponder, from: nil))
        return said.pasteboard.string(forType: .string)
    }

    static let ending = "This Mac's terminal service is not answering. End it in Terminal with kill 42284, then try again."

    /// A banner's words, its line with them, and a card's are selected by a drag and copied with ⌘C
    /// as text; a sentence given no command offers no Copy.
    @Test func theWordsOfABannerAndACardCopy() throws {
        let banner = Banner(.error, title: "Sail could not reach dock.", line: "It is stopped.", look: .light)
        banner.frame = NSRect(x: 0, y: 0, width: 420, height: 80)
        #expect(try Self.copied(banner.said, in: banner, from: "could", to: "is stopped") == "could not reach dock.\nIt ")
        #expect(banner.said.command == nil && banner.said.copyControl.isHidden)
        let card = Card(look: .light)
        card.show(Self.ending, command: "kill 42284", tone: .error, button: "Try again")
        card.frame = NSRect(x: 0, y: 0, width: Card.width, height: 120)
        #expect(try Self.copied(card.said, in: card, from: "with", to: "then") == "with kill 42284, " && card.shown == Self.ending)
    }

    /// The command a banner is given is drawn as code on its wash, the copy icon right after it on
    /// its line, the banner as tall as its words; a press puts exactly the command on the pasteboard
    /// and shows it done. Words holding backticks they were not given as a command are drawn as
    /// written, with no copy icon.
    @Test func aCommandInABannerIsCodeAndCopiesWithOnePress() throws {
        let banner = Banner(.error, title: Self.ending, command: "kill 42284", action: SailButton("Try again", kind: .secondary, size: .small, look: .light, target: nil, action: nil), look: .light)
        banner.frame = NSRect(x: 0, y: 0, width: 420, height: 120)
        banner.layoutSubtreeIfNeeded()
        let said = banner.said, pasteboard = NSPasteboard(name: NSPasteboard.Name("said-command-\(UUID())"))
        said.pasteboard = pasteboard
        #expect(said.string == Self.ending && said.command == "kill 42284" && !said.copyControl.isHidden && said.copyControl.icon == .copy)
        let command = (said.text.string as NSString).range(of: "kill 42284")
        #expect(said.text.textStorage?.attribute(InlineCode.wash, at: command.location, effectiveRange: nil) as? NSColor == NSColor(Look.light.fillHover) && InlineCode.washes(in: said.text).count == 1, "code among words is not on the hover fill")
        let chip = try #require(InlineCode.washes(in: said.text).last?.box), icon = said.copyControl.frame
        #expect(abs(icon.midY - chip.midY) < 0.5 && icon.minX >= chip.maxX + 2 && icon.minX <= chip.maxX + 2 * SaidText.copyGap, "the icon at \(icon), the chip at \(chip)")
        #expect(abs(said.frame.height - said.text.fit(Double(said.frame.width))) < 0.5, "the icon took a row of its own: \(said.frame)")
        ControlsTests.press(said.copyControl)
        #expect(pasteboard.string(forType: .string) == "kill 42284" && said.copyControl.icon == .check)
        let named = Banner(.error, title: "The folder `a` b`c was not found.", look: .light)
        named.frame = NSRect(x: 0, y: 0, width: 420, height: 120)
        named.layoutSubtreeIfNeeded()
        #expect(named.said.string == "The folder `a` b`c was not found." && named.said.command == nil && named.said.copyControl.isHidden && InlineCode.washes(in: named.said.text).isEmpty)
    }

    /// A view that holds the keys and keeps what is typed to it: a terminal under a card.
    final class KeyTaker: NSView {
        var typed = ""

        override var acceptsFirstResponder: Bool {
            true
        }

        override func keyDown(with event: NSEvent) {
            typed += event.characters ?? ""
        }
    }

    /// A banner's words take the keys only from a press in them, never from a view giving them up,
    /// the key-view loop or being asked unclicked; pressed, they give them back to whoever held them
    /// on Escape, on a key typed (which reaches that holder), on a click elsewhere, and when the
    /// banner hides or leaves the window.
    @Test func theWordsOfABannerTakeTheKeysOnlyFromAClickAndGiveThemBack() throws {
        let banner = Banner(.error, title: Self.ending, command: "kill 42284", look: .light)
        banner.frame = NSRect(x: 0, y: 0, width: 420, height: 120)
        let taker = KeyTaker(frame: NSRect(x: 0, y: 150, width: 200, height: 22))
        let window = try Self.shown(banner, beside: taker)
        defer { window.orderOut(nil) }
        let said = banner.said
        window.makeFirstResponder(nil)
        window.selectNextKeyView(nil)
        window.selectNextKeyView(nil)
        #expect(window.firstResponder !== said.text, "the key-view loop gave the words the keys")
        window.makeFirstResponder(said.text)
        #expect(window.firstResponder !== said.text, "the words took the keys unclicked")
        try #require(window.makeFirstResponder(taker))
        func pressed() throws {
            try Self.drag(in: said, from: "with", to: "then")
            try #require(window.firstResponder === said.text, "a press in the words did not give them the keys")
        }
        try pressed()
        said.text.keyDown(with: try RowsTests.key(53, "\u{1b}"))
        #expect(window.firstResponder === taker && taker.typed.isEmpty, "Escape left the keys with \(String(describing: window.firstResponder)), typed \(taker.typed)")
        try pressed()
        said.text.keyDown(with: try RowsTests.key(0, "a"))
        #expect(window.firstResponder === taker && taker.typed == "a", "a key typed went to \(String(describing: window.firstResponder)), typed \(taker.typed)")
        try pressed()
        let content = try #require(window.contentView)
        let elsewhere = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: content.convert(NSPoint(x: 400, y: 190), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        said.text.clickedElsewhere(elsewhere)
        #expect(window.firstResponder === taker, "a click elsewhere left the keys with \(String(describing: window.firstResponder))")
        try pressed()
        banner.isHidden = true
        #expect(window.firstResponder === taker, "the banner hid with the keys")
        banner.isHidden = false
        try pressed()
        banner.removeFromSuperview()
        #expect(window.firstResponder === taker, "the banner left with the keys")
    }

    /// Disabled: the box and its text at 45%, the eyebrow and the help as they were.
    @Test func aDisabledFieldDimsOnlyItsBox() throws {
        let look = Look.light, canvas = NSColor(Tint(look.canvas))
        let field = try Self.field(look)
        field.isEnabled = false
        #expect(abs(Double(field.field.alphaValue) - 0.45) < 0.001 && field.paint.label == look.textSecondary)
        let fill = Self.colour(field, on: canvas, at: NSPoint(x: field.box.minX + 3, y: field.box.midY), scale: 2)
        #expect(Self.tells(fill, Self.swatch(canvas, [NSColor(Tint(look.surface))], opacity: 0.45, scale: 2), from: Self.swatch(canvas, [NSColor(look.separatorStrong)], scale: 2)),
                "the disabled box is \(fill)")
    }

    @Test func theSmallFieldIsTwentyEightOnTheCanvasAndSecureIsSecure() throws {
        let small = try Self.field(.light, size: .small)
        #expect(near(small.box.height, 28) && small.paint.fill == Tint(Look.light.canvas))
        let secure = try Self.field(.light, secure: true), plain = try Self.field(.light)
        #expect(secure.field is NSSecureTextField && !(plain.field is NSSecureTextField))
        #expect(plain.field.accessibilityLabel() == "Name")
    }

    // MARK: State square, keycap, spinner, skeleton

    /// The state square, 7 pt, at 1x and 2x: running is its outline alone in the tertiary ink, the
    /// canvas inside; stopped, ended, not created and unknown fill it grey in that ink; a failure
    /// the danger colour; a state under way the working ink; paused and no template the secondary
    /// ink.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)], [1.0, 2.0])
    func eachSquareIsItsState(_ named: (String, Look), _ scale: Double) {
        let (name, look) = named
        let canvas = NSColor(Tint(look.canvas)), bare = Self.swatch(canvas, [], scale: scale)
        let grey = look.textTertiary, working = SpinnerInk.working(look).arc
        let filled: [RunState: Tint] = [
            .stopped: grey, .ended: grey, .notCreated: grey, .unknown: grey, .error: Tint(look.error), .incomplete: Tint(look.error), .buildFailed: Tint(look.error),
            .starting: working, .stopping: working, .deleting: working, .creating: working, .building: working, .paused: look.textSecondary, .noTemplate: look.textSecondary,
        ]
        for state in RunState.allCases {
            let square = StateMark()
            square.frame = NSRect(x: 0, y: 0, width: StateMarkPaint.side, height: StateMarkPaint.side)
            square.paint(state, look: look)
            let middle = Self.colour(square, on: canvas, at: NSPoint(x: 3.5, y: 3.5), scale: scale)
            let edge = Self.colour(square, on: canvas, at: NSPoint(x: 0.25, y: 3.5), scale: scale)
            guard let ink = filled[state] else {
                let ring = Self.swatch(canvas, [NSColor(grey)], scale: scale)
                #expect(state == .running && Self.tells(middle, bare, from: ring) && Self.tells(edge, ring, from: bare), "\(name) \(scale)x running: inside \(middle), edge \(edge)")
                continue
            }
            let fill = Self.swatch(canvas, [NSColor(ink)], scale: scale)
            #expect(Self.tells(middle, fill, from: bare) && Self.tells(edge, fill, from: bare), "\(name) \(scale)x \(state): inside \(middle), edge \(edge)")
        }
    }

    /// An empty state with no body keeps no room for one: its action stands under its title as it
    /// would stand under a body, and it is that much shorter.
    /// The one state mark, pixel by pixel at 1x and 2x in both looks: 8 pt, its corners cut, a
    /// hollow one a hairline 1 pt wide inside the box and bare within, a filled one its ink through,
    /// needs you the ink with the selection's tint 3 pt round it, new the ink hollow.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)], [1.0, 2.0])
    func theStateMarkIsEightPointsWithCutCornersAndAHairline(_ named: (String, Look), _ scale: Double) {
        let (name, look) = named, canvas = NSColor(Tint(look.canvas)), bare = Self.swatch(canvas, [], scale: scale)
        func drawn(_ paint: StateMarkPaint, _ x: Double, _ y: Double) -> [Double] {
            Self.colour(StateMark(paint), on: canvas, at: NSPoint(x: x, y: y), scale: scale)
        }
        let info = Self.swatch(canvas, [NSColor(look.text)], scale: scale), new = StateMarkPaint.new(look)
        for (x, y) in [(0.25, 4.0), (0.75, 4), (7.75, 4), (4, 0.25), (4, 7.75)] {
            #expect(Self.tells(drawn(new, x, y), info, from: bare), "\(name) \(scale)x: the outline at \(x), \(y)")
        }
        for (x, y) in [(1.25, 4.0), (4, 4), (6.75, 4), (4, 1.25), (4, 6.75)] {
            #expect(Self.tells(drawn(new, x, y), bare, from: info), "\(name) \(scale)x: inside the outline at \(x), \(y)")
        }
        let error = Self.swatch(canvas, [NSColor(Tint(look.error))], scale: scale), failed = StateMarkPaint.failed(look)
        #expect(Self.tells(drawn(failed, 4, 4), error, from: bare) && Self.tells(drawn(failed, 0.25, 4), error, from: bare) && Self.tells(drawn(failed, 7.75, 2.25), error, from: bare))
        for (x, y) in [(0.25, 0.25), (7.75, 0.25), (0.25, 7.75), (7.75, 7.75)] {
            #expect(!drawn(failed, x, y).near(error) && !drawn(new, x, y).near(info), "\(name) \(scale)x: the corner at \(x), \(y) is square")
        }
        let needs = StateMarkPaint.needsYou(look), accent = Self.swatch(canvas, [NSColor(look.text)], scale: scale)
        let ring = Self.swatch(canvas, [NSColor(look.textSelection)], scale: scale)
        #expect(StateMark(needs).frame.size == NSSize(width: 14, height: 14) && StateMark(new).frame.size == NSSize(width: 8, height: 8))
        #expect(Self.tells(drawn(needs, 7, 7), accent, from: ring) && Self.tells(drawn(needs, 3.25, 7), accent, from: ring) && Self.tells(drawn(needs, 10.75, 7), accent, from: ring))
        #expect(Self.tells(drawn(needs, 2.75, 7), ring, from: accent) && Self.tells(drawn(needs, 0.25, 7), ring, from: bare) && Self.tells(drawn(needs, 13.75, 7), ring, from: bare))
    }

    /// A list turned right to left mirrors the heads it makes, as it does its rows and cells: the
    /// words start at the trailing inset and the count stands before them.
    @Test func aListRightToLeftMirrorsItsHeads() throws {
        let list = SailList(rowStyle: .list, look: .light, mono: try Self.mono())
        list.userInterfaceLayoutDirection = .rightToLeft
        list.entries = [.head("Passkeys", count: 2)]
        let head = try #require(list.tableView(list, viewFor: nil, row: 0) as? HeadCell, "no head made")
        head.frame = NSRect(x: 0, y: 0, width: 400, height: 28)
        let title = head.titleFrame, count = head.countFrame
        #expect(head.userInterfaceLayoutDirection == .rightToLeft && near(title.maxX, 400 - head.leading) && count.maxX < title.minX, "the head's words \(title), its count \(count) in 400 pt")
    }

    /// The keycap: a 1 pt edge on top, a 2 pt foot.
    @Test func theKeycapHasAFoot() throws {
        let look = Look.light, canvas = NSColor(Tint(look.canvas))
        let key = Keycap("⌘N", look: look, mono: try Self.mono())
        key.frame = NSRect(origin: .zero, size: key.intrinsicContentSize)
        let height = Double(key.frame.height), middle = Double(key.frame.width) / 2
        let edge = Self.swatch(canvas, [NSColor(Tint(look.surface)), NSColor(look.separatorStrong)], scale: 2)
        let face = Self.swatch(canvas, [NSColor(Tint(look.surface))], scale: 2)
        let top = Self.colour(key, on: canvas, at: NSPoint(x: middle, y: 0.5), scale: 2)
        let under = Self.colour(key, on: canvas, at: NSPoint(x: middle, y: 1.5), scale: 2)
        let foot = Self.colour(key, on: canvas, at: NSPoint(x: middle, y: height - 1.5), scale: 2)
        let over = Self.colour(key, on: canvas, at: NSPoint(x: middle, y: height - 2.5), scale: 2)
        #expect(Self.tells(top, edge, from: face) && Self.tells(under, face, from: edge) && Self.tells(foot, edge, from: face) && Self.tells(over, face, from: edge),
                "the keycap's edge, face, foot and face: \(top) \(under) \(foot) \(over)")
    }

    /// Starting pulses, running does not; a spinner turns; with Reduce Motion neither moves, and
    /// they go on once it is off again.
    @Test func pulsesAndSpinnersFollowReduceMotion() throws {
        let motion = Motion.shared, was = motion.reduced
        defer { motion.reduced = was }
        motion.reduced = false
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let (window, _) = Self.window(holding: holder, on: .white)
        defer { window.orderOut(nil) }
        let starting = StateMark(), running = StateMark()
        starting.paint(.starting, look: .light)
        running.paint(.running, look: .light)
        let spinner = Spinner(look: .light)
        let busy = SailButton("Open", kind: .primary, look: .light, target: nil, action: nil)
        for view in [starting, running, spinner, busy] as [NSView] {
            holder.addSubview(view)
        }
        busy.fly("Opening")
        func moving() -> [Bool] {
            [starting.layer?.animation(forKey: Motion.pulseKey) != nil, running.layer?.animation(forKey: Motion.pulseKey) != nil, spinner.ring.isTurning, busy.spinner.isTurning]
        }
        #expect(moving() == [true, false, true, true])
        motion.reduced = true
        #expect(moving() == [false, false, false, false])
        motion.reduced = false
        #expect(moving() == [true, false, true, true])
    }

    /// A skeleton shows only after 150 ms, then pulses.
    @Test func aSkeletonWaitsThenPulses() async throws {
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let (window, _) = Self.window(holding: holder, on: .white)
        defer { window.orderOut(nil) }
        let bar = Skeleton(width: 64, look: .light)
        holder.addSubview(bar)
        #expect(bar.alphaValue == 0)
        let shown = await Self.until(2) { bar.alphaValue == 1 }
        #expect(shown && (bar.layer?.animation(forKey: Motion.pulseKey) != nil) == !Motion.shared.reduced)
    }

    /// A spinner on its own and a busy button's draw nothing for 150 ms after their work begins, so a fast act shows none, then
    /// the ring; a button that goes busy again waits again.
    @Test func aSpinnerShowsOnlyAfterTheDelay() async throws {
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let (window, _) = Self.window(holding: holder, on: .white)
        defer { window.orderOut(nil) }
        let spinner = Spinner(look: .light), busy = SailButton("Open", kind: .primary, look: .light, target: nil, action: nil)
        holder.addSubview(busy)
        holder.addSubview(spinner)
        busy.fly("Opening")
        #expect(spinner.ring.waiting && spinner.ring.arc.isHidden && busy.spinner.waiting && busy.spinner.track.isHidden)
        let shown = await Self.until(2) { !spinner.ring.waiting && !busy.spinner.waiting }
        #expect(shown && !spinner.ring.arc.isHidden && !busy.spinner.arc.isHidden)
        busy.fly(nil)
        busy.fly("Opening")
        #expect(busy.spinner.waiting, "a second act waits again")
        busy.fly(nil)
        #expect(!busy.spinner.waiting)
    }

    /// The drive's record of loaders: each stage a loader stands at, and how often it showed past quiet since it was watched; a
    /// loader that left stands nowhere.
    @Test func theLoaderLogCountsShowings() {
        let log = LoaderLog.shared, id = "test.loader"
        log.watch(id)
        log.stands(id, at: .quiet)
        log.left(id)
        #expect(log.shown[id] == 0 && log.standing[id] == nil, "a fast answer showed nothing")
        log.stands(id, at: .quiet)
        log.stands(id, at: .skeleton)
        log.stands(id, at: .slow)
        #expect(log.shown[id] == 1 && log.standing[id] == .slow)
        log.left(id)
        #expect(log.standing[id] == nil)
    }

    /// Mast's `Logo` (`icons.tsx`) as its source writes it: the view box, the sigma's path and
    /// stroke, the flare's line and stroke.
    static let mastLogo = (viewBox: "0 0 100 100", sigma: "M 80 28 L 14 28 L 50 58 L 14 88 L 80 88", sigmaWidth: "15", flare: "32 8 68 8", flareWidth: "7")

    /// The numbers in Mast's words, its path's letters left out.
    static func numbers(_ words: String) -> [Double] {
        words.split(separator: " ").compactMap { Double($0) }
    }

    /// The mark is Mast's, number for number and where Mast draws it, read from Mast's own words
    /// (``mastLogo``), never from the mark's code. Drawing, Mast's box is the mark's side; still, it
    /// stands 25 units in on the 150-unit tile, which is Sail's own.
    @Test(arguments: [44.0, 28.0])
    func theMarkIsMastsNumberForNumber(_ side: Double) throws {
        func points(_ words: String) -> [CGPoint] {
            let numbers = Self.numbers(words)
            return stride(from: 0, to: numbers.count, by: 2).map { CGPoint(x: numbers[$0], y: numbers[$0 + 1]) }
        }
        let logo = Self.mastLogo, box = Self.numbers(logo.viewBox)[2], sigma = points(logo.sigma), flare = points(logo.flare)
        let strokes = (sigma: Self.numbers(logo.sigmaWidth)[0], flare: Self.numbers(logo.flareWidth)[0])
        try #require(sigma.count == 5 && flare.count == 2 && box == 100)
        func points(_ path: CGPath?) -> [CGPoint] {
            var found: [CGPoint] = []
            path?.applyWithBlock { element in
                if [.moveToPoint, .addLineToPoint].contains(element.pointee.type) { found.append(element.pointee.points[0]) }
            }
            return found
        }
        func same(_ drawn: [CGPoint], _ mast: [CGPoint], scale: Double, inset: Double) -> Bool {
            drawn.count == mast.count && zip(drawn, mast).allSatisfy { abs($0.x - ($1.x + inset) * scale) < 1e-9 && abs($0.y - ($1.y + inset) * scale) < 1e-9 }
        }
        for (presentation, scale, inset) in [(BrandMark.Presentation.drawing(label: nil), side / box, 0.0), (.still, side / 150, 25.0)] {
            let mark = BrandMark(presentation, side: side, look: .light, mono: try Self.mono())
            #expect(same(points(mark.sigma.path), sigma, scale: scale, inset: inset), "\(presentation) sigma: \(points(mark.sigma.path))")
            #expect(same(points(mark.line.path), flare, scale: scale, inset: inset), "\(presentation) flare: \(points(mark.line.path))")
            #expect(abs(mark.sigma.lineWidth - strokes.sigma * scale) < 1e-9 && abs(mark.line.lineWidth - strokes.flare * scale) < 1e-9, "\(presentation) strokes \(mark.sigma.lineWidth), \(mark.line.lineWidth)")
            #expect(mark.sigma.lineCap == .round && mark.sigma.lineJoin == .round && mark.line.lineCap == .round)
        }
        let still = BrandMark(.still, side: side, look: .light, mono: try Self.mono())
        #expect(still.tile.path?.boundingBox == CGRect(x: 0, y: 0, width: side, height: side) && !still.tile.isHidden)
    }

    static func until(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
        }
        return true
    }
}

/// A window that says it is key, as the person's front window is, or not; a test process's own
/// windows cannot be made key.
final class TestWindow: NSWindow {
    var key = true {
        didSet { contentView?.needsDisplay = true }
    }

    override var isKeyWindow: Bool {
        key
    }
}

final class Presses: NSObject {
    var count = 0

    @objc func press(_: Any?) {
        count += 1
    }
}

/// `view` on `base`, flipped, so points are read from the top left.
final class Backdrop: NSView {
    private let base: NSColor

    init(_ base: NSColor, holding view: NSView) {
        self.base = base
        super.init(frame: NSRect(origin: .zero, size: view.frame.size))
        view.setFrameOrigin(.zero)
        addSubview(view)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func draw(_: NSRect) {
        base.setFill()
        NSBezierPath(rect: bounds).fill()
    }

    func drawn(scale: Double) -> NSBitmapImageRep? {
        layoutSubtreeIfNeeded()
        guard bounds.width > 0, bounds.height > 0, let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        image.size = bounds.size
        cacheDisplay(in: bounds, to: image)
        return image
    }

    /// The 0–255 sRGB channels drawn at `point`, in points from the top left.
    func colour(at point: NSPoint, scale: Double) -> [Double] {
        guard let image = drawn(scale: scale),
              let colour = image.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB)
        else { return [] }
        return [colour.redComponent, colour.greenComponent, colour.blueComponent].map { ($0 * 255).rounded() }
    }

    /// The colours along the row `y` points down, from `start` to `end`, every pixel, drawn once.
    func colours(along y: Double, from start: Double, to end: Double, scale: Double) -> [[Double]] {
        guard let image = drawn(scale: scale) else { return [] }
        return stride(from: Int(start * scale), to: Int(end * scale), by: 1).compactMap { x in
            image.colorAt(x: x, y: Int(y * scale))?.usingColorSpace(.sRGB).map { [$0.redComponent, $0.greenComponent, $0.blueComponent].map { ($0 * 255).rounded() } }
        }
    }

    /// The rectangle, in points from the top left, of the pixels darker than mid grey drawn at
    /// `scale`: the ink.
    func ink(in region: NSRect? = nil, darkerThan limit: Double = 300, scale: Double = 2) -> NSRect? {
        guard let image = drawn(scale: scale) else { return nil }
        var found: NSRect?
        for y in 0 ..< image.pixelsHigh {
            for x in 0 ..< image.pixelsWide {
                let pixel = NSRect(x: Double(x) / scale, y: Double(y) / scale, width: 1 / scale, height: 1 / scale)
                guard region.map({ $0.contains(NSPoint(x: pixel.midX, y: pixel.midY)) }) ?? true,
                      let colour = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      Double(colour.redComponent + colour.greenComponent + colour.blueComponent) * 255 < limit
                else { continue }
                found = found.map { $0.union(pixel) } ?? pixel
            }
        }
        return found
    }
}

/// `layers` composed over `base` as a control composes its drawing, at `opacity` as a whole.
final class Swatch: NSView {
    private let base: NSColor
    private let layers: [NSColor]
    private let opacity: Double

    init(_ base: NSColor, _ layers: [NSColor], opacity: Double) {
        self.base = base
        self.layers = layers
        self.opacity = opacity
        super.init(frame: NSRect(x: 0, y: 0, width: 4, height: 4))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_: NSRect) {
        base.setFill()
        NSBezierPath(rect: bounds).fill()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setAlpha(opacity)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        for layer in layers {
            layer.setFill()
            NSBezierPath(rect: bounds).fill()
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    func colour(at point: NSPoint, scale: Double) -> [Double] {
        let holder = Backdrop(.clear, holding: self)
        return holder.colour(at: point, scale: scale)
    }
}

extension [Double] {
    /// Within 3 of `other` in every channel: a colour drawn and read back.
    func near(_ other: [Double]) -> Bool {
        count == other.count && zip(self, other).allSatisfy { abs($0 - $1) <= 3 }
    }
}

/// Measured geometry agrees within half a point: never compared exactly, as layout and conversions
/// round.
func near(_ a: CGFloat, _ b: CGFloat) -> Bool {
    abs(a - b) < 0.5
}

func near(_ a: NSPoint, _ b: NSPoint) -> Bool {
    near(a.x, b.x) && near(a.y, b.y)
}

func near(_ a: NSRect, _ b: NSRect) -> Bool {
    near(a.origin, b.origin) && near(a.width, b.width) && near(a.height, b.height)
}
