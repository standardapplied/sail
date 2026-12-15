import AppKit
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
import SailVT
@testable import SailShell
import Synchronization
import Testing

/// The user menu behind the rail's avatar (the calm spec's PR 2, in Paper and ink): where it
/// sits at every window size and in either direction, what it says, how the keys and the pointer
/// work it, what each item does, the Appearance the rail's Theme chooses remembered and taken, what
/// VoiceOver hears, and that it adds no accent and no grey to the window it opens over. No test here runs a real event loop (a
/// posted event, a button's own mouse tracking): with no `NSApp.run` under a test, that stopped the
/// main run loop and so ended the suite's process; real clicks are the drive's. No test here holds
/// what is the whole process's, so it passes beside any other suite in one process: each shell's
/// menu is told its window gave up the keys by a notification of the test's own, not the real key
/// window, and its Appearance is set through a recorder, not `NSApp.appearance`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct UserMenuTests {
    init() {
        ExitWatch.install()
    }

    static let whoami = Whoami(fde: "uday", displayName: "Uday Chandra", role: .known(.admin), capabilities: [])
    static let server = "sail.example.com"
    static let uday = UserMenuContent.signedIn(handle: "uday", whoami: whoami, server: server, unreachable: false, refreshing: false)
    static let long = UserMenuContent.signedIn(handle: String(repeating: "k", count: 63), whoami: nil, server: String(repeating: "k", count: 63) + ".example.com", unreachable: true, refreshing: false)
    /// The window's sizes: the least, and widths and heights from narrow to wide.
    static let sizes: [NSSize] = [ShellApp.least, NSSize(width: 720, height: ShellApp.least.height), NSSize(width: 1024, height: 768), NSSize(width: 1180, height: 800), NSSize(width: 1440, height: 900)]

    /// A shell in a window, someone signed in unless `signedIn` is false: the Account pane is then
    /// the menu's Account.
    static func shell(_ look: Look = .light, signedIn: Bool = true) throws -> ShellApp {
        let shell = try Support.shell(look)
        if signedIn { shell.flow.show(AccountPaneTests.someone) }
        shell.window.orderFront(nil)
        own(shell)
        return shell
    }

    /// What each test's shell set as the app's appearance, in place of the process's own.
    static var appearances: [ObjectIdentifier: NSAppearance.Name?] = [:]

    /// `shell` told it gave up the keys by a notification of its own, and its Appearance recorded.
    static func own(_ shell: ShellApp) {
        shell.userMenu.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        let id = ObjectIdentifier(shell)
        shell.setAppearance = { Self.appearances[id] = .some($0?.name) }
    }

    /// The appearance `shell` last set, nil for the Mac's own (or none set).
    static func appearance(of shell: ShellApp) -> NSAppearance.Name? {
        appearances[ObjectIdentifier(shell)] ?? nil
    }

    static func open(_ shell: ShellApp, _ content: UserMenuContent = uday, withKeys: Bool = false) throws {
        shell.rail.menuOpen = true
        shell.userMenu.open(from: shell.rail.button(.account), saying: content, theme: .auto, withKeys: withKeys)
    }

    static func key(_ code: UInt16, _ characters: String) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ))
    }

    static let down: UInt16 = 125, up: UInt16 = 126, left: UInt16 = 123, right: UInt16 = 124, enter: UInt16 = 36, escape: UInt16 = 53

    static func press(_ code: UInt16, in shell: ShellApp) throws {
        shell.window.sendEvent(try key(code, code == enter ? "\r" : code == escape ? "\u{1b}" : " "))
    }

    static func highlighted(_ view: PickerList) -> String {
        guard let index = view.highlighted, view.rows.indices.contains(index) else { return "nothing" }
        return view.rows[index].content.title
    }

    /// At every window size and in either direction the menu is 260 pt wide, its leading edge on the
    /// button's, its foot the picker's gap above the button's top, the shadow's room about it; a child of the
    /// window while open, gone when closed. Left to right, where the button is where the app puts it,
    /// the menu is inside the window; right to left only the button is turned here, still at the
    /// window's left, so the kit-rtl drive's frame shows it inside a right-to-left window.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func theMenuSitsOnItsButtonAtEverySize(_ direction: NSUserInterfaceLayoutDirection) throws {
        let shell = try Self.shell()
        defer { shell.window.orderOut(nil) }
        let button = shell.rail.button(.account)
        button.userInterfaceLayoutDirection = direction
        for size in Self.sizes {
            shell.window.setFrame(NSRect(origin: shell.window.frame.origin, size: size), display: true)
            shell.window.layoutIfNeeded()
            for content in [Self.uday, .signedOut, Self.long] {
                try Self.open(shell, content)
                let box = shell.userMenu.box, menu = shell.userMenu.picker.list
                let square = shell.window.convertToScreen(button.convert(button.alignmentRect(forFrame: button.bounds), to: nil))
                let said = "\(size.width)×\(size.height), \(content.name.prefix(12)): the menu at \(box), its button at \(square), the window \(shell.window.frame)"
                #expect(near(box.width, UserMenu.width) && near(box.height, menu.contentHeight + 2 * Popover.padding), "\(said)")
                let inside = shell.window.convertToScreen(shell.window.contentLayoutRect).insetBy(dx: Picker.margin, dy: Picker.margin)
                let leading = direction == .rightToLeft ? near(box.maxX, max(square.maxX, inside.minX + UserMenu.width)) : near(box.minX, square.minX)
                #expect(leading && near(box.minY, square.maxY + Picker.gap), "\(said)")
                #expect(shell.window.frame.insetBy(dx: -0.5, dy: -0.5).contains(box), "\(said): out of the window")
                #expect(near(shell.userMenu.popover.panel.frame.width, box.width + 2 * Popover.room) && shell.window.childWindows?.contains(shell.userMenu.popover.panel) == true, "\(said)")
                #expect(near(menu.frame.width, UserMenu.width - 2 * Popover.padding) && menu.userInterfaceLayoutDirection == direction, "\(said): the box is laid out \(menu.frame)")
                // Each opening makes its rows anew; a click must find them laid out at once, the
                // first opening (which draws the panel at once) or any later one.
                let unlaid = menu.rows.filter { !near($0.frame.height, MenuRow.height) }.map(\.content.title)
                #expect(unlaid.isEmpty, "\(said): \(unlaid) not laid out as the menu opens")
                shell.userMenu.close()
                #expect(!shell.userMenu.popover.panel.isVisible && shell.window.childWindows?.contains(shell.userMenu.popover.panel) != true, "\(said): still shown closed")
            }
        }
    }

    /// What the menu shows, top to bottom: its words and its items.
    static func rows(_ view: PickerList) -> [String] {
        view.layoutSubtreeIfNeeded()
        let words = Support.found(NSTextField.self, in: view).filter { !$0.isHiddenOrHasHiddenAncestor }.map { (view.convert($0.bounds, from: $0).minY, $0.stringValue) }
        let control = view.control.map { [($0.view.frame.minY - 1, $0.head)] } ?? []
        return (words + control + view.rows.map { ($0.frame.minY, $0.content.title) }).sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// The contract's measures: who it is at the rows' leading inset, a 32 pt disc and the name in 13 semibold over `@handle · Role`
    /// in mono 11 and the control plane signed in to under it; 28 pt rows as wide as the list, 4 pt inside the box; Change Server
    /// and Sign Out under a divider, in a section of their own. In every state exactly the person and where, then what can be done,
    /// and the menu as tall as those rows: the control plane named whether it answers, is asked again or is out of reach; no
    /// control plane signed out, or while who is signed in is checked.
    @Test(arguments: [Look.light, .dark])
    func theMenuSaysWhoWhereAndWhat(_ look: Look) throws {
        let shell = try Self.shell(look)
        defer { shell.window.orderOut(nil) }
        try Self.open(shell)
        let view = shell.userMenu.picker.list
        #expect(view.rows.map(\.content.title) == ["Account", "Light", "Dark", "System", "Change server", "Sign out"] && view.rows.allSatisfy { near($0.frame.height, MenuRow.height) && near($0.frame.minX, 0) && near($0.frame.width, UserMenu.width - 2 * Popover.padding) })
        #expect(near(shell.userMenu.identity.avatarDisc.width, 32) && near(shell.userMenu.identity.avatarDisc.minX, MenuRow.leading))
        let leaving = try #require(view.rows.first { $0.content.title == "Change server" }), account = try #require(view.rows.first { $0.content.title == "Account" })
        #expect(leaving.frame.minY - account.frame.maxY >= PickerList.divider, "Change Server and Sign Out are not in a section apart: \(leaving.frame) after \(account.frame)")
        let themes = ["Light", "Dark", "System"], signedIn = ["Uday Chandra", "@uday · Admin", Self.server, "Account"] + themes + ["Change server", "Sign out"]
        let states: [(String, UserMenuContent, [String], Double)] = [
            ("connected", Self.uday, signedIn, 3),
            ("reconnecting", .signedIn(handle: "uday", whoami: Self.whoami, server: Self.server, unreachable: true, refreshing: true), signedIn, 3),
            ("out of reach", .signedIn(handle: "uday", whoami: Self.whoami, server: Self.server, unreachable: true, refreshing: false), signedIn, 3),
            ("signed out", .signedOut, ["Not signed in", "Sign in"] + themes, 2),
            ("checking", .checking, ["Checking"] + themes + ["Change server", "Sign out"], 2),
        ]
        for (state, content, rows, dividers) in states {
            shell.userMenu.update(content)
            let height = Double(shell.userMenu.identity.fittingSize.height) + Double(view.rows.count) * MenuRow.height + dividers * PickerList.divider + PickerList.head
            #expect(Self.rows(view) == rows && view.dividers.count == Int(dividers) && near(view.contentHeight, height) && near(shell.userMenu.box.height, height + 2 * Popover.padding), "\(state): the menu shows \(Self.rows(view)) under \(view.dividers.count) dividers, \(view.contentHeight) pt tall, not \(height)")
            let name = try #require(Support.found(NSTextField.self, in: view).first { $0.stringValue == content.name })
            let top = content.detail == nil && content.disc != nil ? shell.userMenu.identity.avatarDisc.midY - name.frame.height / 2 : shell.userMenu.identity.avatarDisc.minY
            #expect(near(name.frame.minY, top), "\(state): the name is at \(name.frame) beside the disc at \(shell.userMenu.identity.avatarDisc)")
        }
        shell.userMenu.update(.signedOut)
        #expect(shell.userMenu.content.disc == .person && near(shell.userMenu.identity.avatarDisc.width, 32), "signed out, no person's disc")
    }

    /// Opened by the keys the first item is highlighted, by the pointer none (as a Mac menu); ↓, ↑
    /// and Tab walk the items that can be chosen, round, and Tab never leaves the menu; Return
    /// chooses; Escape closes and the keys go back to the button when the keys opened it, else where
    /// they were.
    @Test func theKeysWorkTheMenu() throws {
        let shell = try Self.shell()
        defer { shell.window.orderOut(nil) }
        let view = shell.userMenu.picker.list, button = shell.rail.button(.account)
        let had = KeyHolder.of(shell.window.firstResponder)
        try Self.open(shell, withKeys: true)
        var walked = [Self.highlighted(view)]
        for code in [Self.down, Self.down, Self.up] {
            try Self.press(code, in: shell)
            walked.append(Self.highlighted(view))
        }
        #expect(walked == ["System", "Change server", "Sign out", "Change server"], "the keys walk \(walked) from the theme in force, not top to bottom")
        try Self.press(Self.down, in: shell)
        shell.window.sendEvent(try Self.key(48, "\t"))
        #expect(Self.highlighted(view) == "Account" && shell.userMenu.isOpen && shell.window.firstResponder is PickerKeys, "Tab left the menu, or moved to \(Self.highlighted(view))")
        try Self.press(Self.escape, in: shell)
        // The rail's button takes the keys on this Mac with Keyboard Navigation off as well (CI's
        // runner gave them to it); where it refuses them, they go back where they were.
        let back: NSResponder? = button.acceptsFirstResponder ? button : had
        #expect(!shell.userMenu.isOpen && !shell.rail.menuOpen && KeyHolder.of(shell.window.firstResponder) === back,
                "Escape left the keys on \(String(describing: shell.window.firstResponder)), not \(String(describing: back))")
        try Self.open(shell, withKeys: true)
        for _ in 0 ..< 3 {
            try Self.press(Self.up, in: shell)
        }
        try #require(Self.highlighted(view) == "Account")
        try Self.press(Self.enter, in: shell)
        #expect(!shell.userMenu.isOpen && shell.section == .account, "Return on Account showed \(shell.section)")
        let field = NSTextField(string: "sail.example.com")
        shell.window.contentView?.addSubview(field)
        shell.window.makeFirstResponder(field)
        let before = KeyHolder.of(shell.window.firstResponder)
        try Self.open(shell)
        #expect(Self.highlighted(view) == "nothing", "opened with the pointer, \(Self.highlighted(view)) is highlighted")
        try Self.press(Self.escape, in: shell)
        #expect(KeyHolder.of(shell.window.firstResponder) === before && before === field, "the keys went to \(String(describing: shell.window.firstResponder))")
    }

    /// The button opens the menu and, again, closes it; a click outside it closes it, as does the
    /// window giving up the keys; Account shows the Account
    /// view.
    @Test func thePointerWorksTheMenu() throws {
        let shell = try Self.shell()
        defer { shell.window.orderOut(nil) }
        let button = shell.rail.button(.account), view = shell.userMenu.picker.list
        button.performClick(nil)
        #expect(shell.userMenu.isOpen && shell.rail.menuOpen, "the button did not open the menu")
        button.performClick(nil)
        #expect(!shell.userMenu.isOpen && !shell.rail.menuOpen, "the button again did not close it")
        try Self.open(shell)
        let rail = shell.rail, at = rail.convert(NSPoint(x: rail.bounds.midX, y: rail.bounds.midY), to: nil)
        let outside = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: at, modifierFlags: [], timestamp: 0, windowNumber: shell.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        shell.userMenu.popover.clickedAnywhere(outside)
        #expect(!shell.userMenu.isOpen, "a click outside left it open")
        try Self.open(shell)
        NotificationCenter.default.post(name: shell.userMenu.popover.keysLeft, object: shell.window)
        #expect(!shell.userMenu.isOpen, "the window giving up the keys left it open")
        try Self.open(shell)
        let account = try #require(view.rows.first { $0.content.title == "Account" })
        view.point(at: account.convert(NSPoint(x: account.bounds.midX, y: account.bounds.midY), to: nil))
        #expect(account.highlighted && account.fill == shell.look.fillChosen, "pointing at Account did not highlight it")
        account.mouseUp(with: try Self.mouse(.leftMouseUp, at: NSPoint(x: account.bounds.midX, y: account.bounds.midY), in: account))
        #expect(!shell.userMenu.isOpen && shell.section == .account, "Account showed \(shell.section)")
    }

    /// Who is signed in learnt while an item is pressed (the drive's step at launch): the item stays
    /// until it is let go, the click chooses it, and the menu then says what was learnt; a press
    /// let go outside it chooses nothing and the menu says it at once.
    @Test func anItemIsNeverTakenFromUnderAPress() throws {
        let shell = try Self.shell()
        defer { shell.window.orderOut(nil) }
        let view = shell.userMenu.picker.list
        try Self.open(shell, .signedOut)
        var signIn = try #require(view.rows.first)
        signIn.mouseDown(with: try Self.mouse(.leftMouseDown, at: NSPoint(x: signIn.bounds.midX, y: signIn.bounds.midY), in: signIn))
        shell.userMenu.update(Self.uday)
        #expect(view.rows.map(\.content.title) == ["Sign in", "Light", "Dark", "System"] && view.rows.first === signIn, "the pressed Sign In was taken: \(view.rows.map(\.content.title))")
        signIn.mouseUp(with: try Self.mouse(.leftMouseUp, at: NSPoint(x: signIn.bounds.midX, y: signIn.bounds.midY), in: signIn))
        #expect(!shell.userMenu.isOpen && shell.section == .work, "the click on Sign In did not show the side panel's place: \(shell.section)")
        try Self.open(shell, .signedOut)
        signIn = try #require(view.rows.first)
        signIn.mouseDown(with: try Self.mouse(.leftMouseDown, at: NSPoint(x: signIn.bounds.midX, y: signIn.bounds.midY), in: signIn))
        shell.userMenu.update(Self.uday)
        signIn.mouseUp(with: try Self.mouse(.leftMouseUp, at: NSPoint(x: -10, y: -10), in: signIn))
        #expect(shell.userMenu.isOpen && view.rows.map(\.content.title) == ["Account", "Light", "Dark", "System", "Change server", "Sign out"], "let go outside, the menu says \(view.rows.map(\.content.title))")
        #expect(near(shell.userMenu.box.height, view.contentHeight + 2 * Popover.padding) && view.rows.allSatisfy { near($0.frame.height, MenuRow.height) }, "the box was not sized again")
        shell.userMenu.close()
    }

    static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in view: NSView) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 0
        ))
    }

    /// The Appearance the rail's Theme chooses is remembered and taken, and Auto is said System: Light and Dark set the app's own,
    /// Auto leaves the Mac's
    /// (the app follows it as it changes); the one kept is taken at the next launch, Auto when none.
    @Test func appearanceIsRememberedAndTaken() throws {
        let shell = try Self.shell()
        defer { shell.window.orderOut(nil) }
        #expect(Appearance.stored(in: shell.defaults) == .auto && Appearance.auto.said == "System", "a first launch is not Auto, said System")
        var taken: NSAppearance.Name?? = .none
        for (appearance, name) in [(Appearance.dark, NSAppearance.Name.darkAqua), (.light, .aqua)] {
            shell.choose(appearance)
            #expect(Self.appearance(of: shell) == name && Appearance.stored(in: shell.defaults) == appearance)
            ShellApp.takeRememberedAppearance(from: shell.defaults) { taken = .some($0?.name) }
            #expect(taken == .some(name), "\(appearance) was not taken at launch")
        }
        shell.choose(.auto)
        ShellApp.takeRememberedAppearance(from: shell.defaults) { taken = .some($0?.name) }
        #expect(taken == .some(nil) && Self.appearance(of: shell) == nil && Appearance.stored(in: shell.defaults) == .auto, "Auto set an appearance of the app's own")
    }

    /// The window giving up the keys closes the menu, by the window's own notice: the one test whose
    /// shell keeps the real name (no other test's window can close a menu it does not hold open).
    @Test func theWindowGivingUpTheKeysClosesTheMenu() throws {
        let shell = try Support.shell(.light)
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        #expect(shell.userMenu.popover.keysLeft == NSWindow.didResignKeyNotification, "the menu listens for \(shell.userMenu.popover.keysLeft.rawValue)")
        try Self.open(shell)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: shell.window)
        #expect(!shell.userMenu.isOpen && !shell.rail.menuOpen, "the window gave up the keys and the menu is still open")
    }

    /// N1: the key catcher is VoiceOver's menu only while the menu is open; closed, it is no element
    /// and has no children, so VoiceOver finds no closed "Account" menu in the window.
    @Test func theClosedMenuIsNoElement() throws {
        let shell = try Self.shell()
        defer { shell.window.orderOut(nil) }
        try Self.open(shell)
        let keys = try #require(shell.window.firstResponder as? PickerKeys)
        #expect(keys.isAccessibilityElement() && (keys.accessibilityChildren()?.count ?? 0) > 0, "open, the menu is no element")
        shell.userMenu.close()
        #expect(!keys.isAccessibilityElement() && (keys.accessibilityChildren() ?? []).isEmpty, "closed, the menu is still an element with children")
    }

    /// VoiceOver hears a menu named Account, its items as menu items by their titles; pressing Account by VoiceOver chooses it.
    @Test func voiceOverHearsAMenu() throws {
        let shell = try Self.shell()
        defer { shell.window.orderOut(nil) }
        try Self.open(shell)
        let view = shell.userMenu.picker.list
        #expect(shell.userMenu.picker.keys.accessibilityRole() == .menu && shell.userMenu.picker.keys.accessibilityLabel() == "Account")
        #expect(view.rows.allSatisfy { $0.accessibilityRole() == .menuItem && $0.accessibilityLabel() == $0.content.title && $0.isAccessibilityEnabled() })
        let button = shell.rail.button(.account)
        #expect(button.accessibilityRole() == .menuButton && button.accessibilityLabel() == "Account", "the rail's avatar is not a menu button named Account")
        let keys = try #require(shell.window.firstResponder as? PickerKeys)
        #expect(keys.isAccessibilityElement() && keys.accessibilityRole() == .menu && keys.accessibilityLabel() == "Account")
        #expect((keys.accessibilityChildren() as? [NSView])?.count == view.rows.count, "the menu's children are not its items")
        #expect(view.rows.allSatisfy { !$0.isAccessibilitySelected() } && keys.accessibilityFocusedUIElement as? PickerKeys === keys, "opened by the pointer, something is selected")
        try Self.press(Self.down, in: shell)
        let account = try #require(view.rows.first { $0.content.title == "Account" })
        #expect(account.isAccessibilitySelected() && keys.accessibilityFocusedUIElement as? MenuRow === account, "the highlight is not the selected, focused element")
        try Self.press(Self.down, in: shell)
        let change = try #require(view.rows.first { $0.content.title == "Light" })
        #expect(!account.isAccessibilitySelected() && change.isAccessibilitySelected() && keys.accessibilityFocusedUIElement as? MenuRow === change)
        #expect(account.accessibilityPerformPress() && !shell.userMenu.isOpen && shell.section == .account)
    }

    /// The pointer and the keys are told apart by how the button was pressed, not by the app's last
    /// event: a press with no click (the keys, VoiceOver) opens it with the first item highlighted;
    /// a click, nothing (the drive's real clicks show it: `m-open-by-a-click`, and kit's keys).
    /// VoiceOver's press and Show Menu on the menu-button-role button open our menu and show no
    /// other window.
    @Test func howTheButtonWasPressedDecides() throws {
        let shell = try Self.shell()
        defer { shell.window.orderOut(nil) }
        let button = shell.rail.button(.account), view = shell.userMenu.picker.list
        #expect(!shell.rail.pressedByPointer, "no click is under way, yet the rail says the pointer pressed")
        let shown = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
        #expect(button.accessibilityPerformPress() && shell.userMenu.isOpen && Self.highlighted(view) != "nothing", "VoiceOver's press highlighted nothing")
        let opened = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber)).subtracting(shown)
        #expect(opened == [shell.userMenu.popover.panel.windowNumber], "VoiceOver's press showed windows \(opened), not only the menu's \(shell.userMenu.popover.panel.windowNumber)")
        shell.userMenu.close()
        #expect(button.accessibilityPerformShowMenu() && shell.userMenu.isOpen && Self.highlighted(view) != "nothing", "VoiceOver's Show Menu did not open the menu")
        shell.userMenu.close()
    }

    /// M1: the control plane's state is true as a check ends and as one starts, with the menu open:
    /// "Checking" while who is signed in is not yet known, out of reach once the check found it so
    /// (not reconnecting, still counted under way when it answered), reconnecting while a check asks
    /// again, then its answer; signed in, the menu names the control plane it asks.
    @Test func theControlPlanesStateIsTrueAsChecksStartAndEnd() async throws {
        let defaults = Support.defaults()
        defaults.set("http://127.0.0.1:7979", forKey: SignInMemory.addressKey)
        let transport = OutOfReach()
        let shell = try ShellApp(
            fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { _ in Signs(sheet: nil) }, connect: { _ in transport },
            vault: OneSession(fde: "uday"), defaults: defaults
        )
        Self.own(shell)
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let view = shell.userMenu.picker.list
        try Self.open(shell, shell.flow.menuContent)
        #expect(Self.rows(view) == ["Not signed in", "Sign in", "Light", "Dark", "System"], "signed out, the menu shows \(Self.rows(view))")
        let said = { "the menu \(shell.userMenu.isOpen ? "open" : "closed (its window gave up the keys)") says \(shell.userMenu.content.name), \(shell.userMenu.content.plane.map { "\($0)" } ?? "no state"); the account \(shell.flow.standing == nil ? "knows no one" : "knows uday"), \(shell.flow.checks) checks" }
        let check = Task { await shell.flow.refresh() }
        await transport.arrived(1, during: check)
        #expect(shell.userMenu.isOpen && Self.rows(view) == ["Checking", "Light", "Dark", "System", "Change server", "Sign out"], "during the first check \(said()): \(Self.rows(view))")
        transport.answer()
        await check.value
        #expect(shell.userMenu.isOpen && shell.userMenu.content.plane == .unreachable && Self.rows(view) == ["uday", "@uday", AccountFlowTests.plane.named, "Account", "Light", "Dark", "System", "Change server", "Sign out"], "the check ended: \(said()): \(Self.rows(view))")
        #expect(shell.userMenu.content == shell.flow.menuContent, "the menu and the account disagree: \(shell.userMenu.content) against \(shell.flow.menuContent)")
        let again = Task { await shell.flow.refresh() }
        await transport.arrived(2, during: again)
        #expect(shell.userMenu.isOpen && shell.userMenu.content.plane == .reconnecting, "asking again: \(said())")
        #expect(shell.userMenu.content == shell.flow.menuContent, "the menu and the account disagree asking again")
        transport.answer()
        await again.value
        #expect(shell.userMenu.isOpen && shell.userMenu.content.plane == .unreachable, "asked again: \(said())")
        shell.userMenu.close()
    }

    /// Minor 1: the keys go back to a field mid-edit with its selection as it was, not all of it
    /// selected; and to the shown pane's own, never the menu's catcher, when the view that held them
    /// has left the window (a tab closed, a rename ended).
    @Test func theKeysGoBackWhereTheyCan() throws {
        let shell = try Self.shell(signedIn: false)
        defer { shell.window.orderOut(nil) }
        shell.showWork()
        let field = shell.welcome.addressField.field
        field.stringValue = "sail.example.com"
        shell.window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor())
        editor.selectedRange = NSRange(location: 4, length: 0)
        try Self.open(shell)
        try Self.press(Self.escape, in: shell)
        let back = try #require(field.currentEditor(), "the field did not get the keys back")
        #expect(back.selectedRange == NSRange(location: 4, length: 0), "the field's selection came back as \(back.selectedRange)")
        let gone = NSTextField(string: "a name being renamed")
        shell.window.contentView?.addSubview(gone)
        shell.window.makeFirstResponder(gone)
        try Self.open(shell)
        gone.removeFromSuperview()
        try Self.press(Self.escape, in: shell)
        let now = KeyHolder.of(shell.window.firstResponder)
        #expect(!(shell.window.firstResponder is PickerKeys) && now === field, "the keys went to \(String(describing: shell.window.firstResponder)), not the welcome's field")
    }

    /// Minor 2: a press let go after the menu closed (Escape while the mouse was held) chooses
    /// nothing: Sign Out acts at once.
    @Test func aReleaseAfterTheMenuClosedChoosesNothing() throws {
        let shell = try Self.shell()
        defer { shell.window.orderOut(nil) }
        try Self.open(shell)
        let view = shell.userMenu.picker.list, section = shell.section
        let account = try #require(view.rows.first { $0.content.title == "Account" })
        let middle = NSPoint(x: account.bounds.midX, y: account.bounds.midY)
        account.mouseDown(with: try Self.mouse(.leftMouseDown, at: middle, in: account))
        try Self.press(Self.escape, in: shell)
        account.mouseUp(with: try Self.mouse(.leftMouseUp, at: middle, in: account))
        #expect(!shell.userMenu.isOpen && shell.section == section, "the release chose Account after the menu closed")
    }

    /// The rail's avatar is drawn open while its menu is, ringed; closed, it is not.
    @Test(arguments: [Look.light, .dark])
    func theButtonIsDrawnOpen(_ look: Look) throws {
        let shell = try Self.shell(look)
        defer { shell.window.orderOut(nil) }
        try Self.open(shell)
        #expect(shell.rail.menuOpen && shell.rail.account.held)
        shell.userMenu.close()
        #expect(!shell.rail.menuOpen && !shell.rail.account.held)
    }

    /// Open over the window, the menu adds no accent and no grey: its one mark is the avatar turned over to ink and, opened by the
    /// keys, the highlighted item on the neutral chosen tile; the window's count is the same as before plus those. A fill in the
    /// paper's tone in a control would be counted grey where it shows: in the dark look, whose paper is darker than its fields; in
    /// the light one the paper, the fields and the menu are one white, so such a fill draws nothing and counts nothing.
    @Test(arguments: [Look.light, .dark])
    func theMenuIsCalm(_ look: Look) throws {
        let shell = try Self.shell(look)
        defer { shell.window.orderOut(nil) }
        shell.window.displayIfNeeded()
        let before = CalmTests.Count(marks(in: shell.window))
        for (withKeys, highlighted) in [(false, 0), (true, 1)] {
            try Self.open(shell, withKeys: withKeys)
            let menu = CalmTests.Count(marks(in: shell.userMenu.picker.list)), whole = CalmTests.Count(marks(in: shell.window))
            let said = "\(withKeys ? "by the keys" : "by the pointer"): the menu \(menu); the window \(whole), before \(before)"
            #expect(menu.focus == 0 && menu.neutral == 0 && menu.error == 0 && menu.inverse == 1 && menu.chosen == highlighted, "\(said)")
            #expect(whole.focus == before.focus && whole.neutral == before.neutral && whole.inverse == before.inverse + 1 && whole.chosen == before.chosen + highlighted, "\(said)")
            shell.userMenu.close()
        }
        #expect(Tint(look.canvas) == look.field ? !look.isDark : look.isDark)
        #expect(look.marks(fill: Tint(look.canvas), area: 100, inControl: true) == (look.isDark ? [.neutralFill(100)] : []))
    }

    /// The menu's marks read from its own pixels at 2x: the highlighted item is on the neutral
    /// chosen fill, never turned over to ink; a row at rest shows the pop surface. The list draws no ground of its own: the
    /// popover's box is under it, so its surface is laid into the bitmap first. The window's colour space is the screen's, so a
    /// token is read back as it is drawn there: a swatch of it filled into a bitmap of the same view, read the same way.
    @Test(arguments: [Look.light, .dark])
    func theHighlightIsNeutralByPixels(_ look: Look) throws {
        let shell = try Self.shell(look)
        defer { shell.window.orderOut(nil) }
        try Self.open(shell, withKeys: true)
        let view = shell.userMenu.picker.list
        view.displayIfNeeded()
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        NSColor(Tint(look.surfacePop)).setFill()
        NSRect(origin: .zero, size: image.size).fill()
        NSGraphicsContext.restoreGraphicsState()
        view.cacheDisplay(in: view.bounds, to: image)
        let scale = Double(image.pixelsWide) / Double(view.bounds.width)
        func channels(_ drawn: NSColor?) -> [Double] {
            guard let drawn = drawn?.usingColorSpace(.sRGB) else { return [] }
            return [drawn.redComponent, drawn.greenComponent, drawn.blueComponent].map { Double($0) * 255 }
        }
        func colour(_ point: NSPoint) -> [Double] {
            channels(image.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)))
        }
        func near(_ drawn: [Double], _ rgb: RGB, under fill: Tint? = nil) -> Bool {
            guard let swatch = view.bitmapImageRepForCachingDisplay(in: NSRect(x: 0, y: 0, width: 4, height: 4)), let context = NSGraphicsContext(bitmapImageRep: swatch) else { return false }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            NSColor(Tint(rgb)).setFill()
            NSRect(x: 0, y: 0, width: 4, height: 4).fill()
            if let fill {
                NSColor(fill).setFill()
                NSBezierPath(rect: NSRect(x: 0, y: 0, width: 4, height: 4)).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            let reference = channels(swatch.colorAt(x: 1, y: 1))
            return drawn.count == 3 && reference.count == 3 && zip(drawn, reference).allSatisfy { abs($0 - $1) <= 3 }
        }
        let highlighted = try #require(view.highlighted.flatMap { view.rows.indices.contains($0) ? view.rows[$0] : nil })
        let corner = view.convert(NSPoint(x: highlighted.bounds.maxX - 4, y: highlighted.bounds.midY), from: highlighted)
        #expect(near(colour(corner), look.surfacePop, under: look.fillChosen) && !near(colour(corner), look.surfacePop) && !near(colour(corner), look.inverse), "the highlighted \(highlighted.content.title) is \(colour(corner)) at \(corner)")
        let rest = try #require(view.rows.last), paper = view.convert(NSPoint(x: 3, y: rest.bounds.midY), from: rest)
        #expect(near(colour(paper), look.surfacePop), "the menu's ground is \(colour(paper))")
    }

    /// Nothing the menu shows is out of reach, with the longest handle, signed out, and in either
    /// direction: no label cut without an ellipsis, none over another.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func nothingInTheMenuIsOutOfReach(_ direction: NSUserInterfaceLayoutDirection) throws {
        let shell = try Self.shell()
        defer { shell.window.orderOut(nil) }
        shell.rail.button(.account).userInterfaceLayoutDirection = direction
        var faults: [String] = []
        for content in [Self.uday, Self.long, .signedOut] {
            try Self.open(shell, content, withKeys: true)
            faults += FilesReach.outOfReach(in: shell.userMenu.picker.list).map { "\(content.name.prefix(12)): \($0)" }
            shell.userMenu.close()
        }
        #expect(faults.isEmpty, "\(faults.count) faults: \(faults.joined(separator: "\n"))")
    }

    /// Account, Change Server and Sign Out start where the avatar does, and a row's key ends as far in from the trailing edge as
    /// the avatar is from the leading one, in either direction: one inset (``MenuMeasure/edge``), by the frames laid and not by two
    /// numbers.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func theRowsStandOnTheHeadsLines(_ direction: NSUserInterfaceLayoutDirection) throws {
        let shell = try Self.shell()
        defer { shell.window.orderOut(nil) }
        shell.rail.button(.account).userInterfaceLayoutDirection = direction
        try Self.open(shell)
        let view = shell.userMenu.picker.list, width = Double(view.bounds.width), rightToLeft = direction == .rightToLeft
        view.layoutSubtreeIfNeeded()
        func inset(_ rect: NSRect, of from: NSView, trailing: Bool) -> Double {
            let box = from.convert(rect, to: view)
            return trailing != rightToLeft ? width - Double(box.maxX) : Double(box.minX)
        }
        let identity = shell.userMenu.identity
        let avatar = inset(identity.avatarDisc, of: identity, trailing: false)
        try #require(view.rows.map(\.content.title) == ["Account", "Light", "Dark", "System", "Change server", "Sign out"], "the rows are \(view.rows.map(\.content.title))")
        for row in view.rows where row.content.current == nil {
            let words = inset(row.bounds, of: row, trailing: false) + row.wordsLeading
            #expect(near(words, avatar), "\(row.content.title) starts \(words) pt in, the avatar \(avatar) pt in")
        }
        let keyed = try #require(view.rows.first { $0.capBox != nil }, "no row shows a key"), cap = try #require(keyed.capBox)
        let key = inset(cap, of: keyed, trailing: true)
        #expect(near(key, avatar), "\(keyed.content.title)'s key ends \(key) pt in, the avatar starts \(avatar) pt in")
    }

    /// Right to left the menu is mirrored: the avatar and the name at its right, the name set right.
    @Test func rightToLeftTheMenuIsMirrored() throws {
        let shell = try Self.shell()
        defer { shell.window.orderOut(nil) }
        shell.rail.button(.account).userInterfaceLayoutDirection = .rightToLeft
        try Self.open(shell, withKeys: true)
        let view = shell.userMenu.picker.list, width = Double(view.bounds.width)
        let name = try #require(Support.found(NSTextField.self, in: view).first { $0.stringValue == "Uday Chandra" })
        #expect(near(shell.userMenu.identity.avatarDisc.maxX, width - MenuRow.leading) && near(name.frame.maxX, width - MenuRow.leading - Look.avatarSide - 10) && name.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil).map { ($0 as? NSParagraphStyle)?.alignment == .right } == true, "the disc is at \(shell.userMenu.identity.avatarDisc), the name at \(name.frame)")
    }
}

