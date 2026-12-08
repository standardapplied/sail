import AppKit
import ImageIO
import SailControls
import SailLook
import SailShell
import Synchronization

/// The controls' gallery: one sheet of controls in every state, in a window of its own for each
/// look (light, dark, and each under Increase Contrast), with motion reduced so every shot is
/// still. Focus is reached by Tab, text by typing, and Space presses each focused button. Hover and
/// a press are set through the control's ``Hover`` and its highlight: the window server, not
/// `sendEvent`, makes a tracking area's enter events, and moving the real pointer needs the
/// Accessibility permission the drive is built not to need; a real click ends its press before a
/// shot can see it. The window is taken
/// as the screen shows it (`screencapture -l`), at rest and once per focused specimen, and cut into
/// `<control>-<state>-<look>.png` beside the whole sheet's `<sheet>-<look>.png`, when every frame
/// is asked for; otherwise the states are reached and checked and no picture is taken.
extension Driver {
    func performKit(_ step: Step) async -> (Bool, String)? {
        guard let sheet = step.kit else { return nil }
        guard NSApplication.shared.isFullKeyboardAccessEnabled else {
            return (false, "keyboard navigation is off, so no button takes the keys: ci/drive turns it on for the kit run")
        }
        guard let fonts = Bundle.main.resourceURL?.appending(path: "Fonts"), let mono = try? LabelFont(directory: fonts),
              let title = try? TitleFont(directory: fonts)
        else { return (false, "the drive's bundle has no fonts") }
        TooltipChip.serif = title
        let motion = Motion.shared, was = motion.reduced
        motion.reduced = true
        defer { motion.reduced = was }
        if sheet == "more-click" { return await moreClick(mono: mono, title: title) }
        var said: [String] = []
        for (name, look) in [("light", Look.light), ("dark", Look.dark), ("light-contrast", Look.light.contrasted()), ("dark-contrast", Look.dark.contrasted())] {
            let kit = Kit(sheet, look: look, mono: mono, title: title)
            guard !kit.specimens.isEmpty else { return (false, "no sheet named \(sheet)") }
            let (ok, detail) = await shoot(kit, look: name)
            said.append("\(name): \(detail)")
            guard ok else { return (false, said.joined(separator: "; ")) }
        }
        return (true, said.joined(separator: "; "))
    }

    private func shoot(_ kit: Kit, look: String) async -> (Bool, String) {
        let window = kit.window
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        guard await waitUntil(5, { window.isKeyWindow }) else { return (false, "the gallery's window never became key") }
        for specimen in kit.specimens {
            guard await prepare(specimen, in: window) else { return (false, "\(specimen.name) could not be put in its state") }
        }
        window.makeFirstResponder(kit.ground)
        kit.fit()
        guard await waitUntil(2, { kit.specimens.allSatisfy { $0.settled } }) else { return (false, "a skeleton never showed") }
        guard var cut = await cutRestingSpecimens(of: kit, in: window, look: look) else { return (false, "the window could not be taken") }
        var keys: [String] = []
        for specimen in kit.specimens where specimen.focused {
            guard await tab(to: specimen, in: window, skipping: kit.specimens.filter { $0.state.contains("disabled") }) else {
                return (false, "Tab never brought the keys to \(specimen.name), or gave them to a disabled control on the way")
            }
            if let list = specimen.list, let id = specimen.id {
                guard choose(id, by: "arrowDown", in: list) else { return (false, "↓ never brought the choice to \(id) in \(specimen.name); it is on \(list.chosen ?? "nothing")") }
            }
            if specimen.view is SailTextField, let right = Keys.named("arrowRight", modifiers: []) { send(right) }
            guard let cutFocused = await cutFocusedSpecimen(specimen, of: kit, in: window, look: look) else { return (false, "the window could not be taken") }
            cut += cutFocused
            if specimen.view is SailButton {
                let before = kit.presses.count
                key(" ")
                guard await waitUntil(2, { kit.presses.count == before + 1 }) else { return (false, "Space did not press \(specimen.name)") }
            }
            if let list = specimen.list {
                guard let said = rowKeys(list, presses: kit.presses) else { return (false, "the row keys of \(specimen.name) did not do what they say: \(list.chosen ?? "nothing") chosen") }
                keys.append(said)
            }
        }
        let wanted = kit.specimens.count
        let cuts = Shot.everyFrame ? "\(cut) of \(wanted) states cut at \(String(format: "%.0f", window.backingScaleFactor))x" : "\(wanted) states reached; \(Self.noFrame.1)"
        return (!Shot.everyFrame || cut == wanted, cuts + (keys.isEmpty ? "" : "; " + keys.joined(separator: "; ")))
    }

    /// The sheet at rest taken and every specimen not focused cut from it: how many were cut, nil
    /// when the window could not be taken. Nothing is taken unless every frame is asked for.
    private func cutRestingSpecimens(of kit: Kit, in window: NSWindow, look: String) async -> Int? {
        guard Shot.everyFrame else { return 0 }
        guard let rest = await take(window, kit: kit, as: "\(kit.sheet)-\(look)") else { return nil }
        return kit.specimens.filter { !$0.focused && save(rest, $0, window: window, as: "\($0.name)-\(look)") }.count
    }

    /// The window taken with `specimen` holding the keys and the specimen cut from it: 1 if it was
    /// cut, nil when the window could not be taken. Nothing is taken unless every frame is asked for.
    private func cutFocusedSpecimen(_ specimen: Specimen, of kit: Kit, in window: NSWindow, look: String) async -> Int? {
        guard Shot.everyFrame else { return 0 }
        guard let shot = await take(window, kit: kit, as: nil) else { return nil }
        return save(shot, specimen, window: window, as: "\(specimen.name)-\(look)") ? 1 : 0
    }

