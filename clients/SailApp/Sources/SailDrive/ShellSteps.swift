import AppKit
import Foundation
import SailControls
import SailDesign
import SailShell
import SailTerminalView

extension Driver {
    /// The shell's steps: where the window is, the destination the rail chooses, a control of the rail, the band or a side panel
    /// pressed as VoiceOver presses it, found by its accessibility identifier and never by its place or its words, whether Back and
    /// Forward are on, an element found by its identifier, the jump field open and what it lists, the side panel shown or not, and what holds the keys.
    func performShell(_ step: Step) async -> (Bool, String)? {
        if let parts = step.place {
            let says = await waitUntil(step.seconds ?? 5) { self.placeParts == parts }
            return (says, "the window is at \(placeParts); \(parts) wanted")
        }
        if let parts = step.settingsPlace {
            let says = await waitUntil(step.seconds ?? 5) { self.settingsParts == parts }
            return (says, "Settings is at \(settingsParts); \(parts) wanted")
        }
        if step.settingsClose == true {
            shell.settings.window.performClose(nil)
            let closed = await waitUntil(step.seconds ?? 5) { !self.shell.settings.model.isOpen && !self.shell.settings.window.isVisible && self.shell.window.isKeyWindow }
            return (closed, "Settings is \(shell.settings.model.isOpen ? "open, at \(settingsParts)" : "closed"); \(whereKeysGo)")
        }
        if let name = step.railChosen {
            let chosen = { self.shell.model.chosen?.rawValue ?? "none" }
            let says = await waitUntil(step.seconds ?? 5) { chosen() == name }
            return (says, "the rail chooses \(chosen()); \(name) wanted")
        }
        if let wanted = step.theme {
            let found = await waitUntil(step.seconds ?? 5) { self.shell.model.theme.rawValue == wanted }
            return (found, "the theme chosen is \(shell.model.theme.rawValue); \(wanted) wanted")
        }
        if step.switchLook == true {
            return await switchLookTwice()
        }
        if let wanted = step.windowTitle {
            let found = await waitUntil(step.seconds ?? 5) { self.shell.window.title == wanted }
            return (found, "the window is titled \(shell.window.title.debugDescription); \(wanted.debugDescription) wanted")
        }
        if let id = step.axPress {
            return await press(id, within: step.seconds ?? 5)
        }
        if let id = step.axClick {
            if Self.pressedByAxClick(id) { return await pressButton(id, within: step.seconds ?? 5) }
            guard let (content, point) = await middle(of: id, within: step.seconds ?? 5, across: step.across ?? 0.5) else { return (false, "no control \(id) is shown") }
            let at = "\(Int(point.x)), \(Int(point.y)) of \(Int(content.bounds.width)) by \(Int(content.bounds.height))"
            return (await click(content, at: point), "clicked \(id) at \(at); the window shows \(placeSaid)")
        }
        if let id = step.axDoubleClick {
            guard let (content, point) = await middle(of: id, within: step.seconds ?? 5) else { return (false, "no control \(id) is shown") }
            return (await click(content, at: point, count: 2), "double-clicked \(id); the window shows \(placeSaid)")
        }
        if let wanted = step.axOffers, let id = wanted.first {
            let offered = { self.actionNames(of: id) }
            let says = await waitUntil(step.seconds ?? 5) { offered() == wanted.dropFirst().sorted() }
            return (says, "\(id) offers \(offered().map { "\($0)" } ?? "nothing, not in the window"); \(wanted.dropFirst().sorted()) wanted")
        }
        if let id = step.axAbsent {
            let gone = await waitUntil(step.seconds ?? 5) { self.element(id) == nil }
            return (gone, "the window \(gone ? "holds no" : "still holds") \(id)")
        }
        if let stress = step.menuStress, stress.count == 2, let times = Int(stress[1]) {
            return await openAndPutAway(stress[0], times: times)
        }
        if let id = step.axRightClick {
            return await rightClickUntilMenu(on: id, within: step.seconds ?? 5)
        }
        if let id = step.axRightClickOpensNothing {
            guard let (content, point) = await rowPoint(of: id, within: step.seconds ?? 5) else { return (false, "no row \(id) in the window") }
            guard rightClick(point, in: content) else { return (false, "no right-click could be made on \(id)") }
            _ = await waitUntil(1) { MenuPresenter.shown?.isShowing == true }
            guard let menu = MenuPresenter.shown, menu.isShowing else { return (true, "right-clicked \(id); no menu opened") }
            let offered = menu.items.compactMap(\.choice?.title)
            menu.close()
            return (false, "right-clicking \(id) opened a kit menu of \(offered)")
        }
        if let tops = step.terminalRightClicks {
            return await rightClickTerminal(at: tops, within: step.seconds ?? 3)
        }
        if let wanted = step.terminalsFiles {
            let terminals = shell.terminals
            if terminals.filesBeside != wanted { terminals.toggleFiles() }
            let says = await waitUntil(step.seconds ?? 5) { terminals.filesBeside == wanted }
            return (says, "the Files \(terminals.filesBeside ? "stand" : "do not stand") beside the Cloud session; \(wanted ? "beside" : "none") wanted")
        }
        if let name = step.railTip {
            return await railTip(name, within: step.seconds ?? 5)
        }
        if let titles = step.menuOffers {
            let offered = { MenuPresenter.shown?.isOpen == true ? MenuPresenter.shown?.items.compactMap(\.choice?.title) ?? [] : [] }
            let says = await waitUntil(step.seconds ?? 5) { offered() == titles }
            return (says, "the menu offers \(offered()); \(titles) wanted")
        }
        if let title = step.menuSubmenu {
            guard await waitUntil(step.seconds ?? 5, { MenuPresenter.shown?.isOpen == true }), let menu = MenuPresenter.shown,
                  let row = menu.items.compactMap(\.choice).first(where: { $0.title == title })
            else { return (false, "the menu shown has no \(title)") }
            menu.openSubmenu(of: row.id)
            let open = await waitUntil(step.seconds ?? 5) { menu.submenu != nil }
            return (open, "\(title)'s submenu \(open ? "opened" : "did not open"): \(menu.submenu?.items.compactMap(\.choice?.title) ?? [])")
        }
        if let title = step.menuChoose {
            return await chooseInMenu(title, within: step.seconds ?? 5, of: "the menu shown")
        }
        if let id = step.axFinds {
            let found = await waitUntil(step.seconds ?? 5) { self.element(id) != nil }
            return (found, "the window \(found ? "holds" : "holds no") \(id); it shows \(placeSaid)")
        }
        if let said = step.axSays, said.count == 2 {
            let says = { () -> String? in
                guard let element = self.element(said[0]) else { return nil }
                return element.accessibilityLabel?() ?? nil
            }
            let found = await waitUntil(step.seconds ?? 5) { says() == said[1] }
            return (found, "\(said[0]) says \(says().map { $0.debugDescription } ?? "nothing, not in the window"); \(said[1].debugDescription) wanted")
        }
        if let parts = step.threadDrawers {
            let open = { self.shell.channels.pane.drawers.map { "\($0)" } }
            let says = await waitUntil(step.seconds ?? 5) { open() == parts }
            return (says, "the thread has \(open()) open; \(parts) wanted")
        }
        if let named = step.axAction, named.count == 2 {
            return await perform(named[1], on: named[0], within: step.seconds ?? 5)
        }
        if let wanted = step.canGo, wanted.count == 2 {
            let model = shell.model
            let says = await waitUntil(step.seconds ?? 5) { [model.canGoBack, model.canGoForward] == wanted }
            return (says, "Back \(model.canGoBack ? "on" : "off"), Forward \(model.canGoForward ? "on" : "off"); \(wanted) wanted")
        }
        if let open = step.jumpOpen {
            let says = await waitUntil(step.seconds ?? 5) { self.shell.jumpField.isOpen == open }
            return (says, "the jump field is \(shell.jumpField.isOpen ? "open" : "closed"); \(whereKeysGo)")
        }
        if let titles = step.jumpLists {
            let listed = { self.shell.jumpField.picker.isOpen ? self.shell.jumpField.picker.list.items.map(\.row.title) : [] }
            let says = await waitUntil(step.seconds ?? 5) { Array(listed().prefix(titles.count)) == titles }
            return (says, "the jump field lists \(listed()); \(titles) first wanted")
        }
        if let titles = step.jumpHas {
            let listed = { self.shell.jumpField.picker.isOpen ? self.shell.jumpField.picker.list.items.map(\.row.title) : [] }
            let says = await waitUntil(step.seconds ?? 5) { Set(titles).isSubset(of: listed()) }
            return (says, "the jump field lists \(listed()); \(titles) wanted among them")
        }
        if let title = step.jumpChoose {
            let row = { self.shell.jumpField.picker.isOpen ? self.shell.jumpField.picker.list.rows.first { $0.content.title == title } : nil }
            guard await waitUntil(step.seconds ?? 5, { row() != nil }), let found = row() else {
                return (false, "the jump field lists no \(title): \(shell.jumpField.picker.list.items.map(\.row.title))")
            }
            let clicked = await click(found)
            return (clicked, "clicked \(title) in the jump field; the window is at \(placeParts)")
        }
        if let away = step.windowAway {
            switch away {
            case "close": shell.window.performClose(nil)
            case "reopen": _ = shell.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            case "key": shell.window.makeKeyAndOrderFront(nil)
            case "hide": NSApp.hide(nil)
            case "unhide": NSApp.unhide(nil)
            case "front":
                NSApp.activate(ignoringOtherApps: true)
                shell.window.makeKeyAndOrderFront(nil)
                let says = await waitUntil(step.seconds ?? 5) { NSApp.isActive && self.shell.window.isKeyWindow }
                return (says, "the app is \(NSApp.isActive ? "" : "not ")active, its window \(shell.window.isKeyWindow ? "" : "not ")key")
            default: return (false, "no way \(away) off screen or back")
            }
            let visible = away == "reopen" || away == "unhide" || away == "key"
            let says = await waitUntil(step.seconds ?? 5) { self.shell.window.isVisible == visible }
            return (says, "the window is \(shell.window.isVisible ? "on" : "off") screen after \(away)")
        }
        if let off = step.channelsOffScreen {
            let channels = shell.channels
            let holds = { channels.offScreen == off && (channels.ages == nil) == off && (!off || self.shell.sessions?.board == nil && self.shell.sessions?.inbox == nil) }
            let says = await waitUntil(step.seconds ?? 5) { holds() }
            return (says, "Channels is \(channels.offScreen ? "off" : "on") screen, its times \(channels.ages == nil ? "stopped" : "said"), its board \(shell.sessions?.board == nil ? "let go" : "held")")
        }
        if let shown = step.sidebarShown {
            let model = shell.model
            let says = await waitUntil(step.seconds ?? 5) { model.showsSidePanel == shown }
            return (says, "the side panel \(model.showsSidePanel ? "shows" : "does not show") beside the main surface")
        }
        if let holder = step.keysWith {
            let holds = { () -> Bool in
                let window = self.shell.window, held = KeyHolder.of(window.firstResponder)
                switch holder {
                case "terminal": return held is TerminalView
                case "jump": return held === self.shell.line.field
                case "field": return window.firstResponder is NSTextView
                case "window": return held == nil || held === window
                default: return false
                }
            }
            let says = await waitUntil(step.seconds ?? 5) { holds() }
            return (says, "\(whereKeysGo); \(holder) wanted")
        }
        return nil
    }

