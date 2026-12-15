import AppKit
import ImageIO
import SailAccount
import SailAPI
import SailControls
import SailLook
import SailShell
import SailTestPasskey
import SailVT

/// The drive's steps on the account: they act through the welcome's and the Account pane's own
/// fields and buttons, and read what they say. No step's detail holds a ticket or a token.
extension Driver {
    func performAccount(_ step: Step) async -> (Bool, String)? {
        let welcome = shell.welcome
        if let place = step.select {
            return await show(place)
        }
        if let state = step.welcomeShows {
            return welcomeShows(state)
        }
        if let how = step.menu {
            return await openMenu(how)
        }
        if let says = step.menuSays {
            let said = await waitUntil(step.seconds ?? 2) { self.menuSaid == says }
            return (said, menuSaid)
        }
        if let address = step.address {
            if welcome.welcome.screen != .address, let chip = welcome.shownChip { chip.change.performClick(nil) }
            welcome.addressField.field.stringValue = address
            return (welcome.welcome.screen == .address, said)
        }
        if let typed = step.typeTicket {
            if welcome.welcome.screen == .back { welcome.toEnroll.performClick(nil) }
            welcome.ticketField.field.stringValue = typed
            return (welcome.welcome.screen == .ticket, said)
        }
        if let shown = step.rail {
            return railReads(shown)
        }
        if let answer = step.passkey {
            guard let chosen = SoftwarePasskey.Answer(rawValue: answer) else { return (false, "no passkey answer \(answer)") }
            passkey.answer(chosen)
            return (true, "")
        }
        if let lines = step.exactly {
            let found = await waitUntil(step.seconds ?? 10) { !self.shell.flow.busy && self.shown.split(separator: "\n").map(String.init) == lines }
            return (found, said)
        }
        if let text = step.pane {
            let found = await waitUntil(step.seconds ?? 10) { !self.shell.flow.busy && self.shown.contains(text) }
            return (found, said)
        }
        if step.titleBar == true {
            return await titleBar(step.name ?? "title-bar")
        }
        return nil
    }

    /// `place` shown as a person shows it: "account" through the user menu, a destination ("home", "inbox", "terminals") by a click
    /// on it on the rail; signed out, "welcome" shows the welcome again, as the user menu's Sign in does.
    private func show(_ place: String) async -> (Bool, String) {
        let channels = shell.channels
        if place == "account" { return await accountByTheMenu() }
        if place == "welcome" {
            channels.showWelcome()
            return (channels.welcomes && !shell.welcome.isHidden, "the window shows \(placeSaid)")
        }
        guard let destination = Destination(rawValue: place), let button = shell.rail.button(destination) else { return (false, "no place \(place) on the rail") }
        guard await click(button) else { return (false, "the rail's \(place) could not be clicked") }
        let shown = await waitUntil(5) { !channels.isHidden && channels.destination == destination && button.chosen }
        return (shown, "the window shows \(placeSaid)")
    }

    /// Where the window is, as the place line says it, or the welcome.
    var placeSaid: String {
        shell.currentPlace.map { shell.words(of: $0).joined(separator: " / ") } ?? "the welcome"
    }

    /// The rail's buttons shown, top to bottom, by the item or destination each is, `shown` wanted, each saying what it is: the
    /// company's tile its name on hover, a destination its name under its icon, Configure and the account on hover.
    private func railReads(_ shown: [String]) -> (Bool, String) {
        let rail = shell.rail
        let items = Rail.Item.allCases.map { (name: $0.rawValue, button: rail.button($0) as NSView, says: $0 == .company ? rail.facts.company?.name : $0.title, said: rail.button($0).tip) }
        let destinations = rail.destinations.map { (name: $0.destination.rawValue, button: $0 as NSView, says: Optional($0.destination.title), said: Optional($0.said)) }
        let order = (items + destinations).filter { !$0.button.isHiddenOrHasHiddenAncestor }.sorted { $0.button.convert($0.button.bounds, to: nil).maxY > $1.button.convert($1.button.bounds, to: nil).maxY }
        let names = order.map(\.name), named = order.allSatisfy { $0.said?.hasPrefix($0.says ?? "\u{0}") == true }
        return (names == shown && named, "the rail shows \(names.joined(separator: ", ")), saying \(order.map { $0.said ?? "" }.joined(separator: ", "))")
    }