/// A control plane that does not answer: each request waits until answered, then fails as the
/// network does, counting the checks of who is signed in asked (not the lists a sign-in starts).
final class OutOfReach: Transport, Sendable {
    private let state = Mutex<(asked: Int, gates: [Gate], arrivals: [Int: Gate])>((0, [], [:]))

    var asked: Int {
        state.withLock { $0.asked }
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        let gate = Gate()
        let arrival = state.withLock { state -> Gate? in
            state.gates.append(gate)
            guard request.route.contains("whoami") else { return nil }
            state.asked += 1
            return state.arrivals[state.asked, default: Gate()]
        }
        arrival?.open()
        await gate.wait()
        throw .unreachable("The network connection was lost.")
    }

    /// Returns once the `count`th check has asked, or once `check`, which should ask it, ended
    /// without asking.
    func arrived(_ count: Int, during check: Task<Void, Never>) async {
        let arrival = state.withLock { state -> Gate in
            let gate = state.arrivals[count] ?? Gate()
            state.arrivals[count] = gate
            if state.asked >= count { gate.open() }
            return gate
        }
        await arrival.wait(during: check)
    }

    func open(_: HTTPRequest) async throws(SailError) -> HTTPStream {
        throw .unreachable("The network connection was lost.")
    }

    /// Every request waiting is answered: out of reach.
    func answer() {
        state.withLock { $0.gates }.forEach { $0.open() }
    }
}
