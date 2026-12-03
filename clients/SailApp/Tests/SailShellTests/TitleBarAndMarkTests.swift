import AppKit
@testable import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// The title bar's strip right to left, and the one wait that owns the Workspaces card today. (The
/// band's geometry in a window is `WorkbenchLookTests`'.)
@MainActor @Suite struct TitleBarAndMarkTests {
    init() {
        ExitWatch.install()
    }

    /// Checking the session held at launch is Sail's mark drawing itself, "Connecting to" the
    /// control plane with no ellipsis; signed out the card holds nothing (the welcome stands in the
    /// section's place).
    @Test func checkingTheHeldSessionIsTheMarkDrawingItself() throws {
        let view = WorkspacesView(look: .light, title: try TitleFont(directory: LookTests.fonts), mono: try LabelFont(directory: LookTests.fonts), locals: try LocalWorkspacesViewTests.locals())
        view.waitForSignIn(at: "sail.example.com")
        let mark = try #require(view.card.subviews.first as? BrandMark, "the card holds \(view.card.subviews)")
        #expect(view.card.subviews.count == 1 && mark.presentation == .drawing(label: "Connecting to sail.example.com") && mark.markSide == BrandMark.side)
        #expect(view.text == "Workspaces\nConnecting to sail.example.com" && view.asking)
        view.signedOut()
        #expect(view.card.subviews.isEmpty && !view.asking, "signed out, the card holds \(view.card.subviews)")
    }