    /// The welcome in one of its states, as the page's frames draw it (sail.example.com, Mara), for
    /// the frames of each; "none" puts back the screen this Mac's memory chooses.
    private func welcomeShows(_ state: String) -> (Bool, String) {
        guard state != "none" else {
            shell.welcome.reset()
            return (true, shell.welcome.text)
        }
        guard let plane = try? ControlPlane(address: "sail.example.com") else { return (false, "no control plane") }
        let mara = RememberedSignIn(handle: "mara", name: "Mara Quill")
        var welcome = Welcome(plane: nil, person: nil, on: .mac)
        shell.welcome.addressField.field.stringValue = plane.named
        switch state {
        case "welcome": break
        case "connecting": welcome.began(.connecting)
        case "unreachable": welcome.refused(AccountRefusal(.unreachable("Could not connect to the server."), at: plane, step: .reaching))
        case "enroll": welcome.reached(plane, person: nil)
        case "creating", "signing-after-enrolling", "ticket-refused", "cancelled-creating", "cancelled-after-enrolling":
            welcome.reached(plane, person: nil)
            let afterEnrolling = ["signing-after-enrolling", "cancelled-after-enrolling"].contains(state)
            welcome.began(afterEnrolling ? .signingAfterEnrolling(handle: "mara") : .creating)
            let forbidden = Refusal(code: .known(.forbidden), message: "Enrollment ticket is invalid or expired.")
            if state == "ticket-refused" { welcome.refused(AccountRefusal(.refused(forbidden), at: plane, step: .enrolling)) }
            if state.hasPrefix("cancelled-") { welcome.refused(AccountRefusal(.cancelled, signingIn: afterEnrolling, at: plane)) }
        case "back", "signing-in", "cancelled", "ended":
            welcome.reached(plane, person: mara)
            if state == "signing-in" { welcome.began(.signingIn) }
            if state == "cancelled" { welcome.refused(AccountRefusal(.cancelled, signingIn: true, at: plane)) }
            if state == "ended" { welcome.ended(on: Date(timeIntervalSince1970: 1_795_608_000)) }
        default: return (false, "no welcome state named \(state)")
        }
        shell.welcome.show(welcome)
        shell.showWork()
        return (!shell.welcome.isHiddenOrHasHiddenAncestor, shell.welcome.text.replacingOccurrences(of: "\n", with: " | "))
    }

    /// What the user menu shows, as one line: closed, and whether its button has the keys; or open,
    /// whom it says and what is highlighted.
    var menuSaid: String {
        let menu = shell.userMenu, list = menu.picker.list
        guard menu.isOpen else { return "closed" + (shell.window.firstResponder === shell.rail.button(.account) ? ", the keys on its button" : "") }
        let content: UserMenuContent = menu.content
        let highlighted = list.highlighted.flatMap { list.rows.indices.contains($0) ? list.rows[$0].content.title : nil } ?? "nothing"
        return "open: " + content.name + "; " + highlighted + " highlighted"
    }

    /// The Account pane through the user menu, as a person reaches it: the avatar, then Account.
    private func accountByTheMenu() async -> (Bool, String) {
        let (opened, said) = await openMenu("click")
        guard opened else { return (false, said) }
        let (chosen, detail) = await clickInMenu(.account)
        return (chosen && shell.section == .account, "\(detail); the window shows \(placeSaid)")
    }

