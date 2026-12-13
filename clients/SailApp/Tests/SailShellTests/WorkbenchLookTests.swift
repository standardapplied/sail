import AppKit
import Foundation
import SailControls
import SailKitTestSupport
import SailLook
import SailRenderer
import SailVT
@testable import SailShell
import SailTerminalView
import SailTestPasskey
import SailWorkbench
import Testing

/// The workbench's controls in the Sail look, never the system's accent (the runner's accent is
/// graphite, so each colour is asserted, not only seen); every command in the menu with the
/// table's key (W8); no pane's view added anywhere but its tab's view (W2, scenario 33).
@MainActor @Suite struct WorkbenchLookTests {
    init() {
        ExitWatch.install()
    }

    static func shell(_ look: Look, defaults: UserDefaults? = nil) throws -> ShellApp {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-tabs-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let passkey = SoftwarePasskey(file: folder.appending(path: "passkey.json"))
        return try ShellApp(fonts: LookTests.fonts, helper: nil, look: look, passkeys: { _ in passkey }, defaults: defaults ?? ReattachTests.defaults())
    }

    static func items() -> [TabStrip.Item] {
        [TabStrip.Item(id: TabID(1), title: "api", zoomed: false), TabStrip.Item(id: TabID(2), title: "This Mac", zoomed: true)]
    }