    /// The look switched to the other and back as the system switches it, then the system's again: true when each was drawn and the
    /// keys' holder, its selection and the place shown are as they were.
    private func switchLookTwice() async -> (Bool, String) {
        let window = shell.window
        func held() -> String {
            let responder = window.firstResponder, holder = KeyHolder.of(responder)
            let selected = (responder as? NSText).map { NSStringFromRange($0.selectedRange) } ?? "no text"
            return "\(holder.map { "\(type(of: $0)) \(ObjectIdentifier($0).hashValue)" } ?? "nothing"), selected \(selected), at \(placeParts)"
        }
        let before = held(), other: NSAppearance.Name = shell.look.isDark ? .aqua : .darkAqua, back: NSAppearance.Name = shell.look.isDark ? .darkAqua : .aqua
        var drawn = true
        for name in [other, back] {
            drawn = await setLook(name) && drawn
            await drawnAndCommitted()
        }
        _ = await setLook(nil)
        await drawnAndCommitted()
        let after = held()
        return (drawn && after == before, "keys before: \(before); after: \(after)\(drawn ? "" : "; a look was not drawn"); \(whereKeysGo)")
    }

    /// The pointer put on destination `name`'s rail icon, its tooltip's anchor told it is over it as SwiftUI's hover tells it, until
    /// its card is up saying the destination's name; "" takes the pointer off every anchor and puts the card away.
    func railTip(_ name: String, within seconds: Double) async -> (Bool, String) {
        let anchors = { self.shell.window.contentView.map { Self.views(in: $0).compactMap { $0 as? TipAnchor } } ?? [] }
        guard !name.isEmpty else {
            anchors().forEach { $0.tooltip?.hover?.put(false) }
            Tooltip.putAway()
            return (anchors().allSatisfy { $0.tooltip?.isShown != true }, "no tooltip is up")
        }
        guard let title = Destination(rawValue: name)?.title,
              let tooltip = anchors().compactMap(\.tooltip).first(where: { $0.text == title })
        else { return (false, "no rail icon says \(name) on hover: the tooltips say \(anchors().compactMap(\.tooltip?.text))") }
        tooltip.hover?.put(true)
        let shown = await waitUntil(seconds) { tooltip.isShown }
        return (shown, "the tooltip saying \(title) is \(shown ? "up" : "not up"), beside its icon: \(tooltip.beside)")
    }