    func openMenu(_ how: String) async -> (Bool, String) {
        let button = shell.rail.button(.account)
        let wasOpen = shell.userMenu.isOpen
        // A person's first click on a window that is not the key one only brings it forward.
        guard await waitUntil(5, { self.shell.window.isKeyWindow }) else { return (false, "the window never became key: \(menuSaid)") }
        let clickedAt = ContinuousClock.now
        var scene = ""
        switch how {
        case "click":
            let at = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
            scene = "; at the click " + clickScene(button, at: at)
            guard await click(button, at: at) else { return (false, "the click was not made") }
        case "keys":
            guard NSApplication.shared.isFullKeyboardAccessEnabled else { return (false, "keyboard navigation is off, so the button cannot take the keys") }
            guard shell.window.makeFirstResponder(button), let space = Keys.named(" ", modifiers: []) else { return (false, "the button did not take the keys") }
            send(space)
        default: return (false, "no way to open the menu named \(how)")
        }
        let sent = (ContinuousClock.now - clickedAt) / .milliseconds(1)
        let toggled = await waitUntil(2) { self.shell.userMenu.isOpen != wasOpen && self.shell.rail.menuOpen == !wasOpen }
        let took = (ContinuousClock.now - clickedAt) / .milliseconds(1)
        return (toggled, "\(menuSaid); the \(how) returned in \(Self.ms(sent)) ms, the menu \(wasOpen ? "closed" : "open") \(Self.ms(took)) ms after it\(scene)")
    }

    /// A click as a person makes it on the open user menu's `item`, done once the menu closed on the Account it shows.
    private func clickInMenu(_ item: UserMenuContent.Item) async -> (Bool, String) {
        let menu = shell.userMenu, title = item.rawValue
        guard menu.isOpen else { return (false, "the menu is closed") }
        guard let row = menu.picker.list.rows.first(where: { $0.content.title == title }) else { return (false, "the menu has no \(title): \(menuSaid)") }
        let before = (row.downs, row.ups), clickedAt = ContinuousClock.now
        let at = NSPoint(x: row.bounds.midX, y: row.bounds.midY)
        let scene = clickScene(row, at: at)
        guard await click(row, at: at) else { return (false, "the click was not made") }
        let done = await waitUntil(2) { !menu.isOpen && self.shell.section == .account }
        let took = (ContinuousClock.now - clickedAt) / .milliseconds(1)
        let reached = "\(title) took \(row.downs - before.0) mouse-down and \(row.ups - before.1) mouse-up in \(Self.ms(took)) ms; at the click \(scene); "
            + "the app's current event after it \(NSApp.currentEvent.map { "\($0.type.rawValue) in window \($0.windowNumber)" } ?? "none")"
        return (done, "\(menuSaid); \(reached)")
    }

