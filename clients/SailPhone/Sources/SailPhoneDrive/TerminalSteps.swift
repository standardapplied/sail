import SailKitTestSupport
import SailPhoneShell
import SailRenderer
import SailSurface
import SailTerminal
import SailTerminalWire
import SailTouch
import SailVT
import SailWorkbench
import UIKit

/// The drive's steps on a terminal: dock's listed terminal opened from Sessions against a runner's
/// door the kit plays, what it prints drawn, typed into (``Drive/typed(_:by:)``), the history
/// under a finger, the phone turned on its side, the app behind and in front again, the link cut
/// and mended, the session's end, and the person signed out with a terminal in front.
extension Drive {
    /// A build's last lines and the prompt after them, in the colours a shell gives them.
    private static let build = [
        "\u{1B}[32mdev@harbor-dock\u{1B}[0m:\u{1B}[36m~/harbor\u{1B}[0m$ ./gradlew test", "> Task :compileKotlin", "> Task :test",
        "BerthTest > sizes \u{1B}[32mPASSED\u{1B}[0m", "PierTest > piers \u{1B}[32mPASSED\u{1B}[0m", "TideTest > rounding \u{1B}[31mFAILED\u{1B}[0m", "",
        "\u{1B}[1mBUILD SUCCESSFUL\u{1B}[0m in 14s", "6 actionable tasks: 2 executed, 4 up-to-date", "\u{1B}[32mdev@harbor-dock\u{1B}[0m:\u{1B}[36m~/harbor\u{1B}[0m$ git sta",
    ].joined(separator: "\r\n")
    private static let history = 200

    func terminal() async throws {
        let door = try await Planes.door()
        check("the runner holds dock's terminal", door.sessions == [Planes.terminal], "\(door.sessions)")
        Self.door = door
        defer { Self.door = nil }
        guard let (screen, sessions, stack) = try await opened(by: door, tapped: 2) else { return }
        try await drawn(screen, by: door)
        try await typed(screen, by: door)
        try await watched(screen, by: door)
        try await scrolled(screen, by: door)
        try await turned(screen, by: door)
        await behindAndBack(screen, by: door)
        await cut(screen, by: door)
        try await ended(screen, by: door, on: stack)
        try await gone(from: sessions, on: stack)
        try await newSessionOverATerminal()
        try await signedOut()
    }

    /// New Session asked from a terminal that holds the keys, the keyboard up: the sheet rises
    /// and the runner hears no size for it; Start pressed twice, the runner hears one create,
    /// naming the harness, and its terminal takes the place in front. On its side the sheet
    /// still shows its primary, and Open Shell there is a create with no agent.
    private func newSessionOverATerminal() async throws {
        let door = try await Planes.door()
        Self.door = door
        defer { Self.door = nil }
        guard let (screen, _, stack) = try await opened(by: door) else { return }
        let view = screen.terminal
        tapTerminal(view)
        await until("tapped, its cells end on the keyboard and the runner is told so") {
            view.isFirstResponder && abs(view.frame.maxY - screen.view.keyboardLayoutGuide.layoutFrame.minY) < 0.5 && door.resizes(of: Planes.terminal).last == view.grid.map(Self.gridSize)
        }
        await settle()
        let told = door.resizes(of: Planes.terminal).count, grid = view.grid, creates = door.createsReceived
        guard let sheet = await newSession(over: screen) else { return }
        check("New Session is a sheet that says when it has gone", (sheet as UIViewController) is any PartingSheet, "")
        check("over a terminal with the keyboard up, the runner hears no size for it", door.resizes(of: Planes.terminal).count == told && view.grid == grid, "\(door.resizes(of: Planes.terminal).dropFirst(told))")
        check("it rises as tall as what it says: every word of it is above its primary", sheet.height > 0 && sheet.list.contentSize.height <= sheet.list.bounds.height + 1, "\(sheet.list.contentSize.height) in \(sheet.list.bounds.height)")
        try await shot("new-session-over-terminal")
        guard case let .offered(panel) = sheet.content, case let .harness(harness) = panel.chosen else { return check("it offers a harness", false, "\(sheet.text)") }
        let start = sheet.primary
        tap(start)
        start.sendActions(for: .touchUpInside)
        await until("Start opens the harness's terminal in the first one's place, attached") {
            (stack.topViewController as? TerminalScreen).map { $0 !== screen && $0.link?.state.phase == .attached } == true && stack.presentedViewController == nil
        }
        guard let begun = stack.topViewController as? TerminalScreen, begun !== screen else { return }
        await settle()
        check("pressed twice, the runner heard one create", door.createsReceived == creates + 1, "\(door.createsReceived - creates) creates")
        check("and it names the harness chosen, in its mode", door.create(of: begun.session)?.agent.harness == harness && door.create(of: begun.session)?.agent.signIn == false, "\(String(describing: door.create(of: begun.session)?.agent))")

        window.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        await until("the window turns with the phone") { self.window.bounds.width > self.window.bounds.height }
        await settle()
        guard let wide = await newSession(over: begun) else { return }
        check("on its side its primary is still on the screen", wide.primary.convert(wide.primary.bounds, to: window).maxY <= window.bounds.maxY && !wide.primary.isHidden, "\(wide.primary.convert(wide.primary.bounds, to: window)) in \(window.bounds)")
        try await shot("new-session-landscape")
        if let plain = wide.list.groups.first(where: { !$0.rows.isEmpty })?.rows.last { tap(plain) }
        await settle()
        check("the Shell chosen, the primary opens it", wide.primary.title == NewSessionWords.openShell, "\(wide.text)")
        tap(wide.primary)
        await until("Open Shell opens a shell in its place, attached") {
            (stack.topViewController as? TerminalScreen).map { $0 !== begun && $0.title == NewSessionWords.shell && $0.link?.state.phase == .attached } == true
        }
        if let shell = stack.topViewController as? TerminalScreen {
            check("the runner heard one more create, with no agent", door.createsReceived == creates + 2 && door.create(of: shell.session)?.agent == SessionAgent.none, "\(door.createsReceived - creates) creates")
        }
        window.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        await until("upright again") { self.window.bounds.width < self.window.bounds.height }
        await settle()
    }