    /// A real click on a chosen row's ⋯ with its tooltip showing: the down sent through the app (its
    /// event monitors, the tooltip's among them) and the window to the button, whose own tracking takes the queued up and sends its action, which opens the menu.
    /// The window stands at the top of the screen, at its leading side's far edge (its right right to
    /// left, where ⋯ is at the window's left), so the menu has room under the button and beside it;
    /// a menu without room would be moved by macOS, so that is checked first. The chip
    /// must be gone as the menu opens, and the menu must hang 4 pt under the button's box (within
    /// 1 pt) from its leading edge: its left at the box's left, its right at the box's right right to
    /// left. The screen is shot while the menu is up.
    private func moreClick(mono: LabelFont, title: TitleFont) async -> (Bool, String) {
        let kit = Kit("row", look: .light, mono: mono, title: title)
        let window = kit.window
        let rightToLeft = NSApp.userInterfaceLayoutDirection == .rightToLeft
        guard let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return (false, "the gallery's window has no screen") }
        let left = rightToLeft ? Double(visible.maxX) - 40 - Double(window.frame.width) : Double(visible.minX) + 40
        window.setFrameTopLeftPoint(NSPoint(x: left, y: Double(visible.maxY) - 20))
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        guard await waitUntil(5, { window.isKeyWindow }) else { return (false, "the gallery's window never became key") }
        guard let list = kit.specimens.first(where: { $0.name == "row-chosen" })?.list else { return (false, "the row sheet has no chosen row") }
        list.choose("dock")
        list.layoutSubtreeIfNeeded()
        let buttons = Self.views(in: list).compactMap { $0 as? SailButton }
        guard let more = buttons.first(where: { $0.accessibilityLabel() == "More" && !$0.isHiddenOrHasHiddenAncestor }), let tooltip = more.tooltip, let menu = more.menu
        else { return (false, "dock's row shows no ⋯ with a tooltip and a menu") }
        tooltip.hover?.put(true)
        guard await waitUntil(3, { tooltip.isShown }) else { return (false, "⋯'s tooltip never showed") }
        let box = window.convertToScreen(more.convert(more.alignmentRect(forFrame: more.bounds), to: nil)), size = menu.size
        let from = rightToLeft ? Double(box.maxX) - Double(size.width) : Double(box.minX), to = from + Double(size.width)
        guard from >= Double(visible.minX), to <= Double(visible.maxX), Double(box.minY) - 2 - Double(size.height) >= Double(visible.minY) else {
            return (false, String(format: "the %.0f × %.0f pt menu has no room on screen under the box at %.0f, %.0f, so macOS would move it", Double(size.width), Double(size.height), Double(box.minX), Double(box.minY)))
        }
        let watch = MenuWatch(tooltip)
        menu.delegate = watch
        let middle = clickPoint(NSPoint(x: more.bounds.midX, y: more.bounds.midY), in: more)
        func click(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: middle, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            )
        }
        guard let down = click(.leftMouseDown), let up = click(.leftMouseUp) else { return (false, "no click could be made") }
        let shot = Shot.everyFrame ? Shot.begin(.menu, to: out.appending(path: "more-click-light.png")) : nil
        Timer.onMain(after: 1.5) {
            watch.frame = NSApp.windows.first { $0.isVisible && $0.level.rawValue >= NSWindow.Level.popUpMenu.rawValue }?.frame
            if !Shot.everyFrame { menu.cancelTracking() }
        }
        if Shot.everyFrame { menu.perform(#selector(NSMenu.cancelTracking), with: nil, afterDelay: 2.5, inModes: [.common]) }
        NSApp.postEvent(up, atStart: false)
        NSApp.sendEvent(down)
        await shot?.taken()
        menu.delegate = nil
        guard watch.opened else { return (false, "the click on ⋯ opened no menu") }
        guard !watch.chipShown else { return (false, "⋯'s tooltip was still showing as its menu opened") }
        guard let frame = watch.frame else { return (false, "the menu opened, but AppKit listed no menu window to measure") }
        let gap = Double(box.minY - frame.maxY), edge = rightToLeft ? Double(frame.maxX - box.maxX) : Double(frame.minX - box.minX)
        let said = String(format: "the %.0f pt wide menu's top %.1f pt under the box, its %@ edge %.1f pt from the box's", Double(frame.width), gap, rightToLeft ? "right" : "left", edge)
        guard abs(gap - Look.Space.xs) <= 0.5, abs(edge) <= 1 else { return (false, said + ", not 4 pt under it from its leading edge") }
        return (shot != nil || !Shot.everyFrame, "the click opened ⋯'s menu with its tooltip gone; " + said + (Shot.everyFrame ? "; shot more-click-light.png" : ""))
    }

    static func views(in view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { views(in: $0) }
    }

    /// `root` and every view in it laid out right to left, or left to right.
    static func direct(_ root: NSView, rightToLeft: Bool) {
        for view in [root] + views(in: root) {
            view.userInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
            view.needsLayout = true
            view.needsDisplay = true
        }
    }

    /// ↓ (or another key) pressed until `id` is chosen, at most once for each row.
    private func choose(_ id: String, by name: String, in list: SailList) -> Bool {
        guard let press = Keys.named(name, modifiers: []) else { return false }
        for _ in 0 ... list.entries.count where list.chosen != id {
            send(press)
        }
        return list.chosen == id
    }

    /// End, Home, type-select and Return on the list holding the keys, each checked by what is
    /// chosen or pressed after it; what was found, or nil when a key did not do its part.
    private func rowKeys(_ list: SailList, presses: KitPresses) -> String? {
        let items = list.entries.compactMap { entry -> SailList.Item? in
            guard case let .item(item) = entry else { return nil }
            return item
        }
        guard let first = items.first, let last = items.last, let end = Keys.named("end", modifiers: []), let home = Keys.named("home", modifiers: []) else { return nil }
        send(end)
        guard list.chosen == last.id else { return nil }
        send(home)
        guard list.chosen == first.id else { return nil }
        let middle = items[items.count / 2]
        if let letter = middle.name.first, items.first(where: { $0.name.first == letter })?.id == middle.id {
            key(letter)
            guard list.chosen == middle.id else { return nil }
        }
        let before = presses.count
        guard let enter = Keys.named("enter", modifiers: []) else { return nil }
        send(enter)
        let pressed = presses.count == before + 1
        guard pressed || !middle.actions.contains(where: { $0.onRow }) else { return nil }
        return "End, Home, type-select (\(middle.name)) and Return (\(pressed ? "pressed" : "nothing to press")) on the list"
    }

    /// Hover, a press, disabled, in flight, a refusal, or text typed into a field.
    private func prepare(_ specimen: Specimen, in window: NSWindow) async -> Bool {
        if let list = specimen.list {
            if specimen.state.contains("hover") { Hover.put(over: specimen.crop, true) }
            if specimen.state.contains("chosen") { list.choose(specimen.id) }
            return true
        }
        if specimen.state.contains("hover") { Hover.put(over: specimen.view, true) }
        if let button = specimen.view as? SailButton {
            if specimen.state.contains("pressed") { button.highlight(true) }
            if let word = specimen.busy { button.fly(word) }
            if specimen.state.contains("disabled") { button.isEnabled = false }
            return true
        }
        guard let field = specimen.view as? SailTextField else { return true }
        if let text = specimen.text {
            window.makeFirstResponder(field.field)
            for character in text { key(character) }
            guard field.field.stringValue == text else { return false }
            window.makeFirstResponder(nil)
        }
        if let error = specimen.error { field.error = error }
        if specimen.state.contains("disabled") { field.isEnabled = false }
        return true
    }

    /// Tab pressed until `specimen` holds the keys; false if it never does or a disabled control
    /// takes them on the way.
    private func tab(to specimen: Specimen, in window: NSWindow, skipping disabled: [Specimen]) async -> Bool {
        window.makeFirstResponder(nil)
        for _ in 0 ..< 60 {
            if disabled.contains(where: { $0.holdsTheKeys(window) }) { return false }
            if specimen.holdsTheKeys(window) { return true }
            key("\t")
        }
        return specimen.holdsTheKeys(window)
    }

    /// The window as the screen shows it, once drawn and committed; saved whole under `whole`.
    private func take(_ window: NSWindow, kit: Kit, as whole: String?) async -> CGImage? {
        window.displayIfNeeded()
        let committed = Mutex(false)
        CATransaction.begin()
        CATransaction.setCompletionBlock { committed.withLock { $0 = true } }
        CATransaction.commit()
        _ = await waitUntil(2) { committed.withLock { $0 } }
        let file = out.appending(path: whole.map { "\($0).png" } ?? "focus.png")
        await capture(.window(window.windowNumber), to: file)
        defer { if whole == nil { try? FileManager.default.removeItem(at: file) } }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// The specimen's cell cut from `image`, saved as `name`.png.
    private func save(_ image: CGImage, _ specimen: Specimen, window: NSWindow, as name: String) -> Bool {
        let scale = Double(image.width) / Double(window.frame.width)
        let crop = specimen.crop
        let frame = crop.convert(crop.bounds, to: nil)
        let rect = CGRect(
            x: Double(frame.minX) * scale, y: Double(window.frame.height - frame.maxY) * scale, width: Double(frame.width) * scale, height: Double(frame.height) * scale
        )
        guard let cut = image.cropping(to: rect.integral), let png = NSBitmapImageRep(cgImage: cut).representation(using: .png, properties: [:]) else {
            return false
        }
        return (try? png.write(to: out.appending(path: "\(name).png"))) != nil
    }
}

/// A control in one state, the cell around it that is cut out, and what puts it there.
@MainActor
struct Specimen {
    let name: String
    let view: NSView
    let cell: NSView
    var state: [String] = []
    var busy: String?
    var text: String?
    var error: String?

    var list: SailList?
    var row = 0
    var id: String?

    var focused: Bool {
        state.contains("focused")
    }

    /// What is cut out: the row's own view for a list's row, else the cell.
    var crop: NSView {
        guard let list else { return cell }
        list.layoutSubtreeIfNeeded()
        return list.rowView(atRow: row, makeIfNecessary: true) ?? cell
    }

    var settled: Bool {
        (view as? Skeleton).map { $0.alphaValue == 1 } ?? view.subviews.allSatisfy { ($0 as? Skeleton).map { $0.alphaValue == 1 } ?? true }
    }

    func holdsTheKeys(_ window: NSWindow) -> Bool {
        (view as? SailTextField).map { $0.field.currentEditor() != nil } ?? (window.firstResponder === view)
    }
}

/// The counter every gallery button presses.
final class KitPresses: NSObject {
    var count = 0

    @objc func press(_: Any?) {
        count += 1
    }
}

/// One sheet of the gallery in one look: its window, its specimens in reading order.
@MainActor
final class Kit {
    let sheet: String
    let look: Look
    let mono: LabelFont
    let title: TitleFont
    let presses = KitPresses()
    /// The sheet's ground, which holds the keys while the whole sheet is shot: the view Create's ⏎
    /// is named through, as a name field is in the app.
    let ground: KitSheet
    private(set) var specimens: [Specimen] = []
    private var rows: [NSView] = []
    /// The pickers whose boxes the menu sheet shows, kept as long as it.
    private var pickers: [Picker] = []

    init(_ sheet: String, look: Look, mono: LabelFont, title: TitleFont) {
        self.sheet = sheet
        self.look = look
        self.mono = mono
        self.title = title
        ground = KitSheet(look: look)
        switch sheet {
        case "button": buttons()
        case "field": fields()
        case "keycap": keycaps()
        case "corner": corners()
        case "shadow": shadows()
        case "type": types()
        case "spinner": spinners()
        case "mark": marks()
        case "row": listRows()
        case "sidebar": sidebarRows()
        case "tooltip": tooltips()
        case "banner": banners()
        case "empty": empties()
        case "scroller": scrollers()
        case "sheet": sheets()
        case "menu": menus()
        case "toast": toasts()
        case "icon": icons()
        default: break
        }
    }

    /// The floating box and what it holds: a menu row in each of its states, on one line and on
    /// two, and a picker's list of each in the popover's own box, padding and shadow.
    private func menus() {
        func menuRow(_ name: String, _ content: MenuRow.Content, highlighted: Bool = false) -> Specimen {
            let row = MenuRow(content, look: look, mono: mono)
            row.highlighted = highlighted
            row.widthAnchor.constraint(equalToConstant: Picker.least - 2 * Popover.padding).isActive = true
            row.heightAnchor.constraint(equalToConstant: row.height).isActive = true
            return held("menu-row-\(name)", row)
        }
        func floated(_ name: String, _ items: [Picker.Item]) -> Specimen {
            let picker = Picker(look: look, mono: mono)
            picker.list.show(items, highlightingOne: true)
            let size = NSSize(width: Picker.least, height: picker.list.contentHeight + 2 * Popover.padding)
            picker.popover.place(NSRect(origin: .zero, size: size))
            pickers.append(picker)
            let box = picker.popover.panel.contentView ?? NSView()
            picker.popover.panel.contentView = nil
            box.widthAnchor.constraint(equalToConstant: size.width + 2 * Popover.room).isActive = true
            box.heightAnchor.constraint(equalToConstant: size.height + 2 * Popover.room).isActive = true
            return held("popover-\(name)", box)
        }
        let rename = MenuRow.Content("Rename", key: "⌥⌘R"), mode = MenuRow.Content("Edits freely", detail: "acceptEdits", current: true)
        row("menu row · rest · under the pointer or the keys · in force", [menuRow("rest", rename), menuRow("highlighted", rename, highlighted: true), menuRow("current", mode)])
        let claude = MenuRow.Content("Claude Code", lead: .monogram("cc"), about: "Your Claude account", current: true)
        let shell = MenuRow.Content("Shell", lead: .icon(.terminal), about: "A terminal in dock, no agent", current: false)
        var gone = MenuRow.Content("OpenCode", lead: .monogram("oc"), about: "Not installed in harbor", current: false)
        gone.dimmed = true
        row("two lines · in force · under the pointer or the keys · does nothing now", [menuRow("two-line-current", claude), menuRow("two-line-highlighted", shell, highlighted: true), menuRow("two-line-dimmed", gone)])
        row("picker · one-line rows under eyebrows, a group apart · two-line rows", [
            floated("one-line", [
                Picker.Item(MenuRow.Content("/review"), head: "Skills"), Picker.Item(MenuRow.Content("/ship"), head: "Skills"),
                Picker.Item(MenuRow.Content("/clear"), head: "Commands"), Picker.Item(rename, divided: true),
            ]),
            floated("two-line", [Picker.Item(claude), Picker.Item(shell), Picker.Item(gone)]),
        ], spacing: 12)
    }

    private func buttons() {
        let kinds: [(ButtonKind, String, String)] = [
            (.primary, "primary", "Open"), (.secondary, "secondary", "Start and Open"), (.quiet, "quiet", "Cancel"),
            (.destructive, "destructive", "Delete Workspace"), (.destructiveQuiet, "destructive-quiet", "Stop"),
        ]
        for (kind, name, title) in kinds {
            row("\(name.replacingOccurrences(of: "-", with: ", ")) · rest, hover, pressed, focused, disabled", ["rest", "hover", "pressed", "focused", "disabled"].map { state in
                var specimen = held("button-\(name)-\(state)", button(title, kind))
                specimen.state = [state]
                return specimen
            })
        }
        var opening = held("button-inflight-opening", button("Open", .primary)), starting = held("button-inflight-starting", button("Start and Open", .secondary))
        var creating = held("button-inflight-creating", button("Create", .primary, size: .small))
        opening.busy = "Opening"
        starting.busy = "Starting"
        creating.busy = "Creating"
        row("In flight", [opening, starting, creating])
        let open = button("Open", .primary, size: .small), check = button("Check Again", .secondary)
        open.shortcut("\r", mono: mono)
        check.shortcut("r", modifiers: .command, mono: mono)
        let create = button("Create", .primary, size: .small)
        create.hint("\r", through: ground, mono: mono)
        row("Sizes, symbols and hints", [
            held("button-small-create", button("Create", .primary, size: .small)), held("button-symbol-build-template", button("Build Template", .primary, icon: .hammer)),
            held("button-large-sign-in", button("Sign In with Passkey", .primary, size: .large)),
            held("button-symbol-new-workspace", button("New Workspace", .secondary, icon: .plus)),
            held("button-icon-list-again", SailButton(icon: .refresh, label: "List Again", look: look, target: presses, action: #selector(KitPresses.press(_:)))),
            held("button-icon-more", SailButton(icon: .more, label: "More", size: .small, look: look, target: presses, action: #selector(KitPresses.press(_:)))),
            held("button-hint-open", open), held("button-hint-check-again", check), held("button-hint-create", create),
            held("button-link-show-dock", LinkButton("Show dock", look: look, target: presses, action: #selector(KitPresses.press(_:)))),
        ])
    }

    private func button(_ title: String, _ kind: ButtonKind, size: ButtonSize = .regular, icon: LineIcon? = nil) -> SailButton {
        SailButton(title, kind: kind, size: size, icon: icon, look: look, target: presses, action: #selector(KitPresses.press(_:)))
    }

    private func fields() {
        let help = "Lowercase letters, digits and dashes."
        for state in ["rest", "hover", "editing", "error", "disabled"] {
            let field = SailTextField(label: "Name", placeholder: "name of a new workspace", help: help, look: look, mono: mono)
            field.widthAnchor.constraint(equalToConstant: 280).isActive = true
            var specimen = held("field-\(state)", field)
            specimen.state = [state == "editing" ? "focused" : state]
            specimen.text = ["editing": "exp-ui", "error": "dock", "disabled": "harbor"][state]
            specimen.error = state == "error" ? "Use lowercase letters, digits and dashes, starting with a letter or digit." : nil
            row(state, [specimen])
        }
        let secure = SailTextField(label: "Ticket", placeholder: "the ticket an admin gave you", secure: true, look: look, mono: mono)
        let small = SailTextField(label: nil, placeholder: "Find a project", size: .small, look: look, mono: mono)
        secure.widthAnchor.constraint(equalToConstant: 280).isActive = true
        small.widthAnchor.constraint(equalToConstant: 212).isActive = true
        var typed = held("field-secure", secure)
        typed.text = "ticket"
        row("Secure · small", [typed, held("field-small", small)])
    }

    private func keycaps() {
        row("Keys · initial", [
            held("keycap-command-n", Keycap("⌘N", look: look, mono: mono)), held("keycap-return", Keycap("⏎", look: look, mono: mono)),
            held("initial", Initial("uday", look: look)),
        ])
        let states: [RunState] = [.running, .starting, .stopped, .paused, .error, .ended]
        row("States · square and words", states.map { held("state-\(Self.slug($0.label))", stated($0)) })
    }

    /// The glyphs a tab leads with, at a tab's size.
    private func icons() {
        func drawn(_ icon: LineIcon, side: Double) -> Specimen {
            let glyph = NSImageView(image: MarkImage.image(icon, side: side, ink: look.text, scale: 2))
            glyph.setContentHuggingPriority(.required, for: .horizontal)
            return held("icon-\(icon.rawValue)-\(Int(side))", glyph)
        }
        row("Tab glyphs · terminal, chat", [LineIcon.terminal, .chat].map { drawn($0, side: 16) }, spacing: 8)
    }

    /// The two shadows, each under a panel's box: raised a little off the page, and floating over it.
    private func shadows() {
        row("Shadows · raised, floating", Look.Shadow.allCases.map { held("shadow-\($0)", ShadowSwatch($0, look: look)) }, spacing: 8)
    }

    /// Each step of the corner scale on a box of one size, and the disc a full corner makes of it.
    private func corners() {
        let steps = [("mark", Look.Corner.mark), ("control", Look.Corner.control), ("panel", Look.Corner.panel), ("surface", Look.Corner.surface), ("full", Look.Corner.full(CornerSwatch.side))]
        row("Corners · mark 4, control 6, panel 10, surface 16, full", steps.map { held("corner-\($0.0)", CornerSwatch(corner: $0.1, look: look)) }, spacing: 8)
    }

    /// Every style of the one type scale, a row a face, each style naming itself in its own face,
    /// size, weight and letter spacing.
    private func types() {
        types("titles", TextStyle<TextFace.Serif>.named) { name, style in Draw.text(name, self.title.font(style) as NSFont, self.look.text) }
        types("interface", TextStyle<TextFace.Sans>.named) { name, style in Draw.text(name, .interface(style), self.look.text) }
        types("mono", TextStyle<TextFace.Mono>.named) { name, style in
            style == .eyebrow ? Draw.eyebrow(name, mono: self.mono, ink: self.look.text) : Draw.text(name, self.mono.font(style) as NSFont, self.look.text)
        }
    }

    private func types<Face>(_ caption: String, _ styles: [(name: String, style: TextStyle<Face>)], set: (String, TextStyle<Face>) -> NSAttributedString) {
        let specimens = styles.map { held("type-\($0.name)", NSTextField(labelWithAttributedString: set($0.name, $0.style))) }
        row("Type · \(caption) · " + styles.map { "\($0.name) \(Int($0.style.size)) / \(Int($0.style.lineHeight))" }.joined(separator: ", "), specimens, spacing: 12)
    }

    /// `state` as its square and its words say it, as one of this Mac's shells' rows sets them: the
    /// square, and the words after it but while running.
    private func stated(_ state: RunState) -> NSView {
        let square = StateMark()
        square.paint(state, look: look)
        square.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([square.widthAnchor.constraint(equalToConstant: StateMarkPaint.side), square.heightAnchor.constraint(equalToConstant: StateMarkPaint.side)])
        let words = state.words(.small, look: look).map(NSTextField.init(labelWithAttributedString:))
        let stated = NSStackView(views: [square] + [words].compactMap { $0 })
        stated.spacing = SidebarRowCell.squareGap
        stated.alignment = .centerY
        return stated
    }

    private func spinners() {
        var busy = held("spinner-on-accent", button("Open", .primary, size: .small))
        busy.busy = "Opening"
        row("Spinner · on accent", [held("spinner", Spinner(look: look)), busy])
        let frame = SkeletonFrame(look: look)
        row("Skeleton row", [held("skeleton-row", frame)])
    }

    /// Sail's mark at 44 pt: still on its tile; drawing, held at 0, 45 and 85 % of its cycle; and
    /// drawing under Reduce Motion, as the gallery runs, whole and still, with its label.
    private func marks() {
        var specimens = [held("mark-still", BrandMark(.still, look: look, mono: mono))]
        for percent in [0, 45, 85] {
            let mark = BrandMark(.drawing(label: nil), look: look, mono: mono)
            mark.held = Double(percent) / 100
            specimens.append(held("mark-drawing-\(percent)", mark))
        }
        specimens.append(held("mark-drawing-reduced", BrandMark(.drawing(label: "Connecting"), look: look, mono: mono)))
        row("Mark · still, drawing at 0, 45 and 85 %, and under Reduce Motion", specimens)
    }

    /// The library's sheet as Stop, Delete and Delete Anyway ask it, each at its own size.
    private func sheets() {
        let asked: [(String, String, String, String, ButtonKind)] = [
            ("stop", "Stop dock?", "Your 2 terminals in it end. Its files stay, and Start and Open brings it back.", "Stop", .destructiveQuiet),
            ("delete", "Delete exp-ui?", "Its files on the runner go with it, and any terminal open in it ends. Commits you pushed are kept by the repo host.", "Delete Workspace", .destructive),
            ("anyway", "Delete dock anyway?", "Workspace dock of harbor, uday's, holds work: app holds uncommitted changes.", "Delete Anyway", .destructive),
        ]
        row("Sheet · stop, delete, delete anyway", asked.map { name, title, body, confirm, kind in
            let sheet = Sheet(title: title, body: body, confirm: confirm, kind: kind, look: look, titleFont: self.title)
            let content = sheet.laidOut()
            let size = content.frame.size
            content.widthAnchor.constraint(equalToConstant: size.width).isActive = true
            content.heightAnchor.constraint(equalToConstant: size.height).isActive = true
            return held("sheet-\(name)", content)
        })
    }

    /// The quiet scroller at rest, hovered and dragged, a third of the way down: each a scroller of
    /// its own, which draws whatever AppKit's overlay fade would do in a scroll view.
    private func scrollers() {
        row("Quiet scroller · rest, hover, dragged", ["rest", "hover", "dragged"].map { state in
            let scroller = QuietScroller(frame: NSRect(x: 0, y: 0, width: ScrollerStyle.track, height: 120))
            scroller.look = look
            scroller.isEnabled = true
            scroller.knobProportion = 0.33
            scroller.doubleValue = 0.3
            scroller.hovered = state == "hover"
            scroller.dragging = state == "dragged"
            scroller.widthAnchor.constraint(equalToConstant: ScrollerStyle.track).isActive = true
            scroller.heightAnchor.constraint(equalToConstant: 120).isActive = true
            return held("scroller-\(state)", scroller)
        })
    }

    /// The design's list specimen: a head, pier at rest and under the pointer, and dock chosen with
    /// and without the keys, each list 440 wide.
    private func listRows() {
        let workspace = { (id: String, name: String, state: RunState) in
            SailList.Item(id: id, name: name, voice: "\(name), \(state.label)", content: MinilistLine(name, state: state, look: self.look, mono: self.mono), actions: [
                SailList.Action(state == .running ? "Open" : "Start and Open") { self.presses.press(nil) },
                SailList.Action("Copy Name", key: "c", modifiers: .command, onRow: false) {},
            ])
        }
        let (rest, restHeld) = listed([.head("Yours", count: 2), .item(workspace("pier", "pier", .stopped)), .item(workspace("pier-hovered", "pier", .stopped))], .list, width: 440)
        let (quiet, quietHeld) = listed([.item(workspace("dock", "dock", .running))], .list, width: 440)
        row("Head · rest · hover", [
            listRow("row-head", rest, restHeld, row: 0), listRow("row-rest", rest, restHeld, row: 1, id: "pier"),
            listRow("row-hover", rest, restHeld, row: 2, id: "pier-hovered", state: ["hover"]),
        ], showing: [restHeld])
        row("Chosen, the keys here or elsewhere", [listRow("row-chosen", quiet, quietHeld, row: 0, id: "dock", state: ["chosen"])], showing: [quietHeld])
    }

    /// The left panel's project rows, 235 wide (its 236 less the hairline), and the design's tiles.
    private func sidebarRows() {
        let project = { (name: String, template: RunState?) in
            SailList.Item(id: name, name: name, voice: name, content: SidebarRowCell(name, template: template, look: self.look, mono: self.mono))
        }
        let projects: [(String, RunState?)] = [("atlas", nil), ("keel", nil), ("harbor", nil), ("demo", .noTemplate), ("quarry", .building), ("beacon", .buildFailed)]
        let (states, statesHeld) = listed(projects.map { .item(project($0.0, $0.1)) }, .sidebar, width: 235)
        row("Rest · hover · chosen, the keys here or elsewhere · readiness", [
            listRow("sidebar-rest", states, statesHeld, row: 0, id: "atlas"), listRow("sidebar-hover", states, statesHeld, row: 1, id: "keel", state: ["hover"]),
            listRow("sidebar-chosen", states, statesHeld, row: 2, id: "harbor", state: ["chosen"]),
            listRow("sidebar-no-template", states, statesHeld, row: 3, id: "demo"), listRow("sidebar-building", states, statesHeld, row: 4, id: "quarry"),
            listRow("sidebar-build-failed", states, statesHeld, row: 5, id: "beacon"),
        ], showing: [statesHeld])
        let stale = { (name: String) -> SailList.Entry in
            let cell = SidebarRowCell(name, template: nil, look: self.look, mono: self.mono)
            cell.stale = true
            return .item(SailList.Item(id: name, name: name, voice: name, content: cell))
        }
        let (dimmed, dimmedHeld) = listed(["harbor", "demo"].map { stale($0) }, .sidebar, width: 235)
        row("A refresh that failed: the names in the secondary ink", [listRow("sidebar-stale", dimmed, dimmedHeld, row: 0, id: "harbor")], showing: [dimmedHeld])
        let names = ["harbor", "demo", "lighthouse", "marina", "atlas", "keel", "quarry", "beacon", "tidewater", "cove", "7seas"]
        row("Tiles", names.map { held("tile-\($0)", Tile($0, look: look, mono: mono)) })
    }

    /// The tooltip chips, each 4 pt from its own control: below an icon-only button, and
    /// beside a rail item (to its left right to left). Each cut is the chip's.
    private func tooltips() {
        let below: [(String, String?, LineIcon)] = [("New Session in dock", "⌘T", .plus), ("List Again", "⌘R", .refresh), ("More", nil, .more)]
        var chips: [Specimen] = [], views: [NSView] = []
        for (words, hint, icon) in below {
            let chip = held("tooltip-\(Self.slug(words))", TooltipChip(words, hint: hint, look: look, mono: mono))
            views.append(Self.hung(chip.cell, from: held("", SailButton(icon: icon, label: words, size: .small, look: look, target: nil, action: nil)).cell, beside: false))
            chips.append(chip)
        }
        let beside = held("tooltip-workspaces", TooltipChip("Workspaces", hint: "⌘1", look: look, mono: mono))
        views.append(Self.hung(beside.cell, from: held("", SailButton(icon: .box, label: "Workspaces", look: look, target: nil, action: nil)).cell, beside: true))
        row("Below an icon-only control · beside a rail item", chips + [beside], showing: views, spacing: 40)
    }

    /// `chip` 4 pt from `control`'s box (each cell keeps 4 pt of room around its view): under it,
    /// or beside it in reading order.
    private static func hung(_ chip: NSView, from control: NSView, beside: Bool) -> NSView {
        let pair = NSStackView(views: [control, chip])
        pair.orientation = beside ? .horizontal : .vertical
        pair.alignment = beside ? .centerY : .centerX
        pair.spacing = TooltipStyle.gap - 2 * Look.controlRoom
        return pair
    }

    private func banners() {
        let tones: [(BannerTone, String, String, String)] = [
            (.info, "harbor’s template is older than its definition", "New workspaces are created from the older one until it is built again.", "Build Template"),
            (.warning, "This runner is creating another workspace", "That takes about a minute.", "Try Again"),
            (.error, "Couldn’t list harbor’s workspaces", "The connection to main.acme.dev was lost.", "Try Again"),
        ]
        for (tone, title, line, action) in tones {
            let banner = Banner(tone, title: title, line: line, action: button(action, .secondary, size: .small), look: look)
            banner.widthAnchor.constraint(equalToConstant: 440).isActive = true
            row("\(tone)", [held("banner-\(tone)", banner)])
        }
        let calm = Banner(.info, title: "Your sign-in ended on 25 November. Your sessions on the runner kept running.", bold: false, look: look)
        calm.widthAnchor.constraint(equalToConstant: 380).isActive = true
        row("info · one calm sentence, regular", [held("banner-calm", calm)])
        func card(_ name: String, _ words: String, _ tone: BannerTone = .info, working: Bool = false, button: String? = nil, second: String? = nil) -> Specimen {
            let card = Card(look: look, mono: mono)
            card.show(words, tone: tone, working: working, button: button, second: second)
            return held("card-\(name)", card)
        }
        row("card over a terminal · waiting, its spinner in the mark's place", [
            card("connecting", "Connecting to harbor · agy on the runner", working: true),
            card("reconnecting", "Reconnecting to harbor · agy…", working: true, button: "Reconnect Now"),
        ])
        row("card · warning · two actions", [
            card("restarted", "The runner restarted, which ends every session it held.", .warning, button: "Open Again"),
            card("ended", "This terminal ended: Workspace dock of harbor was stopped by ana.", .warning, button: "Open a New One", second: "Close"),
        ])
    }

    /// A toast in each state with the room its shadow takes around it, one whose sentence takes
    /// two rows, the longest sentence said today, and a stack of five: the newest three, the oldest of them counting the two it
    /// stands for on a line of its own.
    private func toasts() {
        let room = Popover.room
        func roomed(_ name: String, _ view: NSView, _ size: NSSize) -> Specimen {
            let box = NSView()
            view.frame = NSRect(origin: NSPoint(x: room, y: room), size: size)
            box.addSubview(view)
            box.widthAnchor.constraint(equalToConstant: Double(size.width) + 2 * room).isActive = true
            box.heightAnchor.constraint(equalToConstant: Double(size.height) + 2 * room).isActive = true
            return held("toast-\(name)", box)
        }
        func floated(_ name: String, _ says: Toast.Says) -> Specimen {
            let toast = Toast(says, look: look)
            return roomed(name, toast, NSSize(width: ToastMeasure.width, height: toast.height(at: ToastMeasure.width)))
        }
        let working = Toast.Says(.working(0.34), words: "Downloading 3 of 12 from harbor", detail: "41 MB of 120 MB", action: "Stop")
        let downloaded = Toast.Says(.done, words: "Downloaded my-pic.png", detail: "to Downloads", action: "Show in Finder")
        let failed = Toast.Says(.failed, words: "Lost harbor for 2 minutes.", detail: "1 of 3 downloaded.", action: "Try Again")
        row("toast · under way · done with its action", [floated("working", working), floated("done", downloaded)], spacing: 0)
        row("done · failed", [floated("deleted", Toast.Says(.done, words: "Deleted 12 items", detail: "from docs")), floated("failed", failed)], spacing: 0)
        let long = Toast.Says(.failed, words: "The workspace’s disk has no room for this drop.", detail: "Nothing was uploaded.", action: "Try Again")
        let longest = Toast.Says(.failed, words: "notes.txt is in iCloud but not on this Mac yet, so nothing was added; download it, then drop again.", action: "Try Again")
        row("a sentence on two rows · the longest said today, whole", [floated("long", long), floated("longest", longest)], spacing: 0)
        let stack = ToastStack(look: look)
        stack.show([downloaded, failed, long, Toast.Says(.working(0.38), words: "Copying 2 of 5 to docs", detail: "8 MB of 22 MB", action: "Stop"), working].enumerated().map { ToastStack.Item(id: $0.offset, says: $0.element) })
        let tall = stack.toasts.reduce(2 * ToastMeasure.inset - ToastMeasure.between) { $0 + $1.height(at: ToastMeasure.width) + ToastMeasure.between }
        row("stack · the newest at the corner · the oldest shown counts the rest", [roomed("stack", stack, NSSize(width: ToastMeasure.width + 2 * ToastMeasure.inset, height: tall))])
    }

    private func empties() {
        let anatomy = EmptyState(
            icon: .box, title: "No workspaces in harbor yet", body: "A workspace is your own copy of harbor on the runner.",
            actions: [button("New Workspace", .primary, size: .small)], look: look, titleFont: title
        )
        let check = button("Check Again", .secondary)
        check.shortcut("r", modifiers: .command, mono: mono)
        let missing = EmptyState(
            icon: .layers, title: "demo isn’t ready yet", body: "demo has no template yet. An admin builds demo’s template on the runner first; then you can create workspaces here.",
            actions: [check], line: "signed in as ana · member · main.acme.dev", missing: true, look: look, titleFont: title
        )
        row("Anatomy · something missing", [held("empty-anatomy", EmptyFrame(anatomy, look: look)), held("empty-missing", EmptyFrame(missing, look: look))])
    }

    /// A list of `entries` in a holder of its own height, `width` wide.
    private func listed(_ entries: [SailList.Entry], _ style: RowStyle, width: Double) -> (SailList, NSView) {
        let list = SailList(rowStyle: style, look: look, mono: mono)
        list.entries = entries
        let height = Double(list.rect(ofRow: entries.count - 1).maxY)
        list.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let holder = SurfaceView(look: look)
        holder.addSubview(list)
        holder.widthAnchor.constraint(equalToConstant: width).isActive = true
        holder.heightAnchor.constraint(equalToConstant: height).isActive = true
        return (list, holder)
    }

    /// One row of `list`, cut on its own.
    private func listRow(_ name: String, _ list: SailList, _ holder: NSView, row: Int, id: String? = nil, state: [String] = []) -> Specimen {
        var specimen = Specimen(name: name, view: list, cell: holder)
        specimen.list = list
        specimen.row = row
        specimen.id = id
        specimen.state = state
        return specimen
    }

    static func slug(_ label: String) -> String {
        label.lowercased().replacingOccurrences(of: " ", with: "-")
    }

    /// `view` in a cell 4 pt bigger on every side than its alignment rect: `Look.controlRoom`.
    private func held(_ name: String, _ view: NSView) -> Specimen {
        let cell = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(view)
        let room = Look.controlRoom
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: room), view.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -room),
            view.topAnchor.constraint(equalTo: cell.topAnchor, constant: room), view.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -room),
        ])
        return Specimen(name: name, view: view, cell: cell)
    }

    /// A caption in mono capitals, and the specimens in a row under it.
    private func row(_ caption: String, _ added: [Specimen], showing views: [NSView]? = nil, spacing: Double = 2) {
        let label = NSTextField(labelWithAttributedString: Draw.eyebrow(caption, mono: mono, ink: look.textTertiary))
        let line = NSStackView(views: views ?? added.map { $0.cell })
        line.spacing = spacing
        line.alignment = .centerY
        let group = NSStackView(views: [label, line])
        group.orientation = .vertical
        group.alignment = .leading
        group.spacing = 4
        rows.append(group)
        specimens += added
    }

    /// The window sized to the sheet again, once a refusal or typed text changed a specimen's size.
    func fit() {
        stack.layoutSubtreeIfNeeded()
        window.setContentSize(stack.fittingSize)
    }

    private lazy var stack = NSStackView(views: rows)

    lazy var window: NSWindow = {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 22, bottom: 26, right: 22)
        let sheet = ground
        stack.translatesAutoresizingMaskIntoConstraints = false
        sheet.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: sheet.leadingAnchor), stack.topAnchor.constraint(equalTo: sheet.topAnchor),
        ])
        sheet.layoutSubtreeIfNeeded()
        let size = stack.fittingSize
        let window = KitWindow(contentRect: NSRect(x: 60, y: 60, width: max(size.width, 200), height: max(size.height, 100)), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: look.palette.isDark ? .darkAqua : .aqua)
        window.backgroundColor = NSColor(Tint(look.canvas))
        window.autorecalculatesKeyViewLoop = true
        window.contentView = sheet
        window.isReleasedWhenClosed = false
        return window
    }()
}