    /// The control whose accessibility identifier is `id` pressed as VoiceOver presses it, once the window's accessibility tree
    /// holds it: what a person's click on it does, with no frame read.
    func press(_ id: String, within seconds: Double) async -> (Bool, String) {
        var found: AnyObject?
        guard await waitUntil(seconds, {
            found = self.element(id)
            return found != nil
        }), let element = found else { return (false, "no control \(id) in the window") }
        let pressed = element.accessibilityPerformPress?() == true
        return (pressed, "pressed \(id); the window shows \(placeSaid)")
    }

    /// The row `id` right-clicked as a person right-clicks it, again as one does where nothing opened (the row's view made as the
    /// click came, its watch not yet in the window), until its menu shows within `seconds`.
    func rightClickUntilMenu(on id: String, within seconds: Double) async -> (Bool, String) {
        let began = Date()
        var clicks = 0
        repeat {
            guard let (content, point) = await rowPoint(of: id, within: seconds) else { return (false, "no row \(id) in the window") }
            guard rightClick(point, in: content) else { return (false, "no right-click could be made on \(id)") }
            clicks += 1
            if await waitUntil(1, { MenuPresenter.shown?.isShowing == true }) { return (true, "right-clicked \(id); its menu opened after \(clicks) click\(clicks == 1 ? "" : "s")") }
        } while Date().timeIntervalSince(began) < seconds
        return (false, "\(clicks) right-clicks on \(id) opened no menu")
    }