    /// New Session asked from `screen`'s title: the workspace's sessions, then its New Session row.
    private func newSession(over screen: TerminalScreen) async -> NewSessionSheet? {
        tap(screen.heading)
        await until("the title opens the workspace's sessions") { self.shell.switcher?.viewIfLoaded?.window != nil }
        guard let row = shell.switcher?.list.groups.last?.rows.first(where: { $0.content.name == NewSessionWords.newSession }) else {
            check("the sessions sheet ends in New Session", false, "\(shell.switcher?.text ?? [])")
            return nil
        }
        tap(row)
        await until("New Session rises over the terminal") { self.shell.newSession?.viewIfLoaded?.window != nil }
        await settle()
        return shell.newSession
    }

    /// Dock's terminal opened by its row on Sessions, the row tapped `tapped` times before its
    /// terminal covers it, and attached: once, however often it was tapped.
    private func opened(by door: FakeRunnerDoor, tapped: Int = 1) async throws -> (TerminalScreen, SessionsScreen, UINavigationController)? {
        try restart(signedIn: true)
        await shell.checking?.value
        guard let tabs, let sessions = shell.sessions, let stack = sessions.navigationController else {
            check("Sessions is a tab", false, "")
            return nil
        }
        tabs.selectedIndex = 1
        sessions.loadViewIfNeeded()
        await shell.sessionsDesk.asked?.value
        await settle()
        guard let row = sessions.list.groups.last?.rows.first else {
            check("a terminal is listed", false, "\(sessions.text)")
            return nil
        }
        let attaches = door.attaches(to: Planes.terminal)
        tap(row)
        for _ in 1 ..< tapped { row.sendActions(for: .touchUpInside) }
        await arrived(stack)
        guard let screen = stack.topViewController as? TerminalScreen else {
            check("a terminal's row opens its terminal", false, "\(Swift.type(of: stack.topViewController))")
            return nil
        }
        await until("the terminal attaches, and then says nothing over its cells") { screen.link?.state.phase == .attached && screen.banner.said == nil }
        await settle()
        let terminals = stack.viewControllers.filter { $0 is TerminalScreen }.count
        check("its row tapped \(tapped) times opened one terminal, attached once", terminals == 1 && door.attaches(to: Planes.terminal) == attaches + 1, "\(terminals) terminals, \(door.attaches(to: Planes.terminal) - attaches) attaches")
        check("inside a terminal the tab bar is away", !tabBarInSight, tree(tabs.tabBar))
        return (screen, sessions, stack)
    }