/// The gallery's window: borderless, so the shot is the sheet alone, and able to take the keys.
final class KitWindow: NSWindow {
    override var canBecomeKey: Bool {
        true
    }
}

/// The sheet's ground, the canvas, read from the top. It takes the keys only when given them, never
/// by Tab.
final class KitSheet: NSView {
    let look: Look

    init(look: Look) {
        self.look = look
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    override var canBecomeKeyView: Bool {
        false
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.canvas)).setFill()
        NSBezierPath(rect: bounds).fill()
    }
}

/// A panel's box casting one of the two shadows, with all of the shadow's room around it.
final class ShadowSwatch: NSView {
    private let cast: ShadowView
    private let box: CornerSwatch

    init(_ shadow: Look.Shadow, look: Look) {
        cast = ShadowView(shadow, look: look)
        cast.radius = Look.Corner.panel
        box = CornerSwatch(corner: Look.Corner.panel, look: look)
        super.init(frame: .zero)
        addSubview(cast)
        addSubview(box)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var intrinsicContentSize: NSSize {
        let side = CornerSwatch.side + 2 * cast.depth.reach
        return NSSize(width: side, height: side)
    }

    override func layout() {
        super.layout()
        box.frame = bounds.insetBy(dx: cast.depth.reach, dy: cast.depth.reach)
        cast.frame = box.frame
    }
}

/// A box on the pop surface with a hairline, rounded at one step of the corner scale.
final class CornerSwatch: NSView {
    static let side = 48.0
    private let corner: Double
    private let look: Look