    /// The names of the custom actions the element whose accessibility identifier is `id` offers VoiceOver, sorted; nil while the
    /// window holds none.
    func actionNames(of id: String) -> [String]? {
        guard let element = element(id) else { return nil }
        return (element.accessibilityCustomActions?() ?? []).map(\.name).sorted()
    }

    /// The custom action `name` of the control whose accessibility identifier is `id` performed as VoiceOver performs it, once the
    /// window's accessibility tree holds it.
    func perform(_ name: String, on id: String, within seconds: Double) async -> (Bool, String) {
        var found: AnyObject?
        guard await waitUntil(seconds, {
            found = self.element(id)
            return found != nil
        }), let element = found else { return (false, "no control \(id) in the window") }
        let actions = element.accessibilityCustomActions?() ?? []
        guard let action = actions.first(where: { $0.name == name }) else { return (false, "\(id) offers \(actions.map(\.name)), not \(name)") }
        let performed = action.handler?() == true
        return (performed, "performed \(name) on \(id); the window shows \(placeSaid)")
    }

    /// A point of the frame of the element whose accessibility identifier is `id`, in the content view of the window shown that
    /// holds it (the main one first, then a kit menu's box floating over it, whose rows a person clicks too), once a window's accessibility
    /// tree holds it within `seconds`: halfway down it, `across` its width from its leading edge (its middle at 0.5).
    func middle(of id: String, within seconds: Double, across: Double = 0.5) async -> (content: NSView, point: NSPoint)? {
        NSApp.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        var found: (window: NSWindow, frame: NSRect)?
        guard await waitUntil(seconds, {
            found = ([shell.window] + NSApp.windows.filter { $0 !== self.shell.window }).lazy.filter(\.isVisible).compactMap { window -> (window: NSWindow, frame: NSRect)? in
                guard let frame = ShellIDs.element(id, in: window)?.accessibilityFrame?(), !frame.isEmpty else { return nil }
                return (window, frame)
            }.first
            return found != nil
        }), let found, let content = found.window.contentView else { return nil }
        let local = content.convert(found.window.convertFromScreen(found.frame), from: nil)
        return (content, NSPoint(x: Double(local.minX) + Double(local.width) * across, y: local.midY))
    }