    private func drawn(_ screen: TerminalScreen, by door: FakeRunnerDoor) async throws {
        let view = screen.terminal
        door.print(Planes.terminal, Self.build)
        await until("what the session prints is drawn, every glyph") { view.visibleText.contains("BUILD SUCCESSFUL") && view.visibleText.contains("git sta") && view.isDrawnInFull }
        let safe = screen.view.safeAreaLayoutGuide.layoutFrame
        check("its cells fill the screen inside the safe area", view.frame == safe, "\(view.frame) in \(safe)")
        let cells = Self.cells(of: view)
        check("the grid is the whole cells of its font that fit", view.grid == cells && cells.columns >= 40, "\(String(describing: view.grid)) of \(cells)")
        check("the cells are on the screen as the window draws it", inked(view) > 0, "the window draws the terminal as one flat colour")
        try await shot("terminal")
    }

    /// The whole cells that fit `view`, worked out here and not by the view: its pixels, less the
    /// padding on both sides, divided by a cell's.
    private static func cells(of view: TerminalView) -> GridSize {
        let metrics = view.metrics
        let across = Int((Double(view.bounds.width) * metrics.scale).rounded()) - 2 * metrics.padding.width
        let down = Int((Double(view.bounds.height) * metrics.scale).rounded()) - 2 * metrics.padding.height
        return GridSize(columns: across / metrics.width, rows: down / metrics.height)
    }

    /// History under a finger: the finger's own scroll view moved as a drag moves it. What the
    /// session prints meanwhile moves nothing: it is there once the finger is back at the foot.
    private func scrolled(_ screen: TerminalScreen, by door: FakeRunnerDoor) async throws {
        let view = screen.terminal, back = (view.grid?.rows ?? 0) / 2, line = Double(view.metrics.height) / view.metrics.scale
        door.print(Planes.terminal, "\r\n" + (1 ... Self.history).map { "line \($0)" }.joined(separator: "\r\n"))
        await until("a long build's last line is drawn") { view.visibleText.contains("line \(Self.history)") }
        view.finger.contentOffset.y -= (Double(back) + 0.5) * line
        await until("a finger dragged down shows what scrolled away") { view.visibleText.contains("line \(Self.history - back)") && !view.visibleText.contains("line \(Self.history)") && view.isDrawnInFull }
        try await shot("terminal-scrolled-back")
        let held = view.visibleText, frames = view.framesDrawn
        door.print(Planes.terminal, "\r\nline \(Self.history + 1)")
        await until("a line printed meanwhile reaches the screen") { view.framesDrawn > frames && view.isDrawnInFull }
        check("and what is under the finger does not move", view.visibleText == held, "\(view.visibleText)")
        view.finger.contentOffset.y += (Double(back) + 2) * line
        await until("dragged up again past the line that came, it is back at the last line") { view.visibleText.contains("line \(Self.history + 1)") }
    }

    /// The phone on its side: the terminal turns with it, where no other screen does, and its grid
    /// with it, which the runner is told as one size and none on the way; upright again, the grid
    /// it had, told the same way.
    private func turned(_ screen: TerminalScreen, by door: FakeRunnerDoor) async throws {
        let view = screen.terminal, upright = view.grid
        check("a terminal in front may be held on its side", TerminalScreen.orientations(over: window) == .allButUpsideDown, "")
        var told = door.resizes(of: Planes.terminal).count
        window.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        await until("the window turns with the phone") { self.window.bounds.width > self.window.bounds.height }
        await until("on its side the grid is wider and shorter") { (view.grid?.columns ?? 0) > (upright?.columns ?? .max) && (view.grid?.rows ?? .max) < (upright?.rows ?? 0) }
        await until("and drawn so") { view.isDrawnInFull }
        check("on its side too the grid is the whole cells that fit", view.grid == Self.cells(of: view), "\(String(describing: view.grid)) of \(Self.cells(of: view))")
        await until("the runner is told the size on its side") { door.resizes(of: Planes.terminal).last == view.grid.map(Self.gridSize) }
        await settle()
        check("and no size on the way to it", Self.told(door, since: told) == [view.grid].compactMap { $0 }.map(Self.gridSize), "\(door.resizes(of: Planes.terminal).dropFirst(told))")
        try await shot("terminal-landscape")
        let onItsSide = view.grid
        tapTerminal(view)
        await until("on its side too the keyboard leaves rows above it") { view.isFirstResponder && (view.grid?.rows ?? .max) < (onItsSide?.rows ?? 0) && view.isDrawnInFull }
        await pictured("terminal-keyboard-landscape")
        if let hide = view.row?.hide { press(hide) }
        await until("the keyboard away, the grid on its side is back and told") { !view.isFirstResponder && view.grid == onItsSide && door.resizes(of: Planes.terminal).last == onItsSide.map(Self.gridSize) }
        await settle()
        told = door.resizes(of: Planes.terminal).count
        window.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        await until("upright again it has the grid it had") { self.window.bounds.width < self.window.bounds.height && view.grid == upright }
        await until("the runner is told the size it had") { door.resizes(of: Planes.terminal).last == upright.map(Self.gridSize) }
        await settle()
        check("and no size on the way back", Self.told(door, since: told) == [upright].compactMap { $0 }.map(Self.gridSize), "\(door.resizes(of: Planes.terminal).dropFirst(told))")
    }

