import AppKit
import Foundation
import SailLook
import SailShell
import SailTerminal
import SailTerminalWire

/// What the terminal shown showed, frame by frame, since a step began watching it (``Driver/paneWatch``): read on the main run
/// loop each time it is about to wait, after AppKit's turn and before Core Animation commits what it drew, so whatever a person
/// could see in a frame is read, however short it held. It keeps every banner offering to take the keyboard, and of each pane the
/// first frame its screen showed in after it had been seen concealed, and every text its screen showed.
@MainActor
final class PaneWatch {
    /// Each banner said with Take keyboard, in order, once per stretch it showed.
    private(set) var keyboardBanners: [String] = []
    /// The panes seen with their screen concealed, the text each first showed once shown, and every text a shown screen held.
    private(set) var concealed: Set<ObjectIdentifier> = []
    private(set) var firstShown: [ObjectIdentifier: String] = [:]
    private(set) var shownTexts: Set<String> = []
    private var lastBanner: String?
    private var observer: CFRunLoopObserver?

    init(_ pane: @escaping @MainActor () -> TerminalPane?) {
        let made = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.look(at: pane()) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), made, .commonModes)
        observer = made
    }

    func stop() {
        observer.map { CFRunLoopRemoveObserver(CFRunLoopGetMain(), $0, .commonModes) }
        observer = nil
    }

    private func look(at pane: TerminalPane?) {
        guard let pane, !pane.isHiddenOrHasHiddenAncestor, pane.window != nil else { return }
        let banner = pane.status.offers.contains(Keyboard.take) ? pane.status.says : nil
        if let banner, banner != lastBanner { keyboardBanners.append(banner) }
        lastBanner = banner
        let id = ObjectIdentifier(pane)
        guard pane.screenShown else {
            concealed.insert(id)
            return
        }
        let text = pane.terminal.visibleText
        if shownTexts.count < 500 { shownTexts.insert(text) }
        if concealed.contains(id), firstShown[id] == nil { firstShown[id] = text }
    }
}