    /// The middle of the action's 20 slot of the section head whose accessibility identifier is `id`, at the head's trailing end
    /// (DESIGN-SYSTEM.md section 6, SectionHead), in the window's content view: where a person clicks a section's `+`; with
    /// `words`, a point on the head's words, 24 in from its leading edge, which folds it. Both are half the head's height down from
    /// its element's top, as ``rowPoint(of:within:)`` finds a row: the element's frame may reach past the head's own.
    func actionSlot(of id: String, within seconds: Double, words: Bool = false) async -> (content: NSView, point: NSPoint)? {
        var found: AnyObject?
        guard await waitUntil(seconds, {
            found = self.element(id)
            return found != nil
        }), let frame = found?.accessibilityFrame?(), let content = shell.window.contentView else { return nil }
        let local = content.convert(shell.window.convertFromScreen(frame), from: nil), half = SectionMeasure.head / 2
        let fromEnd = words ? Double(local.width) - 24 : SectionMeasure.inset - Look.Space.xs + SectionMeasure.slot / 2
        let x = content.userInterfaceLayoutDirection == .rightToLeft ? Double(local.minX) + fromEnd : Double(local.maxX) - fromEnd
        return (content, NSPoint(x: x, y: content.isFlipped ? Double(local.minY) + half : Double(local.maxY) - half))
    }

    /// Where a person clicks the row whose accessibility identifier is `id`, in the content view of the window that holds it (``holding(_:)``): 24 pt in from its leading
    /// edge and half a one-line row's height down from its top, as ``clickRow(_:in:)`` clicks a list's; its element's frame may
    /// reach past the row's own.
    func rowPoint(of id: String, within seconds: Double) async -> (content: NSView, point: NSPoint)? {
        var found: (window: NSWindow, element: AnyObject)?
        guard await waitUntil(seconds, {
            found = self.holding(id)
            return found != nil
        }), let found, let frame = found.element.accessibilityFrame?(), let content = found.window.contentView else { return nil }
        let local = content.convert(found.window.convertFromScreen(frame), from: nil), half = ListRowMeasure.oneLine / 2
        let x = content.userInterfaceLayoutDirection == .rightToLeft ? Double(local.maxX) - 24 : Double(local.minX) + 24
        return (content, NSPoint(x: x, y: content.isFlipped ? Double(local.minY) + half : Double(local.maxY) - half))
    }