    /// The app behind another and in front again, by the simulator itself: `ci/drive` reads the
    /// two lines this prints, opens Settings over the app at the first and the app again at the
    /// second. What the session prints while the app is behind reaches the screen and is not
    /// drawn; in front again it is, with no touch and no new output to ask for it.
    private func behindAndBack(_ screen: TerminalScreen, by door: FakeRunnerDoor) async {
        let view = screen.terminal, line = "written while the app was behind"
        print("drive: the app goes behind")
        fflush(stdout)
        await Behind().wait()
        let frames = view.framesDrawn
        door.print(Planes.terminal, "\r\n" + line)
        var hops = 0
        while view.isDrawnInFull, hops < Behind.hops {
            await withCheckedContinuation { landed in DispatchQueue.main.async { landed.resume() } }
            hops += 1
        }
        let seen = (reached: !view.isDrawnInFull, frames: view.framesDrawn - frames, text: view.visibleText)
        print("drive: the app is behind")
        fflush(stdout)
        await until("the simulator brings the app back in front") { UIApplication.shared.applicationState == .active }
        check("behind, what the session printed reached the screen and was not drawn", seen.reached && seen.frames == 0 && !seen.text.contains(line), "reached \(seen.reached), \(seen.frames) frames drawn")
        await until("in front again it is drawn, with no touch and no new output") { view.visibleText.contains(line) && view.isDrawnInFull }
    }

    /// The link cut at the runner, as a network that went away cuts it: said in one line with a
    /// way to try now; the network back, it attaches again, once, and the screen holds what it
    /// held, nothing twice.
    private func cut(_ screen: TerminalScreen, by door: FakeRunnerDoor) async {
        let view = screen.terminal, attaches = door.attaches(to: Planes.terminal), reconnecting = RunnerLine.reconnecting(to: screen.place.label ?? screen.place.names.name)
        let heard = view.onEvent
        var said: [(line: String?, offers: Bool)] = []
        view.onEvent = { event in
            heard(event)
            said.append((screen.banner.said, !screen.banner.button.isHidden))
        }
        defer { view.onEvent = heard }
        door.cut(Planes.terminal)
        await until("a cut link is said in one line over the cells, with Reconnect Now") { said.contains { $0.line == reconnecting && $0.offers } }
        check("the door holds no connection of the cut link", !door.attached(Planes.terminal), "")
        shell.reached()
        shell.activated()
        await until("the network back, it is attached again and says nothing") { screen.link?.state.phase == .attached && screen.banner.said == nil && door.attached(Planes.terminal) }
        await shell.checking?.value
        door.print(Planes.terminal, "\r\nline \(Self.history + 2)")
        await until("what the session prints next is drawn") { view.visibleText.contains("line \(Self.history + 2)") && view.isDrawnInFull }
        let lines = view.visibleText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        check("the screen holds what it held, nothing twice", lines.filter { $0 == "line \(Self.history)" }.count == 1 && lines.filter { $0 == "line \(Self.history + 2)" }.count == 1, "\(lines.suffix(6))")
        check("it attached again once, though the app came back and the network did", door.attaches(to: Planes.terminal) == attaches + 1, "\(door.attaches(to: Planes.terminal) - attaches) attaches")
    }