    init(corner: Double, look: Look) {
        self.corner = corner
        self.look = look
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.side, height: Self.side)
    }

    override func draw(_: NSRect) {
        Draw.box(bounds, radius: corner, fill: Tint(look.surfacePop), edge: look.separatorStrong)
    }
}

/// A list's frame holding one row of skeleton bars where a workspace row's name, instance, state
/// and owner will be, as the loading list draws it.
final class SkeletonFrame: NSView {
    let look: Look

    init(look: Look) {
        self.look = look
        super.init(frame: NSRect(x: 0, y: 0, width: 442, height: 55))
        let bars: [(Double, Double, Double, Double)] = [(21, 15, 64, 10), (21, 32, 104, 8), (179, 19, 74, 18), (283, 23, 60, 10)]
        for (x, y, width, height) in bars {
            let bar = Skeleton(width: width, height: height, look: look)
            bar.frame = NSRect(x: x, y: y, width: width, height: height)
            addSubview(bar)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 442, height: 55)
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Look.Corner.panel, yRadius: Look.Corner.panel).fill()
        NSColor(look.gridLine).setFill()
        NSBezierPath(rect: NSRect(x: 1, y: 1, width: bounds.width - 2, height: 1)).fill()
        NSColor(look.separator).setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Look.Corner.panel - 0.5, yRadius: Look.Corner.panel - 0.5).stroke()
    }
}