    /// Where a click at `point` in `view` lands, as the window server and AppKit see it just before
    /// it is made: the key and main windows, the window under the point on screen and the view that
    /// window's content hits there, the clicked view's window and whether it can become key, and
    /// whether the view takes a first click in a window that is not key.
    func clickScene(_ view: NSView, at point: NSPoint) -> String {
        guard let window = view.window else { return "no window" }
        func named(_ window: NSWindow?) -> String {
            window.map { "\(type(of: $0)) \($0.windowNumber)" } ?? "none"
        }
        let screen = window.convertPoint(toScreen: clickPoint(point, in: view))
        let number = NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0)
        let under = NSApp.window(withWindowNumber: number)
        let hit = under.flatMap { under in under.contentView?.superview?.hitTest(under.convertPoint(fromScreen: screen)) }
        let inWindow = clickPoint(point, in: view)
        let hitThere = window.contentView?.superview?.hitTest(inWindow)
        let first = NSEvent.mouseEvent(
            with: .leftMouseDown, location: clickPoint(point, in: view), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        )
        return "key \(named(NSApp.keyWindow)), main \(named(NSApp.mainWindow)), under the point \(under.map { named($0) } ?? "window \(number), not the app's") hitting "
            + "\(hit.map { String(describing: type(of: $0)) } ?? "nothing"), the clicked view's window \(named(window)) (can become key \(window.canBecomeKey), key \(window.isKeyWindow)), "
            + "it takes a first click \(view.acceptsFirstMouse(for: first)), the app active \(NSApp.isActive); the clicked view's frame \(view.convert(view.bounds, to: nil)) "
            + "in its window, which hits \(hitThere.map { String(describing: type(of: $0)) } ?? "nothing") at \(inWindow)"
    }

    /// What the welcome says while no one is signed in, else the Account pane.
    private var shown: String {
        shell.flow.standing == nil ? shell.welcome.text : shell.account.text
    }

    /// What is shown, as one line.
    private var said: String {
        "it says: " + shown.replacingOccurrences(of: "\n", with: " | ")
    }

    /// `view` drawn by its layer into an sRGB bitmap at twice its size.
    static func drawn(_ view: NSView) -> CGContext? {
        view.display()
        let scale = 2
        let width = Int(view.bounds.width) * scale, height = Int(view.bounds.height) * scale
        guard width > 0, height > 0, let layer = view.layer, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        layer.render(in: context)
        return context
    }

    /// The window's content as a PNG, for the owner to judge the look and for a failed step.
    func windowImage() -> Data? {
        guard let content = shell.window.contentView, let image = Self.drawn(content)?.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// A: the window's chrome is the look's, laid out as Mast's shell, in light and then dark. The
    /// title bar is transparent over a full-size content view in the compact unified style with the
    /// platform's buttons shown; the band is the chrome under the buttons, in the middle and at the
    /// end, and the rail under it is too; and the band's geometry holds (``bandGeometry()``). The top of
    /// the window, the band and the content's first rows, is shot in each look as `<name>-<look>.png`
    /// (`-rtl` right to left) beside the window's other shots; the shot stays only when a check failed
    /// or every frame is asked for.
    private func titleBar(_ name: String) async -> (Bool, String) {
        let window = shell.window
        guard window.styleMask.contains(.fullSizeContentView), window.titlebarAppearsTransparent, window.toolbarStyle == .unifiedCompact,
              [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].allSatisfy({ window.standardWindowButton($0)?.isHidden == false })
        else { return (false, "the window's title bar is the system's, not compact, or a window button is missing") }
        var held = true, said: [String] = []
        let (taken, shots) = await inBothLooks(name) { file in
            let (chrome, chromeSaid) = self.bandIsChrome(), (geometry, geometrySaid) = self.bandGeometry()
            held = held && chrome && geometry
            said.append("\(self.shell.look == .dark ? "dark" : "light"): \(chromeSaid); \(geometrySaid)")
            await self.capture(.window(window.windowNumber), to: file)
            Self.keepTheTop(of: file, points: ShellApp.bandHeight + 48, window: window)
            self.discardIfPassed(file, passed: held)
        }
        return (held && taken, said.joined(separator: " | ") + "; " + shots)
    }

    /// The band under the buttons, in its middle and at its end, and the rail under it, wherever
    /// the direction put the buttons and the rail, sampled in the chrome.
    private func bandIsChrome() -> (Bool, String) {
        let window = shell.window
        guard let content = window.contentView, let context = Self.drawn(content), let bytes = context.data else { return (false, "the window drew nothing") }
        let pixels = bytes.bindMemory(to: UInt8.self, capacity: context.width * context.height * 4)
        let band = Double(content.bounds.height - window.contentLayoutRect.maxY)
        func at(_ x: Double, _ y: Double) -> UInt32 {
            Self.pixel(pixels, (Int(y * 2) * context.width + Int(x * 2)) * 4)
        }
        let chrome = Self.hex(shell.look.chrome)
        let buttons = Double(ShellApp.buttons(of: window)?.midX ?? 40), rail = Double(shell.rail.convert(shell.rail.bounds, to: nil).midX)
        let samples = [("under the buttons", at(buttons, band / 2)), ("mid-band", at(Double(content.bounds.width) / 2, band / 2)),
                       ("the band's end", at(Double(content.bounds.width) - 6, band / 2)), ("the rail", at(rail, band + 4))]
        return (
            samples.allSatisfy { Self.near($0.1, chrome) },
            samples.map { "\($0.0) #" + String(format: "%06X", $0.1) }.joined(separator: ", ") + String(format: " (wanted #%06X)", chrome)
        )
    }

    /// The band as AppKit and the shell laid it out, said in window points: its title row (AppKit's,
    /// or in full screen the one the window draws) against `titleRow`; each window button's frame
    /// and its centre against the band's, within 1 pt; the band beside the buttons fitted
    /// (``ShellApp/bandFit(buttons:start:width:rightToLeft:)``: to the window's far edge, right to
    /// left to the buttons) and its controls centred in it where ``WindowBand/laid`` puts them for
    /// its width, the search line centred on the window; the rail's top and the card's `bandHeight`
    /// down; and no view of the shell, nor a control of the band, over
    /// a window button.
    func bandGeometry() -> (Bool, String) {
        let window = shell.window
        guard let root = window.contentView, let content = shell.channels.superview else { return (false, "the window has no content") }
        root.layoutSubtreeIfNeeded()
        let full = window.styleMask.contains(.fullScreen), height = Double(root.bounds.height), band = shell.band
        let row = full ? Double(band.frame.height) : height - Double(window.contentLayoutRect.maxY)
        let middle = height - row / 2, contentTop = height - Double(content.convert(content.bounds, to: nil).maxY)
        let railTop = height - Double(shell.rail.convert(shell.rail.bounds, to: nil).maxY)
        var misses: [String] = []
        var said = [String(format: "the band %.1f pt", row), String(format: "the rail's top at %.1f, the content's at %.1f", railTop, contentTop)]
        if abs(row - ShellApp.titleRow) >= 0.5 { misses.append(String(format: "the title row is %.1f pt, not %.0f", row, ShellApp.titleRow)) }
        if abs(railTop - ShellApp.bandHeight) >= 0.5 { misses.append(String(format: "the rail is not %.0f pt down, under the band", ShellApp.bandHeight)) }
        if abs(contentTop - ShellApp.bandHeight) >= 0.5 { misses.append(String(format: "the content is not %.0f pt down", ShellApp.bandHeight)) }
        misses += bandControls(band, middle: middle, full: full, said: &said)
        if !full, ShellApp.buttons(of: window) != nil {
            for (kind, named) in [(NSWindow.ButtonType.closeButton, "close"), (.miniaturizeButton, "minimise"), (.zoomButton, "zoom")] {
                guard let button = window.standardWindowButton(kind) else { continue }
                let frame = button.convert(button.bounds, to: nil)
                said.append(named + String(format: " x %.1f–%.1f y %.1f from the top, centred %+.1f", frame.minX, frame.maxX, height - frame.maxY, Double(frame.midY) - middle))
                if abs(Double(frame.midY) - middle) >= 1 { misses.append("\(named) is not centred in the band") }
                for view in [shell.rail, content, band.sidebar, band.back, band.forward, band.line] as [NSView] where !view.isHiddenOrHasHiddenAncestor && view.convert(view.bounds, to: nil).intersects(frame) {
                    misses.append("\(type(of: view)) lies over \(named)")
                }
            }
        }
        return (misses.isEmpty, (misses.isEmpty ? "" : "MISSED " + misses.joined(separator: ", ") + "; ") + said.joined(separator: ", "))
    }

    /// The band fitted beside the window buttons (in full screen across the window), and its
    /// controls centred on the row's `middle` where ``WindowBand/laid`` puts them, the search line
    /// centred on the window; what missed, `said` told where each stands.
    private func bandControls(_ band: WindowBand, middle: Double, full: Bool, said: inout [String]) -> [String] {
        band.layoutSubtreeIfNeeded()
        let window = shell.window, placed = band.convert(band.bounds, to: nil), width = Double(window.frame.width)
        let rightToLeft = band.userInterfaceLayoutDirection == .rightToLeft
        var misses: [String] = []
        said.append(String(format: "the band x %.1f–%.1f, its first control %.1f pt in", placed.minX, placed.maxX, band.leading))
        if full {
            if abs(Double(placed.minX)) >= 0.5 || abs(Double(placed.maxX) - width) >= 0.5 { misses.append("the band does not span the window in full screen") }
        } else if let buttons = ShellApp.buttons(of: window) {
            let fit = ShellApp.bandFit(buttons: buttons, start: Double(placed.minX), width: width, rightToLeft: rightToLeft)
            if abs(Double(placed.maxX) - fit.end) >= 0.5 || abs(band.leading - fit.leading) >= 0.5 {
                misses.append(String(format: "the band ends at %.1f with %.1f pt before its first control, not %.1f and %.1f", placed.maxX, band.leading, fit.end, fit.leading))
            }
        }
        let laid = WindowBand.laid(width: Double(placed.width), leading: band.leading, middle: band.windowMiddle, button: Look.Size.controlSmall)
        func leadingX(_ view: NSView) -> NSRect {
            let box = (view as? SailButton).map { $0.alignmentRect(forFrame: $0.frame) } ?? view.frame
            return band.convert(box, to: nil)
        }
        for (view, wanted, named) in [(band.sidebar, laid.sidebar, "the sidebar toggle"), (band.back, laid.back, "Back"), (band.forward, laid.forward, "Forward"), (band.line, laid.line.lowerBound, "the search line")] as [(NSView, Double, String)] {
            let frame = leadingX(view), found = rightToLeft ? Double(placed.maxX - frame.maxX) : Double(frame.minX - placed.minX)
            if abs(found - wanted) >= 0.5 || abs(Double(frame.midY) - middle) >= 1 {
                misses.append(String(format: "%@ stands %.1f pt in, centred %+.1f, not %.1f", named, found, Double(frame.midY) - middle, wanted))
            }
        }
        let line = leadingX(band.line)
        said.append(String(format: "the search line x %.1f–%.1f, centred %+.1f on the window", line.minX, line.maxX, Double(line.midX) - width / 2))
        if laid.line.upperBound - laid.line.lowerBound >= Look.readableWidth, abs(Double(line.midX) - width / 2) >= 0.5 { misses.append("the search line is not centred on the window") }
        return misses
    }

    /// The shot in `file` cut to the window's top `points`.
    private static func keepTheTop(of file: URL, points: Double, window: NSWindow) {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        let scale = Double(image.width) / Double(window.frame.width)
        guard let top = image.cropping(to: CGRect(x: 0, y: 0, width: Double(image.width), height: (points * scale).rounded())),
              let png = NSBitmapImageRep(cgImage: top).representation(using: .png, properties: [:])
        else { return }
        try? png.write(to: file)
    }

    /// The sRGB colour at byte `offset` of an RGBA bitmap, as `0xRRGGBB`.
    private static func pixel(_ pixels: UnsafeMutablePointer<UInt8>, _ offset: Int) -> UInt32 {
        let red = UInt32(pixels[offset]), green = UInt32(pixels[offset + 1]), blue = UInt32(pixels[offset + 2])
        return red << 16 | green << 8 | blue
    }

    private static func channels(_ rgb: UInt32) -> [Int] {
        [Int(rgb >> 16 & 0xFF), Int(rgb >> 8 & 0xFF), Int(rgb & 0xFF)]
    }

    private static func near(_ found: UInt32, _ wanted: UInt32) -> Bool {
        zip(channels(found), channels(wanted)).allSatisfy { pair in abs(pair.0 - pair.1) <= 2 }
    }

    private static func hex(_ rgb: RGB) -> UInt32 {
        let red = UInt32(rgb.red), green = UInt32(rgb.green), blue = UInt32(rgb.blue)
        return red << 16 | green << 8 | blue
    }
}