    /// ``Step/terminalRightClicks``: each right-click reaches this Mac's terminal shown, whose own menu opens (put away unchosen),
    /// and opens no kit menu (one that opened is closed and said).
    private func rightClickTerminal(at tops: [Double], within seconds: Double) async -> (Bool, String) {
        guard let content = shell.window.contentView,
              let terminal = Self.views(in: content).lazy.compactMap({ $0 as? TerminalView }).first(where: { !$0.isHiddenOrHasHiddenAncestor })
        else { return (false, "no terminal shows") }
        var missed: [String] = []
        for top in tops {
            let x = terminal.userInterfaceLayoutDirection == .rightToLeft ? Double(terminal.bounds.width) - 40 : 40
            let point = NSPoint(x: x, y: terminal.isFlipped ? top : Double(terminal.bounds.height) - top)
            let own = MenuTracked(holding: TerminalsWords.close)
            guard rightClick(point, in: terminal) else {
                own.abandon()
                return (false, "no right-click could be made in the terminal")
            }
            let opened = await own.chosen(within: seconds, by: self)
            if MenuPresenter.shown?.isOpen == true {
                missed.append("\(Int(top)) pt down opened a kit menu of \(MenuPresenter.shown?.items.compactMap(\.choice?.title) ?? [])")
                MenuPresenter.shown?.close()
            } else if !opened {
                missed.append("\(Int(top)) pt down opened no menu of the terminal's")
            }
        }
        return (missed.isEmpty, missed.isEmpty ? "\(tops.count) right-clicks each opened the terminal's own menu" : missed.joined(separator: "; "))
    }

    /// The element of the accessibility tree of the app's windows whose identifier is `id`, as VoiceOver finds it, the drive saying
    /// first that it is an assistive app.
    func element(_ id: String) -> AnyObject? {
        holding(id)?.element
    }

    /// The element `id` and the window that holds it: Settings while it is open, else the main window.
    private func holding(_ id: String) -> (window: NSWindow, element: AnyObject)? {
        NSApp.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        let windows = shell.settings.model.isOpen ? [shell.settings.window, shell.window] : [shell.window]
        return windows.lazy.compactMap { window in ShellIDs.element(id, in: window).map { (window, $0) } }.first
    }

    /// The window a step that shoots one, or answers its sheet, means: Settings while it is open, else the main window.
    var front: NSWindow {
        shell.settings.model.isOpen ? shell.settings.window : shell.window
    }

    /// Where Settings is, as its page's head says it: "Agents", "Deal desk"; none while it is closed.
    var settingsParts: [String] {
        shell.settings.model.isOpen && shell.settings.window.isVisible ? shell.settings.model.words : []
    }

    /// Where the window is, as its place's words: "# app", "Fix the flaky upload test"; none while the welcome shows.
    var placeParts: [String] {
        shell.currentPlace.map(shell.words(of:)) ?? []
    }

    /// ``Step/menuStress``: each real click on `id` opens its kit menu, however soon after the last was put away.
    private func openAndPutAway(_ id: String, times: Int) async -> (Bool, String) {
        let found = if id.hasPrefix("section:") { await actionSlot(of: String(id.dropFirst("section:".count)), within: 5) } else { await middle(of: id, within: 5) }
        guard let (content, point) = found else { return (false, "no control \(id) is shown") }
        guard let escape = Keys.named("escape", modifiers: []) else { return (false, "no escape key") }
        for time in 0 ..< times {
            let before = MenuPresenter.shown.map { "open \($0.isOpen), showing \($0.isShowing)" } ?? "none"
            guard await click(content, at: point) else { return (false, "click \(time + 1) on \(id) could not be made") }
            guard await waitUntil(1, { MenuPresenter.shown?.isShowing == true }) else {
                let after = MenuPresenter.shown.map { "open \($0.isOpen), showing \($0.isShowing)" } ?? "none"
                let hit = content.window?.contentView?.superview?.hitTest(content.convert(point, to: nil)).map { String(describing: type(of: $0)) } ?? "nothing"
                return (false, "click \(time + 1) of \(times) on \(id) opened no menu: the last menu before it \(before), after it \(after); the window hit-tests \(hit) there")
            }
            if time.isMultiple(of: 2) {
                guard await click(content, at: point) else { return (false, "the closing click \(time + 1) could not be made") }
            } else {
                send(escape)
            }
            guard await waitUntil(1, { MenuPresenter.shown?.isShowing != true }) else { return (false, "put away \(time + 1) left the menu showing") }
            let gap = Double((time * 37) % 151) / 1000
            if gap > 0 { try? await Task.sleep(for: .seconds(gap)) }
        }
        return (true, "\(times) clicks on \(id) each opened its menu, put away by its trigger and by Esc in turn, the next click 0 to 150 ms after")
    }
}