/// The drive's steps on a terminal's life: a Cloud session that replays slowly at another size and redraws once its keyboard is
/// taken, a door that parks keyboards as the host does, a session's program exiting at the door, what the pane shown showed meanwhile
/// (``PaneWatch``), what it says, and whether a Cloud row says it is open elsewhere.
extension Driver {
    func performLifecycle(_ step: Step) async -> (Bool, String)? {
        if let held = step.doorReplaysSlowly, held.count >= 3, let columns = Int32(held[1]), let rows = Int32(held[2]) {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            let every = held.count > 3 ? Double(held[3]) ?? 0.15 : 0.15
            let after = held.count > 4 ? Double(held[4]) ?? 0 : 0
            if !door.sessions.contains(held[0]) { door.hold(held[0]) }
            door.size(held[0], TerminalSize(columns: columns, rows: rows))
            door.replayOnAttach(
                held[0], chunks: Self.oldFrame(columns: Int(columns), rows: Int(rows)), redraw: Self.redrawn,
                pace: { Thread.sleep(forTimeInterval: every) }, before: { Thread.sleep(forTimeInterval: after) }
            )
            return (true, "\(held[0]) held at \(columns)x\(rows), its next attach replaying an old full-screen frame in chunks \(every) s apart, its redraw \(after) s after its size")
        }
        if let parks = step.doorParksKeyboards {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            door.parksKeyboards = parks
            return (true, parks ? "the door parks keyboards as the host does" : "the door only records presence")
        }
        if let name = step.doorExits {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            door.exit(name, saying: "exited(0)")
            return (true, "\(name)'s program exited")
        }
        if let wanted = step.doorAttaches, wanted.count >= 2, let count = Int(wanted[1]), let left = wanted.count > 2 ? Int(wanted[2]) : 0 {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            let held = await waitUntil(step.seconds ?? 5) { door.attaches(to: wanted[0]) == count && door.left(wanted[0]) == left }
            return (held, "\(wanted[0]) attached \(door.attaches(to: wanted[0])) times at the door, left \(door.left(wanted[0])) times; \(count) attaches and \(left) left wanted")
        }
        if let name = step.doorCuts {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            door.cut(name)
            return (true, "\(name)'s connections cut")
        }
        if let name = step.doorRedraws {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            door.replayOnAttach(name, chunks: [], redraw: Self.redrawn)
            return (true, "\(name)'s next attach replays nothing and redraws at once")
        }
        if let names = step.doorHolds {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            names.forEach(door.hold)
            return (true, "the door holds \(names) live")
        }
        if let names = step.doorMark {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            for name in names { doorMarks[name] = (door.attaches(to: name), door.left(name)) }
            return (names.allSatisfy { door.attached($0) }, "noted \(names.map { "\($0): \(door.attaches(to: $0)) attaches, \(door.left($0)) left" }); each attached now wanted")
        }
        if let names = step.doorUnchanged {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            let now = names.map { ($0, door.attaches(to: $0), door.left($0)) }
            let same = now.allSatisfy { name, attaches, left in doorMarks[name].map { $0.attaches == attaches && $0.left == left } ?? false }
            return (same, "now \(now.map { "\($0.0): \($0.1) attaches, \($0.2) left" }); noted \(names.map { "\($0): \(doorMarks[$0].map { "\($0.attaches) attaches, \($0.left) left" } ?? "nothing")" })")
        }
        if let name = step.paneSession {
            let shown = { self.pane?.session?.state.session ?? "" }
            let holds = await waitUntil(step.seconds ?? 5) { shown() == name }
            return (holds, "the terminal shown holds \(shown().isEmpty ? "no session" : shown()); \(name) wanted")
        }
        if step.watchPane == true {
            paneWatch?.stop()
            paneWatch = PaneWatch { [weak self] in self?.pane }
            return (true, "watching the terminal shown")
        }
        if step.noKeyboardBanner == true {
            guard let paneWatch else { return (false, "no step began watching the terminal shown") }
            return (paneWatch.keyboardBanners.isEmpty, "banners offering \(Keyboard.take) shown: \(paneWatch.keyboardBanners)")
        }
        if let marks = step.firstShown, marks.count == 2 {
            guard let paneWatch else { return (false, "no step began watching the terminal shown") }
            let first = { self.pane.flatMap { paneWatch.firstShown[ObjectIdentifier($0)] } }
            let shown = await waitUntil(step.seconds ?? 10) { first()?.contains(marks[0]) == true }
            let leaked = paneWatch.shownTexts.filter { $0.contains(marks[1]) }
            let said = "its screen first showed \(first().map { $0.prefix(160).debugDescription } ?? "nothing after being concealed"); \(leaked.count) frames shown held \(marks[1])"
            return (shown && leaked.isEmpty, said)
        }
        if let wanted = step.paneSays {
            let said = { self.pane?.status.says ?? "" }
            let says = await waitUntil(step.seconds ?? 5) { said() == wanted }
            return (says, "the terminal shown says \(said().isEmpty ? "nothing" : said().debugDescription); \(wanted.isEmpty ? "nothing" : wanted.debugDescription) wanted")
        }
        if let wanted = step.paneLoader {
            let said = { self.pane.map { ($0.loaderSays, $0.loader.moving, $0.loader.movesAsItShould) } ?? ([], false, true) }
            let says = await waitUntil(step.seconds ?? 5) { said().0 == wanted && said().2 }
            return (says, "the terminal shown's loader says \(said().0), \(said().1 ? "moving" : "still"); \(wanted) wanted")
        }
        if let wanted = step.paneLoaderSaid {
            let said = { self.pane.map { ($0.loaderSays, $0.loader.moving, $0.loader.movesAsItShould) } ?? ([], false, true) }
            let says = await waitUntil(step.seconds ?? 5) { said().0.first == wanted && said().2 }
            return (says, "the terminal shown's loader says \(said().0), \(said().1 ? "moving" : "still"); first \(wanted.debugDescription) wanted")
        }
        if let name = step.doorHoldsAttaches {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            door.holdAttaches(name)
            return (true, "\(name)'s attaches held unanswered")
        }
        if let name = step.doorReleasesAttaches {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            door.releaseAttaches(name)
            return (true, "\(name)'s attaches answered")
        }
        if let wanted = step.paneLostWashed {
            let dimmed = { self.pane?.lostWashed == true }
            let held = await waitUntil(step.seconds ?? 5) { dimmed() == wanted }
            return (held, "the terminal shown is \(dimmed() ? "washed" : "not washed") with its ground; \(wanted ? "washed" : "not washed") wanted")
        }
        if step.fastAttachQuiet == true {
            guard let pane else { return (false, "no terminal shown") }
            let shown = await waitUntil(step.seconds ?? 10) { pane.revealedAfter != nil }
            let took = pane.revealedAfter.map { "its screen showed \(Int(($0 / .milliseconds(1)).rounded())) ms after it began" } ?? "its screen never showed"
            let quiet = !pane.loader.said || pane.revealedAfter.map { $0 >= .seconds(Look.Timing.skeletonDelay) } == true
            return (shown && quiet, "\(took); its loader \(pane.loader.said ? "said its line" : "said nothing")")
        }
        if let wanted = step.fileMenuClose {
            let said = { () -> String in
                guard let item = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).first(where: { $0.action == NSSelectorFromString("closeTab:") }) else {
                    return "no File ▸ Close"
                }
                let on = self.shell.validateMenuItem(item)
                return item.title + (on ? "" : " (off)")
            }
            let says = await waitUntil(step.seconds ?? 5) { said() == wanted }
            return (says, "File ▸ Close says \(said().debugDescription); \(wanted.debugDescription) wanted")
        }
        if let wanted = step.cloudElsewhere, wanted.count == 2 {
            let panel = shell.channels.terminalsPanel
            let row = { () -> TerminalsPanelModel.CloudRow? in
                guard case let .listed(groups) = panel.cloud else { return nil }
                return groups.flatMap(\.rows).first { $0.session == wanted[0] }
            }
            let says = await waitUntil(step.seconds ?? 5) { row().map { String($0.elsewhere) } == wanted[1] }
            return (says, "\(wanted[0])'s row \(row().map { $0.elsewhere ? "says Open elsewhere" : "says nothing of elsewhere" } ?? "is not listed"); elsewhere \(wanted[1]) wanted")
        }
        return nil
    }

    /// A full-screen program's frame as it was drawn at `columns` × `rows` on another device, in six chunks: the alternate screen
    /// cleared, then rows of `OLD-FRAME` across the whole width, each placed by its own cursor move.
    static func oldFrame(columns: Int, rows: Int) -> [[UInt8]] {
        let lines = (1 ... rows).map { row in "\u{1b}[\(row);1H" + String("OLD-FRAME \(row) ".padding(toLength: columns, withPad: "#", startingAt: 0)) }
        let per = (lines.count + 4) / 5
        return [Array("\u{1b}[?1049h\u{1b}[H\u{1b}[2J".utf8)] + stride(from: 0, to: lines.count, by: per).map { Array(lines[$0 ..< min($0 + per, lines.count)].joined().utf8) }
    }

    /// What the program draws once the keyboard's new holder gives it its size: the screen cleared and drawn again.
    static let redrawn = Array("\u{1b}[H\u{1b}[2J\u{1b}[1;1HREDRAWN at its own size\u{1b}[2;1H$ ".utf8)
}