/// A workspace row's words as the design's list specimen (its narrower "minilist") sets them, which the
/// gallery's rows are compared with: the name in 14 medium over its
/// instance in mono 11, 158 pt, then the state in words when not running; the labels' frames start 2 pt early, as a
/// label draws its text 2 pt in.
final class MinilistLine: NSStackView {
    init(_ name: String, state: RunState, look: Look, mono: LabelFont) {
        let title = NSTextField(labelWithAttributedString: NSAttributedString(string: name, attributes: [
            .font: NSFont.interface(.body.weighted(.medium)), .foregroundColor: NSColor(look.text),
        ]))
        let instance = NSTextField(labelWithAttributedString: NSAttributedString(string: "harbor-\(name)", attributes: [
            .font: mono.font(.code) as NSFont, .foregroundColor: NSColor(look.textTertiary),
        ]))
        let words = NSStackView(views: [title, instance])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 3
        words.widthAnchor.constraint(equalToConstant: 160).isActive = true
        super.init(frame: .zero)
        setViews([words] + [state.words(.label, look: look).map(NSTextField.init(labelWithAttributedString:))].compactMap { $0 }, in: .leading)
        spacing = 0
        alignment = .centerY
        edgeInsets = NSEdgeInsets(top: 0, left: -2, bottom: 0, right: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }
}

/// The design's frame around an empty state: the surface in a panel's corners with a hairline, 420 wide
/// inside it and 28 pt above and below.
final class EmptyFrame: NSView {
    let look: Look

