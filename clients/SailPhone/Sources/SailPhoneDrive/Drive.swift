import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
import SailPhoneShell
import SailTouch
import UIKit

/// The phone's drive: the app's own shell in the simulator, against the kit's recorded control
/// plane and a scripted passkey. Each step acts as a person does (a tap is the window's own hit
/// test at the control's centre, then the control's action; typing is the field's own edit), checks
/// what the screen says, and leaves the frame in the look the simulator is in. It prints a line a
/// step and the count.
@MainActor
final class Drive {
    static let passkey = ScriptedPasskey()
    static let phone = Device.iPhone(.faceID)

    private let window: UIWindow
    private var shell: PhoneShell
    private var steps = 0, failed = 0
    private let frames: URL

    init(_ window: UIWindow) {
        self.window = window
        shell = Self.made
        frames = URL.documentsDirectory.appending(path: "frames")
    }

    private static var made: PhoneShell!
    /// What the shell made last keeps its session and its memory in.
    private static var vault = MemoryVault(), defaults = UserDefaults.standard

    /// The shell a launch starts with: no one signed in, nothing remembered.
    static func shell(_ window: UIWindow) throws -> PhoneShell {
        UIView.setAnimationsEnabled(false)
        made = try fresh(window)
        return made
    }

    /// A shell on `window` that holds a session when `signedIn`, on a device that remembers nothing
    /// unless it is `again` the device of the shell before.
    static func fresh(_ window: UIWindow, signedIn: Bool = false, again: Bool = false) throws -> PhoneShell {
        let name = "sail.drive.\(UUID().uuidString)"
        guard let defaults = again ? defaults : UserDefaults(suiteName: name) else { throw LookError.missing("no defaults named \(name)") }
        let vault = MemoryVault(), plane = try ControlPlane(address: Planes.good)
        (Self.vault, Self.defaults) = (vault, defaults)
        if signedIn {
            _ = vault.holding(PasskeySession(sessionToken: "sess_golden14", fde: "uday", expiresAt: .distantFuture), at: plane)
            SignInMemory(defaults).reached(plane)
        }
        passkey.fail(nil)
        let account = Account(authenticator: passkey, vault: vault, on: phone, connect: try Planes.connect())
        return PhoneShell(window: window, account: account, defaults: defaults, on: phone, type: try PhoneApp.type())
    }