    private func ended(_ screen: TerminalScreen, by door: FakeRunnerDoor, on stack: UINavigationController) async throws {
        door.exit(Planes.terminal, saying: "the workspace stopped")
        await until("how it ended is said in one line") { screen.banner.said == "The workspace stopped." }
        check("an end offers nothing to press", screen.banner.button.isHidden, "")
        await settle()
        let cells = screen.terminal.convert(screen.terminal.bounds, to: screen.view), edge = CellMetrics.paddingPoints, safe = screen.view.safeAreaLayoutGuide.layoutFrame
        check("the line that stays has room of its own above the cells: it covers no row", abs(screen.banner.frame.minX - cells.minX - edge.x) < 0.5 && abs(screen.banner.frame.maxX - cells.maxX + edge.x) < 0.5 && abs(screen.banner.frame.minY - safe.minY - edge.y) < 0.5 && abs(cells.minY - screen.banner.frame.maxY - edge.y) < 0.5, "\(screen.banner.frame) and \(cells)")
        await until("what the session last printed is still on the screen under it") { screen.terminal.visibleText.contains("line \(Self.history + 2)") && screen.terminal.isDrawnInFull }
        let typed = door.typed(into: Planes.terminal)
        tapTerminal(screen.terminal)
        screen.terminal.insertText("ls\n")
        await settle()
        check("a session that ended takes no keys and raises no keyboard", !screen.terminal.isFirstResponder && door.typed(into: Planes.terminal) == typed, "")
        try await shot("terminal-ended")
        stack.popViewController(animated: false)
        await arrived(stack)
        check("away from the terminal the phone is held upright again", TerminalScreen.orientations(over: window) == .portrait, "")
        check("and the tab bar is back", tabBarInSight, "")
    }

    /// The terminal opened again once the runner holds it no longer: the ticket is refused, and the
    /// screen says why from the refusal and the workspace's listing, never a bare failure.
    private func gone(from sessions: SessionsScreen, on stack: UINavigationController) async throws {
        await shell.sessionsDesk.asked?.value
        await settle()
        guard let row = sessions.list.groups.last?.rows.first else { return check("the terminal is still listed", false, "\(sessions.text)") }
        tap(row)
        await arrived(stack)
        guard let screen = stack.topViewController as? TerminalScreen else { return check("its row opens it again", false, "") }
        await until("a refused ticket ends the wait") { if case .ended = screen.link?.state.phase { true } else { false } }
        await screen.asking?.value
        await settle()
        check("a terminal the runner no longer holds says so in words, and offers nothing", screen.banner.said.map { !$0.isEmpty && !$0.hasPrefix("Connecting") } == true && screen.banner.button.isHidden, "\(screen.banner.said ?? "nothing")")
        check("above its cells, covering none", screen.terminal.frame.minY >= screen.banner.frame.maxY, "\(screen.banner.frame) and \(screen.terminal.frame)")
        try await shot("terminal-gone")
        stack.popViewController(animated: false)
        await arrived(stack)
    }

    /// The person signed out while a terminal is in front, as the server ending their session
    /// does it: the window's root is swapped under the terminal, which is never popped, and its
    /// connection is closed all the same. The runner sees the phone leave and holds no socket of it.
    private func signedOut() async throws {
        let door = try await Planes.door()
        Self.door = door
        guard let (screen, _, _) = try await opened(by: door) else { return }
        let attaches = door.attaches(to: Planes.terminal)
        check("the door holds the phone's connection", door.attached(Planes.terminal), "")
        let refused = shell.flow.signOut()
        await until("signed out, first run is back") { self.shell.firstRun != nil && self.window.rootViewController === self.shell.firstRun }
        check("signing out was not refused", refused == nil, "\(String(describing: refused))")
        await until("the runner sees the phone leave: no connection of it stays") { !door.attached(Planes.terminal) }
        check("the terminal holds no session, and opens none again", screen.link == nil, "\(String(describing: screen.link?.state.phase))")
        await settle()
        check("nothing attached again after it", door.attaches(to: Planes.terminal) == attaches && !door.attached(Planes.terminal), "\(door.attaches(to: Planes.terminal) - attaches) attaches")
    }