    init(_ empty: EmptyState, look: Look) {
        self.look = look
        super.init(frame: .zero)
        empty.translatesAutoresizingMaskIntoConstraints = false
        addSubview(empty)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 422), empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1), empty.topAnchor.constraint(equalTo: topAnchor, constant: 29),
            empty.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -29),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Look.Corner.panel, yRadius: Look.Corner.panel).fill()
        NSColor(look.separator).setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Look.Corner.panel - 0.5, yRadius: Look.Corner.panel - 0.5).stroke()
    }
}

/// The surface a list or the left panel stands on, under the rows the gallery shows.
final class SurfaceView: NSView {
    let look: Look

    init(look: Look) {
        self.look = look
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        NSBezierPath(rect: bounds).fill()
    }
}

/// What a ⋯ menu saw as it opened: whether the tooltip still showed, and where its window stood.
@MainActor
final class MenuWatch: NSObject, NSMenuDelegate {
    let tooltip: Tooltip
    var opened = false
    var chipShown = true
    var frame: NSRect?

    init(_ tooltip: Tooltip) {
        self.tooltip = tooltip
    }

    nonisolated func menuWillOpen(_: NSMenu) {
        MainActor.assumeIsolated {
            opened = true
            chipShown = tooltip.isShown
        }
    }
}