    /// The asking mark's centre is the card's, exactly, in a window of either parity: the mark then
    /// centres what it draws on it.
    @Test(arguments: [720.0, 721.0])
    func theAskingMarkStandsOnTheCardsCentre(_ width: Double) throws {
        let view = WorkspacesView(look: .light, title: try TitleFont(directory: LookTests.fonts), mono: try LabelFont(directory: LookTests.fonts), locals: try LocalWorkspacesViewTests.locals())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 480), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.waitForSignIn(at: "sail.example.com")
        view.layoutSubtreeIfNeeded()
        let mark = try #require(view.card.subviews.first as? BrandMark, "the card holds \(view.card.subviews)")
        #expect(mark.frame.midX == view.card.bounds.midX, "in a window \(width) pt wide the mark \(mark.frame) stands off the card's centre \(view.card.bounds.midX)")
    }

    /// A redraw while asking, for a change of look or the same wait told again, keeps the mark that
    /// is drawing and its cycle: only its look changes.
    @Test func aRedrawWhileAskingKeepsTheMarkDrawingOn() throws {
        let motion = Motion.shared, was = motion.reduced
        defer { motion.reduced = was }
        motion.reduced = false
        let view = WorkspacesView(look: .light, title: try TitleFont(directory: LookTests.fonts), mono: try LabelFont(directory: LookTests.fonts), locals: try LocalWorkspacesViewTests.locals())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.waitForSignIn(at: "sail.example.com")
        let mark = try #require(view.card.subviews.first as? BrandMark, "the card holds \(view.card.subviews)")
        let cycle = try #require(mark.sigma.animation(forKey: BrandMark.drawKey), "in a window, asking, the mark does not draw")
        view.look = .dark
        view.waitForSignIn(at: "sail.example.com")
        #expect(view.card.subviews.count == 1 && view.card.subviews.first === mark, "redrawn, the card holds \(view.card.subviews), not the mark it drew")
        #expect(mark.look == .dark && mark.sigma.animation(forKey: BrandMark.drawKey) === cycle, "redrawn, the mark is not in the dark look or began its cycle again")
    }

    /// Right to left is AppKit's one answer, the window's title bar's direction: whatever the
    /// strip's own direction was, the strip is placed and runs its tabs that way, its first tab
    /// `tabsIn` past the card's leading edge, its foot clear of the window buttons, and never nearer
    /// than a foot to where the strip begins, so the title bar's accessory does not cut that foot.
    @Test func theStripRunsTheWayTheTitleBarIsLaidOut() throws {
        let shell = try WorkbenchLookTests.shell(.light)
        let window = shell.window
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        shell.select(.sessions)
        let strip = shell.thisMac.strip, titleBar = window.windowTitlebarLayoutDirection
        strip.userInterfaceLayoutDirection = titleBar == .rightToLeft ? .leftToRight : .rightToLeft
        shell.placeTheStrip()
        strip.show(WorkbenchLookTests.items(), selected: TabID(1))
        strip.layoutSubtreeIfNeeded()
        let buttons = try #require(ShellApp.buttons(of: window)), first = try #require(strip.tabs.first), card = try #require(shell.thisMac.superview)
        let tab = first.convert(first.bounds, to: nil), edge = card.convert(card.bounds, to: nil)
        let stripStart = Double(strip.convert(NSPoint.zero, to: nil).x)
        let wanted = titleBar == .rightToLeft ? min(Double(edge.maxX) - ShellApp.tabsIn, Double(buttons.minX) - TabButton.foot) : max(Double(edge.minX) + ShellApp.tabsIn, Double(buttons.maxX) + TabButton.foot, stripStart + TabButton.foot)
        let found = titleBar == .rightToLeft ? Double(tab.maxX) : Double(tab.minX), frame = strip.convert(strip.bounds, to: nil)
        let room = titleBar == .rightToLeft ? Double(frame.maxX - tab.maxX) : Double(tab.minX - frame.minX)
        #expect(strip.userInterfaceLayoutDirection == titleBar, "the strip runs \(strip.userInterfaceLayoutDirection.rawValue), the title bar \(titleBar.rawValue)")
        #expect(abs(found - wanted) < 0.5, "the first tab \(tab) starts at \(found), not \(wanted): the card \(edge), the window buttons \(buttons)")
        #expect(room >= TabButton.foot - 0.5, "the strip \(frame) holds \(room) pt before the first tab \(tab), not its foot")
    }

    /// Out of full screen with the window's frame as it was, so no resize follows, and the window
    /// buttons shown again only after `windowDidExitFullScreen`, as AppKit may: until then the strip
    /// is at least as wide as it was last fitted (AppKit may stretch it over the hidden buttons' room),
    /// its tabs shown, never 0 pt with none shown; on the next turn it is fitted beside them, its
    /// first tab at its place and + after it.
    @Test func leavingFullScreenFitsTheStripOnceTheButtonsAreBack() async throws {
        let shell = try WorkbenchLookTests.shell(.light)
        let window = shell.window
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        shell.select(.sessions)
        let strip = shell.thisMac.strip
        try await Self.twoTabs(shell)
        shell.placeTheStrip()
        let fitted = strip.frame.width
        shell.placeTheStrip(fullScreen: true)
        let frame = window.frame
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        buttons.forEach { $0.isHidden = true }
        shell.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
        #expect(strip.frame.width >= fitted && strip.tabs.allSatisfy { !$0.isHidden } && strip.add.frame.minX > 0,
                "with the buttons hidden the strip is \(strip.frame), less than its \(fitted), its tabs hidden \(strip.tabs.map(\.isHidden)), + at \(strip.add.frame)")
        buttons.forEach { $0.isHidden = false }
        await WorkbenchLookTests.mainQueueTurns()
        #expect(window.frame == frame, "the window's frame changed: \(window.frame), was \(frame)")
        try Self.expectFitted(shell, "back from full screen")
    }

    /// Out of full screen with the window buttons still hidden a turn later, and more: meanwhile the
    /// card alone places the strip's first tab, `tabsIn` past the card's leading edge, every tab
    /// shown; on the turn after the buttons are shown the strip is fitted beside them, with no resize.
    @Test func leavingFullScreenWithTheButtonsBackLateFitsTheStripOnceTheyAre() async throws {
        let shell = try WorkbenchLookTests.shell(.light)
        let window = shell.window
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        shell.select(.sessions)
        try await Self.twoTabs(shell)
        shell.placeTheStrip(fullScreen: true)
        let frame = window.frame
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        buttons.forEach { $0.isHidden = true }
        shell.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
        await WorkbenchLookTests.mainQueueTurns()
        let strip = shell.thisMac.strip
        strip.layoutSubtreeIfNeeded()
        let card = try #require(shell.thisMac.superview), first = try #require(strip.tabs.first)
        let edge = card.convert(card.bounds, to: nil), tab = first.convert(first.bounds, to: nil), placed = strip.convert(strip.bounds, to: nil)
        let rightToLeft = window.windowTitlebarLayoutDirection == .rightToLeft
        let wanted = rightToLeft ? Double(edge.maxX) - ShellApp.tabsIn : max(Double(edge.minX) + ShellApp.tabsIn, Double(placed.minX) + TabButton.foot)
        #expect(strip.tabs.allSatisfy { !$0.isHidden } && abs((rightToLeft ? Double(tab.maxX) : Double(tab.minX)) - wanted) < 0.5,
                "with the buttons still hidden the first tab \(tab) is not at \(wanted) by the card \(edge): the strip \(placed), its tabs hidden \(strip.tabs.map(\.isHidden))")
        buttons.forEach { $0.isHidden = false }
        await WorkbenchLookTests.mainQueueTurns()
        #expect(window.frame == frame, "the window's frame changed: \(window.frame), was \(frame)")
        try Self.expectFitted(shell, "the buttons back late")
    }

    /// The strip waits for the window buttons after full screen only until the window enters full
    /// screen again or closes.
    @Test func theWaitForTheButtonsEndsOnFullScreenAndOnClose() async throws {
        let shell = try WorkbenchLookTests.shell(.light)
        let window = shell.window
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        shell.select(.sessions)
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        defer { buttons.forEach { $0.isHidden = false } }
        let leave: @MainActor () async throws -> Void = {
            buttons.forEach { $0.isHidden = true }
            shell.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
            await WorkbenchLookTests.mainQueueTurns()
            try #require(shell.waitsForTheButtons, "the strip never waited for the buttons")
        }
        try await leave()
        shell.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification, object: window))
        #expect(!shell.waitsForTheButtons, "entering full screen kept the wait")
        try await leave()
        _ = shell.windowShouldClose(window)
        #expect(!shell.waitsForTheButtons, "closing the window kept the wait")
    }

    /// The strip's frame changed by another hand than the fit's, as AppKit's placing the title
    /// bar's accessory late on the way out of full screen changes it (AppKit allows no one else to
    /// move it): the strip is fitted again where it stands at once, no resize of the window asked.
    @Test func theStripIsFittedAgainWheneverItsFrameChanges() throws {
        let shell = try WorkbenchLookTests.shell(.light)
        let window = shell.window
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        shell.select(.sessions)
        let strip = shell.thisMac.strip
        strip.show(WorkbenchLookTests.items(), selected: TabID(1))
        shell.placeTheStrip()
        strip.setFrameSize(NSSize(width: 0, height: strip.frame.height))
        try Self.expectFitted(shell, "its frame changed")
    }

    /// Two tabs of this Mac's in the strip, put there once the restore is done: a restore whose
    /// host does not answer opens none and redraws the strip with none.
    static func twoTabs(_ shell: ShellApp) async throws {
        let bench = shell.thisMac
        try #require(await RunnerTabTests.until(10) { bench.restored }, "the restore never ended")
        for name in ["api", "notes"] { _ = bench.model.newTab(session: "mac-\(name)", place: .thisMac(folder: "/")) }
        bench.apply()
    }

    /// The strip beside the window buttons fitted: to the window's far edge (right to left, a foot
    /// past its first tab), the first tab shown at its place, every tab shown and + after the last,
    /// as the next layout draws them.
    static func expectFitted(_ shell: ShellApp, _ label: String) throws {
        let window = shell.window, strip = shell.thisMac.strip
        strip.layoutSubtreeIfNeeded()
        let buttons = try #require(ShellApp.buttons(of: window), "\(label): no window buttons"), card = try #require(shell.thisMac.superview)
        let placed = strip.convert(strip.bounds, to: nil), edge = card.convert(card.bounds, to: nil), foot = TabButton.foot
        let rightToLeft = window.windowTitlebarLayoutDirection == .rightToLeft
        let wanted = rightToLeft ? min(Double(edge.maxX) - ShellApp.tabsIn, Double(buttons.minX) - foot) : max(Double(edge.minX) + ShellApp.tabsIn, Double(buttons.maxX) + foot, Double(placed.minX) + foot)
        let end = rightToLeft ? wanted + foot : Double(window.frame.width)
        #expect(abs(Double(placed.maxX) - end) < 0.5, "\(label): the strip \(placed) ends at \(placed.maxX), not \(end)")
        let first = try #require(strip.tabs.first), tab = first.convert(first.bounds, to: nil), add = strip.add.convert(strip.add.bounds, to: nil)
        #expect(!first.isHidden && abs((rightToLeft ? Double(tab.maxX) : Double(tab.minX)) - wanted) < 0.5, "\(label): the first tab \(tab), hidden \(first.isHidden), not at \(wanted)")
        #expect(!strip.add.isHidden && add.minX >= 0 && add.maxX <= window.frame.width, "\(label): + stands at \(add)")
        let tabs = strip.tabs.map { $0.convert($0.bounds, to: nil) }, last = try #require(tabs.last)
        #expect(strip.tabs.allSatisfy { !$0.isHidden } && (rightToLeft ? add.maxX <= last.minX : add.minX >= last.maxX), "\(label): the tabs \(tabs), hidden \(strip.tabs.map(\.isHidden)), + at \(add)")
    }

    /// Right to left the strip runs from its right edge, beside the window buttons AppKit puts
    /// there: the first tab ends `leading` from it, the next tab and `+` follow leftward, and a
    /// dragged tab is placed by its middle read from that edge; scrolling, the count stands at the
    /// strip's left end and the leading fade at the right.
    @Test func rightToLeftTheTabsRunFromTheRight() throws {
        let strip = try Self.strip()
        strip.userInterfaceLayoutDirection = .rightToLeft
        #expect(strip.count.userInterfaceLayoutDirection == .rightToLeft && strip.add.userInterfaceLayoutDirection == .rightToLeft, "the count's menu would hang from its left-to-right corner")
        strip.frame = NSRect(x: 0, y: 0, width: 600, height: ShellApp.titleRow)
        strip.leading = 16
        strip.show(WorkbenchLookTests.items(), selected: TabID(1))
        strip.layoutSubtreeIfNeeded()
        let first = try #require(strip.tabs.first), second = try #require(strip.tabs.last)
        let one = first.convert(first.bounds, to: strip), two = second.convert(second.bounds, to: strip)
        #expect(abs(Double(one.maxX) - 584) < 0.5, "the first tab ends at \(one.maxX), not 16 pt from the strip's right edge")
        #expect(two.maxX <= one.minX && strip.add.frame.maxX <= two.minX, "the tabs \(one) \(two) and + \(strip.add.frame) do not run leftward")
        var moved: (TabID, Int)?
        strip.onMove = { moved = ($0, $1) }
        first.dragging = true
        first.setFrameOrigin(NSPoint(x: second.frame.minX, y: first.frame.minY))
        first.onDrop(first)
        #expect(moved?.0 == TabID(1) && moved?.1 == 1, "the first tab dropped on the second's place moved to \(String(describing: moved))")
        strip.show(Self.items(12), selected: TabID(12))
        strip.layoutSubtreeIfNeeded()
        #expect(!strip.count.isHidden && abs(Double(strip.count.frame.minX) - Look.Space.s) < 0.5, "right to left the count stands at \(strip.count.frame)")
        #expect(!strip.fades.before.isHidden && strip.fades.before.frame.maxX > strip.fades.after.frame.maxX || strip.fades.after.isHidden,
                "right to left the leading fade \(strip.fades.before.frame) is not on the right")
        #expect(!strip.fades.before.solidOnTheLeft, "right to left the leading fade is solid on its left")
    }

    static func strip() throws -> TabStrip {
        TabStrip(look: .light, mono: try LabelFont(directory: LookTests.fonts))
    }

    /// `count` tabs titled as the drive's longest names run: "This Mac" and "This Mac 2" on.
    static func items(_ count: Int) -> [TabStrip.Item] {
        (1 ... count).map { TabStrip.Item(id: TabID($0), title: $0 == 1 ? "This Mac" : "This Mac \($0)", zoomed: false) }
    }

    /// The strip of a window at its usual 1180 pt: after the buttons and the gap, 8 pt in.
    static func shown(_ count: Int, selected: Int, width: Double = 1094) throws -> TabStrip {
        let strip = try Self.strip()
        strip.frame = NSRect(x: 0, y: 0, width: width, height: ShellApp.titleRow)
        strip.leading = Look.Space.s
        strip.show(Self.items(count), selected: TabID(selected))
        strip.layoutSubtreeIfNeeded()
        return strip
    }

    /// The tabs a person sees whole: in the lane and under no fade.
    static func visible(_ strip: TabStrip) -> [Int] {
        let fades = [strip.fades.before, strip.fades.after].filter { !$0.isHidden }.map(\.frame)
        return strip.tabs.indices.filter { index in
            let tab = strip.tabs[index], frame = tab.convert(tab.bounds, to: strip)
            return !tab.isHidden && strip.lane.bounds.contains(tab.frame) && !fades.contains { $0.intersects(frame) }
        }
    }

    /// The row is laid out for the strip's width the moment that changes, by any hand, not at a
    /// later layout pass: laid out at 0 pt (no tab shows, + before the strip), then widened, with
    /// no window and no layout asked, its tabs and + stand where a strip that wide lays them.
    @Test func aWidenedStripLaysItsRowOutForItsNewWidthAtOnce() throws {
        let strip = try Self.shown(5, selected: 1, width: 0)
        try #require(strip.tabs.allSatisfy(\.isHidden) && strip.add.frame.maxX <= 0, "at 0 pt a tab shows or + stands at \(strip.add.frame)")
        strip.setFrameSize(NSSize(width: 952, height: ShellApp.titleRow))
        let wanted = try Self.shown(5, selected: 1, width: 952)
        #expect(strip.tabs.map(\.isHidden) == wanted.tabs.map(\.isHidden) && strip.tabs.map(\.frame) == wanted.tabs.map(\.frame),
                "the tabs \(strip.tabs.map(\.frame)), not \(wanted.tabs.map(\.frame))")
        #expect(!strip.add.isHidden && strip.add.frame == wanted.add.frame, "+ stands at \(strip.add.frame), not \(wanted.add.frame)")
    }

    /// Scenarios 1 and 2: three tabs as shipped, with no count and no fade; twelve at 124 pt from
    /// the first, the selected one shown, the trailing edge fading over the next tab, "12" at the
    /// strip's end, `+` after the tabs, and nothing drawn over anything else.
    @Test func twelveTabsShrinkTo124AndTheCountShows() throws {
        let three = try Self.shown(3, selected: 1)
        #expect(three.count.isHidden && three.fades.before.isHidden && three.fades.after.isHidden, "three tabs show the count or a fade")
        #expect(three.tabs.allSatisfy { !$0.isHidden && abs(Double($0.frame.width) - TabRow.widest) < 0.5 })
        let strip = try Self.shown(12, selected: 6)
        let whole = Self.visible(strip)
        #expect(whole == Array(0 ..< 7) && strip.tabs.filter { !$0.isHidden }.allSatisfy { abs(Double($0.frame.width) - TabRow.narrowest) < 0.5 }, "twelve tabs show \(whole) whole")
        #expect(!strip.count.isHidden && strip.count.attributedTitle.string == "12" && abs(Double(strip.count.frame.maxX) - (1094 - Look.Space.s)) < 0.5,
                "the count \(strip.count.attributedTitle.string) stands at \(strip.count.frame)")
        #expect(strip.fades.before.isHidden && !strip.fades.after.isHidden && strip.fades.after.solidOnTheLeft == false)
        let peek = try #require(strip.tabs[7].isHidden ? nil : strip.tabs[7], "the eighth tab shows nothing under the fade")
        let peekFrame = peek.convert(peek.bounds, to: strip), fade = strip.fades.after.frame
        #expect(peekFrame.minX < fade.maxX && peekFrame.maxX > strip.lane.frame.maxX, "the eighth tab \(peekFrame) is not cut under the fade \(fade)")
        let under = NSPoint(x: fade.midX, y: fade.midY)
        #expect(strip.fades.after.hitTest(under) == nil && strip.hitTest(under) === peek, "a click on the fade reaches \(String(describing: strip.hitTest(under)))")
        let controls = Self.visible(strip).map { strip.tabs[$0].convert(strip.tabs[$0].bounds, to: strip) } + [strip.add.frame, strip.count.frame]
        for (index, control) in controls.enumerated() {
            #expect(strip.bounds.contains(control), "\(control) is outside the strip")
            for other in controls[(index + 1)...] { #expect(!control.intersects(other), "\(control) is drawn over \(other)") }
        }
        #expect(strip.add.frame.minX > strip.lane.frame.maxX && strip.count.frame.minX - strip.add.frame.maxX >= TabRow.stretch, "+ \(strip.add.frame) is not after the tabs")
    }

    /// Invariant 6: a tab at its narrowest shows the drive's longest title of a terminal, "Home 12",
    /// whole, chosen (semibold) or not, centred in the tab; the frames of the first run showed
    /// "This…ac 10" at a 24 pt inset.
    @Test func aTabAtItsNarrowestShowsHome12Whole() throws {
        let tab = TabButton(id: TabID(12), look: .light)
        tab.frame = NSRect(x: 0, y: 0, width: TabRow.narrowest, height: TabStrip.tall(in: ShellApp.titleRow))
        for selected in [false, true] {
            tab.show(TabStrip.Item(id: TabID(12), title: "Home 12", zoomed: false), selected: selected, look: .light)
            tab.layoutSubtreeIfNeeded()
            let wanted = Double(tab.label.intrinsicContentSize.width), given = Double(tab.label.frame.width)
            #expect(given >= wanted - 0.5, "selected \(selected): \"Home 12\" wants \(wanted) pt and is given \(given) pt")
            let title = tab.label.alignmentRect(forFrame: tab.label.frame)
            #expect(abs(title.midX - tab.bounds.midX) <= 0.5, "selected \(selected): the title's middle at \(title.midX), the tab's at \(tab.bounds.midX)")
        }
    }

    /// A tab's title is centred in its tab at every strip width (owner, 29 Nov): at the owner's
    /// 1267 pt window, a 1600 pt one, CI's 1024 pt screen and the least window (480 pt), for a
    /// terminal, a chat and a chat with a state mark, each leading with the glyph of its kind.
    /// Centred means the title's middle is the tab's middle, the glyph in the leading slot and the
    /// mark in the trailing one staying where they are, the title never nearer either than a step.
    @Test(arguments: [1267.0, 1600, 1024, 480])
    func aTabsTitleIsCentredInItsTab(_ window: Double) throws {
        let strip = try Self.strip()
        strip.frame = NSRect(x: 0, y: 0, width: window - 86, height: ShellApp.titleRow)
        strip.leading = Look.Space.s
        var chat = TabStrip.Item(id: TabID(2), title: "howdy?", zoomed: false)
        chat.chat = true
        var working = TabStrip.Item(id: TabID(3), title: "Why does PierTest time out on CI", zoomed: false)
        working.chat = true
        working.mark = .working
        strip.show([TabStrip.Item(id: TabID(1), title: "This Mac", zoomed: false), chat, working], selected: TabID(3))
        strip.layoutSubtreeIfNeeded()
        let shown = strip.tabs.filter { !$0.isHidden }
        #expect(shown.contains { $0.id == TabID(3) }, "at \(window) pt the selected chat is not shown")
        for tab in shown {
            tab.layoutSubtreeIfNeeded()
            let title = tab.label.alignmentRect(forFrame: tab.label.frame), name = "\(tab.label.stringValue) at \(window) pt"
            #expect(abs(title.midX - tab.bounds.midX) <= 0.5 && title.width > 0, "\(name): the title \(title), its middle at \(title.midX), the tab's at \(tab.bounds.midX)")
            #expect(tab.kind == (tab.id == TabID(1) ? .terminal : .chat) && !tab.icon.isHidden && tab.glyph.isHidden == (tab.id != TabID(3)), "\(name): it leads with \(tab.kind), mark shown \(!tab.glyph.isHidden)")
            #expect(title.minX - tab.icon.frame.maxX >= Look.Space.s - 0.5, "\(name): the title starts \(title.minX - tab.icon.frame.maxX) pt after its glyph")
            if !tab.glyph.isHidden { #expect(tab.glyph.frame.minX - title.maxX >= Look.Space.s - 0.5, "\(name): the title ends \(tab.glyph.frame.minX - title.maxX) pt before its mark") }
        }
    }

    /// Scenario 7 and invariant 6: at the least window the strip shows one tab whole, the count says
    /// four, and `+` and the count stay inside it, apart.
    @Test func theLeastWindowShowsOneTabTheCountAndThePlus() throws {
        let strip = try Self.shown(4, selected: 4, width: Double(ShellApp.leastFrame.width) - 86)
        #expect(Self.visible(strip) == [3] && strip.count.attributedTitle.string == "4" && !strip.count.isHidden, "at the least window \(Self.visible(strip)) show")
        #expect(strip.bounds.contains(strip.add.frame) && strip.bounds.contains(strip.count.frame) && !strip.add.frame.intersects(strip.count.frame))
    }

    /// Scenario 5: two steps of a mouse's sideways wheel move the shown tabs by two and select
    /// none; past the end the strip stays at it; a title changing keeps where the scroll left the
    /// strip, and a tab chosen brings it into view.
    @Test func aSidewaysScrollMovesTheTabsAStepAndSelectsNone() throws {
        let strip = try Self.shown(12, selected: 6)
        var chosen: [TabID] = []
        strip.onSelect = { chosen.append($0) }
        func scroll(_ lines: Int32) throws {
            let made = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: lines, wheel3: 0))
            strip.scrollWheel(with: try #require(NSEvent(cgEvent: made)))
            strip.layoutSubtreeIfNeeded()
        }
        try scroll(-1)
        try scroll(-1)
        #expect(strip.row.first == 2 && Self.visible(strip).first == 2 && chosen.isEmpty, "two steps left the strip at \(strip.row.first), chose \(chosen)")
        #expect(!strip.fades.before.isHidden && !strip.fades.after.isHidden, "in the middle an edge does not fade")
        for _ in 0 ..< 10 { try scroll(-1) }
        #expect(strip.row.first == 5 && !strip.row.fadesAfter, "past the end the strip is at \(strip.row.first)")
        var retitled = Self.items(12)
        retitled[3] = TabStrip.Item(id: TabID(4), title: "make test", zoomed: false)
        strip.show(retitled, selected: TabID(6))
        strip.layoutSubtreeIfNeeded()
        #expect(strip.row.first == 5, "a title changing moved the strip to \(strip.row.first)")
        strip.show(retitled, selected: TabID(1))
        strip.layoutSubtreeIfNeeded()
        #expect(strip.row.first == 0 && Self.visible(strip).contains(0), "the first tab chosen is not brought into view")
        try scroll(1)
        #expect(strip.row.first == 0, "a step back from the start moved the strip to \(strip.row.first)")
    }

    static func bench(tabs: Int, look: Look = .light) throws -> (ShellApp, WorkbenchView) {
        let shell = try WorkbenchLookTests.shell(look)
        let bench = shell.thisMac
        for index in 1 ... tabs { _ = bench.model.newTab(session: "mac-\(index)", place: .thisMac(folder: "/")) }
        bench.apply()
        return (shell, bench)
    }

    static func said(_ items: [NSMenuItem]) -> [String] {
        items.map { ($0.state == .on ? "✓ " : "") + $0.title + ($0.keyEquivalent.isEmpty ? "" : " ⌘" + $0.keyEquivalent) }
    }

    /// Scenarios 3 and 4: the count's menu lists the twelve tabs in the strip's order with their
    /// titles, ⌘1 to ⌘8 and ⌘9 on the twelfth, the selected checked, each with a 10 pt slot before
    /// its icon; a long title cut in the middle and whole in its tooltip; choosing the tenth selects
    /// it and the strip shows it.
    @Test func theCountsMenuListsEveryTabWithItsKey() throws {
        let (shell, bench) = try Self.bench(tabs: 12)
        let long = "linuxuser@lightgrid: ~/workspace/a/rather/long/path/to/a/project/with/a/deep/folder"
        bench.model.rename(bench.model.tabs[1].id, to: long)
        bench.apply()
        let menu = bench.tabsMenu()
        let titles = bench.model.tabs.map { bench.model.title(of: $0.id) }
        try #require(menu.items.count == 12)
        #expect(menu.items.map(\.toolTip) == titles)
        #expect(menu.items.map(\.keyEquivalent) == ["1", "2", "3", "4", "5", "6", "7", "8", "", "", "", "9"])
        #expect(menu.items.allSatisfy { $0.keyEquivalentModifierMask == .command && $0.target === bench })
        #expect(menu.items.map { $0.state == .on } == bench.model.tabs.map { $0.id == bench.model.selected })
        let cut = menu.items[1].title
        #expect(cut != long && cut.contains("\u{2026}") && cut.hasPrefix("linuxuser@") && cut.hasSuffix("folder"), "the long title is listed as \(cut)")
        #expect(NSAttributedString(string: cut, attributes: [.font: NSFont.menuFont(ofSize: 0)]).size().width <= WorkbenchView.listedTitleWidth)
        #expect(menu.items[2].title == titles[2])
        let image = try #require(menu.items[0].image)
        #expect(image.isTemplate && Double(image.size.width) > TabIcon.slot + Look.Space.s, "the item's image \(image.size) holds no slot before its icon")
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        bench.strip.layoutSubtreeIfNeeded()
        menu.performActionForItem(at: 9)
        bench.strip.layoutSubtreeIfNeeded()
        #expect(bench.model.selected == bench.model.tabs[9].id && bench.strip.row.shows(9) && shell.rail.selected == .sessions,
                "choosing the tenth selected \(String(describing: bench.model.selected)), the strip from \(bench.strip.row.first)")
    }

    /// A mouse's sideways wheel, `lines` notches, on `strip`: a positive count back toward the
    /// first tab.
    static func scroll(_ strip: TabStrip, _ lines: Int32) throws {
        let made = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: lines, wheel3: 0))
        strip.scrollWheel(with: try #require(NSEvent(cgEvent: made)))
        strip.layoutSubtreeIfNeeded()
    }

    /// No command acts on a tab the person cannot see: with the last of twelve selected and the
    /// strip scrolled two steps back, View > Rename Tab brings it into view whole and opens its
    /// field there; choosing it again from the count, scrolled away once more, brings it back.
    @Test func aCommandOnATabTheStripScrolledPastShowsItFirst() throws {
        let (shell, bench) = try Self.bench(tabs: 12)
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        shell.select(.sessions)
        let last = try #require(bench.model.tabs.last?.id)
        bench.change { $0.select(last) }
        let strip = bench.strip
        shell.placeTheStrip()
        shell.window.contentView?.superview?.layoutSubtreeIfNeeded()
        strip.layoutSubtreeIfNeeded()
        try #require(Self.visible(strip).contains(11), "the last tab selected is not shown: \(Self.visible(strip))")
        try Self.scroll(strip, 1)
        try Self.scroll(strip, 1)
        try #require(!Self.visible(strip).contains(11), "two steps back still show \(Self.visible(strip))")
        bench.renameTab(nil)
        let tab = strip.tabs[11]
        #expect(Self.visible(strip).contains(11) && tab.field != nil, "Rename Tab opened \(tab.field == nil ? "no field" : "a field") with \(Self.visible(strip)) shown")
        tab.endRename()
        try Self.scroll(strip, 1)
        try Self.scroll(strip, 1)
        try #require(!Self.visible(strip).contains(11))
        bench.tabsMenu().performActionForItem(at: 11)
        #expect(Self.visible(strip).contains(11), "choosing the selected tab from the count left \(Self.visible(strip)) shown")
    }

    /// ⌘W on the last terminal of a tab the strip scrolled past brings the tab into view before it
    /// asks or ends anything, as every command on a tab does.
    @Test func closingTheLastPaneOfATabOutOfViewShowsItFirst() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let bench = try await ThisMacEndingTests.workbench(at: door, tabs: 12)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = bench
        window.orderFront(nil)
        let strip = bench.strip, last = bench.model.tabs[11].id
        strip.frame = NSRect(x: 0, y: 0, width: 1094, height: ShellApp.titleRow)
        strip.leading = Look.Space.s
        bench.change { $0.select(last) }
        strip.layoutSubtreeIfNeeded()
        try Self.scroll(strip, 1)
        try Self.scroll(strip, 1)
        try #require(!Self.visible(strip).contains(11), "two steps back still show \(Self.visible(strip))")
        bench.closePane(nil)
        #expect(bench.model.tabs.contains { $0.id == last } && Self.visible(strip).contains(11), "⌘W on the last tab left \(Self.visible(strip)) shown")
        if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
    }

    /// The rename field opens over the title in either direction, centred where the title is, as
    /// wide as the room between the title's insets and setting its words centred, so the name
    /// stays where it was: a short title in one wide tab, a terminal's in a tab at its narrowest, a
    /// chat's, each clear of its glyph.
    @Test(arguments: [(228.0, "api", false), (TabRow.narrowest, "This Mac 2", false), (228.0, "howdy?", true)])
    func theRenameFieldOpensOverTheTitleEitherWay(_ width: Double, _ title: String, _ chat: Bool) throws {
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let tab = TabButton(id: TabID(1), look: .light)
            tab.userInterfaceLayoutDirection = direction
            tab.frame = NSRect(x: 0, y: 0, width: width, height: TabStrip.tall(in: ShellApp.titleRow))
            var item = TabStrip.Item(id: TabID(1), title: title, zoomed: false)
            item.chat = chat
            tab.show(item, selected: true, look: .light)
            tab.layoutSubtreeIfNeeded()
            let before = tab.label.frame, inset = TabButton.titleInset, name = "\(title), \(direction == .rightToLeft ? "right to left" : "left to right")"
            #expect(abs(before.midX - tab.bounds.midX) <= 0.5, "\(name): the title at \(before) is not centred")
            tab.rename()
            let field = try #require(tab.field)
            #expect(abs(field.frame.midX - before.midX) <= 0.5 && abs(Double(field.frame.width) - (width - 2 * inset)) <= 0.5, "\(name): the field \(field.frame) over the title \(before)")
            #expect(field.alignment == .center, "\(name): the field sets its words \(field.alignment.rawValue), not centred")
            tab.endRename()
        }
    }

    /// Every tab leads with the glyph of its kind, a terminal's prompt or a chat's bubble, in one
    /// slot and one ink (the chosen tab's in the text's, the others' in the secondary), no accent,
    /// so the titles of both kinds start on one line; under the pointer the close button stands
    /// where the glyph was, and the glyph is back as the pointer leaves; a tab keeps its glyph while
    /// it is renamed and under the name it is given.
    @Test(arguments: ["light", "dark"])
    func aTabLeadsWithTheGlyphOfItsKind(_ named: String) throws {
        let look = named == "dark" ? Look.dark : .light
        let long = "a title far too long for the tab it names, whatever the tab holds"
        let strip = try JoinedTabTests.scene(look, tabs: 3, direction: .leftToRight).strip
        var chat = TabStrip.Item(id: TabID(2), title: long, zoomed: false)
        chat.chat = true
        strip.show([TabStrip.Item(id: TabID(1), title: long, zoomed: false), chat, TabStrip.Item(id: TabID(3), title: "Home", zoomed: false)], selected: TabID(2))
        strip.layoutSubtreeIfNeeded()
        let kinds: [LineIcon] = [.terminal, .chat, .terminal]
        for (tab, kind) in zip(strip.tabs, kinds) {
            tab.layoutSubtreeIfNeeded()
            let name = "\(named), tab \(tab.id)", ink = tab.isSelected ? look.text : look.textSecondary
            #expect(!tab.icon.isHidden && tab.icon.shown == KindGlyph.Shown(icon: kind, ink: ink), "\(name): it leads with \(String(describing: tab.icon.shown))")
            #expect(tab.icon.frame.size == NSSize(width: TabButton.slot, height: TabButton.slot) && abs(tab.icon.frame.midY - tab.bounds.midY) <= 0.5, "\(name): the glyph at \(tab.icon.frame)")
            #expect(try Self.inked(tab.icon, in: ink) > 20, "\(name): the glyph's slot holds no line of its ink")
        }
        let starts = strip.tabs.prefix(2).map { Double($0.label.alignmentRect(forFrame: $0.label.frame).minX) }
        #expect(starts.allSatisfy { abs($0 - TabButton.titleInset) <= 0.5 }, "\(named): a terminal's title and a chat's start \(starts) pt into their tabs")
        let terminal = strip.tabs[2]
        Hover.put(over: terminal, true)
        terminal.layoutSubtreeIfNeeded()
        #expect(!terminal.close.isHidden && terminal.icon.isHidden && abs(terminal.close.frame.midX - terminal.icon.frame.midX) <= 0.01, "\(named): under the pointer the glyph at \(terminal.icon.frame), the close button at \(terminal.close.frame)")
        Hover.put(over: terminal, false)
        #expect(terminal.close.isHidden && !terminal.icon.isHidden, "\(named): the pointer gone, the glyph did not come back")
        terminal.rename()
        #expect(terminal.field != nil && !terminal.icon.isHidden && terminal.icon.shown?.icon == .terminal, "\(named): the tab being renamed lost its glyph")
        terminal.endRename()
        terminal.show(TabStrip.Item(id: TabID(3), title: "deploys", zoomed: false), selected: false, look: look)
        #expect(terminal.label.stringValue == "deploys" && !terminal.icon.isHidden && terminal.icon.shown == KindGlyph.Shown(icon: .terminal, ink: look.textSecondary))
    }

    /// How many of `view`'s pixels are drawn in `ink`, as the view draws itself.
    static func inked(_ view: NSView, in ink: Tint) throws -> Int {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let wanted = try #require(NSColor(ink).usingColorSpace(.sRGB))
        return (0 ..< bitmap.pixelsWide * bitmap.pixelsHigh).filter { index in
            guard let found = bitmap.colorAt(x: index % bitmap.pixelsWide, y: index / bitmap.pixelsWide)?.usingColorSpace(.sRGB), found.alphaComponent > 0.25 else { return false }
            return abs(found.redComponent - wanted.redComponent) < 0.02 && abs(found.greenComponent - wanted.greenComponent) < 0.02 && abs(found.blueComponent - wanted.blueComponent) < 0.02
        }.count
    }

    /// A tab's glyph is as far in from the tab's leading edge as its mark is from the trailing
    /// one, a step of the spacing scale, in the first tab as in one between two others and either
    /// way round: right to left the glyph leads on the right. Under the pointer the close button
    /// stands in the glyph's slot, as far in. So nothing reads as touching the tab's corner.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aTabsGlyphAndMarkStandOneStepInFromItsEdges(_ direction: NSUserInterfaceLayoutDirection) throws {
        #expect([Look.Space.s, Look.Space.m, Look.Space.l].contains(TabButton.edge) && TabButton.edge > Look.Corner.control, "\(TabButton.edge) pt is no step past the tab's corner")
        let strip = try JoinedTabTests.scene(.light, tabs: 3, direction: direction).strip, rightToLeft = direction == .rightToLeft
        strip.show((1 ... 3).map { TabStrip.Item(id: TabID($0), title: "tab \($0)", zoomed: true) }, selected: TabID(1))
        strip.layoutSubtreeIfNeeded()
        for tab in strip.tabs.prefix(2) {
            tab.userInterfaceLayoutDirection = direction
            tab.needsLayout = true
            tab.layoutSubtreeIfNeeded()
            let glyph = tab.icon.frame, mark = tab.zoomMark.alignmentRect(forFrame: tab.zoomMark.frame), width = tab.bounds.width, name = "tab \(tab.id), \(rightToLeft ? "right to left" : "left to right")"
            let leading = Double(rightToLeft ? width - glyph.maxX : glyph.minX), trailing = Double(rightToLeft ? mark.minX : width - mark.maxX)
            #expect(!tab.icon.isHidden && !tab.zoomMark.isHidden && abs(leading - TabButton.edge) <= 0.01 && abs(trailing - TabButton.edge) <= 0.01, "\(name): the glyph \(leading) pt in, the mark \(trailing) pt in")
            #expect(Double(mark.width) == TabButton.slot && Double(glyph.width) == TabButton.slot && (glyph.midX < mark.midX) != rightToLeft)
            let title = tab.label.alignmentRect(forFrame: tab.label.frame)
            #expect(abs(title.midX - tab.bounds.midX) <= 0.5 && title.minX >= min(glyph.maxX, mark.maxX) + Look.Space.s - 0.5 && title.maxX <= max(glyph.minX, mark.minX) - Look.Space.s + 0.5, "\(name): the title \(title) between \(glyph) and \(mark)")
            Hover.put(over: tab, true)
            tab.layoutSubtreeIfNeeded()
            #expect(!tab.close.isHidden && abs(tab.close.frame.minX - glyph.minX) <= 0.01 && Double(tab.close.frame.width) == TabButton.slot, "\(name): the close button at \(tab.close.frame), the glyph's slot \(glyph)")
            Hover.put(over: tab, false)
        }
    }

    /// As tabs shrink the title gives way, never what stands at the tab's ends: at a tab's least
    /// width the glyph, the close button in its place and the mark keep their step from its edges
    /// and a title too long for it is cut in the room between them, a step clear of each, some of
    /// it still read.
    @Test func atATabsLeastWidthTheTitleIsCutAndItsEndsKeepTheirPlaces() throws {
        for (chat, hovered) in [(false, false), (true, false), (false, true)] {
            let tab = TabButton(id: TabID(1), look: .light)
            tab.frame = NSRect(x: 0, y: 0, width: TabRow.narrowest, height: TabStrip.tall(in: ShellApp.titleRow))
            var item = TabStrip.Item(id: TabID(1), title: "linuxuser@lightgrid: ~/a/rather/long/working/directory", zoomed: true)
            item.chat = chat
            tab.show(item, selected: true, look: .light)
            Hover.put(over: tab, hovered)
            tab.layoutSubtreeIfNeeded()
            let title = tab.label.alignmentRect(forFrame: tab.label.frame), room = TabRow.narrowest - 2 * TabButton.titleInset, name = "chat \(chat), hovered \(hovered)"
            let lead = hovered ? tab.close : tab.icon as NSView, mark = tab.zoomMark.alignmentRect(forFrame: tab.zoomMark.frame)
            #expect(!lead.isHidden && abs(Double(lead.frame.minX) - TabButton.edge) <= 0.01 && abs(TabRow.narrowest - Double(mark.maxX) - TabButton.edge) <= 0.01, "\(name): the leading slot at \(lead.frame), the mark at \(mark)")
            #expect(Double(tab.label.intrinsicContentSize.width) > room && abs(Double(title.width) - room) <= 0.5 && room >= 3 * TabButton.slot, "\(name): the title is given \(title.width) pt of \(room)")
            #expect(Double(title.minX - lead.frame.maxX) >= Look.Space.s - 0.5 && Double(mark.minX - title.maxX) >= Look.Space.s - 0.5, "\(name): the title \(title) runs into the tab's ends")
        }
    }

    /// The marks a tab's trailing slot holds keep it, clear of the glyph and of the title, the
    /// pointer over the tab or not: a chat working or needing the person, a zoomed tab, a terminal
    /// whose end is not known. The close button never takes their place.
    @Test func aTabsMarkKeepsItsSlotUnderThePointer() throws {
        var working = TabStrip.Item(id: TabID(1), title: "Why does PierTest time out on CI", zoomed: true)
        working.chat = true
        working.mark = .working
        var needing = working
        needing.mark = .needsYou
        var unended = TabStrip.Item(id: TabID(1), title: "This Mac", zoomed: true)
        unended.unended = true
        for (item, name) in [(working, "working"), (needing, "needs you"), (TabStrip.Item(id: TabID(1), title: "api", zoomed: true), "zoomed"), (unended, "unended")] {
            let tab = TabButton(id: TabID(1), look: .light)
            tab.frame = NSRect(x: 0, y: 0, width: TabRow.narrowest, height: TabStrip.tall(in: ShellApp.titleRow))
            tab.show(item, selected: false, look: .light)
            let marks: [NSView] = [tab.glyph, tab.zoomMark, tab.unendedMark]
            for hovered in [false, true, false] {
                Hover.put(over: tab, hovered)
                tab.layoutSubtreeIfNeeded()
                let shown = marks.filter { !$0.isHidden }, said = "\(name), hovered \(hovered)"
                let mark = try #require(shown.first, "\(said): the tab shows no mark")
                #expect(shown.count == 1 && mark === (item.unended ? tab.unendedMark : item.mark.drawnInTheStrip ? tab.glyph : tab.zoomMark), "\(said): \(shown.count) marks show")
                #expect(tab.showsUnended == item.unended && tab.close.isHidden == !hovered && tab.icon.isHidden == hovered)
                #expect(abs(mark.frame.midX - tab.zoomMark.frame.midX) <= 0.5 && !mark.frame.intersects(tab.close.frame) && mark.frame.minX >= tab.label.frame.maxX, "\(said): the mark at \(mark.frame), the title at \(tab.label.frame)")
            }
        }
    }

    /// An ended chat's tab says its title in the quiet ink, selected or not, at the selected weight
    /// when selected (invariant 7), and draws no mark.
    @Test func anEndedChatsTabIsQuietSelectedOrNot() {
        let tab = TabButton(id: TabID(1), look: .light)
        var item = TabStrip.Item(id: TabID(1), title: "Hello", zoomed: false)
        item.chat = true
        item.mark = .ended
        for selected in [true, false] {
            tab.show(item, selected: selected, look: .light)
            #expect(tab.label.textColor == NSColor(Look.light.textTertiary), "selected \(selected): \(String(describing: tab.label.textColor))")
            #expect(tab.glyph.isHidden && tab.sign.isHidden, "selected \(selected): the ended chat's tab draws a mark")
        }
    }

    /// A turn ended unseen signs its tab's title with an asterisk 2 pt after its words (the labels'
    /// alignment rects, their words' own edges; their ink 2 pt and the two glyphs' own side bearings
    /// apart, within three quarters of a point (the ink read at 4 pixels a point): 3.5 pt after "s",
    /// 4.5 before "H"), cut or whole, either direction, in a window of 1 and of 2 pixels a point
    /// (the sign's frame is rounded to that scale's pixels, its asterisk kept to its side toward
    /// the words), at the title's regular weight and in its full ink, in both looks, and draws no
    /// dot; its menu item draws no mark in its slot and ends its title with the asterisk. Seen, the
    /// sign goes.
    @Test(arguments: ["light", "dark"], [1.0, 2.0])
    func anUnseenTurnSignsItsTitle(_ name: String, _ scale: Double) throws {
        let look = name == "dark" ? Look.dark : Look.light, window = JoinedTabTests.ScaledWindow(scale: scale)
        var tab = TabButton(id: TabID(2), look: look)
        var item = TabStrip.Item(id: TabID(2), title: "Count the moorings in the harbor and the bay beyond it", zoomed: false)
        item.chat = true
        item.mark = .unseenTurn
        for (title, direction) in [("Count the moorings in the harbor and the bay beyond it", NSUserInterfaceLayoutDirection.leftToRight), ("Hello", .leftToRight), ("Count the moorings in the harbor and the bay beyond it", .rightToLeft), ("Hello", .rightToLeft)] {
            var signed = TabStrip.Item(id: TabID(2), title: title, zoomed: false)
            signed.chat = true
            signed.mark = .unseenTurn
            tab.removeFromSuperview()
            tab = TabButton(id: TabID(2), look: look)
            tab.frame = NSRect(x: 0, y: 0, width: 220, height: TabStrip.tall(in: ShellApp.titleRow))
            tab.userInterfaceLayoutDirection = direction
            window.contentView?.addSubview(tab)
            tab.show(signed, selected: false, look: look)
            tab.layoutSubtreeIfNeeded()
            let words = try #require(try ChatPaneTests.ink(in: tab.label, tab.label.bounds)), asterisk = try #require(try ChatPaneTests.ink(in: tab.sign, tab.sign.bounds))
            let rightToLeft = direction == .rightToLeft, label = tab.label.frame, sign = tab.sign.frame
            let gap = rightToLeft ? Double(label.minX) + words.lowerBound - Double(sign.minX) - asterisk.upperBound : Double(sign.minX) + asterisk.lowerBound - Double(label.minX) - words.upperBound
            let room = rightToLeft ? Double(sign.minX) : Double(tab.frame.width - sign.maxX)
            let edges = (tab.label.alignmentRect(forFrame: label), tab.sign.alignmentRect(forFrame: sign))
            #expect((rightToLeft ? edges.0.minX - edges.1.maxX : edges.1.minX - edges.0.maxX) == 2)
            let font = try #require(tab.label.font), cut = Double(tab.label.attributedStringValue.size().width) > Double(label.width)
            let edge = rightToLeft ? String(title.prefix(1)) : cut ? "…" : String(title.suffix(1))
            let wanted = TabMark.signGap + JoinedTabTests.bearing(of: edge, font as CTFont, trailing: !rightToLeft) + JoinedTabTests.bearing(of: "*", font as CTFont, trailing: rightToLeft)
            #expect(abs(gap - wanted) <= 0.75, "\(name), \(scale)x, \(title.count) letters, \(direction): the sign's ink is \(gap) pt after the words', not 2 pt and the glyphs' bearings, \(wanted)")
            #expect(room >= 4, "\(name), \(direction): the sign is \(room) pt from the tab's end")
            #expect(tab.sign.alignment == (rightToLeft ? .right : .left), "\(name), \(scale)x, \(direction): the sign sets its asterisk \(tab.sign.alignment.rawValue), not on its side toward the words")
        }
        let regular = NSFont.interface(.label)
        #expect(tab.glyph.isHidden && !tab.sign.isHidden && tab.sign.stringValue == "*", "\(name): the unseen tab shows \(tab.sign.stringValue), its dot shown \(!tab.glyph.isHidden)")
        #expect(tab.label.font == regular && tab.sign.font == regular, "\(name): the unseen title is \(String(describing: tab.label.font))")
        #expect(tab.label.textColor == NSColor(look.text) && tab.sign.textColor == tab.label.textColor, "\(name): the sign is \(String(describing: tab.sign.textColor))")
        let image = TabIcon.chat(.unseenTurn, look: look)
        let bitmap = try #require(image.representations.first as? NSBitmapImageRep)
        let slot = try #require(bitmap.colorAt(x: Int(TabIcon.slot), y: bitmap.pixelsHigh / 2))
        #expect(slot.alphaComponent < 0.05, "\(name): the menu's slot holds a mark \(slot)")
        item.mark = .none
        tab.show(item, selected: false, look: look)
        #expect(tab.sign.isHidden && tab.label.textColor == NSColor(look.textSecondary), "\(name): a seen turn keeps its sign")
    }

    /// T8: the tab menus sign an unseen turn's title by the strip's one rule: the asterisk
    /// ``TabMark/signGap`` after the words' advance, in their ink and weight (no colour or font of
    /// its own), so drawn in the menu's font its ink is 2 pt and the two glyphs' side bearings after
    /// the words' ink, within three quarters of a point, as in the strip; a title with no sign is
    /// listed as it is.
    @Test func theMenusSignATitleByTheStripsRule() throws {
        let font = NSFont.menuFont(ofSize: 0)
        for title in ["Count the moorings", "Hello", "Why does PierTest time…out on CI"] {
            let listed = WorkbenchView.listed(title, sign: "*", font: font), plain = WorkbenchView.listed(title, sign: nil, font: font)
            #expect(listed.string == title + "*" && plain.string == title && plain.attribute(.kern, at: plain.length - 1, effectiveRange: nil) == nil, "\(title): listed \(listed.string)")
            let signAttributes = listed.attributes(at: listed.length - 1, effectiveRange: nil)
            #expect(signAttributes[.foregroundColor] == nil && signAttributes[.font] as? NSFont == font, "\(title): the sign has attributes of its own \(signAttributes)")
            let signed = try Self.inkColumns(listed), sign = try #require(signed.indices.last { $0 > 0 && signed[$0 - 1] + 1 < signed[$0] }, "\(title): no sign drawn apart from the words")
            let gap = Double(signed[sign] - signed[sign - 1] - 1) / 4
            let wanted = TabMark.signGap + JoinedTabTests.bearing(of: String(title.suffix(1)), font as CTFont, trailing: true) + JoinedTabTests.bearing(of: "*", font as CTFont, trailing: false)
            #expect(abs(gap - wanted) <= 0.75, "\(title): the sign's ink is \(gap) pt after the words', not 2 pt and the glyphs' bearings, \(wanted), as in the strip")
        }
    }

    /// The columns `text` puts ink in, drawn offscreen at 4 pixels a point from 2 pt in.
    static func inkColumns(_ text: NSAttributedString) throws -> [Int] {
        let size = text.size()
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int((Double(size.width) + 4) * 4), pixelsHigh: Int((Double(size.height) + 4) * 4),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.size = NSSize(width: Double(size.width) + 4, height: Double(size.height) + 4)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        text.draw(at: NSPoint(x: 2, y: 2))
        NSGraphicsContext.restoreGraphicsState()
        return (0 ..< bitmap.pixelsWide).filter { x in (0 ..< bitmap.pixelsHigh).contains { (bitmap.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.3 } }
    }

    /// A change of look recolours the fades at once, and a change of the window's size moves them at
    /// once: a frame taken right after either shows the fade where and as it is, not midway.
    @Test func aChangeOfLookRecoloursTheFadesAtOnce() throws {
        let fade = StripFade()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView?.addSubview(fade)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        CATransaction.flush()
        fade.chrome = Look.dark.chrome
        CATransaction.flush()
        #expect(fade.layer?.animationKeys()?.isEmpty ?? true, "the fade animates to its new chrome: \(fade.layer?.animationKeys() ?? [])")
        #expect(fade.solid.left == NSColor(Look.dark.chrome).cgColor)
        fade.frame = NSRect(x: 40, y: 0, width: 120, height: 40)
        fade.solidPart = 0.7
        CATransaction.flush()
        #expect(fade.layer?.animationKeys()?.isEmpty ?? true, "the fade slides to its new place: \(fade.layer?.animationKeys() ?? [])")
    }

    /// The leading fade is solid over the title of the tab past it: a long title, filling its tab
    /// from the leading inset, ends under the fade's solid part, so no tail of it shows beside the
    /// window buttons.
    @Test func theLeadingFadeHidesTheTitleOfTheTabPastIt() throws {
        let long = "linuxuser@lightgrid: ~/workspace/a/rather/long/path"
        let strip = try Self.strip()
        strip.frame = NSRect(x: 0, y: 0, width: 1094, height: ShellApp.titleRow)
        strip.leading = Look.Space.s
        strip.show((1 ... 12).map { TabStrip.Item(id: TabID($0), title: long, zoomed: false) }, selected: TabID(9))
        strip.layoutSubtreeIfNeeded()
        try #require(strip.row.fadesBefore && !strip.fades.before.isHidden, "the strip at \(strip.row.first) does not fade before")
        let past = strip.tabs[strip.row.first - 1], fade = strip.fades.before.frame
        let title = past.convert(past.label.alignmentRect(forFrame: past.label.frame), to: strip), tab = past.convert(past.bounds, to: strip)
        let solid = Double(fade.minX) + Double(fade.width) * strip.fades.before.solidPart
        #expect(abs(Double(title.minX - tab.minX) - TabButton.titleInset) <= 0.5, "the title starts \(title.minX - tab.minX) pt into its tab")
        #expect(Double(title.maxX) <= solid + 0.5, "the title past the leading edge ends at \(title.maxX), the fade is solid to \(solid)")
    }

    /// ⌘9 off Sessions, with three tabs, selects the last tab and shows Sessions, as ⌘1 to ⌘8 do
    /// from the Window menu.
    @Test func commandNineOffSessionsSelectsTheLastTabAndShowsSessions() throws {
        let (shell, bench) = try Self.bench(tabs: 3)
        NSApp.mainMenu = shell.menu()
        bench.change { $0.selectTab(at: 0) }
        shell.select(.workspaces)
        let nine = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil, characters: "9",
            charactersIgnoringModifiers: "9", isARepeat: false, keyCode: 0
        ))
        #expect(NSApp.mainMenu?.performKeyEquivalent(with: nine) == true, "no item took ⌘9 off Sessions")
        #expect(bench.model.selected == bench.model.tabs.last?.id && shell.rail.selected == .sessions,
                "⌘9 on Workspaces selected \(String(describing: bench.model.selected)), showing \(String(describing: shell.rail.selected))")
    }

    /// ⌘9 selects the last tab with eight tabs or fewer, where the last tab's item has its own
    /// number and no item holds ⌘9; ⌘8 with two tabs selects nothing.
    @Test func commandNineSelectsTheLastTabWithEightOrFewer() throws {
        let (shell, bench) = try Self.bench(tabs: 3)
        NSApp.mainMenu = shell.menu()
        shell.select(.sessions)
        func key(_ characters: String) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0
            ))
        }
        bench.change { $0.selectTab(at: 0) }
        #expect(bench.performKeyEquivalent(with: try key("9")) && bench.model.selected == bench.model.tabs.last?.id, "⌘9 with three tabs selected \(String(describing: bench.model.selected))")
        bench.change { $0.selectTab(at: 0) }
        #expect(bench.performKeyEquivalent(with: try key("3")) && bench.model.selected == bench.model.tabs.last?.id)
        bench.change { $0.selectTab(at: 0) }
        #expect(!bench.performKeyEquivalent(with: try key("8")) && bench.model.selected == bench.model.tabs.first?.id, "⌘8 with three tabs selected a tab")
    }

    /// Invariant 4 and scenario 6: the Window menu lists every tab after its own items with the
    /// count's titles and keys; it follows a rename, a close, a move and a selection at once; ⌘1
    /// is its first tab's key; with no tab it lists none.
    @Test func theWindowMenuListsEveryTabAndFollowsEveryChange() throws {
        let (shell, bench) = try Self.bench(tabs: 12)
        let bar = shell.menu()
        let window = try #require(bar.items.first { $0.title == "Window" }?.submenu)
        func tabs() -> [NSMenuItem] {
            window.items.filter { $0.action == #selector(WorkbenchView.selectTab(_:)) }
        }
        #expect(Self.said(tabs()) == Self.said(bench.tabsMenu().items) && tabs().count == 12)
        let shipped = try #require(window.items.firstIndex { $0.title == "Show Next Tab" })
        #expect(window.items[shipped + 1].isSeparatorItem && window.items.count == shipped + 14)
        let other = NSMenuItem(title: "Bring All to Front", action: nil, keyEquivalent: "")
        window.addItem(other)
        let ids = bench.model.tabs.map(\.id)
        bench.model.rename(ids[1], to: "deploy")
        bench.apply()
        let fifth = try #require(bench.model.tabs[4].layout.leaves.first)
        _ = bench.model.close(fifth)
        bench.apply()
        try #require(tabs().count == 11, "after a rename and a close the Window menu lists \(Self.said(tabs()))")
        #expect(tabs()[1].title == "deploy" && tabs().map(\.keyEquivalent) == ["1", "2", "3", "4", "5", "6", "7", "8", "", "", "9"],
                "after a rename and a close the Window menu lists \(Self.said(tabs()))")
        bench.change { $0.moveTab(ids[0], to: 3) }
        bench.change { $0.select(ids[2]) }
        #expect(tabs().map { $0.representedObject as? TabID } == bench.model.tabs.map(\.id) && tabs().filter { $0.state == .on }.map { $0.representedObject as? TabID } == [ids[2]])
        let one = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil, characters: "1",
            charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 0
        ))
        #expect(WorkbenchView.shortcut(for: one, in: bar, target: bench)?.representedObject as? TabID == bench.model.tabs.first?.id)
        bench.change { bench in
            for tab in bench.tabs { tab.layout.leaves.forEach { _ = bench.close($0) } }
        }
        #expect(tabs().isEmpty && window.items.count == shipped + 2 && window.items.last === other, "with no tab the Window menu holds \(window.items.map(\.title))")
    }
}
