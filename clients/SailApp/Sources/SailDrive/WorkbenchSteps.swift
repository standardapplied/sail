import AppKit
import Darwin
import QuartzCore
import SailControls
import SailKitTestSupport
import SailLook
import SailShell
import SailMeasures
import SailSurface
import SailTerminal
import SailTerminalView
import SailWorkbench
import Synchronization

/// The drive's steps on the workbench. Shortcuts are `press` steps, key events through the app's
/// `sendEvent`, so they reach the menu as a person's do; clicks and drags are mouse events at window
/// points through the same door. What a step asserts it reads from the model and from the views
/// the model drew.
extension Driver {
    var workbench: WorkbenchView {
        shell.thisMac
    }

    /// The files the section shown shows: the open thread's in Channels, else the selected workspace tab's.
    var filesHere: any FilesShowing {
        shell.rail.selected == .channels ? shell.channels.pane : workbench
    }

    func performWorkbench(_ step: Step) async -> (Bool, String)? {
        if let expected = step.arrangement {
            let found = await waitUntil(step.seconds ?? 5) { self.arrangementMisses(expected).isEmpty }
            return (found, found ? arrangementSaid : arrangementMisses(expected).joined(separator: "; ") + "; " + arrangementSaid)
        }
        if let index = step.clickPane {
            guard let view = paneView(at: index) else { return (false, "no pane \(index) in the selected tab") }
            let middle = clickPoint(NSPoint(x: view.bounds.midX, y: view.bounds.midY), in: view)
            mouse(.leftMouseDown, at: middle, clicks: 1)
            mouse(.leftMouseUp, at: middle, clicks: 1)
            return (true, "")
        }
        if let index = step.dragDivider {
            return await dragDivider(index, by: step.by ?? 0, moves: step.moves ?? 1, interval: step.interval ?? 10)
        }
        if let tabs = step.dragTab, tabs.count == 2 {
            return dragTab(from: tabs[0], to: tabs[1])
        }
        if let index = step.renameTab {
            return rename(index, to: step.rename ?? "", with: step.renameWith ?? "enter")
        }
        if let answer = step.sheet {
            return await sheet(answer, asking: step.asking, within: step.seconds ?? 5)
        }
        if let words = step.sheetShows {
            let said = { Self.texts(self.shell.window.attachedSheet?.contentView).joined(separator: " ") }
            let shown = await waitUntil(step.seconds ?? 5) { said().contains(words) }
            return (shown, "the sheet says '\(said())'")
        }
        if step.heldAtHost == true {
            return await heldAtHost(within: step.seconds ?? 10)
        }
        if step.remember == true {
            remembered = pane?.name
            return (remembered != nil, "kept \(remembered ?? "no session")")
        }
        if let live = step.listed {
            guard let remembered else { return (false, "no session was kept") }
            let deadline = ContinuousClock.now + .seconds(step.seconds ?? 10)
            var listed = await listedLive()
            while listed[remembered] ?? false != live, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(100))
                listed = await listedLive()
            }
            return (listed[remembered] ?? false == live, "the host lists \(remembered) \(listed[remembered].map { $0 ? "live" : "ended" } ?? "not at all")")
        }
        if step.stripHits == true {
            return stripHits()
        }
        if step.barFilesPress == true {
            let shown = workbench.barShown, button = shown.files
            guard !shown.hidden, button.isEnabled else { return (false, "the bar's Files is hidden or off: \(shown.words)") }
            let clicked = await click(button)
            return (clicked, clicked ? "clicked Files" : "Files is in no window")
        }
        if let shot = step.barMore {
            return await barMore(shot: shot)
        }
        if let words = step.barFiles {
            return await barFiles(words, enabled: step.barFilesOff != true, within: step.seconds ?? 5)
        }
        if let kind = step.contextMenu {
            return contextMenu(kind, at: step.at ?? 0, items: step.items, choose: step.choose)
        }
        if step.blink == true {
            return await blinks()
        }
        if let renaming = step.renaming {
            let window = shell.window
            let field = { self.workbench.strip.tabs.compactMap(\.field).first }
            let reached = await waitUntil(2) {
                guard renaming else { return field() == nil }
                return field().map { $0.currentEditor() != nil && window.firstResponder === $0.currentEditor() } ?? false
            }
            let holder = window.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing"
            return (reached, "the field is \(field() == nil ? "closed" : "open"); the keys are with \(holder)")
        }
        if let name = step.shot {
            var joins: [(Bool, String)] = []
            let looks = step.joined == true ? inBothLooks : framesInBothLooks
            let (taken, said) = await looks(name) { file in
                await self.capture(.window(self.shell.window.windowNumber), to: file)
                guard step.joined == true else { return }
                let join = self.joinSeen(in: file)
                joins.append(join)
                self.discardIfPassed(file, passed: join.0)
            }
            return (taken && joins.allSatisfy(\.0), ([said] + joins.map(\.1)).joined(separator: " | "))
        }
        if let listed = step.tabsMenu {
            return await tabsMenu(listed, choosing: step.chooseTab, within: step.seconds ?? 5)
        }
        if let name = step.tabsMenuShot {
            return await framesInBothLooks(name) { file in await self.captureWithTheCountsMenuOpen(to: file) }
        }
        if let listed = step.windowMenuTabs {
            let window = NSApp.mainMenu?.items.first { $0.title == "Window" }?.submenu
            let tabs = window?.items.filter { $0.action == #selector(WorkbenchView.selectTab(_:)) } ?? []
            let said = Self.said(tabs), wanted = Self.said(workbench.tabItems())
            return (tabs.count == listed && said == wanted, "the Window menu lists " + said.joined(separator: " | ") + (said == wanted ? "" : "; the count's: " + wanted.joined(separator: " | ")))
        }
        if let leading = step.appMenu {
            let items = NSApp.mainMenu?.items.first?.submenu?.items ?? []
            let said = items.prefix(leading.count).map { $0.isSeparatorItem ? "" : $0.title }
            return (said == leading, "the Sail menu starts " + said.joined(separator: " | "))
        }
        if let name = step.shotMenu {
            return await framesInBothLooks(name) { file in await self.captureWithTheMenuOpen(to: file) }
        }
        if let name = step.fullScreen {
            return await fullScreen(name)
        }
        if let into = step.inFullScreen {
            return await inFullScreen(into)
        }
        if let state = step.otherHost {
            return await otherHost(state)
        }
        if let pattern = step.kill {
            let pkill = Process()
            pkill.executableURL = URL(filePath: "/usr/bin/pkill")
            pkill.arguments = ["-U", String(getuid()), "-f", pattern]
            try? pkill.run()
            pkill.waitUntilExit()
            return (pkill.terminationStatus <= 1, "pkill -U \(getuid()) -f \(pattern) exited \(pkill.terminationStatus)" + (pkill.terminationStatus == 1 ? " (none was running)" : ""))
        }
        if step.panes4 == true {
            return await fourPanes(byMenu: step.switchBy == "menu")
        }
        if step.colourScript == true {
            return (FileManager.default.fileExists(atPath: Self.colourAsker), Self.colourAsker)
        }
        if let name = step.look {
            let appearances: [String: NSAppearance.Name?] = ["light": .aqua, "dark": .darkAqua, "system": nil]
            guard let appearance = appearances[name] else { return (false, "no look named \(name)") }
            let drawn = await setLook(appearance)
            return (drawn, "the shell's look is \(shell.look == .dark ? "dark" : "light"); \(drawn ? "every" : "not every") terminal shown drew it")
        }
        if step.onceResized == true {
            let holds = dragHolds
            let resized = await waitUntil(step.seconds ?? 5) { self.orderedPanes.allSatisfy { Self.resizedPerHold($0, holds: holds) } }
            let said = orderedPanes.map { view in
                "\(Self.winches(view)) for a grid of \(view.terminal.grid.map { "\($0.columns)" } ?? "none") columns"
            }
            return (resized, "at most \(holds + 1) sizes allowed (the drag held \(holds) times); " + said.joined(separator: "; "))
        }
        if let text = step.occurs {
            let times = step.times ?? 1
            let found = await waitUntil(step.seconds ?? 5) { self.screenText.components(separatedBy: text).count - 1 == times }
            return (found, "the screen holds it \(screenText.components(separatedBy: text).count - 1) times")
        }
        if step.markTop == true {
            markedTop = lines.first
            return (markedTop != nil, "the top line is '\(markedTop ?? "")'")
        }
        if step.sameTop == true {
            return (lines.first == markedTop, "the top line is '\(lines.first ?? "")', it was '\(markedTop ?? "")'")
        }
        if let times = step.titleBurst {
            let last = "t\(times)"
            let made = await arrangementWrites({ _ in self.workbench.model.focusedPane?.programTitle == last }, seen: "the pane's last title, \(last),") {
                typeText("for i in $(seq 1 \(times)); do printf '\\e]2;t%s\\a' $i; done\r")
            }
            return (made.failure == nil && made.writes == 0, "the program set its title \(times) times; " + (made.failure.map { "FAILED: \($0); " } ?? "") + made.said)
        }
        if let times = step.dividerBurst {
            let made = await arrangementWrites({ $0 >= 1 }, seen: "the arrangement's save after ⌃⌘→") {
                for _ in 0 ..< times { press("arrowRight", ["command", "control"]) }
            }
            return (made.failure == nil && made.writes == 1, "⌃⌘→ \(times) times at once; " + (made.failure.map { "FAILED: \($0); " } ?? "") + made.said)
        }
        if step.hold == true {
            guard let view = pane?.terminal else { return (false, "no pane is focused") }
            held = (view, view.latency.refresh.count)
            return (true, "")
        }
        if step.heldPaused == true {
            guard let held else { return (false, "no view was kept") }
            let refreshes = held.view.latency.refresh.count
            try? await Task.sleep(for: .seconds(1))
            let paused = held.view.drawingState.contains("display link paused")
            let still = held.view.latency.refresh.count == refreshes
            return (held.view.isHiddenOrHasHiddenAncestor && paused && still, "hidden \(held.view.isHiddenOrHasHiddenAncestor); \(held.view.drawingState)")
        }
        if step.heldResumed == true {
            guard let held else { return (false, "no view was kept") }
            let drew = await waitUntil(step.seconds ?? 2) { held.view.latency.refresh.count > held.refreshes }
            return (drew && !held.view.isHiddenOrHasHiddenAncestor, held.view.drawingState)
        }
        if let seconds = step.wait {
            try? await Task.sleep(for: .seconds(seconds))
            return (true, "")
        }
        if let text = step.absent {
            return (!screenText.contains(text), screenText.contains(text) ? "the screen holds '\(text)'" : "")
        }
        return nil
    }

    /// Whether the host holds, live, only This Mac sessions the workbench's panes hold, waiting up
    /// to `seconds` for ends still under way; else each it holds that no pane does, named. Such a
    /// session comes back as a tab at the next launch: `Workbench.restore` gives a tab to every
    /// live This Mac session the kept arrangement does not hold.
    func heldAtHost(within seconds: Double) async -> (Bool, String) {
        let held = Set(workbench.model.panes.values.filter { !$0.place.onRunner }.map(\.session))
        let deadline = ContinuousClock.now + .seconds(seconds)
        var unheld = ["none: the host did not answer"]
        repeat {
            guard let listed = try? await SessionListing.sessions(at: workbench.host.address, timeout: 2) else {
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            let live = listed.filter { $0.live && $0.name.hasPrefix(Place.thisMacSessions) }
            unheld = live.filter { !held.contains($0.name) }.map { "\($0.name) (\($0.command.joined(separator: " ")), \($0.attached) attached)" }
            if unheld.isEmpty { return (true, "the host holds \(live.count) live This Mac sessions, each a pane's") }
            try? await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        return (false, "the host holds live This Mac sessions no pane holds: \(unheld.joined(separator: ", ")); the panes hold \(held.sorted())")
    }

    /// The sessions the host lists, each live or not.
    private func listedLive() async -> [String: Bool] {
        let sessions = (try? await SessionListing.sessions(at: workbench.host.address, timeout: 2)) ?? []
        return Dictionary(sessions.map { ($0.name, $0.live) }) { first, _ in first }
    }

    /// The selected tab's pane views in reading order.
    private var orderedPanes: [TerminalPane] {
        (workbench.model.selectedTab?.layout.leaves ?? []).compactMap { workbench.panes[$0] }
    }

    private func paneView(at index: Int) -> TerminalPane? {
        orderedPanes.indices.contains(index) ? orderedPanes[index] : nil
    }

    /// The workbench in words: each tab's panes and title, the selected one, the focused pane, the
    /// frames of the selected tab's panes as its views have them.
    var arrangementSaid: String {
        let model = workbench.model
        let tabs = model.tabs.map { "\($0.layout.leaves.count) '\(model.title(of: $0.id))'\($0.id == model.selected ? " selected" : "")" }
        let frames = orderedPanes.map { view in
            view.isHidden ? "hidden" : String(format: "(%.1f, %.1f, %.1f, %.1f)", view.frame.minX, view.frame.minY, view.frame.width, view.frame.height)
        }
        let focus = model.selectedTab.flatMap { $0.layout.leaves.firstIndex(of: $0.focused) }.map(String.init) ?? "none"
        return "tabs [\(tabs.joined(separator: ", "))], focused pane \(focus), frames \(frames.joined(separator: " ")), zoomed "
            + "\(model.selectedTab?.zoomed != nil)"
    }

    /// What differs from `expected`. Frames are fractions of the tab's room, within 1 pt; the views'
    /// own frames must be the model's to the point, and every pane's view the first responder when
    /// it is focused.
    private func arrangementMisses(_ expected: Step.Expected) -> [String] {
        let model = workbench.model
        var misses: [String] = []
        if let tabs = expected.tabs, tabs != model.tabs.map({ $0.layout.leaves.count }) { misses.append("tabs are not \(tabs)") }
        if let selected = expected.selected, model.tabs.firstIndex(where: { $0.id == model.selected }) != selected {
            misses.append("tab \(selected) is not selected")
        }
        if let titles = expected.titles, titles != model.tabs.map({ model.title(of: $0.id) }) { misses.append("titles are not \(titles)") }
        if let zoomed = expected.zoomed, zoomed != (model.selectedTab?.zoomed != nil) { misses.append(zoomed ? "nothing is zoomed" : "a pane is zoomed") }
        if let empty = expected.empty, empty != saysNoTerminal { misses.append(empty ? "'No terminal is open' is not shown" : "'No terminal is open' shows") }
        guard let tab = model.selectedTab else { return misses + (expected.tabs == [] ? [] : ["no tab"]) }
        if let focus = expected.focus, tab.layout.leaves.firstIndex(of: tab.focused) != focus { misses.append("pane \(focus) is not focused") }
        if let unended = expected.unended, unended != workbench.strip.tabs.map(\.showsUnended) {
            misses.append("the tabs marked unended are \(workbench.strip.tabs.map(\.showsUnended)), not \(unended)")
        }
        if let dimmed = expected.dimmed, dimmed != orderedPanes.map(\.isDimmed) { misses.append("the dimmed panes are \(orderedPanes.map(\.isDimmed)), not \(dimmed)") }
        if let focused = workbench.focused, shell.window.isKeyWindow, shell.window.firstResponder !== focused.terminal {
            misses.append("the focused pane is not the first responder")
        }
        let room = workbench.room
        let (width, height) = (Double(room.width), Double(room.height))
        let frames = model.frames(in: room, scale: Double(shell.window.backingScaleFactor)).panes
        for id in tab.layout.leaves {
            guard let view = workbench.panes[id] else { misses.append("\(id) has no view"); continue }
            if view.isHidden != (frames[id] == nil) { misses.append("\(id)'s view is \(view.isHidden ? "hidden" : "shown") against the model") }
            if let frame = frames[id], view.frame != frame { misses.append("\(id)'s view is at \(view.frame), the model's \(frame)") }
        }
        if let fractions = expected.frames {
            let shown = tab.layout.leaves.compactMap { frames[$0] }
            if shown.count != fractions.count { misses.append("\(shown.count) panes shown, not \(fractions.count)") }
            for (frame, fraction) in zip(shown, fractions) where fraction.count == 4 || fraction.count == 8 {
                let points: [Double] = fraction.count == 8 ? Array(fraction[4...]) : [0, 0, 0, 0]
                let scaled: [Double] = [fraction[0] * width, fraction[1] * height, fraction[2] * width, fraction[3] * height]
                let wanted = zip(scaled, points).map { $0 + $1 }
                let found: [Double] = [Double(frame.minX), Double(frame.minY), Double(frame.width), Double(frame.height)]
                if zip(wanted, found).contains(where: { abs($0 - $1) > 1 }) { misses.append("a pane is at \(frame), not near \(wanted)") }
            }
        }
        return misses
    }

    func mouse(_ type: NSEvent.EventType, at point: NSPoint, clicks: Int) {
        guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: shell.window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1
        ) else { return }
        NSApp.sendEvent(event)
    }

    /// Scenario 17: the divider pressed at its middle and moved `by` points in `moves` moves,
    /// `interval` ms apart; the panes must follow each move.
    private func dragDivider(_ index: Int, by distance: Double, moves: Int, interval: Int) async -> (Bool, String) {
        let dividers = workbench.model.frames(in: workbench.room, scale: Double(shell.window.backingScaleFactor)).dividers
        guard dividers.indices.contains(index), let tab = workbench.model.selectedTab else { return (false, "no divider \(index)") }
        let below = Double(workbench.bounds.height - workbench.room.height)
        let divider = dividers[index]
        let first = tab.layout.leaves.first.flatMap { workbench.panes[$0] }
        let before = first?.frame ?? .zero
        let start = (x: Double(divider.line.midX), y: Double(divider.line.midY))
        let along = divider.axis == .sideBySide
        func windowPoint(_ offset: Double) -> NSPoint {
            clickPoint(NSPoint(x: start.x + (along ? offset : 0), y: below + start.y + (along ? 0 : offset)), in: workbench)
        }
        mouse(.leftMouseDown, at: windowPoint(0), clicks: 1)
        var followed = 0
        var handled: [Double] = []
        var sentAt: [ContinuousClock.Instant] = []
        let views = tab.layout.leaves.compactMap { workbench.panes[$0] }
        views.forEach { $0.terminal.resetLatency() }
        mainThread.reset()
        ownThread.reset()
        let began = ContinuousClock.now
        for move in 1 ... max(1, moves) {
            let wanted = distance * Double(move) / Double(max(1, moves))
            let sent = ContinuousClock.now
            sentAt.append(sent)
            mouse(.leftMouseDragged, at: windowPoint(wanted), clicks: 1)
            handled.append((ContinuousClock.now - sent) / .milliseconds(1))
            let now = first?.frame ?? .zero
            let edge = along ? Double(now.maxX - before.maxX) : Double(now.maxY - before.maxY)
            if abs(edge - wanted) <= 1 { followed += 1 }
            try? await Task.sleep(for: .milliseconds(interval))
        }
        mouse(.leftMouseUp, at: windowPoint(distance), clicks: 1)
        let spent = (ContinuousClock.now - began) / .milliseconds(1)
        dragHolds = zip(sentAt, sentAt.dropFirst()).filter { $1 - $0 >= TerminalSession.resizeHold }.count
        let timing = String(format: "a move handled in p50 %.1f ms, at most %.1f ms; ", handled.sorted()[handled.count / 2], handled.max() ?? 0)
            + "\(handled.count) moves in \(Int(spent)) ms, \(dragHolds) of the gaps between them \(Int(TerminalSession.resizeHold / .milliseconds(1))) ms or more; the main thread held at most \(Int(mainThread.longest)) ms, a thread of the drive's own "
            + "\(Int(ownThread.longest)) ms; the panes' longest refresh " + views.map { String(format: "%.1f ms", $0.terminal.latency.refresh.max) }.joined(separator: ", ")
        return (followed == max(1, moves), "the panes followed \(followed) of \(max(1, moves)) moves; \(timing); \(arrangementSaid)")
    }

    /// The middle of the tab at `index` in window points, the window laid out first as it is
    /// before it is drawn: a tab is where a person sees it.
    private func tabMiddle(_ index: Int) -> NSPoint? {
        shell.window.layoutIfNeeded()
        let tabs = workbench.strip.tabs
        guard tabs.indices.contains(index) else { return nil }
        return clickPoint(NSPoint(x: tabs[index].bounds.midX, y: tabs[index].bounds.midY), in: tabs[index])
    }

    /// Scenario 28: the tab at `from` pressed, dragged to the middle of the tab at `to`, let go.
    private func dragTab(from: Int, to: Int) -> (Bool, String) {
        guard let start = tabMiddle(from), let end = tabMiddle(to) else { return (false, "no tab \(from) or \(to)") }
        press("\(to + 1)", ["command"])
        shell.window.layoutIfNeeded()
        let tab = workbench.strip.tabs[from]
        let before = tab.frame.minX
        mouse(.leftMouseDown, at: start, clicks: 1)
        let pressed = workbench.model.tabs.firstIndex { $0.id == workbench.model.selected } == from
        for step in 1 ... 10 {
            mouse(.leftMouseDragged, at: NSPoint(x: start.x + (end.x - start.x) * Double(step) / 10, y: start.y), clicks: 1)
        }
        let moved = tab.frame.minX
        mouse(.leftMouseUp, at: end, clicks: 1)
        return (true, "the press \(pressed ? "selected" : "did not select") the tab; it went from x \(Int(before)) to \(Int(moved)) before the release; "
            + arrangementSaid)
    }

    /// Scenario 29: a double-click on the tab, `text` typed into its field, then Return or Escape.
    private func rename(_ index: Int, to text: String, with ending: String) -> (Bool, String) {
        guard let middle = tabMiddle(index) else { return (false, "no tab \(index)") }
        mouse(.leftMouseDown, at: middle, clicks: 1)
        mouse(.leftMouseUp, at: middle, clicks: 1)
        mouse(.leftMouseDown, at: middle, clicks: 2)
        mouse(.leftMouseUp, at: middle, clicks: 2)
        guard workbench.strip.isRenaming else { return (false, "the double-click opened no field") }
        if let all = Keys.named("a", modifiers: ["command"]) { send(all) }
        for character in text { key(character) }
        guard ending != "none" else { return (workbench.strip.isRenaming, "the field is \(workbench.strip.isRenaming ? "open" : "closed")") }
        guard let end = Keys.named(ending, modifiers: []) else { return (false, "no key named \(ending)") }
        send(end)
        return (!workbench.strip.isRenaming, "the field is \(workbench.strip.isRenaming ? "still open" : "closed"); \(arrangementSaid)")
    }

    /// Answers the sheet the window shows: its button named `answer`; or, for "none", no sheet comes.
    private func sheet(_ answer: String, asking: String?, within seconds: Double) async -> (Bool, String) {
        let asked = await waitUntil(answer == "none" ? 1 : seconds) { self.shell.window.attachedSheet != nil }
        if answer == "none" { return (!asked, asked ? "a sheet asked" : "no sheet asked") }
        guard asked, let sheet = shell.window.attachedSheet else { return (false, "no sheet asked") }
        let words = Self.texts(sheet.contentView).joined(separator: " ")
        if let asking, !words.contains(asking) { return (false, "the sheet says '\(words)', not '\(asking)'") }
        guard let button = Self.button(answer, in: sheet.contentView) else { return (false, "the sheet has no \(answer): '\(words)'") }
        button.performClick(nil)
        let gone = await waitUntil(5) { self.shell.window.attachedSheet !== sheet }
        return (gone, "the sheet said '\(words)'; \(answer)")
    }

    static func texts(_ view: NSView?) -> [String] {
        guard let view else { return [] }
        return ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
    }

    /// Whether `pane`'s terminal reaches the sheet's leading edge, where the sheet's hairline runs
    /// over it, in a look that draws one.
    private func reachesTheSheetsEdge(_ pane: TerminalPane) -> Bool {
        guard shell.look.cardEdge != nil, let card = workbench.superview else { return false }
        let sheet = card.convert(card.bounds, to: nil), terminal = pane.terminal.convert(pane.terminal.bounds, to: nil)
        let rightToLeft = card.superview?.userInterfaceLayoutDirection == .rightToLeft
        return rightToLeft ? abs(Double(terminal.maxX - sheet.maxX)) <= 1 : abs(Double(terminal.minX - sheet.minX)) <= 1
    }

    /// The window's own hit testing: a tab's middle reaches the tab, which never moves the window;
    /// the tabs' row's empty end reaches the row, which moves it (by `performDrag`, as it stands
    /// under the title bar); the band's controls (the sidebar toggle, Back, the place
    /// line, its keycap too) reach themselves and never move it; the band's empty parts (just after the window's
    /// buttons, between the toggle and Back, at its far end) reach no control, and a view inside the
    /// title bar's own view (`NSTitlebarView`) that moves the window, which takes the drag and
    /// performs the double-click System Settings names. On macOS 27, whose title bar view no longer
    /// spans the gap beside the buttons, the full-size content view itself, under the title bar, is
    /// taken too, and no other view. The double-click itself cannot be made in process (a made event
    /// handed to the title bar's view crashes the app; see the spec's report).
    private func stripHits() -> (Bool, String) {
        let window = shell.window, band = shell.band
        guard let frame = window.contentView?.superview, let tab = workbench.strip.tabs.first, let middle = tabMiddle(0),
              let zoom = window.standardWindowButton(.zoomButton)
        else { return (false, "no tab to hit") }
        let strip = workbench.strip
        let hit = frame.hitTest(middle)
        let buttons = zoom.convert(zoom.bounds, to: nil)
        func box(_ view: NSView) -> NSRect {
            band.convert((view as? SailButton).map { $0.alignmentRect(forFrame: $0.frame) } ?? view.frame, to: nil)
        }
        let toggle = box(band.sidebar), back = box(band.back), placed = band.convert(band.bounds, to: nil)
        let rightToLeft = band.userInterfaceLayoutDirection == .rightToLeft
        let between = NSPoint(x: rightToLeft ? (toggle.minX + back.maxX) / 2 : (toggle.maxX + back.minX) / 2, y: toggle.midY)
        let farEnd = NSPoint(x: rightToLeft ? placed.minX + 4 : placed.maxX - 4, y: placed.midY)
        let places = [
            ("just after the window's buttons", NSPoint(x: rightToLeft ? buttons.minX - 2 : buttons.maxX + 2, y: buttons.midY)),
            ("between the toggle and Back", between), ("the band's far end", farEnd),
        ]
        let controls = [band.sidebar, band.back, band.line] as [NSView]
        let said = places.map { name, point -> (Bool, String) in
            let empty = frame.hitTest(point)
            let chain = empty.map { sequence(first: $0, next: \.superview).map { "\(type(of: $0))" } } ?? []
            let onControl = empty.map { view in controls.contains { view === $0 || view.isDescendant(of: $0) } } ?? false
            var titleBar = chain.contains("NSTitlebarView")
            if #available(macOS 27, *) { titleBar = titleBar || empty != nil && empty === window.contentView }
            let titleBars = !onControl && titleBar && empty?.mouseDownCanMoveWindow == true
            return (titleBars, "\(name) hits \(chain.joined(separator: " < "))")
        }
        let reached = controls.map { control -> (Bool, String) in
            let point = NSPoint(x: box(control).midX, y: box(control).midY), found = frame.hitTest(point)
            let own = (found === control || found?.isDescendant(of: control) == true) && found?.mouseDownCanMoveWindow == false
            return (own, "\(type(of: control)) at its middle hits \(found.map { "\(type(of: $0))" } ?? "nothing")")
        }
        let key = band.line.key.convert(band.line.key.bounds, to: nil), onKey = frame.hitTest(NSPoint(x: key.midX, y: key.midY))
        let keyed = (onKey === band.line && !band.line.mouseDownCanMoveWindow, "the place line's ⌘K at its middle hits \(onKey.map { "\(type(of: $0))" } ?? "nothing")")
        let rowEnd = clickPoint(NSPoint(x: strip.bounds.maxX - 4, y: strip.bounds.midY), in: strip), row = frame.hitTest(rowEnd)
        let rowMoves = (row === strip || row?.superview === strip && !(row is NSControl)) && strip.mouseDownCanMoveWindow
        let onTab = (hit === tab || hit?.isDescendant(of: tab) == true) && !tab.mouseDownCanMoveWindow
        let whole = said + reached + [keyed, (rowMoves, "the tabs' row's empty end, which moves the window as the strip asks it, hits \(row.map { "\(type(of: $0))" } ?? "nothing")")]
        return (onTab && whole.allSatisfy(\.0), "a tab's middle hits \(hit.map { "\(type(of: $0))" } ?? "nothing"); " + whole.map(\.1).joined(separator: "; "))
    }

    /// The bar's Files says `words` (the View item's title, or its reason while off), enabled or not
    /// as asked, held pressed exactly while the files show, its panel's header over the panel; the
    /// bar's line, Files and ⋯ inside the bar, apart; the terminals and a chat under it.
    private func barFiles(_ words: String, enabled: Bool, within seconds: Double) async -> (Bool, String) {
        let ok = await waitUntil(seconds) { let shown = self.workbench.barShown; return shown.words == words && shown.files.isEnabled == enabled && !shown.hidden && self.gridFits().fits }
        workbench.layoutSubtreeIfNeeded()
        let shown = workbench.barShown, grid = gridFits()
        let apart = shown.parts.allSatisfy { shown.bounds.contains($0) } && zip(shown.parts, shown.parts.dropFirst()).allSatisfy { !$0.intersects($1) }
        let headed = shown.panel == shown.panelBelow && shown.held == (shown.panelBelow != nil)
        return (ok && apart && headed && shown.under,
                "Files says \(shown.words), enabled \(shown.files.isEnabled), held \(shown.held); the line, Files and ⋯ at \(shown.parts) in \(shown.bounds); the panel's header \(shown.panel.map { "\($0) pt" } ?? "none") over a panel \(shown.panelBelow.map { "\($0) pt" } ?? "not shown"); the tab under the bar \(shown.under); \(grid.said)")
    }

    /// ⋯ clicked in each direction and look, each menu shot (`shot`, and it with `-rtl`) and
    /// measured as the kit's ⋯ is (KitSteps' more-click): laid out in the bar's direction, its top
    /// edge 4 pt under ⋯'s box, its trailing edge at the box's.
    private func barMore(shot name: String) async -> (Bool, String) {
        let bench = workbench, before = bench.userInterfaceLayoutDirection
        defer {
            bench.userInterfaceLayoutDirection = before
            bench.setFrameSize(bench.frame.size)
        }
        var fits = true, said: [String] = []
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            bench.userInterfaceLayoutDirection = direction
            bench.setFrameSize(bench.frame.size)
            bench.layoutSubtreeIfNeeded()
            let rightToLeft = direction == .rightToLeft
            let (shot, shotSaid) = await inBothLooks(rightToLeft ? "\(name)-rtl" : name) { file in
                let (opens, words) = await self.opensUnder(self.workbench.barShown.more, rightToLeft: rightToLeft, shot: file)
                fits = fits && opens
                said.append("\(file.lastPathComponent): \(words)")
            }
            fits = fits && shot
            said.append(shotSaid)
        }
        return (fits, said.joined(separator: "; "))
    }

    /// `more` clicked with a real mouse-down and its mouse-up queued; the menu its action opens is
    /// shot into `file` a second later, measured, and closed.
    private func opensUnder(_ more: NSView, rightToLeft: Bool, shot file: URL) async -> (Bool, String) {
        guard let window = more.window else { return (false, "⋯ is in no window") }
        let box = window.convertToScreen(more.convert(more.alignmentRect(forFrame: more.bounds), to: nil))
        let opened = OpenedMenu()
        let watch = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            nonisolated(unsafe) let menu = note.object as? NSMenu
            MainActor.assumeIsolated { opened.caught(menu) }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        let shot = Shot.everyFrame ? Shot.begin(.menu, to: file) : nil
        _ = await click(more)
        await shot?.taken()
        guard let menu = opened.menu else { return (false, "the click on ⋯ opened no menu") }
        guard let frame = opened.frame else { return (false, "the menu opened, but AppKit listed no menu window to measure") }
        let laid = menu.userInterfaceLayoutDirection == (rightToLeft ? .rightToLeft : .leftToRight)
        let gap = Double(box.minY - frame.maxY), edge = rightToLeft ? Double(box.minX - frame.minX) : Double(frame.maxX - box.maxX)
        let words = String(format: "the %.0f pt wide menu laid out %@, its top %.1f pt under the box, its %@ edge %.1f pt from the box's", Double(frame.width), laid ? "as the bar" : "against the bar", gap, rightToLeft ? "left" : "right", edge)
        return ((shot != nil || !Shot.everyFrame) && laid && abs(gap - Look.Space.xs) <= 0.5 && abs(edge) <= 1, words)
    }

    /// The focused terminal told its program the grid its view holds now: the bar and the files
    /// panel took their room before the size was reported, never after.
    private func gridFits() -> (fits: Bool, said: String) {
        guard let terminal = workbench.focused?.terminal else { return (true, "no terminal in front") }
        let scale = Double(shell.window.backingScaleFactor), largest = TerminalSession.largestGrid
        let fitted = terminal.metrics.grid(fitting: PixelSize(width: max(1, Int((Double(terminal.bounds.width) * scale).rounded())), height: max(1, Int((Double(terminal.bounds.height) * scale).rounded()))))
        let columns = min(fitted.columns, largest.columns), rows = min(fitted.rows, largest.rows)
        return (terminal.grid?.columns == columns && terminal.grid?.rows == rows, "the terminal \(terminal.bounds.size) told \(terminal.grid.map(\.description) ?? "nothing"), its view holds \(columns)x\(rows)")
    }

    func press(_ name: String, _ modifiers: [String]) {
        if let key = Keys.named(name, modifiers: modifiers) { send(key) }
    }

    private func typeText(_ text: String) {
        for character in text { key(character) }
    }

    /// What each of `panes4`'s three floods writes: ``lines`` lines of 151 bytes each ``period``
    /// seconds, 2,114,000 bytes per second per pane. Twice a heavy build log's 1 MiB/s, and on the
    /// 3-vCPU runner well within the 1.5 CPUs allowed the terminal host and the app together: at
    /// it they took 0.43 (24 % and 19 %); unlimited, the same three floods took them 2.4 (sail#429).
    static let paneLoad = (lines: 280, period: 0.02)
    static var paneBytesPerSecond: Int {
        Int((Double(paneLoad.lines * 151) / paneLoad.period).rounded())
    }

    /// Scenario 32, `panes4`: a tab of four panes in a 2x2 grid. Three flood (lines of 150 `x` at
    /// ``paneLoad``, until the echo is measured, then the marker) while the fourth echoes 200 keys
    /// at one per 50 ms. Budgets: the echo pane's key to echo p95 ≤ 50 ms and output to committed
    /// p95 ≤ 2 refreshes (``LatencyFigures/outputToCommittedOurs``, and ``LatencyFigures/keyToEchoEstimatedOurs`` where the
    /// display tells no presentation time); each flood shows its last bytes, and none of its output waited, nor was
    /// the main thread held, over 100 ms (``Driver/flood(_:)``); the four views' refresh work p95,
    /// summed, ≤ 8 ms; the look switched four times with the four panes' scrollback full, each
    /// look drawn by every pane with no wait over 100 ms (``switchLooks(_:times:)``); ⌘D to the
    /// new pane's first committed frame, ten times, p95 ≤ 100 ms. Each
    /// wait is net of the machine's share of it. Reported: the host's and the app's CPU shares over
    /// the measure's first second; each flood's frames and longest commit gap with what reached
    /// the screen and what was asked for in it; memory; and, after, the same three floods unlimited
    /// for 2.5 s, judged the same way and never gated. Every tab it closes must be gone, its
    /// terminals' ends confirmed, before it goes on, so no end runs beside a later measure or step.
    private func fourPanes(byMenu: Bool) async -> (Bool, String) {
        let before = Footprint.peak
        let tabsBefore = Set(workbench.model.tabs.map(\.id))
        _ = mainStacks
        let files = Self.floodFiles
        let stop = Self.privateFile("flood-stop")
        try? FileManager.default.removeItem(atPath: stop)
        mainThread.reset()
        press("t", ["command"])
        let pressed = CACurrentMediaTime()
        guard await waitUntil(10, { self.workbench.model.selected.map { !tabsBefore.contains($0) } == true && self.pane?.session?.state.phase == .attached }) else {
            let phase = pane?.session.map { "\($0.state.phase)" } ?? "none"
            return (false, "⌘T made no attached tab: \(tabsBefore.count) tabs before it, the focused pane's session \(phase); \(arrangementSaid)")
        }
        print(String(format: "panes4 ⌘T to an attached tab %.1f ms", (CACurrentMediaTime() - pressed) * 1000))
        press("d", ["command"])
        press("d", ["command", "shift"])
        press("arrowLeft", ["command", "option"])
        press("d", ["command", "shift"])
        let grid = orderedPanes
        guard grid.count == 4, await waitUntil(20, { grid.allSatisfy { $0.session?.state.phase == .attached } }) else {
            return (false, "the grid did not attach four panes: \(arrangementSaid)")
        }
        let four = Footprint.peak
        print("panes4 idle, the echo pane focused: \(await wakeups(for: 5).said)")
        panes4["main thread's longest stall making the grid ms"] = mainThread.longest
        let echo = grid[1], floods = [grid[0], grid[2], grid[3]]
        func focus(_ view: TerminalPane) {
            view.window?.makeFirstResponder(view.terminal)
        }
        focus(echo)
        typeText("cat\r")
        func generate(_ block: Int, every period: Double, marker: Int) {
            let command = "clear; perl \(Self.floodPacer) \(files.lines) \(stop) \(block) \(period); cat \(files.tail); echo flood-$((\(marker - 1)+1))\r"
            for view in floods {
                focus(view)
                typeText(command)
            }
            focus(echo)
        }
        let rate = Self.paneBytesPerSecond
        print("panes4 load: each flood pane writes \(rate) bytes per second (\(Self.paneLoad.lines) lines of 151 bytes every \(Int(Self.paneLoad.period * 1000)) ms)")
        panes4["flood rate per pane, bytes per second"] = Double(rate)
        generate(Self.paneLoad.lines * 151, every: Self.paneLoad.period, marker: 2)
        print(String(format: "panes4 phase floods typed %.3f", CACurrentMediaTime()))
        let begun = await waitUntil(10) { floods.allSatisfy { ((try? $0.session?.screen.text()) ?? "").contains("xxxxxxxxxx") } }
        print(String(format: "panes4 phase floods begun %.3f", CACurrentMediaTime()))
        let over = overThe(floods)
        print("panes4 over the floods' terminals: " + (over.isEmpty ? "nothing" : over.joined(separator: "; ")))
        let shares = await cpuShares()
        print("panes4 CPU shares over the measure's first second: \(shares.said)")
        panes4["terminal host CPU share at the measure's start, %"] = shares.host
        panes4["app CPU share at the measure's start, %"] = shares.app
        await Self.processes().forEach { print("panes4 ps: \($0)") }
        floods.forEach { $0.terminal.resetLatency() }
        let measuredFrom = CACurrentMediaTime()
        let framesBefore = floods.map { Self.committed($0.terminal) }
        let (ok, said) = await measure(200, interval: 50, name: "panes4-echo")
        print(String(format: "panes4 phase echo measured %.3f", CACurrentMediaTime()))
        await Self.processes().forEach { print("panes4 ps at the echo's end: \($0)") }
        // The gaps between frames are judged up to the stop: after it come the drive's own tail
        // (the stop file, the shell starting `cat`), which once read as a 469 ms stall.
        let flooding = floods.map(\.terminal.latency)
        await Self.touch(stop)
        panes4["main thread's longest stall while four ran ms"] = mainThread.longest
        panes4["a thread of the drive's own, longest stall while four ran ms"] = ownThread.longest
        let refresh = 1000 / Double(max(1, shell.window.screen?.maximumFramesPerSecond ?? 60))
        let echoed = echo.terminal.latency
        let presented = echoed.keyToEcho.count > 0
        let keyToEcho = presented ? echoed.keyToEcho.p95 : echoed.keyToEchoEstimated.p95
        let keyToEchoOurs = presented ? keyToEcho : echoed.keyToEchoEstimatedOurs.p95
        let echoJudged = presented ? "presented" : "estimated, each less the time a drawable was awaited behind a frame late at the GPU: "
            + "net \(Self.ms(keyToEchoOurs)) ms, raw \(Self.ms(keyToEcho)) ms"
        let marker = "xxxxxxxxxxxxxxxxxxxxflood-2"
        var ran = [LatencyFigures?](repeating: nil, count: floods.count), frames = [Int](repeating: 0, count: floods.count)
        var lasted = [Double](repeating: 0, count: floods.count)
        let shown = await waitUntil(180) {
            for (index, view) in floods.enumerated() where ran[index] == nil && Self.shows(view, marker) {
                print(String(format: "panes4 phase flood %d shown to its end %.3f", index + 1, CACurrentMediaTime()))
                ran[index] = view.terminal.latency
                frames[index] = Self.committed(view.terminal) - framesBefore[index]
                lasted[index] = CACurrentMediaTime() - measuredFrom
            }
            return !ran.contains(nil)
        }
        var timed = [
            "echo key to echo p95 <= 50 ms (\(echoJudged))": keyToEchoOurs <= 50,
            "echo output to committed p95 <= 2 refreshes, each less the time a drawable was awaited behind a frame late at the GPU "
                + "(net \(Self.ms(echoed.outputToCommittedOurs.p95)) ms, raw \(Self.ms(echoed.outputToCommitted.p95)) ms)":
                echoed.outputToCommittedOurs.p95 <= 2 * refresh,
        ]
        var budgets = [
            "every flood begun within 10 s": begun,
            "every flood shown to its last bytes": shown,
        ]
        for (index, view) in floods.enumerated() {
            let figures = ran[index] ?? view.terminal.latency, gaps = flooding[index]
            let judged = flood(figures)
            if let span = gaps.longestBetweenCommits {
                print(String(format: "panes4 flood %d longest gap %.3f–%.3f; refresh max %.1f ms", index + 1, span.start, span.end, figures.refresh.max))
                mainStacks.told(span).forEach { print("panes4 flood \(index + 1) in its longest gap: \($0)") }
            }
            budgets["flood \(index + 1) committed a frame"] = frames[index] > 0
            timed["flood \(index + 1): no output waited, nor the main thread held, over 100 ms in its \(frames[index]) frames (\(judged.said))"] = judged.ours <= 100
            measures.append(measurement("panes4-flood-\(index + 1)", keys: 0, figures: figures, budgets: [:]))
            panes4["flood \(index + 1) longest gap between committed frames ms"] = (gaps.longestBetweenCommits?.length ?? 0) * 1000
            panes4["flood \(index + 1), ours (the larger of its longest output wait and the main thread's longest hold, less the machine's share), ms"] = judged.ours
            panes4["flood \(index + 1) frames committed"] = Double(frames[index])
            panes4["flood \(index + 1) screen changes a second"] = Double(figures.changes) / max(lasted[index], 1e-9)
            panes4["flood \(index + 1) main-thread wakes for them a second"] = Double(figures.wakes) / max(lasted[index], 1e-9)
            panes4["flood \(index + 1) outputs that reached the screen in its longest commit gap"] = Double(gaps.longestGapOutputs)
            panes4["flood \(index + 1) ms a drawable was being asked for in its longest commit gap"] = gaps.longestGapFetching
            panes4["flood \(index + 1) longest wait to be shown ms"] = figures.outputToShown.max
            panes4["flood \(index + 1) refresh p95 ms"] = figures.refresh.p95
        }
        // A layer over the panes' Metal layers is composited with every frame they present: the
        // full-card shape layer once made each flood wait 80 to 100 ms for drawables. Healthy code
        // waits about 1 ms, but a busy runner has made unchanged code wait up to 48 ms in all three
        // floods, so the bound is on the least of the three, above that.
        let waits = floods.indices.map { panes4["flood \($0 + 1) ms a drawable was being asked for in its longest commit gap"] ?? 0 }
        let waited = waits.map { String(format: "%.1f", $0) }.joined(separator: ", ")
        timed["the least of the floods' drawable waits in their longest commit gaps <= \(Int(Self.drawableWaitBound)) ms (\(waited))"] =
            (waits.min() ?? 0) <= Self.drawableWaitBound
        for gap in mainThread.stalls.gaps where gap.length > 0.06 {
            print(String(format: "panes4 main thread held %.3f–%.3f (%.1f ms), the drive's own thread %.1f ms of it", gap.start, gap.end, gap.length * 1000,
                         ownThread.stalls.shared(with: gap) * 1000))
            mainStacks.told(gap).forEach { print("panes4 main thread held: \($0)") }
        }
        let work = grid.map { $0.terminal.latency.refreshWork.p95 }.reduce(0, +)
        timed["the four views' refresh work p95 summed <= 8 ms (CPU time, the main thread's own clock)"] = work <= 8
        panes4["four views' refresh work p95 summed, CPU time, ms"] = work
        panes4["four views' refresh p95 summed, wall time, ms"] = grid.map { $0.terminal.latency.refresh.p95 }.reduce(0, +)
        panes4["echo key to echo p95 ms"] = keyToEcho
        panes4["echo key to echo p95 less drawables awaited behind frames late at the GPU ms"] = keyToEchoOurs
        panes4["echo output to committed p95 ms"] = echoed.outputToCommitted.p95
        panes4["echo output to committed p95 less drawables awaited behind frames late at the GPU ms"] = echoed.outputToCommittedOurs.p95
        panes4["peak resident memory at one pane MB"] = before
        panes4["peak resident memory at four panes MB"] = four
        for (bound, met) in await switchLooks(grid, times: 4, byMenu: byMenu) {
            budgets["the look switched 4 times, four panes' scrollback full, \(bound)"] = met
        }
        await unlimitedFloods(floods, start: { generate(Self.paneLoad.lines * 151, every: 0, marker: 3) }, stop: stop)
        let gridClosed = await closeSelectedTab(asking: "Its 4 terminals will end.")
        let splits = await timeSplits(10)
        print("panes4 splits: \(splits.said)")
        let unclosed = (gridClosed.0 ? [] : [gridClosed.1]) + splits.unclosed
        budgets["every tab the step closed was gone before it went on" + (unclosed.isEmpty ? "" : ": " + unclosed.joined(separator: "; "))] = unclosed.isEmpty
        timed["⌘D: our own time to the new pane's first frame <= \(Int(Self.splitOursBound)) ms in every one of ten splits, the worst \(Self.ms(splits.oursWorst)) ms"] =
            splits.oursWorst <= Self.splitOursBound
        timed["⌘D: the new pane's first drawable waited <= \(Int(Self.splitDrawableBound)) ms at the median of ten splits, \(Self.ms(splits.drawableMedian)) ms (the worst \(Self.ms(splits.drawableWorst)) ms)"] =
            splits.drawableMedian <= Self.splitDrawableBound
        panes4["⌘D to first committed frame p95 ms"] = splits.total
        panes4["⌘D to first committed frame, less the drive's own thread's hold, p95 ms"] = splits.ours
        panes4["⌘D: our own time to the first frame, the worst split ms"] = splits.oursWorst
        panes4["⌘D: the first drawable's wait, the median split ms"] = splits.drawableMedian
        panes4["⌘D: the first drawable's wait, the worst split ms"] = splits.drawableWorst
        panes4["of which ⌘D handled (pane, view, session made) p95 ms"] = splits.handled
        panes4["main thread's longest stall within a split p95 ms"] = splits.held

        let verdict = Budgets.judge(missed: budgets.filter { !$0.value }.keys.sorted(), late: timed.filter { !$0.value }.keys.sorted(), gated: gatesTiming)
        let numbers = panes4.sorted { $0.key < $1.key }.map { "\($0.key) \(String(format: "%.1f", $0.value))" }.joined(separator: ", ")
        return (ok && verdict.ok, verdict.said + "; echo: \(said); \(numbers)")
    }

    /// The bound on the least of the three floods' drawable waits, in ms.
    static let drawableWaitBound = 60.0

    /// What the window draws over each of `panes`' terminals: every view shown, other than the
    /// terminal's own, that lies over part of it later in the window's order, with its size and
    /// whether it has a layer. A layer over a pane's Metal layer is composited with every frame the
    /// pane presents, so one the pane's size slows each frame's drawable.
    private func overThe(_ panes: [TerminalPane]) -> [String] {
        guard let root = shell.window.contentView?.superview else { return [] }
        return panes.enumerated().flatMap { index, pane in OverTerminals.covers(of: pane.terminal, in: root).map { "pane \(index + 1): \($0.said)" } }
    }

    /// What lies over the four panes' terminals against ``OverTerminals``' rule, checked at each
    /// `check`: what breaks it, what it expects to find and did not (each unfocused pane's scrim,
    /// the dividers, the card's edge in a look that has one), and every bitmap given meanwhile to
    /// the large layers it found (``PaintWatch``).
    @MainActor private final class OverWatch {
        private(set) var broken: [String] = []
        private(set) var checks = 0
        private let painting = PaintWatch()

        var paints: Int {
            painting.paints
        }

        /// The sheet's edge is looked for over a pane whose terminal reaches the sheet's leading
        /// edge, the one side of the sheet beside the terminals that has a hairline (its top is the
        /// bar's), where the look has one.
        func check(_ grid: [TerminalPane], in root: NSView?, edged: (TerminalPane) -> Bool, _ when: String) {
            guard let root else { return broken.append("\(when): the window has no frame view to look in") }
            guard grid.count == 4 else { return broken.append("\(when): the grid has \(grid.count) panes, not 4") }
            checks += 1
            for (index, pane) in grid.enumerated() {
                broken += OverTerminals.misses(over: pane.terminal, of: pane, in: root).map { "pane \(index + 1), \(when): \($0)" }
                broken += OverTerminals.unfound(over: pane.terminal, of: pane, in: root, dimmed: pane.isDimmed, edged: edged(pane)).map { "pane \(index + 1), \(when): \($0) not found over it" }
                painting.watch(OverTerminals.largeLayers(over: pane.terminal, of: pane, in: root))
            }
        }

        func stop() {
            painting.stop()
        }
    }

    /// The terminal host's and the app's CPU shares, in %, over the next second.
    private func cpuShares() async -> (host: Double, app: Double, said: String) {
        let shares = await Self.cpuShares(host: workbench.host.servingProcess()?.pid, over: 1)
        guard let host = shares.host, let app = shares.app else {
            return (-1, -1, "not measured: ps listed \(shares.host == nil ? "no terminal host" : "the host") and \(shares.app == nil ? "not the app" : "the app")")
        }
        return (host, app, String(format: "terminal host %.0f %%, app %.0f %%, together %.2f CPUs", host, app, (host + app) / 100))
    }

    /// Report-only: the three floods unlimited for 2.5 s, then their marker; each judged as the
    /// gated floods are (``Driver/flood(_:)``), with the CPU shares over its first second.
    private func unlimitedFloods(_ floods: [TerminalPane], start: () -> Void, stop: String) async {
        try? FileManager.default.removeItem(atPath: stop)
        floods.forEach { $0.terminal.resetLatency() }
        mainThread.reset()
        ownThread.reset()
        let began = CACurrentMediaTime()
        start()
        let shares = await cpuShares()
        try? await Task.sleep(for: .seconds(max(0, 2.5 - (CACurrentMediaTime() - began))))
        await Self.touch(stop)
        let marker = "xxxxxxxxxxxxxxxxxxxxflood-3"
        let shown = await waitUntil(60) { floods.allSatisfy { Self.shows($0, marker) } }
        print("panes4 unlimited 2.5 s (reported, not gated): CPU shares over its first second \(shares.said); "
            + (shown ? "every flood shown to its last bytes" : "not every flood shown to its last bytes within 60 s"))
        panes4["unlimited: terminal host CPU share, %"] = shares.host
        panes4["unlimited: app CPU share, %"] = shares.app
        for (index, view) in floods.enumerated() {
            let judged = flood(view.terminal.latency)
            print("panes4 unlimited flood \(index + 1) (reported, not gated): \(judged.said)")
            panes4["unlimited flood \(index + 1), ours, ms"] = judged.ours
        }
    }

    /// A right-click's menu, asked of the view as AppKit asks it before it would show it.
    private func contextMenu(_ kind: String, at index: Int, items: [String]?, choose: String?) -> (Bool, String) {
        shell.window.layoutIfNeeded()
        let target: NSView?
        switch kind {
        case "pane": target = paneView(at: index)?.terminal
        case "tab": target = workbench.strip.tabs.indices.contains(index) ? workbench.strip.tabs[index] : nil
        default: target = nil
        }
        guard let target, let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: clickPoint(NSPoint(x: target.bounds.midX, y: target.bounds.midY), in: target), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: shell.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { return (false, "no \(kind) \(index)") }
        guard let menu = target.menu(for: event) else { return (false, "the \(kind) offered no menu") }
        let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
        let focused = kind != "pane" || shell.window.firstResponder === target
        var said = "the menu holds \(titles)" + (kind == "pane" ? "; the pane \(focused ? "was" : "was not") focused first" : "")
        guard items.map({ $0 == titles }) ?? true, focused else { return (false, said) }
        if let choose {
            guard let item = menu.items.firstIndex(where: { $0.title == choose }) else { return (false, said + "; no \(choose)") }
            menu.performActionForItem(at: item)
            said += "; chose \(choose)" + (workbench.strip.isRenaming ? ", a rename field is open" : "")
        }
        return (true, said)
    }

    /// P2: the focused pane's cursor in two frames a blink apart: they differ only inside the
    /// cursor's cell. Unfocused, its display link goes idle, no blink is due, and the cursor shows.
    /// The blink's wakeups and the frames committed a second, idle, over 5 s, are reported.
    private func blinks() async -> (Bool, String) {
        let view = terminal
        guard await waitUntil(3, { view.cursorOn }), let shown = try? view.snapshot(),
              await waitUntil(3, { !view.cursorOn }), let hidden = try? view.snapshot(),
              let cursor = view.lastFrame?.cursor.position
        else { return (false, "the cursor did not blink: \(view.drawingState)") }
        let metrics = view.metrics, origin = metrics.origin(of: cursor)
        let cell = (minX: origin.x, minY: origin.y, maxX: origin.x + 2 * metrics.width, maxY: origin.y + metrics.height)
        var outside = 0, inside = 0
        for y in 0 ..< min(shown.height, hidden.height) {
            for x in 0 ..< min(shown.width, hidden.width) {
                let at = (y * shown.width + x) * 4
                guard shown.bgra[at ..< at + 4] != hidden.bgra[at ..< at + 4] else { continue }
                if (cell.minX ..< cell.maxX).contains(x), (cell.minY ..< cell.maxY).contains(y) { inside += 1 } else { outside += 1 }
            }
        }
        let rate = await wakeups(for: 5)
        shell.window.makeFirstResponder(nil)
        let idle = await waitUntil(2) { view.drawingState.contains("display link paused") && view.drawingState.contains("not awaiting a drawable") }
        let still = idle && !view.isBlinking && view.cursorOn
        shell.window.makeFirstResponder(view)
        print("blink: \(rate.said) with \(workbench.panes.count) panes")
        let linkSlept = rate.linkFires < Self.idleLinkFires
        return (
            inside > 0 && outside == 0 && still && linkSlept,
            "a blink apart, \(inside) pixels differ inside the cursor's cell and \(outside) outside it; unfocused, "
                + (still ? "its link idle, no blink due, the cursor shown" : "idle \(idle), a blink due \(view.isBlinking), the cursor shown \(view.cursorOn)")
                + (linkSlept ? "; blinking, its display link slept" : "; blinking, its display link fired \(rate.linkFires) a second") + "; \(rate.said)"
        )
    }

    /// A blinking idle pane draws each half-blink on a drawable it asks for at once, so its display
    /// link does not fire; the old way fired it twice a half-blink, 4 a second.
    static let idleLinkFires = 0.5

    /// The idle cost a second over `seconds`, across every pane: the blink's timer wakeups, the
    /// display refreshes and the frames committed; then each pane's frames, the focused one marked,
    /// so a pane drawing for another reason shows; then how the focused pane's refreshes ended, and
    /// how many a second its display link fired (`linkFires`).
    func wakeups(for seconds: Double) async -> (said: String, linkFires: Double) {
        let views = orderedPanes.map(\.terminal)
        let counts = { views.map { ($0.blinkWakeups, $0.refreshes, Self.committed($0)) } }
        let focused = terminal
        let outcomes = { (focused.refreshOutcomes, focused.linkFires) }
        let before = counts(), outcomesBefore = outcomes()
        try? await Task.sleep(for: .seconds(seconds))
        let after = counts(), outcomesAfter = outcomes()
        let by = RefreshOutcome.allCases.map { outcome in
            "\(outcome)" + String(format: " %.1f", Double(outcomesAfter.0[outcome.rawValue] - outcomesBefore.0[outcome.rawValue]) / seconds)
        }.joined(separator: ", ")
        let per = zip(before, after).map { (Double($1.0 - $0.0) / seconds, Double($1.1 - $0.1) / seconds, Double($1.2 - $0.2) / seconds) }
        let total = per.reduce((0.0, 0.0, 0.0)) { ($0.0 + $1.0, $0.1 + $1.1, $0.2 + $1.2) }
        let panes = zip(views, per).map { view, rate in (view === terminal ? "*" : "") + String(format: "%.1f", rate.2) }.joined(separator: " ")
        let fires = Double(outcomesAfter.1 - outcomesBefore.1) / seconds
        let said = String(format: "%.1f blink wakeups, %.1f display refreshes and %.1f frames a second; frames a second by pane (* focused): ", total.0, total.1, total.2) + panes
            + String(format: "; the focused pane's refreshes a second, %.1f asked for by the display link, ending: ", fires) + by
        return (said, fires)
    }

    /// What a step that only makes pictures says when none is asked for.
    static let noFrame = (true, "no frame: passing steps save none")

    /// ``inBothLooks(_:_:)`` when every frame is asked for; otherwise it takes nothing and switches
    /// no look, for a step that has no use for a look but its picture.
    func framesInBothLooks(_ name: String, _ take: (URL) async -> Void) async -> (Bool, String) {
        guard Shot.everyFrame else { return Self.noFrame }
        return await inBothLooks(name, take)
    }

    /// Removes the shot `file` once its step judged it well, unless every frame is asked for: a
    /// shot read for a judgement stays only to show a failure.
    func discardIfPassed(_ file: URL, passed: Bool) {
        guard passed, !Shot.everyFrame else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// `take` in the light look, then the dark, each switched while the app runs and taken once the
    /// window, every terminal shown among it, has been drawn in it; the look the system gives comes
    /// back after. Fails when a terminal shown did not draw a look, or, with every frame asked for,
    /// when a file is missing or empty.
    func inBothLooks(_ name: String, _ take: (URL) async -> Void) async -> (Bool, String) {
        let folder = out.deletingLastPathComponent().appending(path: "window")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var taken: [String] = []
        var undrawn: [String] = []
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let drawn = await setLook(appearance)
            if !drawn { undrawn.append(look) }
            await drawnAndCommitted()
            await onTheCursorsVisiblePhase()
            // kit-rtl shoots kit's steps again: its frames are named apart, not over kit's.
            let direction = NSApp.userInterfaceLayoutDirection == .rightToLeft ? "-rtl" : ""
            let file = folder.appending(path: "\(name)\(direction)-\(look).png")
            await take(file)
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            taken.append(Shot.everyFrame ? "\(file.lastPathComponent) \(size) bytes" : "\(look) drawn")
        }
        _ = await setLook(nil)
        await drawnAndCommitted()
        let said = taken.joined(separator: ", ") + (undrawn.isEmpty ? "" : "; a terminal shown did not draw the \(undrawn.joined(separator: " or ")) look")
        return (undrawn.isEmpty && taken.allSatisfy { !$0.hasSuffix(" 0 bytes") }, said)
    }

    /// Sets the app's appearance (nil: the system's again), as the system's changing sets it; true
    /// once the shell took its look and every terminal shown drew a frame in that look's palette,
    /// within 5 s.
    func setLook(_ appearance: NSAppearance.Name?) async -> Bool {
        NSApp.appearance = appearance.flatMap { NSAppearance(named: $0) }
        let drawn = await lookDrawn()
        keepPointed()
        return drawn
    }

    /// Whether the shell took the app's look, New session too where it is open, and every terminal
    /// shown drew a frame in its palette, within 5 s.
    func lookDrawn() async -> Bool {
        await waitUntil(5) {
            let look = Look.of(NSApp.effectiveAppearance), newSession = self.shell.workspaces.newSession
            return self.shell.look == look && (!newSession.isOpen || newSession.look == look) && self.shownTerminals.allSatisfy { pane in
                pane.terminal.lastFrame.map { $0.colors.background == look.palette.background } ?? true
            }
        }
    }

    /// The terminals a person sees now: in the window and not hidden.
    private var shownTerminals: [TerminalPane] {
        workbench.panes.values.filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
    }

    /// The most the median of switches 2 to 4 may hold the main thread, counted as ours and clipped
    /// to each switch: half the 100 ms within which a change reads as instant, the other half the
    /// panes' frames'. That median was at most 34.8 ms (median 11.3, p99 26.6) in 166 passing runs of
    /// the two four-pane steps, and 36.4 ms on a runner whose CPUs had none idle; one busy switch
    /// moves one of the three, a cost every switch pays moves the median. The first switch the four
    /// panes' views see is AppKit's first measuring of their text in the other look, so it is judged
    /// on its own bound, ``firstSwitchHold``.
    static let lookSwitchHold = 50.0
    /// The most the first switch may hold the main thread, counted as ours: about two and a half
    /// times the 54–58 ms seen, so a cost of ours that lands only there cannot pass unseen.
    static let firstSwitchHold = 150.0
    /// How long no pane's screen may change before the switches, so they measure the looks alone,
    /// not a prompt or a flood's tail still arriving.
    static let quietBeforeSwitching = 0.3
    /// The most the median switch's worst pane may wait to show its change, counted as ours. The
    /// step's worst pane over all four switches, which no single switch exceeds, was at most 71.2
    /// ms (median 29.2, p95 55.7) in 166 passing runs of the two four-pane steps, so a healthy
    /// median sits well under it; a cost every switch pays, as a layer over the panes is, moves the
    /// median with it, while one busy moment moves one switch.
    static let lookShownMedian = 80.0
    /// How long a switch may take for every pane's change to be shown and measured and its frames
    /// told presented before its figures are read, the figures being cleared for the next switch.
    static let switchToldWithin = 0.5
    /// How long the switches' holds wait for the main thread's clock to tick after the last of them
    /// ends: a hold is known only once the tick that ends it has come, and a switch shorter than
    /// the clock's 10 ms has often ended before the next.
    static let tickedWithin = Duration.seconds(1)

    /// The look switched `times` times, each the other of the one before, with the four panes'
    /// scrollback full and quiet (the spec `sail-app-a-change-of-look-holds-the-main-thread-briefly`).
    /// Judged, numbered in the order judged so the first missed is listed first, only what holds
    /// whatever the machine: the panes quiet before the switches; every pane drew every look by
    /// the step's end; no symbol resolved by switches 2 to 4, between looks already shown
    /// (``SymbolInk/resolutions``); no layout of the workbench's tabs during any switch
    /// (``WorkbenchView/tabLayouts``); from the second switch on, between looks already shown, which
    /// only change colours, in the app's windows as this step shows them: no text's storage
    /// edited, no view of the app's, nor one of any kind standing in one of the app's, there after
    /// them that was not before, no view of any kind moved, and no view of the app's laid out more
    /// than once a switch (``RecolourWatch``: AppKit lays every view out once at a change of the
    /// appearance, so a pass more is an invalidation of ours; the spec
    /// `sail-app-a-change-of-look-lays-nothing-out`);
    /// the median of switches 2 to 4's main-thread holds at most
    /// ``lookSwitchHold``, counted as ours and clipped to each, every switch measured by a main
    /// thread still ticking after it, the worst always said; the median of the four switches' worst
    /// pane waits to show the change at most ``lookShownMedian``, each net of the machine's share
    /// (``shownWait(_:hold:)``), with a change shown and measured in every pane of every switch, each
    /// one not told by its screen updates and frames in flight, the worst always said; over every
    /// pane, before the switches and after each, nothing but ``OverTerminals``' known views covering
    /// more than a sliver or a corner, none of those painting, and no bitmap given to their layers
    /// during the switches. Reported and not judged: the first
    /// switch's hold, every switch's main-thread CPU time, and an empty window's own switches. Nothing of the drive's runs on the main
    /// thread inside a switch: the stacks are described, and every line printed, after the last.
    private func switchLooks(_ grid: [TerminalPane], times: Int, byMenu: Bool) async -> [(String, Bool)] {
        let empty = await emptyWindowSwitches()
        let opened = byMenu ? await openMenu("click") : (true, "")
        let quiet = await settled(grid)
        mainThread.reset()
        ownThread.reset()
        var switches: [(at: Double, setting: Double, took: Double, span: Span)] = []
        var drawn = 0
        var resolvedLater = 0
        var resolvedFirst = 0
        let keptBefore = SymbolInk.kept
        let laidOut = workbench.tabLayouts
        var passesBeforeLater = LayoutPasses.ran, recolours: RecolourWatch?
        var figures: [[LatencyFigures]] = []
        let overWatch = OverWatch(), root = shell.window.contentView?.superview
        overWatch.check(grid, in: root, edged: reachesTheSheetsEdge, "before the switches, in \(shell.look == .dark ? "dark" : "light")")
        for index in 0 ..< times {
            grid.forEach { $0.terminal.resetLatency() }
            let other: NSAppearance.Name = shell.look == .dark ? .aqua : .darkAqua
            let resolved = SymbolInk.resolutions
            if index == 1 {
                passesBeforeLater = LayoutPasses.ran
                recolours = RecolourWatch(over: NSApp.windows.compactMap { $0.contentView?.superview })
            }
            let began = ContinuousClock.now
            let at = CACurrentMediaTime()
            if byMenu {
                _ = await clickAppearance(other == .darkAqua ? .dark : .light)
            } else {
                NSApp.appearance = NSAppearance(named: other)
            }
            let setting = (CACurrentMediaTime() - at) * 1000
            if await lookDrawn() { drawn += 1 }
            await drawnAndCommitted()
            let span = Span(at, CACurrentMediaTime())
            if index > 0 { resolvedLater += SymbolInk.resolutions - resolved } else { resolvedFirst = SymbolInk.resolutions - resolved }
            switches.append((at, setting, (ContinuousClock.now - began) / .milliseconds(1), span))
            _ = await waitUntil(Self.switchToldWithin) {
                grid.allSatisfy {
                    let latency = $0.terminal.latency
                    return latency.unpresented.isEmpty && latency.outputToShown.count > 0
                }
            }
            figures.append(grid.map { $0.terminal.latency })
            overWatch.check(grid, in: root, edged: reachesTheSheetsEdge, "after switch \(index + 1), in \(shell.look == .dark ? "dark" : "light")")
        }
        recolours?.stop()
        let laidOutLater = LayoutPasses.said(since: passesBeforeLater) ?? "none", laidOutTwice = recolours?.laidOut(over: times - 1) ?? []
        let edits = recolours?.edits ?? 0, moved = recolours?.moved ?? []
        let made = (recolours?.made ?? []).filter { Self.ours($0) || $0.superview.map(Self.ours) == true }
        overWatch.stop()
        let layouts = workbench.tabLayouts - laidOut
        let lastEnd = switches.last?.span.end ?? 0
        _ = await mainThread.ticked(after: lastEnd, within: Self.tickedWithin)
        let sampled = await waitUntil(Double(Self.tickedWithin.components.seconds)) { (self.mainStacks.lastLook ?? 0) >= lastEnd }
        let holds = switches.map { heldWithin($0.span) }
        let cpus = switches.map { mainStacks.cpu(in: $0.span) }
        let waits = figures.indices.map { index in figures[index].map { shownWait($0, hold: holds[index].gap) } }
        for (index, done) in switches.enumerated() {
            let cpu = cpus[index].map { String(format: "%.1f ms", $0) }
                ?? (sampled ? "not covered by the looks" : "unknown: the CPU sampler stopped before switch \(index + 1) ended")
            let untold = figures[index].map(\.unpresented.count).reduce(0, +)
            print(String(format: "look switch %d at %.3f: setting the appearance took %.1f ms on the main thread; the last pane drew it %.1f ms after the switch; ", index + 1, done.at, done.setting, done.took)
                + "the main thread's longest hold in it, ours, \(Self.ms(holds[index].ours)) ms, its CPU time in it \(cpu); "
                + "its worst pane waited, ours, \(Self.ms(waits[index].max() ?? 0)) ms to show it (by pane \(waits[index].map { Self.ms($0) }.joined(separator: ", ")) ms)"
                + (untold == 0 ? "" : "; \(untold) frames not told presented within \(Self.ms(Self.switchToldWithin * 1000)) ms, not judged"))
            if let gap = holds[index].gap {
                print(String(format: "look switch %d: the main thread's longest hold %.3f–%.3f (%.1f ms)", index + 1, gap.start, gap.end, gap.length * 1000))
                mainStacks.told(gap, frames: MainStacks.depth).forEach { print("look switch \(index + 1): main thread held: \($0)") }
            }
        }
        let worstBySwitch = waits.map { $0.max() ?? 0 }
        let worstSwitch = worstBySwitch.indices.max { worstBySwitch[$0] < worstBySwitch[$1] }
        let worstPane = worstSwitch.flatMap { index in waits[index].indices.max { waits[index][$0] < waits[index][$1] } }
        let worstSaid = worstSwitch.flatMap { index in worstPane.map { "switch \(index + 1), pane \(($0) + 1): \(flood(figures[index][$0]).said)" } } ?? "none"
        let medianWait = Self.median(worstBySwitch)
        let unmeasuredPanes = figures.indices.flatMap { index in
            grid.indices.filter { figures[index][$0].outputToShown.count == 0 }.map { pane in
                let figure = figures[index][pane]
                let flying = figure.unpresented.isEmpty ? "no frame in flight" : "in flight \(figure.unpresented.map(\.description).joined(separator: "; "))"
                return "switch \(index + 1), pane \(pane + 1): \(figure.screenUpdates) screen updates told, \(flying)"
            }
        }
        let changes = grid.indices.map { pane in figures.map { $0[pane].changes }.reduce(0, +) }
        let draws = grid.indices.map { pane in figures.map { $0[pane].refresh.max }.max() ?? 0 }.reduce(0, +)
        var closed = (true, "")
        if byMenu {
            let auto = await clickAppearance(.auto)
            let drawnAuto = await lookDrawn() && NSApp.appearance == nil
            if let escape = Keys.named("escape", modifiers: []) { send(escape) }
            let shut = await waitUntil(2) { !self.shell.userMenu.isOpen }
            closed = (auto && drawnAuto && shut, "Auto \(drawnAuto ? "drawn" : "not drawn"); \(menuSaid)")
        } else {
            _ = await setLook(nil)
        }
        let way = byMenu ? "by clicks on the user menu's Appearance, the menu open over the panes (\(opened.1))" : "by the system's appearance"
        print("look switch: the looks switched \(way)")
        let longest = holds.map(\.ours).max() ?? 0
        let later = holds.dropFirst().map(\.ours).max() ?? 0
        let laterMedian = Self.median(holds.dropFirst().map(\.ours))
        let ticked = mainThread.lastTick
        let unmeasured = switches.indices.filter { switches[$0].span.end > ticked }.map { $0 + 1 }
        let worstLater = holds.indices.dropFirst().max { holds[$0].ours < holds[$1].ours }.map { $0 + 1 }
        let beyond = holds.map { $0.ours - empty.second }
        panes4["look switched, ours, the worst pane ms"] = worstBySwitch.max() ?? 0
        panes4["look switched, ours, the worst pane, the median switch ms"] = medianWait
        panes4["look switched, the main thread's longest hold, ours ms"] = longest
        panes4["look switched first, the main thread's hold, ours ms (reported, not judged)"] = holds.first?.ours ?? 0
        panes4["look switched first, the main thread's CPU time ms"] = (cpus.first ?? nil) ?? -1
        panes4["look switched after the first, the main thread's longest hold, ours ms"] = later
        panes4["look switched after the first, the main thread's hold, the median switch, ours ms"] = laterMedian
        panes4["look switched, the main thread's CPU time in a switch, the most ms"] = cpus.compactMap(\.self).max() ?? -1
        panes4["look switched, the longest hold less an empty window's second switch ms"] = beyond.max() ?? 0
        panes4["look switched, an empty window's first switch, ours ms"] = empty.first
        panes4["look switched, an empty window's second switch, ours ms"] = empty.second
        panes4["look switched, the four panes' longest draws summed ms"] = draws
        let perSwitch = holds.map { Self.ms($0.ours) }.joined(separator: ", ")
        let cpuSaid = cpus.map { $0.map { Self.ms($0) } ?? "?" }.joined(separator: ", ")
        print("look switch: the main thread's longest hold a switch, ours and clipped to it (the median of switches 2 to \(times) judged at \(Self.ms(Self.lookSwitchHold)) ms), \(perSwitch) ms; its CPU time a switch \(cpuSaid) ms; "
            + "an empty window's own first switch \(Self.ms(empty.first)) ms and second \(Self.ms(empty.second)) ms")
        let changed = changes.map { "\($0)" }.joined(separator: ", ")
        let quietSaid = "no screen changed for \(Self.ms(Self.quietBeforeSwitching * 1000)) ms before them"
        let reached = switches.map { "\(Self.ms($0.took)) ms" }.joined(separator: ", ")
        let drewSaid = "drawn \(drawn) of \(times), screen changes a pane \(changed), the last pane drawing each (polled every 10 ms) \(reached) after it"
        let laterHolds = holds.dropFirst().map { Self.ms($0.ours) }.joined(separator: ", ")
        let firstHold = Self.ms(holds.first?.ours ?? 0)
        let firstCPU = (cpus.first ?? nil).map { Self.ms($0) } ?? "?"
        let firstSaid = "ours \(firstHold) ms, its CPU time \(firstCPU) ms; \(resolvedFirst) symbol images resolved, \(keptBefore) kept before it"
        let measuredSaid = unmeasured.isEmpty ? "every switch measured" : "switches \(unmeasured.map(String.init).joined(separator: ", ")) not measured: the main thread's clock last ticked before they ended"
        let laterSaid = "ours, clipped to each: \(laterHolds) ms, the median \(Self.ms(laterMedian)) ms; the worst, \(Self.ms(later)) ms, at switch \(worstLater.map(String.init) ?? "none"); "
            + "\(measuredSaid); the first, judged on its own: \(firstHold) ms, its CPU time \(firstCPU) ms"
        let unmeasuredSaid = unmeasuredPanes.isEmpty ? "" : " (not measured: \(unmeasuredPanes.joined(separator: ", ")))"
        let waitSaid = "a change shown and measured in \(times * grid.count - unmeasuredPanes.count) of \(times * grid.count) panes' switches\(unmeasuredSaid); the worst pane a switch, ours, \(worstBySwitch.map { Self.ms($0) }.joined(separator: ", ")) ms, the median \(Self.ms(medianWait)) ms; "
            + "the worst, \(Self.ms(worstBySwitch.max() ?? 0)) ms, \(worstSaid); the four panes' longest draws summed \(Self.ms(draws)) ms"
        print("look switch: \(waitSaid)")
        return [
            ("1: the four panes quiet before the switches (\(quiet ? quietSaid : "a screen still changing after 5 s"))", quiet),
            ("2: every pane drew every look (\(drewSaid))", drawn == times && changes.allSatisfy { $0 >= times }),
            ("3: no symbol resolved by switches 2 to \(times), between looks already shown (\(resolvedLater) resolved)", resolvedLater == 0),
            ("4: no layout of the workbench's tabs during the switches (\(layouts) laid out)", layouts == 0),
            ("5: the first switch held the main thread at most \(Self.ms(Self.firstSwitchHold)) ms and resolved at most one symbol image per one kept (\(firstSaid))",
             (holds.first?.ours ?? 0) <= Self.firstSwitchHold && resolvedFirst <= keptBefore && !unmeasured.contains(1)),
            ("6: switches 2 to \(times) held the main thread at most \(Self.ms(Self.lookSwitchHold)) ms at their median (\(laterSaid))", laterMedian <= Self.lookSwitchHold && unmeasured.isEmpty),
            ("7: the median switch's worst pane waited at most \(Self.ms(Self.lookShownMedian)) ms to show the change (\(waitSaid))", medianWait <= Self.lookShownMedian && unmeasuredPanes.isEmpty),
            ("8: over every pane, nothing but its own scrim and the dividers covers more than 1 pt or 10 × 10 pt, each of those found, nothing covering more paints, and nothing covering more was painted during the switches "
                + "(checked \(overWatch.checks) times, before the switches and after each, in both looks; \(overWatch.paints) bitmaps painted; "
                + "\(overWatch.broken.isEmpty ? "nothing broke the rule" : overWatch.broken.joined(separator: "; ")))",
             overWatch.broken.isEmpty && overWatch.paints == 0 && overWatch.checks == times + 1),
            ("9: switches 2 to \(times), between looks already shown, only recoloured: \(edits) edits of a text's storage, "
                + "\(made.isEmpty ? "no view made again in the app's" : "made again: \(RecolourWatch.named(made))"), "
                + "\(moved.isEmpty ? "no view moved" : "moved: \(RecolourWatch.named(moved))"), "
                + "\(laidOutTwice.isEmpty ? "no view of the app's laid out more than once a switch" : "laid out more than once a switch: \(RecolourWatch.named(laidOutTwice))") "
                + "(laid out once a view by AppKit, by kind: \(laidOutLater))",
             recolours != nil && edits == 0 && made.isEmpty && moved.isEmpty && laidOutTwice.isEmpty),
        ] + (byMenu ? [("10: the user menu opened over the panes, switched each look, chose Auto and closed (\(closed.1))", opened.0 && closed.0)] : [])
    }

    /// Whether `view`'s kind is the app's own, not AppKit's.
    private static func ours(_ view: NSView) -> Bool {
        !Bundle(for: type(of: view)).bundlePath.hasPrefix("/System/")
    }

    /// How long a pane waited to show a switch's change, ours, in ms: its longest output to shown
    /// and the switch's longest main-thread hold, each less the machine's share, as a flood is
    /// judged (``flood(_:)``).
    private func shownWait(_ figures: LatencyFigures, hold: Span?) -> Double {
        let verdict = FloodVerdict.ours(figures, mainHold: hold, tick: Heartbeat.interval, own: ownThread.stalls, main: mainStacks.looks)
        return max(verdict.shown, verdict.held) * 1000
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.isEmpty ? 0 : sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    /// The main thread's longest hold inside `span`, each of its stalls clipped to the span, so one
    /// that began before it (the drive's own work between switches) counts only from its start.
    private func heldWithin(_ span: Span) -> (ours: Double, said: String, gap: Span?) {
        let clipped = mainThread.stalls.gaps.compactMap { gap -> Span? in
            let part = Span(max(gap.start, span.start), min(gap.end, span.end))
            return part.length > 0 ? part : nil
        }.max { $0.length < $1.length }
        let held = ours(clipped, less: Heartbeat.interval)
        return (held.ours, held.said, clipped)
    }

    /// AppKit's own change of look for a window with nothing of ours in it, at the shell window's
    /// size, measured as the four panes' switches are: the main thread's longest hold, counted as
    /// ours, over its first change (the window never drawn in the other look) and its second.
    private func emptyWindowSwitches() async -> (first: Double, second: Double) {
        let window = NSWindow(contentRect: shell.window.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: shell.look == .dark ? .darkAqua : .aqua)
        window.orderFront(nil)
        await drawnAndCommitted(window)
        var held: [Double] = []
        for _ in 0 ..< 2 {
            let dark = window.appearance?.name == .darkAqua
            mainThread.reset()
            ownThread.reset()
            let at = CACurrentMediaTime()
            window.appearance = NSAppearance(named: dark ? .aqua : .darkAqua)
            await drawnAndCommitted(window)
            held.append(heldWithin(Span(at, CACurrentMediaTime())).ours)
        }
        window.orderOut(nil)
        shell.window.makeKeyAndOrderFront(nil)
        await drawnAndCommitted()
        return (held[0], held[1])
    }

    /// Whether no pane's screen changed for ``quietBeforeSwitching``, within `seconds`.
    private func settled(_ grid: [TerminalPane], within seconds: Double = 5) async -> Bool {
        var last = grid.map { $0.terminal.latency.changes }
        var since = CACurrentMediaTime()
        return await waitUntil(seconds) {
            let now = grid.map { $0.terminal.latency.changes }
            if now != last {
                last = now
                since = CACurrentMediaTime()
            }
            return CACurrentMediaTime() - since >= Self.quietBeforeSwitching
        }
    }

    /// Returns once the window has drawn what it owes and that drawing is committed to the window
    /// server (the transaction's completion), at most 2 s: the fact a shot of the screen waits on.
    func drawnAndCommitted(_ window: NSWindow? = nil) async {
        (window ?? shell.window).displayIfNeeded()
        let committed = Mutex(false)
        CATransaction.begin()
        CATransaction.setCompletionBlock { committed.withLock { $0 = true } }
        CATransaction.commit()
        _ = await waitUntil(2) { committed.withLock { $0 } }
    }

    /// Returns just after the focused pane's cursor was drawn shown, at the start of its visible
    /// phase, so a shot shows what a person mostly sees; at once when no terminal shows or its
    /// cursor does not blink.
    private func onTheCursorsVisiblePhase() async {
        guard !workbench.isHiddenOrHasHiddenAncestor, let view = workbench.focused?.terminal, view.isBlinking else { return }
        _ = await waitUntil(2) { !view.cursorOn }
        let hidden = Self.committed(view)
        _ = await waitUntil(2) { view.cursorOn && Self.committed(view) > hidden }
    }

    /// A shot of `kind` into `file` (``Shot``); screencapture's own error, if any, is printed.
    func capture(_ kind: Shot.Kind, to file: URL) async {
        await Shot.begin(kind, to: file)?.taken()
    }

    /// ``capture(_:to:)`` when every frame is asked for: for a step that judges by state and
    /// shoots only to be looked at.
    func captureIfAsked(_ kind: Shot.Kind, to file: URL) async {
        guard Shot.everyFrame else { return }
        await capture(kind, to: file)
    }

    /// Menu items as one line each: ✓ for the checked one, the title, its key.
    static func said(_ items: [NSMenuItem]) -> [String] {
        items.map { ($0.state == .on ? "✓ " : "") + $0.title + ($0.keyEquivalent.isEmpty ? "" : " ⌘" + $0.keyEquivalent) }
    }

    /// The count clicked with real mouse events; once the menu it opens says it is tracked
    /// (``MenuTracked``, within `seconds`), its items are read against the tabs' own, it is closed
    /// and the tab `choosing` (from 1) chosen, as a click on it does.
    private func tabsMenu(_ listed: Int, choosing: Int?, within seconds: Double) async -> (Bool, String) {
        let strip = workbench.strip, count = strip.count
        guard !count.isHiddenOrHasHiddenAncestor else { return (false, "no count shows with \(strip.tabs.count) tabs") }
        let make = strip.onCount, wanted = Self.said(workbench.tabItems())
        var said: [String] = [], tracked: MenuTracked?
        strip.onCount = {
            let menu = make()
            said = Self.said(menu.items)
            tracked = MenuTracked(menu) { menu in
                said = Self.said(menu.items)
                return choosing.flatMap { menu.items.indices.contains($0 - 1) ? $0 - 1 : nil }
            }
            return menu
        }
        defer { strip.onCount = make }
        _ = await click(count)
        _ = await waitUntil(seconds) { tracked != nil }
        let up = await tracked?.chosen(within: seconds, by: self) ?? false
        let lists = up && said.count == listed && said == wanted
        var detail = (up ? "the menu opened, listing " : "no menu opened; it would list ") + said.joined(separator: " | ") + (said == wanted ? "" : "; the tabs': " + wanted.joined(separator: " | "))
        guard let choosing else { return (lists, detail) }
        let index = choosing - 1, model = workbench.model
        let chosen = await waitUntil(seconds) {
            model.tabs.indices.contains(index) && self.workbench.model.selected == model.tabs[index].id && self.workbench.strip.row.shows(index)
        }
        detail += "; tab \(choosing) \(chosen ? "selected and shown" : "not selected and shown"), the strip from tab \(workbench.strip.row.first + 1)"
        return (lists && chosen, detail)
    }

    /// The count's menu open as a click on the count opens it, the whole screen taken a second
    /// later, then the menu closed.
    private func captureWithTheCountsMenuOpen(to file: URL) async {
        let strip = workbench.strip, count = strip.count, make = strip.onCount
        guard !count.isHiddenOrHasHiddenAncestor else { return print("no count shows") }
        strip.onCount = {
            let menu = make()
            menu.perform(#selector(NSMenu.cancelTracking), with: nil, afterDelay: 2.5, inModes: [.common])
            return menu
        }
        defer { strip.onCount = make }
        guard let shot = Shot.begin(.menu, to: file) else { return }
        _ = await click(count)
        await shot.taken()
    }

    /// The focused pane's context menu, popped up as a right-click shows it, the whole screen taken
    /// a second later (the menu is a window of its own), then the menu closed.
    private func captureWithTheMenuOpen(to file: URL) async {
        let view = terminal
        guard let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: clickPoint(NSPoint(x: 80, y: 60), in: view), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: shell.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ), let menu = view.menu(for: event) else { return print("the pane offered no menu") }
        guard let shot = Shot.begin(.menu, to: file) else { return }
        menu.perform(#selector(NSMenu.cancelTracking), with: nil, afterDelay: 2.5, inModes: [.common])
        menu.popUp(positioning: nil, at: NSPoint(x: 80, y: 60), in: view)
        await shot.taken()
    }

    /// The window in full screen once AppKit says the transition ended, filling its screen, its band
    /// measured there (``bandGeometry()``), the whole screen taken in both looks, then out of it again once AppKit says so, to the frame it had
    /// before, inside its screen, its band measured again there: the buttons back, the first tab `tabsIn` past the card, every tab and + where
    /// the row puts them; three times, as a person goes in and out; each frame seen on the way back is said. A window that does not enter full
    /// screen fails the step; one that cannot (on no screen, or not allowing full screen) is skipped, saying why.
    private func fullScreen(_ name: String) async -> (Bool, String) {
        let window = shell.window
        guard window.screen != nil else { return (true, "skipped: the window is on no screen, so this runner cannot show it in full screen") }
        guard window.styleMask.contains(.resizable), !window.collectionBehavior.contains(.fullScreenNone) else {
            return (true, "skipped: the window does not allow full screen")
        }
        var said: [String] = []
        for time in 1 ... 3 {
            let (passed, saidThisTime) = await inAndOutOfFullScreen(shooting: time == 1 ? name : nil)
            said.append("\(time): " + saidThisTime)
            guard passed else { return (false, said.joined(separator: "; ")) }
        }
        return (true, said.joined(separator: "; "))
    }

    /// The window into full screen (`into`) or out of it, once AppKit says the transition ended: in,
    /// filling its screen. One that cannot show in full screen is skipped, saying why.
    private func inFullScreen(_ into: Bool) async -> (Bool, String) {
        let window = shell.window
        guard let screen = window.screen, window.styleMask.contains(.resizable), !window.collectionBehavior.contains(.fullScreenNone) else {
            return (true, "skipped: the window cannot show in full screen here")
        }
        let ended = Mutex(false), center = NotificationCenter.default
        let watch = center.addObserver(forName: into ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification, object: window, queue: nil) { _ in
            ended.withLock { $0 = true }
        }
        defer { center.removeObserver(watch) }
        window.toggleFullScreen(nil)
        let done = await waitUntil(10) { ended.withLock { $0 } && (!into || window.frame == screen.frame) }
        return (done, "the window \(done ? "went" : "did not finish going within 10 s") \(into ? "into" : "out of") full screen: its frame \(NSStringFromRect(window.frame))")
    }

    /// Into full screen and out again once (``fullScreen(_:)``), the screen taken in both looks into `shooting`'s files when named.
    private func inAndOutOfFullScreen(shooting name: String?) async -> (Bool, String) {
        let window = shell.window
        let before = window.frame
        guard let screen = window.screen else { return (false, "the window left its screen") }
        let entered = Mutex(false), exited = Mutex(false)
        let center = NotificationCenter.default
        let watches = [
            center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: nil) { _ in entered.withLock { $0 = true } },
            center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: nil) { _ in exited.withLock { $0 = true } },
        ]
        defer { watches.forEach { center.removeObserver($0) } }
        window.toggleFullScreen(nil)
        guard await waitUntil(10, { entered.withLock { $0 } && window.frame == screen.frame }) else {
            return (false, "the window did not finish entering full screen within 10 s: its frame \(NSStringFromRect(window.frame)), the screen's \(NSStringFromRect(screen.frame))")
        }
        let (band, bandSaid) = bandGeometry()
        var taken = true, said = "in full screen " + bandSaid
        if let name, Shot.everyFrame {
            let (shot, shots) = await inBothLooks(name) { file in await self.capture(.screen, to: file) }
            taken = shot
            said += "; " + shots
        }
        var passed: [String] = []
        func sample() {
            let frame = NSStringFromRect(window.frame)
            if passed.last != frame { passed.append(frame) }
        }
        window.toggleFullScreen(nil)
        let back = await waitUntil(10) {
            sample()
            return exited.withLock { $0 } && window.frame == before
        }
        let (bandBack, bandBackSaid) = bandGeometry()
        let after = window.frame, visible = window.screen?.visibleFrame ?? .zero
        let same = abs(after.width - before.width) < 1 && abs(after.height - before.height) < 1
        let inside = after.width <= visible.width + 1 && after.height <= visible.height + 1
        let frames = "before \(NSStringFromRect(before)), after \(NSStringFromRect(after)), the screen's visible frame \(NSStringFromRect(visible)); "
            + "on the way back: \(passed.joined(separator: " → ")); back from full screen " + bandBackSaid
        return (band && taken && back && same && inside && bandBack, said + (back ? "; " : "; the window did not come back to its frame within 10 s; ") + frames)
    }

    /// P4 and the design note's rule, against another copy's host: with a client on it, with none
    /// and nothing live (`ci/drive`'s third run), and with a live session and none (its fourth),
    /// both of a host from before the handover; and one that hands over, with a client and then
    /// with a live session and none (its fifth). A host handed over is told from one ended and
    /// started again by who started it: this build's copy serves, the only host, and the app
    /// started none of them, where it started the one that replaced a host it ended.
    private func otherHost(_ state: String) async -> (Bool, String) {
        let host = workbench.host
        func serving() -> String { host.servingProcess()?.executable ?? "none" }
        let ours = { serving().contains("/Application Support/Sail/Host/") && !serving().contains("/other-build/") }
        let other = { serving().contains("/other-build/") }
        if state == "free" {
            let deadline = ContinuousClock.now + .seconds(10)
            var said = "nothing (no answer)"
            while ContinuousClock.now < deadline {
                if let listed = try? await SessionListing.sessions(at: host.address, timeout: 1) {
                    if listed.allSatisfy({ $0.attached == 0 }) { return (true, "the host lists \(listed.count) sessions, none with a client") }
                    said = listed.map { "\($0.name) attached \($0.attached)" }.joined(separator: ", ")
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return (false, "after 10 s the host lists: \(said)")
        }
        if state == "ended" {
            for session in (try? await SessionListing.sessions(at: host.address, timeout: 1)) ?? [] where session.live {
                try? await SessionListing.end(session.name, at: host.address, timeout: 5)
            }
            let none = await waitUntilAsync(10) { ((try? await SessionListing.sessions(at: host.address, timeout: 1)) ?? []).allSatisfy { !$0.live } }
            return (none, none ? "the host holds no live session" : "after 10 s the host still holds a live session")
        }
        let reached: Bool
        switch state {
        case "used": reached = await waitUntil(20) { self.workbench.thisMacListed && self.workbench.bannerSays == nil && other() }
        case "kept": reached = await waitUntil(20) { self.workbench.unlisted?.contains(LocalHost.inUse(attached: 1)) == true && self.workbench.bannerSays == nil && other() }
        case "replaced":
            reached = await waitUntil(30) { self.workbench.thisMacListed && self.workbench.bannerSays == nil && ours() && host.startedPID != nil }
        case "handed", "carried":
            reached = await waitUntil(30) { self.workbench.thisMacListed && self.workbench.bannerSays == nil && ours() && host.startedPID == nil }
        default: return (false, "no other-host state \(state)")
        }
        var kept = (true, "")
        if state == "used" {
            kept = await keptSession(of: host, printed: "p7-kept-marker")
        } else if state == "carried" {
            kept = await keptSession(of: host, printed: "p8-kept-marker")
        }
        var hosts = await Self.processes(matching: "_pty-host --local")
        let settled = ContinuousClock.now + .seconds(10)
        while hosts.count != 1, ContinuousClock.now < settled {
            try? await Task.sleep(for: .milliseconds(200))
            hosts = await Self.processes(matching: "_pty-host --local")
        }
        return (
            reached && hosts.count == 1 && kept.0,
            "serving: \(serving()), \(host.startedPID == nil ? "which the app did not start" : "which the app started"); the banner says: \(workbench.bannerSays ?? "nothing"); this Mac's pages say: \(workbench.unlisted ?? "nothing"); hosts: \(hosts)\(kept.1)"
        )
    }

    /// That the host the app kept, or had handed over, lists the session `ci/drive` staged on it
    /// (`kept`, in its fourth and fifth runs) as live with no client, and replays the `marker` it
    /// printed to a client that attaches.
    private func keptSession(of host: LocalHost, printed marker: String) async -> (Bool, String) {
        guard case let .unix(socket) = host.address, let sail = host.servingProcess()?.executable else { return (false, "; no host serves at a socket") }
        let listed = (try? await SessionListing.sessions(at: host.address, timeout: 1)) ?? []
        guard let session = listed.first(where: { $0.name == "kept" && $0.live && $0.attached == 0 }) else {
            return (false, "; the host lists: \(listed.map { "\($0.name) live \($0.live) attached \($0.attached)" }.joined(separator: ", "))")
        }
        let replayed = await replay(of: session.name, from: sail, at: socket, containing: marker)
        return (replayed, "; the host lists \(session.name) live with no client; its replay \(replayed ? "has" : "lacks") the marker")
    }

    /// Whether a client of `session` sees `marker` replayed within 10 s: `sail session attach` run
    /// under `script` for the terminal it needs, ended with the check.
    private func replay(of session: String, from sail: String, at socket: String, containing marker: String) async -> Bool {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/script")
        process.arguments = ["-q", "/dev/null", sail, "session", "attach", session, "--socket", socket]
        let output = Pipe(), input = Pipe(), seen = Heard()
        process.standardOutput = output
        process.standardInput = input
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { handle in
            let bytes = handle.availableData
            seen.bytes.withLock { $0.append(bytes) }
        }
        guard (try? process.run()) != nil else { return false }
        defer {
            output.fileHandleForReading.readabilityHandler = nil
            process.terminate()
            process.waitUntilExit()
        }
        return await waitUntil(10) { seen.bytes.withLock { String(decoding: $0, as: UTF8.self).contains(marker) } }
    }

    private final class Heard: Sendable {
        let bytes = Mutex(Data())
    }

    /// The lines `view`'s shell printed at each size change, `winch-<columns>`.
    static func winches(_ view: TerminalPane) -> [String] {
        let text = (try? view.session?.screen.text()) ?? ""
        return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("winch-") }
    }

    /// A size reached `view`'s program only when the drag held (`holds` times) and once at its
    /// end, and the last was the view's grid.
    static func resizedPerHold(_ view: TerminalPane, holds: Int) -> Bool {
        guard let columns = view.terminal.grid?.columns else { return false }
        let sizes = winches(view)
        return (1 ... holds + 1).contains(sizes.count) && sizes.last == "winch-\(columns)"
    }

    /// How many times `act` wrote the arrangement itself (``WorkbenchView/arrangementKey``), counted
    /// from once no save of an earlier step is pending until the action is settled (``settled``:
    /// `processed`, given the writes so far, holds and no save is pending), and which other
    /// defaults changed meanwhile, named and never counted. `failure` says what did not hold: a
    /// save of an earlier step still pending before the action, or `seen` not seen, or a save of
    /// its own still pending, after 10 s.
    private func arrangementWrites(
        _ processed: @escaping @MainActor (Int) -> Bool, seen: String, _ act: () -> Void
    ) async -> (writes: Int, failure: String?, said: String) {
        guard await waitUntil(10, { !self.workbench.isKeepingSoon }) else {
            return (0, "a save of the arrangement from an earlier step was still pending after 10 s, so the step did not begin", "nothing was counted")
        }
        let defaults = UserDefaults.standard, key = WorkbenchView.arrangementKey
        let before = defaults.dictionaryRepresentation()
        let last = Mutex(defaults.data(forKey: key))
        let writes = Mutex(0)
        let watch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { _ in
            let now = UserDefaults.standard.data(forKey: key)
            let changed = last.withLock { kept in
                defer { kept = now }
                return kept != now
            }
            if changed { writes.withLock { $0 += 1 } }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        act()
        let failure = await settled(within: 10, seen: seen) { processed(writes.withLock { $0 }) }
        let after = defaults.dictionaryRepresentation()
        let others = Set(before.keys).union(after.keys).filter { $0 != key && before[$0] as? NSObject != after[$0] as? NSObject }.sorted()
        let count = writes.withLock { $0 }
        return (count, failure, "the arrangement was written \(count) times"
            + (others.isEmpty ? "" : "; other defaults changed meanwhile, not counted: " + others.joined(separator: ", ")))
    }

    /// Nil once `processed` holds and no save of the arrangement is pending, on two looks with a
    /// turn of the main queue between them. One look could fall between the action's work and a
    /// save it schedules a turn later (an event handled on the next turn, a keep scheduled from
    /// inside one): by the second look that save is pending, so the wait goes on until it is done.
    /// Otherwise, after `seconds`, which of the two did not hold.
    private func settled(within seconds: Double, seen: String, _ processed: @MainActor () -> Bool) async -> String? {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if processed(), !workbench.isKeepingSoon {
                await Self.nextMainTurn()
                if processed(), !workbench.isKeepingSoon { return nil }
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return processed()
            ? "a save of the arrangement was still pending after \(Int(seconds)) s"
            : "\(seen) was not seen within \(Int(seconds)) s"
    }

    /// Returns after the main queue has run one more turn.
    private static func nextMainTurn() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
    }

    /// How many frames `view` has committed, as its drawing state says.
    static func committed(_ view: TerminalView?) -> Int {
        guard let state = view?.drawingState, let found = state.range(of: "committed ") else { return 0 }
        return Int(state[found.upperBound...].prefix { $0.isNumber }) ?? 0
    }

    /// "No terminal is open" shows: its New Terminal button is on screen.
    var saysNoTerminal: Bool {
        Self.button("New Terminal", in: workbench).map { !$0.isHiddenOrHasHiddenAncestor } ?? false
    }

    /// Whether a line of `view`'s screen, trimmed, is `line`.
    static func shows(_ view: TerminalPane, _ line: String) -> Bool {
        let text = (try? view.session?.screen.text()) ?? ""
        return text.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == line }
    }

    /// ⌘D in a new tab, `count` times: each from the key to the new pane's first committed frame,
    /// in ms, the p95; beside it, of the same splits, the p95 of the key's own handling (the pane
    /// and its view made, its session opened) and of the main thread's longest stall. Each tab is
    /// closed after.
    /// Our own time in any one split, ⌘D to the new pane's first committed frame less the system's
    /// wait for its first drawable and the drive's own thread's hold. Across 107 runs the slowest
    /// split's whole time, the drawable's wait included, was at most 50.1 ms, so a split of ours
    /// over this is ours to fix.
    static let splitOursBound = 75.0

    /// The median, over the ten splits, of the system's wait for the new pane's first drawable. One
    /// WindowServer stall (153.7 ms in one split of #491's run, 509 ms in an earlier one, about one
    /// split in six hundred) cannot move a median of ten; a change that makes every first drawable
    /// wait (a layer over the panes made each frame wait 80 to 100 ms) does. Whole splits, the wait
    /// included, take 15 to 28 ms.
    static let splitDrawableBound = 50.0

    private func timeSplits(_ count: Int) async
        -> (total: Double, ours: Double, said: String, handled: Double, held: Double, oursWorst: Double, drawableMedian: Double, drawableWorst: Double, unclosed: [String])
    {
        var totals: [Double] = [], ours: [Double] = [], handled: [Double] = [], held: [Double] = [], ownHeld: [Double] = []
        var drawables: [Double] = [], ourOwn: [Double] = []
        var samples: [String] = [], unclosed: [String] = []
        for _ in 0 ..< count {
            press("t", ["command"])
            _ = await waitUntil(10) { Self.committed(self.pane?.terminal) > 0 }
            mainThread.reset()
            ownThread.reset()
            let visibleAtKey = shell.window.occlusionState.contains(.visible)
            let began = CACurrentMediaTime()
            press("d", ["command"])
            handled.append((CACurrentMediaTime() - began) * 1000)
            let made = pane
            while Self.committed(made?.terminal) == 0, CACurrentMediaTime() - began < 5 {
                try? await Task.sleep(for: .milliseconds(1))
            }
            let wait = Span(began, CACurrentMediaTime())
            totals.append(wait.length * 1000)
            held.append(mainThread.longest)
            ownHeld.append(ownThread.stalls.shared(with: wait) * 1000)
            ours.append(self.ours(wait).ours)
            let drawable = (made?.terminal.drawableAsks(in: wait).reduce(0) { $0 + $1.overlap(wait) } ?? 0) * 1000
            drawables.append(drawable)
            ourOwn.append(max(0, (totals.last ?? 0) - drawable - (ownHeld.last ?? 0)))
            if wait.length > 0.1, let view = made?.terminal {
                print(splitMarks(of: view, in: wait, number: totals.count, visibleAtKey: visibleAtKey))
            }
            samples.append(String(format: "handled %.1f, first frame %.1f, the first drawable's wait %.1f, own thread %.1f, ours %.1f", handled.last ?? 0, totals.last ?? 0,
                                  drawable, ownHeld.last ?? 0, ourOwn.last ?? 0))
            _ = await waitUntil(5) { made?.session?.state.phase == .attached }
            let closed = await closeSelectedTab(asking: nil)
            if !closed.0 { unclosed.append("split \(totals.count): \(closed.1)") }
        }
        panes4["a thread of the drive's own, held during a split p95 ms"] = Self.p95(ownHeld)
        let median = Self.median(drawables)
        let said = "p95 (the slowest of \(totals.count)) waited \(Self.ms(Self.p95(totals))) ms, the drive's own thread held \(Self.ms(Self.p95(ownHeld))) ms; "
            + "each split in ms: " + samples.joined(separator: " | ")
        return (Self.p95(totals), Self.p95(ours), said, Self.p95(handled), Self.p95(held), ourOwn.max() ?? 0, median, drawables.max() ?? 0, unclosed)
    }

    /// Closes the selected tab by ⌘⌥W, answering its sheet, and waits for the tab to go: the
    /// workbench keeps a pane until its host confirms the end, so the sheet going says nothing of
    /// the tab, and a step that goes on at once runs beside that end.
    private func closeSelectedTab(asking: String?) async -> (Bool, String) {
        guard let id = workbench.model.selected else { return (false, "no tab was selected to close") }
        press("w", ["command", "option"])
        let answered = await sheet("Close", asking: asking, within: 5)
        let within = Double(Door.endLimit.components.seconds) + 1
        guard await waitUntil(within, { !self.workbench.model.tabs.contains { $0.id == id } }) else {
            return (false, "\(answered.1); the tab was still there \(Int(within)) s on: \(arrangementSaid)")
        }
        return (true, answered.1)
    }

    /// What a split's new view did between ⌘D and its first frame, for a split over 100 ms: its
    /// drawable asks, its refreshes by outcome, the drawables it threw for their size, and whether
    /// the window read as visible at ⌘D and at the end. What these say decides a late first frame:
    /// asks covering the wait are the system's drawable coming late; a view not asking while it
    /// read as hidden is our deferral; drawables thrown are our retry.
    private func splitMarks(of view: TerminalView, in wait: Span, number: Int, visibleAtKey: Bool) -> String {
        let asks = view.drawableAsks(in: wait)
        let asked = asks.reduce(0) { $0 + $1.overlap(wait) } * 1000
        let longest = (asks.map { $0.overlap(wait) }.max() ?? 0) * 1000
        let offsets = asks.map { String(format: "+%.1f ms for %.1f ms", ($0.start - wait.start) * 1000, $0.length * 1000) }.joined(separator: ", ")
        let outcomes = zip(RefreshOutcome.allCases, view.refreshOutcomes).map { "\($0) \($1)" }.joined(separator: ", ")
        let visibleNow = shell.window.occlusionState.contains(.visible)
        return String(format: "split %d: %.1f ms to its first frame; drawable asks in it %d, %.1f ms in all, the longest %.1f ms", number, wait.length * 1000, asks.count, asked, longest)
            + (asks.isEmpty ? "; " : " (each from ⌘D: \(offsets)); ")
            + "refreshes by outcome: \(outcomes); drawables thrown for their size \(view.drawablesThrownForSize); "
            + "the window visible at ⌘D \(visibleAtKey ? "yes" : "no"), at the end \(visibleNow ? "yes" : "no")"
    }

    static func p95(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? .infinity : sorted[min(sorted.count - 1, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)]
    }
}

/// The menu a click opened, caught as it began tracking: its window's frame a second later, closed
/// then, or at 2.5 s when every frame is asked for, after the shot begun with the click is taken,
/// as the kit's more-click closes its menu.
@MainActor
final class OpenedMenu {
    private(set) var menu: NSMenu?
    private(set) var frame: NSRect?

    func caught(_ menu: NSMenu?) {
        guard self.menu == nil, let menu else { return }
        self.menu = menu
        Timer.onMain(after: 1) { [self] in
            frame = NSApp.windows.first { $0.isVisible && $0.level.rawValue >= NSWindow.Level.popUpMenu.rawValue }?.frame
            if !Shot.everyFrame { menu.cancelTracking() }
        }
        if Shot.everyFrame { menu.perform(#selector(NSMenu.cancelTracking), with: nil, afterDelay: 2.5, inModes: [.common]) }
    }
}
