import AppKit
import SailAPI
import SailChat
@testable import SailControls
import SailKitTestSupport
import SailLook
import SailVT
@testable import SailShell
import SailWorkbench
import Testing

/// Every clickable control the shell draws by hand answers the pointer as the shared controls do:
/// the hover fill under it (a quiet button's, Mast's `--surface-hover`), the pressed fill while
/// held where it has a press of its own, an ink edge on a bordered one; nothing while disabled.
/// The pointer is put over each through its ``Hover``, as the window server's events reach it.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct HoverTests {
    /// A tab under the pointer shows its × and its shape at half strength, its title as it was.
    @Test(arguments: [Look.light, .dark])
    func aTabUnderThePointerShowsOnlyItsClose(_ look: Look) throws {
        let tab = TabButton(id: TabID(1), look: look)
        tab.show(TabStrip.Item(id: TabID(1), title: "harbor · dock", zoomed: false), selected: false, look: look)
        #expect(tab.close.isHidden && tab.drawnInk.fill == nil && tab.label.textColor == NSColor(look.textSecondary))
        Hover.put(over: tab, true)
        #expect(!tab.close.isHidden, "the pointer over the tab did not show its ×")
        #expect(tab.drawnInk.fill == nil && tab.shapeInk.fill == Tint(look.chrome.blended(toward: look.canvas, by: 0.5)) && tab.shapeInk.edge == nil && tab.label.textColor == NSColor(look.textSecondary),
                "a hovered tab is not its shape at half strength, or took an ink")
        Hover.put(over: tab, false)
        #expect(tab.close.isHidden)
    }

    /// The strip's +, All Tabs and a tab's × take a quiet button's fills, under the pointer and
    /// pressed by a click, which highlights the cell, not the button.
    @Test func theStripsButtonsTakeAQuietButtonsFills() throws {
        let look = Look.dark, strip = TabStrip(look: look, mono: try LabelFont(directory: LookTests.fonts))
        for button in [strip.add, strip.count, TabButton(id: TabID(1), look: look).close] {
            button.paint(look)
            #expect(button.layer?.backgroundColor == NSColor.clear.cgColor)
            Hover.put(over: button, true)
            #expect(button.layer?.backgroundColor == NSColor(look.fillHover).cgColor, "\(button.toolTip ?? "")")
            let cell = try #require(button.cell)
            cell.highlight(true, withFrame: button.bounds, in: button)
            #expect(button.layer?.backgroundColor == NSColor(look.fillPressed).cgColor, "\(button.toolTip ?? ""): a click's press drew no pressed fill")
            cell.highlight(false, withFrame: button.bounds, in: button)
            #expect(button.layer?.backgroundColor == NSColor(look.fillHover).cgColor, "\(button.toolTip ?? ""): let go, the press stayed")
            Hover.put(over: button, false)
            #expect(button.layer?.backgroundColor == NSColor.clear.cgColor)
        }
    }

    /// The bar's Files and ⋯, in the panel's header too, light under the pointer's own enter
    /// events over their box, take the pressed fill from a click's press, keep the hover through a
    /// change of look (the bar repaints in place), and go dark when the pointer leaves.
    @Test func theBarsFilesAndMoreAnswerThePointer() throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, bench) = try FilesPanelTests.shell(door)
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = bench
        defer { window.orderOut(nil) }
        func pointer(_ type: NSEvent.EventType, over button: SailButton) throws -> NSEvent {
            let at = button.convert(NSPoint(x: button.box.midX, y: button.box.midY), to: nil)
            return try #require(NSEvent.enterExitEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        }
        for shown in [false, true] {
            if shown { bench.toggleFiles(nil) }
            bench.layoutSubtreeIfNeeded()
            for button in [bench.bar.files, bench.bar.more] {
                bench.look = .light
                let hover = try #require(Hover.of(button)), name = "\(button.toolTip ?? button.title), files shown \(shown)"
                func lit(_ look: Look) -> Tint? {
                    button.held ? look.fillPressed : look.fillHover
                }
                hover.mouseEntered(with: try pointer(.mouseEntered, over: button))
                #expect(button.hovered && button.paint.fill == lit(.light), "\(name): under the pointer it stands on \(String(describing: button.paint.fill))")
                let cell = try #require(button.cell)
                cell.highlight(true, withFrame: button.bounds, in: button)
                #expect(button.paint.fill == Look.light.fillPressed, "\(name): a click's press drew \(String(describing: button.paint.fill))")
                cell.highlight(false, withFrame: button.bounds, in: button)
                bench.look = .dark
                #expect(button.hovered && button.paint.fill == lit(.dark), "\(name): a change of look took its hover: \(button.paint)")
                hover.mouseExited(with: try pointer(.mouseExited, over: button))
                #expect(!button.hovered && button.paint.fill == (button.held ? Look.dark.fillPressed : nil), "\(name): left, it stands on \(String(describing: button.paint.fill))")
            }
        }
        _ = shell
    }

    /// Files, moved 4 pt under a still pointer as the files panel shows, goes dark where the
    /// pointer is now off its box, and lights again as the panel hides and Files comes back.
    @Test func theBarsFilesFollowsAStillPointerAsThePanelToggles() throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, bench) = try FilesPanelTests.shell(door)
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = bench
        defer { window.orderOut(nil) }
        bench.layoutSubtreeIfNeeded()
        let files = bench.bar.files, resting = NSPoint(x: files.box.minX + 1, y: files.box.midY), at = files.convert(resting, to: nil)
        bench.bar.pointer = { at }
        let entered = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: at, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        try #require(Hover.of(files)).mouseEntered(with: entered)
        try #require(files.hovered, "Files did not light under the pointer")
        bench.toggleFiles(nil)
        bench.layoutSubtreeIfNeeded()
        try #require(files.convert(at, from: nil).x < files.box.minX, "Files did not move from under the pointer")
        #expect(!files.hovered, "Files moved from under the pointer kept its hover")
        bench.toggleFiles(nil)
        bench.layoutSubtreeIfNeeded()
        #expect(files.hovered, "Files come back under the pointer stayed dark")
        _ = shell
    }

    /// Tabs moved under a still pointer answer it where they now are: the tab a close slides under
    /// the pointer shows its ×, so a second click there closes it too, and two steps of a sideways
    /// scroll (the first only insets the row past the leading fade) move the hover onto the tab
    /// they bring under the pointer.
    @Test func tabsMovedUnderAStillPointerAnswerIt() throws {
        for (count, closing) in [(3, true), (12, false)] {
            let strip = try TitleBarAndMarkTests.shown(count, selected: 1)
            let window = NSWindow(contentRect: strip.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = strip
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            strip.layoutSubtreeIfNeeded()
            let second = strip.tabs[1], resting = NSPoint(x: second.bounds.midX, y: second.bounds.midY), at = second.convert(resting, to: nil)
            strip.pointer = { at }
            try ChatCardsTests.enter(second, at: resting)
            try #require(second.hovering && !second.close.isHidden, "the tab did not show its × under the pointer")
            if closing {
                strip.show(TitleBarAndMarkTests.items(count).filter { $0.id != second.id }, selected: TabID(1))
                strip.layoutSubtreeIfNeeded()
            } else {
                try TitleBarAndMarkTests.scroll(strip, -1)
                try TitleBarAndMarkTests.scroll(strip, -1)
            }
            let under = try #require(strip.tabs.first { !$0.isHidden && $0.convert($0.bounds, to: nil).contains(at) }, "no tab came under the pointer")
            try #require(under !== second, "the tabs did not move")
            #expect(under.hovering && !under.close.isHidden && !strip.tabs.contains { $0 !== under && $0.hovering }, "\(closing ? "after a close" : "after a sideways scroll") the hover is on \(strip.tabs.filter(\.hovering).map(\.id)), not on \(under.id) under the pointer")
        }
    }

    /// A rail item under the pointer takes the hover fill on its wash and its icon in ink; the
    /// chosen one keeps its tile.
    @Test func aRailItemUnderThePointerTakesTheHoverFill() throws {
        let look = Look.light, rail = Rail(look: look)
        rail.show(.workspaces)
        let sessions = try #require(rail.button(.sessions) as? RailButton), workspaces = try #require(rail.button(.workspaces) as? RailButton)
        #expect(rail.wash(.sessions)?.layer?.backgroundColor == NSColor.clear.cgColor)
        Hover.put(over: sessions, true)
        Hover.put(over: workspaces, true)
        #expect(rail.wash(.sessions)?.layer?.backgroundColor == NSColor(look.fillHover).cgColor, "the item under the pointer is not washed")
        #expect(rail.wash(.workspaces)?.layer?.backgroundColor == NSColor(look.fillChosen).cgColor, "the chosen item lost its tile")
        let cell = try #require(sessions.cell)
        cell.highlight(true, withFrame: sessions.bounds, in: sessions)
        #expect(rail.wash(.sessions)?.layer?.backgroundColor == NSColor(look.fillPressed).cgColor, "a click's press drew no pressed fill")
        cell.highlight(false, withFrame: sessions.bounds, in: sessions)
        Hover.put(over: sessions, false)
        #expect(rail.wash(.sessions)?.layer?.backgroundColor == NSColor.clear.cgColor)
    }

    /// A New Session row under the pointer stands on the hover fill with a row's rounded corners,
    /// as a sidebar's row does: its corner bare, its middle filled.
    @Test func aNewSessionRowUnderThePointerStandsOnTheHoverFill() throws {
        let look = Look.light
        let row = NewSessionRow(.shell, name: "Shell", line: "", tile: .icon(.terminal), chosen: false, off: false, look: look, mono: try LabelFont(directory: LookTests.fonts), direction: .leftToRight)
        row.frame = NSRect(x: 0, y: 0, width: 240, height: NewSessionView.row)
        #expect(row.fill == nil)
        Hover.put(over: row, true)
        #expect(row.fill == look.fillHover)
        let image = try #require(row.bitmapImageRepForCachingDisplay(in: row.bounds))
        row.cacheDisplay(in: row.bounds, to: image)
        let scale = Double(image.pixelsWide) / Double(row.bounds.width)
        func alpha(_ x: Double, _ y: Double) -> Double {
            Double(image.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? 0)
        }
        #expect(alpha(0, 0) == 0 && alpha(200, NewSessionView.row / 2) > 0, "the fill's corner is \(alpha(0, 0)) opaque, its middle \(alpha(200, NewSessionView.row / 2))")
    }

    /// The + saying "Asking" is in flight and does not answer the pointer.
    @Test func aPlusInFlightDoesNotAnswerThePointer() {
        let plus = SailButton(icon: .plus, label: "New Session", kind: .quiet, size: .row, look: .light, target: nil, action: nil)
        plus.fly(NewSessionWords.asking)
        Hover.put(over: plus, true)
        #expect(plus.paint.fill == nil && plus.paint.label == Look.light.textSecondary, "the + in flight took \(plus.paint)")
    }

    /// An agent's check and a New Session row take the pressed fill while a press is held on them,
    /// as a button does, give it up dragged off and take it again dragged back; let go, they are
    /// at rest.
    @Test func anAgentsCheckAndANewSessionRowShowTheirPress() throws {
        let look = Look.light, window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        let check = AgentCheck("Claude Code", look: look)
        let row = NewSessionRow(.shell, name: "Shell", line: "", tile: .icon(.terminal), chosen: false, off: false, look: look, mono: try LabelFont(directory: LookTests.fonts), direction: .leftToRight)
        for (view, fill) in [(check as NSView, { check.paint.fill }), (row, { row.press })] {
            view.frame = NSRect(x: 0, y: 0, width: 240, height: NewSessionView.row)
            window.contentView?.addSubview(view)
            defer { view.removeFromSuperview() }
            let middle = NSPoint(x: view.bounds.midX, y: view.bounds.midY), off = NSPoint(x: -20, y: view.bounds.midY)
            view.mouseDown(with: try UserMenuTests.mouse(.leftMouseDown, at: middle, in: view))
            #expect(fill() == look.fillPressed, "\(type(of: view)) held drew \(String(describing: fill()))")
            view.mouseDragged(with: try UserMenuTests.mouse(.leftMouseDragged, at: off, in: view))
            #expect(fill() != look.fillPressed, "\(type(of: view)) dragged off kept its press")
            view.mouseDragged(with: try UserMenuTests.mouse(.leftMouseDragged, at: middle, in: view))
            #expect(fill() == look.fillPressed, "\(type(of: view)) dragged back took no press")
            view.mouseUp(with: try UserMenuTests.mouse(.leftMouseUp, at: middle, in: view))
            #expect(fill() != look.fillPressed, "\(type(of: view)) let go kept its press")
        }
    }

    /// The chosen New Session row, in both looks: on the chosen tile, its check at the end in ink
    /// and not one accent pixel in the row; a press held on it lays the pressed fill over the tile,
    /// so the row takes more ink than at rest rather than less.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aChosenNewSessionRowHasAnInkCheckAndItsPressShows(_ name: String, _ look: Look) throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        let row = NewSessionRow(.shell, name: "Shell", line: "", tile: .icon(.terminal), chosen: true, off: false, look: look, mono: try LabelFont(directory: LookTests.fonts), direction: .leftToRight)
        row.frame = NSRect(x: 0, y: 0, width: 240, height: NewSessionView.row)
        window.contentView?.addSubview(row)
        #expect(row.fill == look.fillChosen && row.drawnMarks == [.chosenTile], "\(name): the chosen row counts \(row.drawnMarks)")
        let scale = 2.0, rest = try FilesChangeTests.drawn(row, scale: scale)
        let ink = try #require(NSColor(look.text).usingColorSpace(.sRGB))
        var accented = 0, inked = 0
        for x in 0 ..< rest.pixelsWide {
            for y in 0 ..< rest.pixelsHigh {
                guard let pixel = rest.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), pixel.alphaComponent > 0.3 else { continue }
                if pixel.redComponent - pixel.greenComponent > 0.25 && pixel.redComponent - pixel.blueComponent > 0.3 { accented += 1 }
                let near = abs(pixel.redComponent - ink.redComponent) + abs(pixel.greenComponent - ink.greenComponent) + abs(pixel.blueComponent - ink.blueComponent) < 0.3
                if near && Double(x) / scale > 240 - NewSessionRow.gap - NewSessionRow.check { inked += 1 }
            }
        }
        #expect(accented == 0 && inked > 0, "\(name): \(accented) accent pixels in the chosen row, \(inked) ink pixels in its check")
        let middle = NSPoint(x: 160, y: row.bounds.midY)
        row.mouseDown(with: try UserMenuTests.mouse(.leftMouseDown, at: middle, in: row))
        let held = try FilesChangeTests.drawn(row, scale: scale)
        row.mouseUp(with: try UserMenuTests.mouse(.leftMouseUp, at: middle, in: row))
        let alpha = { (image: NSBitmapImageRep) in Double(image.colorAt(x: Int(160 * scale), y: Int(Double(row.bounds.midY) * scale))?.alphaComponent ?? 0) }
        #expect(alpha(held) > alpha(rest) + 0.05, "\(name): the chosen row pressed is \(alpha(held)) ink, at rest \(alpha(rest))")
    }

    /// What a chat's card offers to click answers the pointer: a choice stands on a row's hover
    /// fill (a chosen one stands on the chosen tile), and the Always Allow line's words and chevron
    /// step up to the secondary ink.
    @Test func aCardsChoicesAndItsLineAnswerThePointer() throws {
        let ink = try ChatPaneTests.ink, look = ink.look
        let choice = ChoiceRow(label: "Yes", about: nil, multiple: false, ink: ink)
        #expect(choice.fill == nil)
        Hover.put(over: choice, true)
        #expect(choice.fill == look.fillHover, "a choice under the pointer stands on \(String(describing: choice.fill))")
        choice.show(chosen: true, words: "")
        #expect(choice.fill == look.fillChosen, "a chosen choice under the pointer is not on the chosen tile")
        let line = Disclosure(ChatWords.alwaysKeeps, ink: ink)
        #expect(line.wordsInk == look.textTertiary)
        Hover.put(over: line, true)
        #expect(line.wordsInk == look.textSecondary && line.words.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor(look.textSecondary))
    }

    /// A card's choice and its What Always Allow keeps line show their press while it is held and
    /// give it up dragged off; they act only let go over themselves, as a button does.
    @Test func aChoiceAndTheAlwaysLineShowTheirPressAndActOnRelease() throws {
        let ink = try ChatPaneTests.ink, look = ink.look, window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        let choice = ChoiceRow(label: "Blue", about: nil, multiple: false, ink: ink), line = Disclosure(ChatWords.alwaysKeeps, ink: ink)
        var acted = 0
        choice.onChoose = { acted += 1 }
        line.onToggle = { acted += 1 }
        for (view, pressed) in [(choice as NSView, { choice.fill == look.fillPressed }), (line, { line.wordsInk == look.text })] {
            view.frame = NSRect(x: 0, y: 0, width: 240, height: 40)
            window.contentView?.addSubview(view)
            defer { view.removeFromSuperview() }
            acted = 0
            let middle = NSPoint(x: view.bounds.midX, y: view.bounds.midY), off = NSPoint(x: -20, y: view.bounds.midY)
            view.mouseDown(with: try UserMenuTests.mouse(.leftMouseDown, at: middle, in: view))
            #expect(pressed() && acted == 0, "\(type(of: view)) held drew no press, or acted on the press")
            view.mouseDragged(with: try UserMenuTests.mouse(.leftMouseDragged, at: off, in: view))
            #expect(!pressed(), "\(type(of: view)) dragged off kept its press")
            view.mouseUp(with: try UserMenuTests.mouse(.leftMouseUp, at: off, in: view))
            #expect(acted == 0, "\(type(of: view)) let go off it acted")
            view.mouseDown(with: try UserMenuTests.mouse(.leftMouseDown, at: middle, in: view))
            view.mouseUp(with: try UserMenuTests.mouse(.leftMouseUp, at: middle, in: view))
            #expect(!pressed() && acted == 1, "\(type(of: view)) let go over it acted \(acted) times")
        }
    }

    /// An agent's check under the pointer turns its edge to ink, as a bordered control's; disabled,
    /// it does not.
    @Test func anAgentsCheckUnderThePointerTurnsItsEdgeToInk() throws {
        let look = Look.light, check = AgentCheck("Claude Code", look: look)
        #expect(check.paint.edge == look.separatorStrong)
        Hover.put(over: check, true)
        #expect(check.paint.edge == look.text)
        check.isEnabled = false
        #expect(check.paint.edge == look.separatorStrong, "a disabled check answers the pointer")
    }
}