    /// A tap on the terminal where a finger lands: the window's hit test at its middle must find
    /// the view the tap is read from, before the tap is told as its recogniser tells it.
    func tapTerminal(_ view: TerminalView) {
        window.layoutIfNeeded()
        let hit = window.hitTest(view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: window), with: nil)
        let found = hit === view.finger && view.finger.gestureRecognizers?.contains { $0 is UITapGestureRecognizer && $0.isEnabled } == true
        check("a tap in the middle of the terminal lands on what reads its taps", found, "it hit \(hit.map { "\(Swift.type(of: $0))" } ?? "nothing")")
        if found { view.perform(NSSelectorFromString("tapped")) }
    }

    /// A key of the row over the keyboard touched as `touch` says, where a finger lands: the hit
    /// test of the window the system hosts the row in must find the key.
    func press(_ key: UIControl, _ touch: UIControl.Event = .touchUpInside) {
        let host = key.window, hit = host?.hitTest(key.convert(CGPoint(x: key.bounds.midX, y: key.bounds.midY), to: host), with: nil)
        let found = sequence(first: hit, next: { $0?.superview }).contains { $0 === key }
        check("a touch lands on the row's key", found, "it hit \(hit.map { "\(Swift.type(of: $0))" } ?? "nothing") in \(host.map { "\(Swift.type(of: $0))" } ?? "no window")")
        if found { key.sendActions(for: touch) }
    }

    /// The screen as the simulator itself shows it, the system's keyboard and the row over it
    /// included, which no window of the app draws. Only a person looks at it, so it is asked for
    /// when a step failed or every frame is wanted: `ci/drive` reads the line this prints, takes
    /// the picture into the frames, and then leaves a file of the picture's name in the app's
    /// Documents, which is how the drive is told the picture was taken before it moves on.
    func pictured(_ name: String) async {
        await settle()
        guard Self.everyFrame || pictureOwed else {
            check("no frame of \(name): passing steps save none", true, "")
            return
        }
        pictureOwed = false
        let named = "\(name)-\(window.traitCollection.userInterfaceStyle == .dark ? "dark" : "light")"
        let taken = URL.documentsDirectory.appending(path: "pictured-\(named)").path
        print("drive: the screen \(named)")
        fflush(stdout)
        let waited = await waitFor(file: taken)
        check("the simulator took its picture of \(name)", FileManager.default.fileExists(atPath: taken), "not told after \(Int(waited.rounded())) s")
    }

    /// The seconds a file took to appear, polled a turn of the main queue at a time, never more
    /// than `Self.pictureWait`.
    private func waitFor(file path: String) async -> Double {
        let clock = ContinuousClock(), began = clock.now
        while !FileManager.default.fileExists(atPath: path), clock.now - began < Self.pictureWait { await settle() }
        return (clock.now - began) / .seconds(1)
    }

    /// The most the host may take for a picture. The first of a launch took over 29 s on a hosted
    /// runner (run 47973359145), so this is three times that, and under the 300 s `ci/drive` gives a whole run.
    private static let pictureWait = Duration.seconds(90)

    /// How many of the pixels the window draws where `view` stands differ from the first of them,
    /// which is its padding: none when the window draws it as one flat colour. Read from the PNG
    /// a frame is saved as, so the count is of what a frame shows.
    private func inked(_ view: UIView) -> Int {
        let frame = view.convert(view.bounds, to: window).integral, format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        guard let drawn = image.pngData().flatMap(RenderedImage.init(png:)) else { return 0 }
        let columns = Int(frame.minX) ..< min(Int(frame.maxX), drawn.width), rows = Int(frame.minY) ..< min(Int(frame.maxY), drawn.height)
        guard let left = columns.first, let top = rows.first else { return 0 }
        let ground = (top * drawn.width + left) * 4
        return rows.reduce(0) { count, y in
            count + columns.count { x in (0 ..< 3).contains { abs(Int(drawn.bgra[(y * drawn.width + x) * 4 + $0]) - Int(drawn.bgra[ground + $0])) > 24 } }
        }
    }
}

/// The app going behind another, awaited: told by the system, never by the clock.
@MainActor
private final class Behind: NSObject {
    /// A turn of the main queue for every hop of a screen change to it, many times over.
    static let hops = 200_000
    private var went: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { went in
            self.went = went
            NotificationCenter.default.addObserver(self, selector: #selector(gone), name: UIApplication.didEnterBackgroundNotification, object: nil)
        }
    }

    @objc private func gone() {
        NotificationCenter.default.removeObserver(self)
        went?.resume()
        went = nil
    }
}