    @Test(arguments: [("dark", Look.dark), ("light", Look.light)])
    func theStripsTabsAreTheLooks(_ name: String, _ look: Look) throws {
        let shell = try Self.shell(look)
        let strip = shell.thisMac.strip
        strip.showsTabs = true
        strip.show(Self.items(), selected: TabID(1))
        let selected = try #require(strip.tabs.first), other = try #require(strip.tabs.last)
        #expect(strip.layer?.backgroundColor == nil, "\(name): the strip draws a ground over the window's chrome and the card's edge")
        #expect(selected.shapeInk.fill == Tint(look.canvas) && selected.shapeInk.edge == look.cardEdge && !selected.shape.isHidden, "\(name): the selected tab is not the card's colour")
        #expect(selected.label.textColor == NSColor(look.text))
        #expect(selected.label.font == NSFont.interface(.labelStrong), "\(name): the selected title is not semibold")
        #expect(other.label.font == NSFont.interface(.label))
        strip.frame = NSRect(x: 0, y: 0, width: 600, height: ShellApp.titleRow)
        strip.layoutSubtreeIfNeeded()
        selected.layoutSubtreeIfNeeded()
        #expect(strip.isFlipped && !selected.isFlipped, "\(name): the tab's own y no longer runs up from its foot")
        let width = Double(selected.bounds.width), drawn = try #require(selected.shape.path?.boundingBoxOfPath)
        #expect(width > 2 * Look.Corner.control, "\(name): the tab was not laid out (\(width) pt wide)")
        #expect(abs(Double(drawn.minX) + TabButton.foot) <= 0.5 && abs(Double(drawn.maxX) - width - TabButton.foot) <= 0.5 && abs(Double(drawn.minY)) <= 0.5 && abs(Double(drawn.maxY) - Double(selected.bounds.height)) <= 0.5,
                "\(name): the selected shape \(drawn) is not the tab's frame and a 6 pt foot each side, down to its foot")
        #expect(selected.drawnMarks.allSatisfy { if case .neutralFill = $0 { return true } else { return false } } && other.drawnMarks.isEmpty,
                "\(name): the tabs draw \(selected.drawnMarks) and \(other.drawnMarks), an accent in the strip")
        #expect(other.shape.isHidden && other.outline.isHidden, "\(name): an unselected tab is not flat")
        #expect(other.label.textColor == NSColor(look.textSecondary))
        #expect(selected.close.isHidden && other.close.isHidden, "\(name): a close button shows without the pointer on its tab")
        Hover.put(over: other, true)
        #expect(other.shapeInk.fill == look.fillHover && !other.shape.isHidden && other.label.textColor == NSColor(look.textSecondary),
                "\(name): a hovered tab is not its shape at half strength")
        #expect(!other.close.isHidden)
        for button in [selected.close, other.close, strip.add] {
            #expect(!button.isBordered, "\(name): \(button.tip ?? "") draws the system's bezel")
            #expect(button.focusRingType == .none, "\(name): \(button.tip ?? "") draws the system's focus ring")
            #expect(button.contentTintColor == nil && button.image?.isTemplate == false, "\(name): \(button.tip ?? "") is a tinted template")
            let symbol = button === strip.add ? "plus" : "xmark"
            #expect(button.image === TabButton.symbol(symbol, accessibility: button.tip ?? "", colour: look.textSecondary), "\(name): \(button.tip ?? "") is not textSecondary")
            #expect(button.keyEquivalent.isEmpty)
            #expect(button.layer?.borderWidth == 0, "\(name): \(button.tip ?? "") is ringed unfocused")
            #expect(button.becomeFirstResponder())
            #expect(button.layer?.borderWidth == 2, "\(name): \(button.tip ?? "") shows no keyboard focus")
            #expect(button.layer?.borderColor == NSColor(look.accent).cgColor, "\(name): \(button.tip ?? "")'s focus is not the accent")
            #expect(button.resignFirstResponder())
            #expect(button.layer?.borderWidth == 0)
        }
        #expect(selected.label.font == NSFont.interface(.labelStrong))
        #expect(selected.tip == "api")
        #expect(!selected.mouseDownCanMoveWindow && strip.mouseDownCanMoveWindow, "\(name): a tab moves the window, or the strip's empty part does not")
        #expect(strip.accessibilityRole() == .tabGroup)
        #expect(selected.accessibilityRole() == .radioButton)
        #expect(selected.accessibilitySubrole() == TabButton.tabButton)
        var pressed: TabID?
        strip.onSelect = { pressed = $0 }
        #expect(other.accessibilityPerformPress())
        #expect(pressed == TabID(2), "VoiceOver's press selects no tab")
    }

    /// A tab's title is centred in it at three widths, with the close button shown (the pointer on
    /// the tab) and hidden; a title too long for the tab is cut in the middle, filling the room from
    /// its leading inset, clear of the close button and the zoom mark.
    @Test(arguments: [100.0, 180.0, 240.0])
    func aTabsTitleIsCentredClearOfItsButtons(_ width: Double) throws {
        for title in ["api", "linuxuser@lightgrid: ~/a/rather/long/working/directory"] {
            let tab = TabButton(id: TabID(1), look: .dark)
            tab.frame = NSRect(x: 0, y: 0, width: width, height: 20)
            tab.show(TabStrip.Item(id: TabID(1), title: title, zoomed: true), selected: true, look: .dark)
            for hovered in [false, true] {
                if hovered { Hover.put(over: tab, true) }
                tab.layoutSubtreeIfNeeded()
                let label = tab.label.alignmentRect(forFrame: tab.label.frame)
                #expect(tab.close.isHidden == !hovered)
                #expect(abs(label.midX - tab.bounds.midX) <= 0.5, "\(title) at \(width) pt, hovered \(hovered): the title's middle at \(label.midX), the tab's at \(tab.bounds.midX)")
                #expect(title == "api" || abs(Double(label.minX) - TabButton.titleInset) <= 0.5, "\(title) at \(width) pt, hovered \(hovered): the cut title starts at \(label.minX)")
                #expect(label.minX >= tab.close.frame.maxX - 1 && label.maxX <= tab.bounds.maxX - TabButton.titleInset + 1, "\(title) at \(width) pt overlaps the close button or the zoom mark: \(label)")
            }
            #expect(tab.label.lineBreakMode == .byTruncatingMiddle)
        }
    }

    /// One band across the window's top in the chrome (sampled under the buttons' inset, in the
    /// middle and at the end), AppKit's compact band as high as the one full screen draws, the
    /// rail's top edge at the band's bottom, the sheet beside it, its top edge the title row's last
    /// line, or in Sessions a tabs' row lower, and no view over a window button; the window buttons
    /// centred in the row; in Sessions the tabs in their row over the sheet, 2 pt under its top
    /// standing on the sheet, the first one 16 pt past the sheet's leading edge, in a window and in
    /// full screen. Both panes, both looks.
    @Test(arguments: [("dark", Look.dark), ("light", Look.light)])
    func theBandRunsAcrossTheTopAndTheRailStartsUnderIt(_ name: String, _ look: Look) throws {
        let shell = try Self.shell(look)
        let window = shell.window
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        for pane in [Rail.Item.sessions, .account] {
            shell.select(pane)
            for full in [false, true] {
                shell.placeTheBand(fullScreen: full)
                window.layoutIfNeeded()
                let root = try #require(window.contentView)
                let band = full ? ShellApp.titleRow : Double(root.bounds.height - window.contentLayoutRect.maxY)
                let context = try #require(Self.drawn(root))
                let pixels = try #require(context.data).bindMemory(to: UInt8.self, capacity: context.width * context.height * 4)
                func isChrome(_ x: Double, _ y: Double, _ chrome: RGB) -> Bool {
                    let at = (Int(y * 2) * context.width + Int(x * 2)) * 4
                    let found = [pixels[at], pixels[at + 1], pixels[at + 2]], wanted = [chrome.red, chrome.green, chrome.blue]
                    return zip(found, wanted).allSatisfy { abs(Int($0) - Int($1)) <= 2 }
                }
                for x in [40.0, Double(root.bounds.width) / 2, Double(root.bounds.width) - 6] {
                    #expect(isChrome(x, band / 2, look.chrome), "\(name) \(pane) full \(full): the band at x \(x) is not the chrome")
                }
                #expect(isChrome(Rail.width / 2, ShellApp.bandHeight + 4, look.chrome) && isChrome(Rail.width / 2, ShellApp.bandHeight - 2, look.chrome),
                        "\(name) \(pane) full \(full): the band's foot or the rail under it is not the chrome")
                #expect(isChrome(4, Double(root.bounds.height) - 4, look.chrome), "\(name) \(pane) full \(full): the chrome at the bottom is not the band's one fill")
                let railTop = Double(root.bounds.height - shell.rail.frame.maxY)
                #expect(abs(railTop - ShellApp.bandHeight) < 0.5, "\(name) \(pane) full \(full): the rail starts at \(railTop), the band ends at \(ShellApp.bandHeight)")
                #expect(window.toolbarStyle == .unifiedCompact && abs(band - ShellApp.titleRow) < 0.5,
                        "\(name) full \(full): the title row is \(band) pt, the one full screen draws \(ShellApp.titleRow)")
                let cardTop = Double(root.bounds.height) - Double(try #require(shell.thisMac.superview).frame.maxY)
                let sheetDown = ShellApp.bandHeight + (pane == .sessions ? ShellApp.tabsRow : 0)
                #expect(abs(cardTop - sheetDown) < 0.5, "\(name) \(pane) full \(full): the sheet starts \(cardTop) pt down, not \(sheetDown)")
                let card = try #require(shell.thisMac.superview)
                let cardFrame = card.convert(card.bounds, to: nil), cardStart = Double(cardFrame.minX)
                let strip = shell.thisMac.strip
                #expect(strip.superview === root && strip.isHidden == (pane != .sessions), "\(name) \(pane) full \(full): the tabs' row is not the sheet's, shown only in Sessions")
                if pane == .sessions {
                    strip.show(Self.items(), selected: TabID(1))
                    strip.layoutSubtreeIfNeeded()
                    let firstTab = try #require(strip.tabs.first)
                    let tab = firstTab.convert(firstTab.bounds, to: nil), row = strip.convert(strip.bounds, to: nil)
                    #expect(abs(Double(tab.minX) - cardStart - ShellApp.tabsIn) < 0.5, "\(name) full \(full): the first tab starts at \(tab.minX), the sheet at \(cardStart)")
                    #expect(abs(Double(tab.minY) - (Double(cardFrame.maxY) - Look.hairline)) < 0.5 && abs(Double(tab.height) - TabStrip.tall(in: ShellApp.titleRow)) < 0.5,
                            "\(name) full \(full): the first tab \(tab) does not stand on the sheet's top edge at \(cardFrame.maxY)")
                    #expect(abs(Double(row.minX) - cardStart) < 0.5 && abs(Double(row.maxX) - Double(cardFrame.maxX)) < 0.5, "\(name) full \(full): the tabs' row \(row) is not as wide as the sheet \(cardFrame)")
                }
                guard !full else { continue }
                let views: [NSView] = [shell.rail, shell.thisMac, shell.welcome, shell.account, shell.thisMac.strip]
                var buttonsEnd = 0.0
                for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                    let button = try #require(window.standardWindowButton(kind))
                    let frame = button.convert(button.bounds, to: nil)
                    buttonsEnd = max(buttonsEnd, Double(frame.maxX))
                    #expect(abs(Double(frame.midY) - (Double(root.bounds.height) - band / 2)) < 1.5, "\(name): \(kind) is not centred in the band")
                    for view in views where view.window != nil && !view.isHiddenOrHasHiddenAncestor {
                        #expect(!view.convert(view.bounds, to: nil).intersects(frame), "\(name) \(pane): \(type(of: view)) lies over \(kind)")
                    }
                }
                #expect(card.layer.map { Double($0.cornerRadius) } == ShellApp.sheetCorner && card.layer?.maskedCorners == .layerMinXMaxYCorner && card.layer?.masksToBounds == true,
                        "\(name): the pane is not a sheet with its top leading corner at 10 pt")
                #expect(abs(Double(card.frame.minX - shell.rail.frame.maxX)) < 0.5 && abs(Double(root.bounds.maxX - card.frame.maxX)) < 0.5 && abs(Double(card.frame.minY)) < 0.5,
                        "\(name): the sheet does not reach the rail and the window's edges: \(card.frame)")
                let row = shell.band.convert(shell.band.bounds, to: nil)
                #expect(abs(Double(row.height) - band) < 1 && abs(Double(row.maxX) - Double(root.bounds.width)) < 1 && Double(row.minX) >= buttonsEnd - 0.5,
                        "\(name): the band \(row) does not fill the row after the buttons (\(band) pt)")
            }
        }
    }

    static func drawn(_ view: NSView) -> CGContext? {
        view.display()
        let width = Int(view.bounds.width) * 2, height = Int(view.bounds.height) * 2
        guard width > 0, height > 0, let layer = view.layer, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: 2, y: 2)
        layer.render(in: context)
        return context
    }

    /// The rename field: no system focus ring and no box of its own; the tab's pill is a field with
    /// the keys, the surface in the accent's 1 pt edge (`FieldPaint`); the field's font and
    /// alignment are the title's; its selection `textSelection` and its caret the accent.
    @Test(arguments: [("dark", Look.dark), ("light", Look.light)])
    func theRenameFieldIsTheLooks(_ name: String, _ look: Look) throws {
        let shell = try Self.shell(look)
        shell.select(.sessions)
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let strip = shell.thisMac.strip
        strip.show(Self.items(), selected: TabID(1))
        strip.layoutSubtreeIfNeeded()
        let tab = try #require(strip.tabs.first)
        tab.rename()
        let field = try #require(tab.field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        #expect(field.focusRingType == .none)
        #expect(!field.isBezeled && !field.isBordered && !field.drawsBackground, "\(name): the field draws a box of its own")
        #expect(field.font == tab.label.font && field.alignment == tab.label.alignment, "\(name): the field's text is not set as the title's")
        let held = FieldPaint(.row, FieldState(editing: true), look: look)
        #expect(tab.pill.borderWidth == Look.hairline && !tab.pill.isHidden, "\(name): the tab's field has no 1 pt edge")
        #expect(tab.pill.borderColor == NSColor(held.edge).cgColor && held.edge == Tint(look.accent), "\(name): the edge is not a field's with the keys")
        #expect(tab.pill.backgroundColor == NSColor(look.surface).cgColor, "\(name): the pill is not the surface")
        #expect(abs(Double(tab.pill.frame.height) - 26) < 0.5 && abs(Double(tab.pill.frame.midY) - Double(tab.bounds.midY)) < 0.5 && !tab.shape.isHidden,
                "\(name): the pill \(tab.pill.frame) is not 26 pt in the joined tab's middle, over its shape")
        #expect(editor.selectedTextAttributes[.backgroundColor] as? NSColor == NSColor(look.textSelection))
        #expect(editor.insertionPointColor == NSColor(look.accent))
    }

    /// The name does not jump when the field opens: its text's ink is the title's, within half a
    /// point in y, and both start at the tab's leading inset, within a point.
    @Test func theRenameFieldsTextIsWhereTheTitleWas() throws {
        let shell = try Self.shell(.light)
        shell.select(.sessions)
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let strip = shell.thisMac.strip
        strip.show(Self.items(), selected: TabID(1))
        strip.layoutSubtreeIfNeeded()
        let tab = try #require(strip.tabs.first)
        #expect(!tab.shape.isHidden, "the selected tab shows no shape")
        let title = try #require(Self.ink(tab), "the title drew no ink")
        tab.rename()
        let editor = try #require(tab.field?.currentEditor() as? NSTextView)
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        let text = try #require(Self.ink(tab), "the field drew no ink")
        #expect(abs(text.minY - title.minY) <= 0.5 && abs(text.maxY - title.maxY) <= 0.5, "the text is at \(text), the title was at \(title)")
        #expect(abs(text.minX - title.minX) <= 1, "the title started at \(title.minX), the text starts at \(text.minX)")
    }

    /// A rename goes on when the field loses the keys to nothing (the window itself first responder,
    /// as when the title bar is laid out again) and through a change of appearance, and Escape then
    /// restores the name; the keys taken by another view, the name typed is kept.
    @Test func aRenameOutlivesLosingTheKeysToNothingAndEscapeRestoresTheName() async throws {
        let shell = try Self.shell(.light)
        shell.select(.sessions)
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        try #require(await RunnerTabTests.until(10) { shell.thisMac.restored }, "the restore, which lists this Mac and redraws the strip, never ended")
        let strip = shell.thisMac.strip
        strip.show(Self.items(), selected: TabID(1))
        strip.layoutSubtreeIfNeeded()
        var renamed: [String?] = []
        strip.onRename = { _, name in renamed.append(name) }
        let tab = try #require(strip.tabs.first)
        func type(_ text: String) throws {
            let editor = try #require(tab.field?.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
        }
        tab.rename()
        try type("build")
        shell.window.makeFirstResponder(nil)
        await Self.mainQueueTurns()
        #expect(strip.isRenaming, "the rename ended when the field lost the keys to nothing")
        shell.window.appearance = NSAppearance(named: .darkAqua)
        shell.apply(.dark)
        shell.window.displayIfNeeded()
        await Self.mainQueueTurns()
        #expect(strip.isRenaming, "a change of appearance ended the rename")
        let editor = try #require(tab.field?.currentEditor() as? NSTextView)
        #expect(editor.string == "build")
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(!strip.isRenaming && renamed == [nil], "Escape did not restore the name: \(renamed)")
        #expect(tab.label.stringValue == "api" && !tab.label.isHidden)
        tab.rename()
        try type("deploy")
        let other = NSTextField()
        shell.window.contentView?.addSubview(other)
        shell.window.makeFirstResponder(other)
        await Self.mainQueueTurns()
        #expect(!strip.isRenaming && renamed.last == "deploy", "the keys taken by another view, the name typed was not kept: \(renamed)")
    }

    /// A rename under way in a background tab goes on through redraws that choose no tab (a focus
    /// change, a shell ending in another tab, the selected tab closing, another tab's close button)
    /// and Escape then keeps nothing; another tab chosen ends it with the name typed.
    @Test func aBackgroundTabsRenameOutlivesRedrawsThatChooseNoTab() async throws {
        let shell = try Self.shell(.light)
        shell.select(.sessions)
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        try #require(await RunnerTabTests.until(10) { shell.thisMac.restored }, "the restore, which lists this Mac and redraws the strip, never ended")
        let bench = shell.thisMac
        let place = Place.thisMac(folder: "/")
        let panes = ["a", "b", "c", "d", "e"].map { bench.model.newTab(session: "mac-\($0)", place: place) }
        bench.apply()
        let ids = bench.model.tabs.map(\.id)
        let strip = bench.strip
        strip.layoutSubtreeIfNeeded()
        let tab = try #require(strip.tabs.first)
        func type(_ text: String) throws {
            let editor = try #require(tab.field?.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
        }
        tab.rename()
        try type("build")
        bench.apply()
        _ = bench.model.close(panes[1])
        bench.apply()
        _ = bench.model.close(panes[4])
        bench.apply()
        let selected = bench.model.selected
        strip.onClose(ids[2])
        await Self.mainQueueTurns()
        #expect(strip.isRenaming, "a redraw that chose no tab ended the background tab's rename")
        #expect(bench.model.selected == selected, "another tab's close button selected it")
        let editor = try #require(tab.field?.currentEditor() as? NSTextView)
        #expect(editor.string == "build")
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        await Self.mainQueueTurns()
        #expect(!strip.isRenaming && bench.model.tabs.first?.name == nil, "Escape kept a name: \(String(describing: bench.model.tabs.first?.name))")
        tab.rename()
        try type("deploy")
        strip.onSelect(ids[2])
        await Self.mainQueueTurns()
        #expect(!strip.isRenaming && bench.model.tabs.first?.name == "deploy", "another tab chosen did not keep the name typed")
    }

    /// Closing a tab that is not the one shown, by its X, names it in the question, as the strip
    /// names it; the shown tab is "this tab", or "this terminal" when it holds one.
    @Test func theCloseQuestionNamesATabThatIsNotShown() throws {
        let shell = try Self.shell(.light)
        let bench = shell.thisMac
        let place = Place.thisMac(folder: "/")
        _ = bench.model.newTab(session: "mac-api", place: place)
        _ = bench.model.newTab(session: "mac-shown", place: place)
        let behind = try #require(bench.model.tabs.first)
        let shown = try #require(bench.model.tabs.last)
        bench.model.rename(behind.id, to: "api")
        #expect(bench.closeQuestion(for: behind, terminals: 1) == "Close api?")
        #expect(bench.closeQuestion(for: behind, terminals: 2) == "Close api?")
        #expect(bench.closeQuestion(for: shown, terminals: 1) == "Close this terminal?")
        #expect(bench.closeQuestion(for: shown, terminals: 2) == "Close this tab?")
    }

    /// A change of look reaches every pane, a background tab's as the shown one's: the spec's
    /// "every tab, focused or not".
    @Test func aBackgroundTabsPanesTakeTheNewLook() throws {
        let shell = try Self.shell(.dark)
        let bench = shell.thisMac
        let place = Place.thisMac(folder: "/")
        let ids = ["behind", "shown"].map { bench.model.newTab(session: "mac-\($0)", place: place) }
        let views = try ids.map { id in
            let pane = try #require(bench.model.panes[id])
            return try #require(bench.makeView(pane, start: .attach, points: 15))
        }
        let behind = try #require(views[0].superview)
        behind.isHidden = true
        #expect(behind.isHidden && views[1].superview?.isHidden == false, "the background tab's view is not the only one hidden")
        bench.look = .light
        for (name, view) in zip(["the background tab's", "the shown tab's"], views) {
            #expect(view.look == .light, "\(name) pane kept the dark look")
            #expect(view.layer?.backgroundColor == NSColor(Look.light.palette.background).cgColor, "\(name) pane is not drawn light")
        }
    }

    /// The window's first frame fits its screen: the designed 1180 × 800 on a 1024 × 743 visible
    /// frame is 1024 × 743, and a frame that fits is kept.
    @Test func theWindowsFirstFrameFitsItsScreen() {
        let visible = NSRect(x: 0, y: 25, width: 1024, height: 743)
        #expect(ShellApp.fitted(NSRect(x: 10, y: 20, width: 1180, height: 800), in: visible) == NSRect(x: 10, y: 20, width: 1024, height: 743))
        #expect(ShellApp.fitted(NSRect(x: 10, y: 20, width: 900, height: 600), in: visible) == NSRect(x: 10, y: 20, width: 900, height: 600))
    }

    /// A screen that leaves less than the designed height (a person's tall Dock, a runner whose
    /// Dock cut the design's 684 pt to 682) gives a shorter window and nothing clipped: at 1024 by
    /// 16 pt over the least frame, and at the least frame itself, every section shown lies inside
    /// the window and asks no more room than it has; a frame asked for below it is held at it.
    @Test func aShorterScreenGivesAShorterWindowWithNothingClipped() throws {
        let shell = try Self.shell(.light)
        let window = shell.window
        let content = try #require(window.contentView)
        let sections: [(String, NSView)] = [
            ("the rail", shell.rail), ("Sessions", shell.thisMac), ("Workspaces", shell.workspaces), ("the welcome", shell.welcome), ("Account", shell.account),
        ]
        let least = Double(ShellApp.leastFrame.height)
        window.setFrame(NSRect(x: 0, y: 0, width: 1024, height: 100), display: false)
        #expect(Double(window.frame.height) == least,
                "a frame asked for at 100 pt is held at \(window.frame.height), not the least frame's \(least) (minSize \(window.minSize.height), the band \(window.frame.height - window.contentLayoutRect.height), the toolbar's row \(ShellApp.toolbarRow))")
        for (item, height) in shell.rail.items.flatMap({ item in [(item, least + 16), (item, least)] }) {
            window.setFrame(NSRect(x: 0, y: 0, width: 1024, height: height), display: false)
            shell.select(item)
            content.layoutSubtreeIfNeeded()
            #expect(Double(window.frame.height) == height, "\(item): the window is \(window.frame)")
            for (name, view) in sections where !view.isHiddenOrHasHiddenAncestor {
                let frame = content.convert(view.bounds, from: view)
                #expect(content.bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(item): \(name) at \(frame) lies outside the window's \(content.bounds)")
                let asks = view.fittingSize
                #expect(Double(asks.height) <= Double(view.frame.height) + 0.5 && Double(asks.width) <= Double(view.frame.width) + 0.5,
                        "\(item): \(name) asks \(asks) and has \(view.frame.size)")
            }
        }
    }

    /// Turns of the main queue, each after whatever was queued before it.
    static func mainQueueTurns(_ count: Int = 3) async {
        for _ in 0 ..< count {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
        }
    }

    /// The rectangle, in points from the top left, of `view`'s mostly opaque pixels darker than
    /// `limit` (red, green and blue summed, of 765): the text, in the light look. Drawn at 2x as
    /// AppKit draws views (`cacheDisplay`): a layer's render left out the title's text. Pixels with
    /// a hue are left out by colour: the words are neutral ink, a field's accent edge is not.
    static func ink(_ view: NSView, darkerThan limit: Double = 300) -> CGRect? {
        view.layoutSubtreeIfNeeded()
        guard view.bounds.width > 0, view.bounds.height > 0, let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        image.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: image)
        let scale = Double(image.pixelsWide) / Double(view.bounds.width)
        var found: (minX: Int, minY: Int, maxX: Int, maxY: Int)?
        for y in 0 ..< image.pixelsHigh {
            for x in 0 ..< image.pixelsWide {
                guard let colour = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), colour.alphaComponent > 0.5,
                      Double(colour.redComponent + colour.greenComponent + colour.blueComponent) * 255 < limit,
                      Self.neutral(colour)
                else { continue }
                found = found.map { (minX: min($0.minX, x), minY: min($0.minY, y), maxX: max($0.maxX, x), maxY: max($0.maxY, y)) } ?? (minX: x, minY: y, maxX: x, maxY: y)
            }
        }
        return found.map {
            CGRect(x: Double($0.minX) / scale, y: Double($0.minY) / scale, width: Double($0.maxX - $0.minX + 1) / scale, height: Double($0.maxY - $0.minY + 1) / scale)
        }
    }

    /// Without a hue: every channel within 16 levels of the others, as the inks are and the accent,
    /// or the accent blended into a ground, is not.
    static func neutral(_ colour: NSColor) -> Bool {
        let channels = [colour.redComponent, colour.greenComponent, colour.blueComponent].map { Double($0) * 255 }
        return (channels.max() ?? 0) - (channels.min() ?? 0) <= 16
    }

    /// A change of look recolours a tab's dividers where they are: nothing is laid out again, and
    /// the line takes the new look's colour at once.
    @Test func aChangeOfLookRecoloursTheDividersWhereTheyAre() throws {
        var bench = Workbench()
        _ = bench.newTab(session: "mac-left", place: .thisMac(folder: "/"))
        let size = CGSize(width: 800, height: 600)
        let right = bench.split(.sideBySide, session: "mac-right", place: .thisMac(folder: "/"), in: size, minimum: CGSize(width: 100, height: 100), scale: 2)
        try #require(right != nil, "the tab did not split")
        let dividers = bench.frames(in: size, scale: 2).dividers
        try #require(dividers.count == 1)
        let host = StageHost(), room = TabView(frame: NSRect(origin: .zero, size: size), stage: try FilesStageTests.stage(host))
        room.show(dividers, look: .dark)
        let divider = try #require(room.subviews.compactMap { $0 as? DividerView }.first)
        let frame = divider.frame, line = divider.line.frame
        #expect(divider.line.backgroundColor == NSColor(Look.dark.separatorStrong).cgColor)
        room.paint(.light)
        #expect(divider.line.backgroundColor == NSColor(Look.light.separatorStrong).cgColor, "the divider kept the dark look's colour")
        #expect(near(divider.frame, frame) && near(divider.line.frame, line), "a change of look moved the divider")
    }

    @Test func theScrimIsTheTerminalBackgroundAt30PercentAndTakesNoClick() throws {
        let shell = try Self.shell(.dark)
        var bench = Workbench()
        let id = bench.newTab(session: "mac-scrim", place: .thisMac(folder: "/"))
        let pane = try TerminalPane(
            try #require(bench.panes[id]), start: .attach, host: shell.thisMac.host, runner: nil, person: "", fonts: TerminalFonts(directory: LookTests.fonts),
            points: 15, look: .dark
        )
        let scrim = try #require(pane.subviews.first { $0 is Scrim })
        #expect(scrim.layer?.backgroundColor == NSColor(Look.dark.palette.background).withAlphaComponent(0.3).cgColor)
        #expect(!pane.isDimmed && scrim.isHidden)
        pane.isDimmed = true
        #expect(!scrim.isHidden)
        #expect(scrim.hitTest(NSPoint(x: 10, y: 10)) == nil)
    }

    /// The look changes while the pane runs: its background and scrim take the other palette's.
    @Test func aPaneTakesTheOtherLooksBackgroundAndScrimAtOnce() throws {
        let shell = try Self.shell(.dark)
        var bench = Workbench()
        let id = bench.newTab(session: "mac-look", place: .thisMac(folder: "/"))
        let pane = try TerminalPane(
            try #require(bench.panes[id]), start: .attach, host: shell.thisMac.host, runner: nil, person: "", fonts: TerminalFonts(directory: LookTests.fonts),
            points: 15, look: .dark
        )
        let scrim = try #require(pane.subviews.first { $0 is Scrim })
        #expect(pane.layer?.backgroundColor == NSColor(Look.dark.palette.background).cgColor)
        pane.look = .light
        #expect(pane.layer?.backgroundColor == NSColor(Look.light.palette.background).cgColor)
        #expect(scrim.layer?.backgroundColor == NSColor(Look.light.palette.background).withAlphaComponent(0.3).cgColor)
    }

    /// W8: every command is a menu item with the table's key and modifiers.
    @Test func everyCommandHasItsMenuItemAndTheTablesKey() throws {
        let shell = try Self.shell(.dark)
        func items(_ menu: NSMenu) -> [NSMenuItem] {
            menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) }
        }
        let all = items(shell.menu())
        func arrow(_ key: Int) -> String {
            UnicodeScalar(UInt16(key)).map { String(Character($0)) } ?? ""
        }
        let command: NSEvent.ModifierFlags = .command
        let table: [(String, String, NSEvent.ModifierFlags)] = [
            ("New Tab", "t", command), ("Split Right", "d", command), ("Split Down", "D", [.command, .shift]), ("Close", "w", command),
            ("Close Tab", "w", [.command, .option]), ("Close Window", "W", [.command, .shift]), ("Cut", "x", command), ("Copy", "c", command),
            ("Paste", "v", command), ("Select All", "a", command), ("Bigger", "+", command), ("Smaller", "-", command), ("Actual Size", "0", command),
            ("Rename Tab", "", command), ("Show Latency", "l", [.command, .option]), ("Show Preview", "P", [.command, .shift]), ("Minimize", "m", command),
            ("Zoom Split", "\r", [.command, .shift]), ("Select Previous Split", "[", command), ("Select Next Split", "]", command),
            ("Select Split Above", arrow(NSUpArrowFunctionKey), [.command, .option]), ("Select Split Below", arrow(NSDownArrowFunctionKey), [.command, .option]),
            ("Select Split Left", arrow(NSLeftArrowFunctionKey), [.command, .option]), ("Select Split Right", arrow(NSRightArrowFunctionKey), [.command, .option]),
            ("Equalize Splits", "=", [.command, .control]), ("Move Divider Up", arrow(NSUpArrowFunctionKey), [.command, .control]),
            ("Move Divider Down", arrow(NSDownArrowFunctionKey), [.command, .control]), ("Move Divider Left", arrow(NSLeftArrowFunctionKey), [.command, .control]),
            ("Move Divider Right", arrow(NSRightArrowFunctionKey), [.command, .control]), ("Show Previous Tab", "{", [.command, .shift]),
            ("Show Next Tab", "}", [.command, .shift]), ("Account", ",", command), ("Show Inbox", "I", [.command, .shift]),
            ("Show Threads", "1", [.command, .option]), ("Show Board", "2", [.command, .option]), ("Show Terminal", "t", [.command, .option]),
            ("Show Files", "f", [.command, .option]), ("Back", "[", command), ("Forward", "]", command), ("Jump to Place", "k", command),
            ("New File", "n", [.option, .command]), ("New Folder", "N", [.command, .shift]), ("Rename", FilesPanel.renameKey, []), ("Delete", "\u{8}", command),
        ]
        for (title, key, modifiers) in table {
            let found = all.filter { $0.title == title }
            #expect(found.contains { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == modifiers }, "\(title) is not in the menu with its key")
        }
        #expect(!all.contains { $0.title.hasSuffix("…") || $0.title.hasSuffix("...") }, "a menu item ends in an ellipsis")
        #expect(!all.contains { $0.title == "Close" && $0.keyEquivalent == "w" && $0.action == #selector(NSWindow.performClose(_:)) }, "⌘W still closes the window")
        #expect(!all.contains { $0.title.hasPrefix("Select Tab") }, "a hidden Select Tab item is still in the menu")
        #expect(all.filter { $0.title == "Select Last Tab" }.allSatisfy { $0.isHidden && $0.keyEquivalent == TabMenu.lastKey }, "Select Last Tab shows or holds no ⌘9")
    }

    /// P1: each command a context menu offers is a menu bar item with the same action and target,
    /// so both are one action validated alike; a context menu's item shows no key (Apple's
    /// guidelines), and with nothing to act on the workbench's commands are left out, not dimmed.
    @Test func everyContextMenuCommandIsTheMenuBarsOwn() throws {
        let shell = try Self.shell(.dark)
        func items(_ menu: NSMenu) -> [NSMenuItem] {
            menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) }
        }
        let bar = items(shell.menu())
        let workbench = shell.thisMac
        let offered: [(Command, AnyObject?)] = [
            (.copy, nil), (.paste, nil), (.selectAll, nil), (.splitRight, workbench), (.splitDown, workbench), (.zoomSplit, workbench),
            (.close, workbench), (.renameTab, workbench), (.closeTab, workbench), (.closeOtherTabs, workbench), (.newTab, workbench),
        ]
        for (command, target) in offered {
            let context = command.item(target: target, keyed: false)
            #expect(context.keyEquivalent.isEmpty, "\(command.title) shows a key in a context menu")
            #expect(bar.contains { $0.action == context.action && $0.target === context.target && $0.title == command.title }, "\(command.title) is not the menu bar's own")
        }
        let pane = workbench.paneMenu().items.map { $0.isSeparatorItem ? "-" : $0.title }
        #expect(pane == ["Copy", "Paste", "Select All"], "with no terminal, only the edit commands, dimmed by the responder chain: \(pane)")
        #expect(workbench.tabMenu(for: TabID(1)).items.map(\.title) == ["New Tab"])
    }

    /// The workbench takes its own keys before the menu bar: each finds its menu item, shifted
    /// keys by what the keyboard sends (`charactersIgnoringModifiers` "D", "{"), arrows by their
    /// function-key characters; a key of no workbench item finds none, ⌘9 among them while no tab is open.
    @Test func eachShortcutFindsItsMenuItem() throws {
        let shell = try Self.shell(.dark)
        let menu = shell.menu()
        func key(_ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0
            ))
        }
        let left = String(Character(try #require(UnicodeScalar(UInt16(NSLeftArrowFunctionKey)))))
        let cases: [(NSEvent, Selector?)] = [
            (try key("d", .command), #selector(WorkbenchView.splitRight(_:))),
            (try key("D", [.command, .shift]), #selector(WorkbenchView.splitDown(_:))),
            (try key(left, [.command, .option, .function, .numericPad]), #selector(WorkbenchView.selectSplit(_:))),
            (try key("\r", [.command, .shift]), #selector(WorkbenchView.zoomSplit(_:))),
            (try key("{", [.command, .shift]), #selector(WorkbenchView.showPreviousTab(_:))),
            (try key("9", .command), nil),
            (try key("c", .command), nil),
            (try key("d", [.command, .option]), nil),
        ]
        for (event, action) in cases {
            let found = WorkbenchView.shortcut(for: event, in: menu, target: shell.thisMac)
            #expect(found?.action == action, "\(event.charactersIgnoringModifiers ?? "") found \(found?.title ?? "nothing")")
        }
    }

    /// A shortcut the workbench takes is validated as the menu would: with no tab, ⌘D does nothing
    /// and is taken (no program gets it); a key no workbench item owns is left to the menu and the
    /// view (⌘K to Go ▸ Jump to Place, ⌘C to Edit).
    @Test func aDisabledShortcutDoesNothingAndAnUnownedKeyPassesOn() throws {
        let shell = try Self.shell(.dark)
        NSApp.mainMenu = shell.menu()
        shell.select(.sessions)
        func key(_ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0
            ))
        }
        #expect(shell.thisMac.model.tabs.isEmpty)
        #expect(shell.thisMac.performKeyEquivalent(with: try key("d", .command)), "a disabled ⌘D was passed on")
        #expect(shell.thisMac.model.tabs.isEmpty, "a disabled ⌘D acted")
        #expect(!shell.thisMac.performKeyEquivalent(with: try key("k", .command)), "⌘K, no item's, was taken")
        #expect(!shell.thisMac.performKeyEquivalent(with: try key("c", .command)), "⌘C, Edit's, was taken")
    }

    /// W2 and scenario 33: the workbench adds a pane's view in one place, `TabView.addPane`,
    /// called once when a terminal pane is made and once when a chat pane is; nothing else it adds
    /// is a pane (the tab view's stage adds its files and the divider before its file pane itself,
    /// ``FilesStage/stand(in:)``; the toasts float over the tab views; a card adds itself while it
    /// shows, ``Card/stand(in:_:_:held:)``).
    @Test func aPanesViewIsAddedOnlyToItsTabsView() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/SailShell")
        let source = try String(contentsOf: sources.appending(path: "WorkbenchView.swift"), encoding: .utf8)
        let chats = try String(contentsOf: sources.appending(path: "WorkbenchChats.swift"), encoding: .utf8)
        #expect(chats.matches(of: /addSubview\(/).isEmpty && chats.matches(of: /\.addPane\(/).count == 1, "a chat pane is added other than when it is made")
        let added = source.matches(of: /addSubview\((\w+)/).map { String($0.output.1) }
        #expect(Set(added) == ["room", "empty", "bar", "toasts", "pane", "divider"], "\(added)")
        #expect(added.filter { $0 == "pane" }.count == 1)
        #expect(source.matches(of: /\.addPane\(/).count == 1, "a pane's view is added again somewhere")
        #expect(source.contains("func addPane(_ pane: NSView) {\n        addSubview(pane, positioned: .below, relativeTo: dividers.first)"))
    }
}