    func run() async {
        try? FileManager.default.removeItem(at: frames)
        do {
            try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
            try await kitSheet()
            try await firstRun()
            try await signedIn()
        } catch {
            check("the drive ran to its end", false, "\(error)")
        }
        print("drive: \(steps) steps, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }

    private func kitSheet() async throws {
        window.rootViewController = KitSheet(type: try PhoneApp.type())
        await settle()
        try await shot("kit-sheet")
        check("every control on the sheet is at least a finger tall", KitSheet.controls(in: window).allSatisfy { $0.bounds.height >= Look.touchTarget }, "\(KitSheet.controls(in: window).map(\.bounds.height))")
    }

    private func firstRun() async throws {
        try restart()
        var screen = try first()
        check("first run opens on Welcome", screen.text.first == "Welcome to Sail", "\(screen.text)")
        try await shot("first-run-welcome")

        type("not an address", in: screen.address)
        tap(screen.primary)
        await acted()
        check("a wrong address is said with what to do", screen.address.refusal.first == "That is not a control plane address." && screen.address.refusal.count == 2 && !screen.primary.busy, "\(screen.address.refusal)")
        try await shot("first-run-wrong-address")

        type(Planes.down, in: screen.address)
        tap(screen.primary)
        check("Continue says Connecting while it asks", screen.primary.title == "Connecting" && screen.primary.busy, screen.primary.title)
        await acted()
        check("an unreachable control plane is said with what to do and nothing spins", screen.address.refusal.first?.hasPrefix("Sail cannot reach") == true && screen.address.refusal.count == 2 && !screen.primary.busy, "\(screen.address.refusal)")
        try await shot("first-run-unreachable")

        type(Planes.good, in: screen.address)
        tap(screen.primary)
        await acted()
        check("a good address asks for the ticket", screen.text.first == "Enroll this iPhone", "\(screen.text)")
        try await shot("first-run-enroll")

        Self.passkey.fail(.cancelled)
        type("AAAA-BBBB-CCCC", in: screen.ticket)
        tap(screen.primary)
        await acted()
        check("the ticket leaves its field as it is read", (screen.ticket.input.text ?? "").isEmpty, screen.ticket.input.text ?? "")
        check("a cancelled passkey is said under the field, as no refusal", screen.ticket.help == "Nothing changed. Paste the ticket again to create your passkey." && screen.ticket.refusal.isEmpty, screen.ticket.help)
        try await shot("first-run-ticket-refused")

        if let link = screen.link { tap(link) } else { check("Enroll offers Sign In with Passkey", false, "no link") }
        await acted()
        check("a cancelled sheet leaves Welcome back with its sign-in to press", screen.text.first == "Welcome back" && !screen.primary.busy, "\(screen.text)")
        check("no field holds the keys on Welcome back, which has none", !screen.address.input.isFirstResponder && !screen.ticket.input.isFirstResponder, "")
        await until("the keyboard is down on Welcome back: its foot stands on the screen's own") { screen.view.keyboardLayoutGuide.layoutFrame.minY >= screen.view.bounds.maxY - screen.view.safeAreaInsets.bottom - Look.hairline }
        let laid = try places(screen)
        try await shot("first-run-welcome-back")

        Self.passkey.fail(.failed("The operation couldn’t be completed. (1004)"))
        tap(screen.primary)
        await acted()
        check("a refused passkey is said over the primary", screen.text.contains("iOS did not finish the passkey request."), "\(screen.text)")
        try await shot("first-run-passkey-refused")

        Self.passkey.fail(nil)
        tap(screen.primary)
        await acted()
        await listed()
        check("a passkey lands on Workspaces", shell.workspaces?.text.contains("harbor") == true && shell.firstRun == nil, "\(shell.workspaces?.text ?? [])")
        try await shot("workspaces-after-sign-in")
        screen = try await signOut()
        check("Sign Out returns to first run, on Welcome back", screen.text.first?.hasPrefix("Welcome back") == true, "\(screen.text)")
        let again = try places(screen), memory = SignInMemory(Self.defaults)
        check("Welcome back is laid out as it was before signing in", again == laid, "\(again) was \(laid)")
        check("the person's name stays for Welcome back", memory.plane.flatMap { memory.signIn(at: $0) }?.handle == "uday", "\(screen.text)")
        try await shot("signed-out")
    }

    private func signedIn() async throws {
        try restart(signedIn: true)
        check("a launch with a session goes straight to Workspaces", shell.workspaces != nil && shell.firstRun == nil, "")
        await shell.checking?.value
        await listed()
        guard let workspaces = shell.workspaces, let stack = workspaces.navigationController else { return check("Workspaces is shown", false, "") }
        check("the control plane heads the list over its projects", workspaces.text.first == workspaces.desk.model.person.named && workspaces.text.contains("harbor"), "\(workspaces.text)")
        try await shot("workspaces")

        guard let harbor = workspaces.list.groups.first?.rows.first(where: { $0.content.name == "harbor" }) else { return check("harbor is listed", false, "\(workspaces.text)") }
        tap(harbor)
        await until("harbor's workspaces are listed") { workspaces.list.groups.first?.rows.contains { $0.content.nested } == true }
        let rows = workspaces.list.groups.first?.rows ?? []
        check("a running workspace says nothing of its state", rows.first { $0.content.name == "dock" }?.content.end == nil, "\(workspaces.text)")
        check("a stopped workspace says Stopped", rows.first { $0.content.name == "pier" }?.content.end == "Stopped", "\(workspaces.text)")
        check("other people's workspaces are counted, not listed", workspaces.text.contains("Other people's · 1") && !workspaces.text.contains { $0.hasPrefix("quay") }, "\(workspaces.text)")
        try await shot("workspaces-project-open")

        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        await settle()
        check("the largest text size cuts no row's name", workspaces.list.groups.flatMap(\.rows).allSatisfy { !$0.cutsItsName }, "")
        try await shot("workspaces-largest-text")
        window.traitOverrides.preferredContentSizeCategory = .large
        await settle()

        guard let dock = workspaces.list.groups.first?.rows.first(where: { $0.content.name == "dock" }) else { return check("dock is listed", false, "\(workspaces.text)") }
        UIView.setAnimationsEnabled(true)
        tap(dock)
        await arrived(stack)
        UIView.setAnimationsEnabled(false)
        guard let page = stack.topViewController as? WorkspaceScreen else { return check("dock's page is pushed", false, "") }
        await page.asked?.value
        await settle()
        check("a workspace's page lists the person's live sessions", page.text.contains("Sessions") && page.text.contains("hi · Claude Code · Chat"), "\(page.text)")
        check("a session's row opens nothing", page.list.groups.flatMap(\.rows).allSatisfy { !$0.isEnabled }, "")
        let back = backControl(of: stack)
        check("a pushed screen's way back is in the bar, where a finger lands", back.map(shows) == true, tree(stack.navigationBar))
        check("the system's back swipe is on", stack.interactivePopGestureRecognizer?.isEnabled == true, "")
        try await shot("workspace")
        UIView.setAnimationsEnabled(true)
        back?.sendActions(for: .touchUpInside)
        await arrived(stack)
        UIView.setAnimationsEnabled(false)
        check("a tap on the way back returns to Workspaces", stack.topViewController === workspaces, tree(stack.navigationBar))
        if stack.topViewController !== workspaces {
            stack.popToRootViewController(animated: false)
            await settle()
        }
        try await account()
    }

    /// A launch after the last: the list as the person left it, then their account from the bar.
    private func account() async throws {
        try restart(signedIn: true, again: true)
        await shell.checking?.value
        await listed()
        guard let workspaces = shell.workspaces else { return check("Workspaces is shown", false, "") }
        await until("a project left open is open at the next launch, its workspaces listed") { workspaces.list.groups.first?.rows.contains { $0.content.nested } == true }
        guard let avatar = workspaces.avatar else { return check("the bar holds the person's initial", false, "") }
        let disc = avatar.drawn.size == CGSize(width: Look.avatarSide, height: Look.avatarSide), target = min(avatar.bounds.width, avatar.bounds.height) >= Look.touchTarget
        check("the bar's initial is the person's, on its disc under a finger's target", avatar.initial == "U" && disc && target, "\(avatar.initial) \(avatar.drawn) in \(avatar.bounds)")
        tap(avatar)
        await until("the account sheet is up") { self.shell.account?.viewIfLoaded?.window != nil }
        check("the account sheet says who is signed in and this iPhone", shell.account?.text.contains("This iPhone") == true, "\(shell.account?.text ?? [])")
        try await shot("account")
        _ = try await signOut()
        try await shot("signed-out-from-the-sheet")
    }

    private func restart(signedIn: Bool = false, again: Bool = false) throws {
        shell = try Self.fresh(window, signedIn: signedIn, again: again)
        shell.start()
    }

    private func first() throws -> FirstRunScreen {
        guard let screen = shell.firstRun else { throw LookError.missing("first run is not shown") }
        screen.loadViewIfNeeded()
        return screen
    }

    private func signOut() async throws -> FirstRunScreen {
        if shell.account == nil, let avatar = shell.workspaces?.avatar { tap(avatar) }
        await until("the account sheet is up") { self.shell.account?.viewIfLoaded?.window != nil }
        guard let sheet = shell.account else { throw LookError.missing("the account sheet is not shown") }
        tap(sheet.signOut)
        await until("first run is back with nothing over it") { self.shell.firstRun != nil && self.window.rootViewController?.presentedViewController == nil }
        let screen = try first()
        await settle()
        let centre = screen.primary.convert(CGPoint(x: screen.primary.bounds.midX, y: screen.primary.bounds.midY), to: window)
        let hit = window.hitTest(centre, with: nil)
        check("after Sign Out a finger reaches the primary", sequence(first: hit, next: { $0?.superview }).contains { $0 === screen.primary }, "it hit \(hit.map { "\(Swift.type(of: $0))" } ?? "nothing")")
        let listing = if case .loading = shell.desk.model.screen { false } else { true }
        check("after Sign Out no session, client or listing is left", shell.flow.standing == nil && !shell.flow.holdsASession() && Self.vault.sessions.isEmpty && shell.desk.client == nil && !listing && shell.workspaces == nil, "\(Self.vault.sessions.count) sessions, listing \(listing)")
        check("the control plane's address stays for the next sign-in", SignInMemory(Self.defaults).plane != nil, "\(String(describing: SignInMemory(Self.defaults).plane))")
        return screen
    }

    /// Where Welcome back's two links stand: one screen is laid out one way.
    private func places(_ screen: FirstRunScreen) throws -> [Int] {
        guard let change = screen.change, let link = screen.link else { throw LookError.missing("Welcome back shows no link") }
        window.layoutIfNeeded()
        return [change, link].flatMap { [$0.convert($0.bounds, to: window).minX, $0.convert($0.bounds, to: window).maxX] }.map { Int($0.rounded()) }
    }

    /// The bar's label that says `title`, where a person sees it.
    private func barTitle(_ title: String) -> UILabel? {
        guard let bar = (window.rootViewController as? UINavigationController)?.navigationBar else { return nil }
        return Self.all(UILabel.self, in: bar).first { $0.text == title && shows($0) }
    }

    /// The control a finger lands on where a bar's way back stands.
    private func backControl(of stack: UINavigationController) -> UIControl? {
        window.layoutIfNeeded()
        let bar = stack.navigationBar, leading = bar.effectiveUserInterfaceLayoutDirection == .leftToRight
        let reach = Look.Space.l + Look.touchTarget / 2
        let point = bar.convert(CGPoint(x: leading ? bar.bounds.minX + reach : bar.bounds.maxX - reach, y: bar.bounds.midY), to: window)
        return sequence(first: window.hitTest(point, with: nil), next: { $0?.superview }).compactMap { $0 as? UIControl }.first
    }

    private func shows(_ view: UIView) -> Bool {
        sequence(first: view, next: { $0.superview }).allSatisfy { !$0.isHidden && $0.alpha > 0 } && view.window != nil
    }

    private static func all<Kind: UIView>(_: Kind.Type, in view: UIView) -> [Kind] {
        view.subviews.flatMap { [$0 as? Kind].compactMap { $0 } + all(Kind.self, in: $0) }
    }

    /// What is under `view`, a line each: said when a step that looks for something there fails.
    private func tree(_ view: UIView, depth: Int = 0) -> String {
        let said = (view as? UILabel)?.text.map { " “\($0)”" } ?? ""
        let line = String(repeating: " ", count: depth) + "\(Swift.type(of: view)) \(view.frame.integral) alpha \(view.alpha)\(view.isHidden ? " hidden" : "")\(said)"
        return ([line] + view.subviews.map { tree($0, depth: depth + 1) }).joined(separator: "\n")
    }

    /// A push or a pop under way has ended: told by the transition itself, never by the clock.
    private func arrived(_ stack: UINavigationController) async {
        await settle()
        if let moving = stack.transitionCoordinator {
            await withCheckedContinuation { done in
                if !moving.animate(alongsideTransition: nil, completion: { _ in done.resume() }) { done.resume() }
            }
        }
        await settle()
    }

    /// A tap where a finger lands: the window's own hit test at the control's centre must find the
    /// control, enabled, before its action is sent.
    private func tap(_ control: UIControl) {
        window.layoutIfNeeded()
        let centre = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        let hit = window.hitTest(centre, with: nil)
        let found = sequence(first: hit, next: { $0?.superview }).contains { $0 === control }
        check("a tap at \(Int(centre.x)), \(Int(centre.y)) lands on \(Swift.type(of: control))", found && control.isEnabled, "it hit \(hit.map { "\(Swift.type(of: $0))" } ?? "nothing")")
        if found, control.isEnabled { control.sendActions(for: .touchUpInside) }
    }

    private func type(_ text: String, in field: TouchField) {
        field.input.text = text
        field.input.sendActions(for: .editingChanged)
    }

    /// The person's action under way has ended, and the screen has drawn it.
    private func acted() async {
        await shell.flow.underWay?.value
        await settle()
    }

    private func listed() async {
        await shell.desk.projectsAsked?.value
        await settle()
    }

    /// The main queue has run what was waiting on it, the screen has drawn two frames, and the
    /// window is laid out. The frames are the screen's own, not a time: UIKit carries a change of
    /// text size into a bar on the screen's next update, which hops of the main queue never reach.
    private func settle() async {
        for _ in 0 ..< 3 { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
        for _ in 0 ..< 2 { await ScreenFrame().next() }
        window.layoutIfNeeded()
    }

    /// Waits, a turn of the main queue at a time and never by the clock, until `holds`; the step
    /// fails when it still does not after `Self.turns` turns.
    private func until(_ what: String, _ holds: () -> Bool) async {
        var turns = 0
        while !holds(), turns < Self.turns {
            await settle()
            turns += 1
        }
        check(what, holds(), "not after \(turns) turns of the main queue")
    }

    private static let turns = 2000

    private func check(_ what: String, _ passed: Bool, _ found: String) {
        steps += 1
        if !passed { failed += 1 }
        print("drive: \(passed ? "ok" : "FAILED") \(what)\(passed ? "" : ": \(found)")")
    }

    /// The window as it stands, as a frame named for the look the simulator is in: `ci/drive` runs
    /// the drive once in each, set as a person sets it, in the system. (A look forced on the window
    /// alone never reached what the system hosts in a bar: its title, its way back and the avatar
    /// kept the look before, and a frame of it showed what no phone does.) Each frame is of a
    /// screen laid out one way, with its bar in the look it shows.
    private func shot(_ name: String) async throws {
        await settle()
        let style = window.traitCollection.userInterfaceStyle, word = style == .dark ? "dark" : "light", look = style == .dark ? Look.dark : Look.light
        let title = (window.rootViewController as? UINavigationController)?.topViewController?.title
        let label = title.flatMap(barTitle), worn = ([label, shell.workspaces?.avatar] as [UIView?]).compactMap { $0 }.filter(shows)
        check("the bar wears the \(word) look in \(name)", worn.allSatisfy { $0.traitCollection.userInterfaceStyle == style }, "\(worn.map { "\(Swift.type(of: $0)) style \($0.traitCollection.userInterfaceStyle.rawValue)" })")
        if let label {
            let ink = (label.attributedText?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor ?? label.textColor).resolvedColor(with: label.traitCollection)
            check("the bar's title is the \(word) look's ink in \(name)", Self.rgb(ink) == Self.rgb(UIColor(look.text)), "\(Self.rgb(ink))")
        }
        let unsure = Self.all(UIView.self, in: window).filter { ours($0) && $0.hasAmbiguousLayout }
        check("\(name) is laid out one way", unsure.isEmpty, unsure.map { "\(Swift.type(of: $0)) \($0.frame.integral)" }.joined(separator: ", "))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        guard let png = image.pngData() else { throw LookError.missing("no frame of \(name)") }
        try png.write(to: frames.appending(path: String(format: "%02d-%@-%@.png", shots, name, word)))
        shots += 1
    }

    /// A view the app laid out and a person sees: under a screen's own view, and under no bar,
    /// refresh control or other view the system lays out for itself.
    private func ours(_ view: UIView) -> Bool {
        let above = Array(sequence(first: view, next: { $0.superview }))
        let system = above.contains { $0 is UINavigationBar || $0 is UIRefreshControl || String(describing: Swift.type(of: $0)).hasPrefix("_") } || above.dropFirst().contains { $0 is UITextField }
        return !system && above.allSatisfy { !$0.isHidden } && above.contains { $0 is TouchList || $0 is UIStackView || $0 is UIControl }
    }

    private static func rgb(_ colour: UIColor) -> [Int] {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        colour.getRed(&red, green: &green, blue: &blue, alpha: nil)
        return [red, green, blue].map { Int(($0 * 255).rounded()) }
    }

    private var shots = 1
}

/// The screen's next frame, awaited once.
@MainActor
private final class ScreenFrame: NSObject {
    private var drawn: CheckedContinuation<Void, Never>?

    func next() async {
        await withCheckedContinuation { drawn in
            self.drawn = drawn
            CADisplayLink(target: self, selector: #selector(tick)).add(to: .main, forMode: .common)
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        link.invalidate()
        drawn?.resume()
        drawn = nil
    }
}
