import AppKit
import Foundation
import SailDesign
import SailPanels
import SailShell
import SailTerminal
import SailTerminalView
import SailTerminalWire
import SailVT
import Synchronization

/// The drive's steps on the Terminals place, this Mac's terminals on this Mac's host: what its side panel lists and what it says in
/// a terminal's place, a session kept and found live or ended at the host, every live session a terminal's, a program running in the
/// one chosen, its cursor's blink; and another copy of Sail's host that `ci/drive` staged before the launch, what the app did with
/// it, and a process ended as a person quitting it ends it. Keys are `press` steps through the app's `sendEvent`, so ⌘T and ⌘W reach
/// the menu as a person's do.
extension Driver {
    /// The session of this Mac's terminal whose row is titled `title`.
    private func macRow(titled title: String) -> String? {
        shell.terminals.rows.first { $0.title == title }?.session
    }

    /// The Cloud row of the session named `session`, as the side panel lists it.
    private func cloudRow(of session: String) -> CloudTerminalsModel.Row? {
        shell.channels.terminalsPanel.cloud.rows.first { $0.session == session }
    }

    /// What the side panel's row `id` says at its end because its terminal wants the person, "" while it does not, and, where the
    /// window holds the row (its accessibility identifier `row`) and VoiceOver's value of it says otherwise, that too.
    private func wants(_ id: String, row: String) -> [String] {
        let said = shell.channels.terminalsPanel.wants(id)?.said ?? ""
        guard let spoken = (element(row) as? any NSAccessibilityProtocol)?.accessibilityValue() as? String, spoken != said else { return [said] }
        return [said, "VoiceOver: \(spoken)"]
    }

    func performTerminals(_ step: Step) async -> (Bool, String)? {
        let place = shell.terminals
        if let id = step.sectionAction {
            guard let (content, point) = await actionSlot(of: id, within: step.seconds ?? 5) else { return (false, "no section head \(id) is shown") }
            return (await click(content, at: point), "clicked the action of \(id) at \(point)")
        }
        if let id = step.sectionWords {
            guard let (content, point) = await actionSlot(of: id, within: step.seconds ?? 5, words: true) else { return (false, "no section head \(id) is shown") }
            let clicked = await click(content, at: point)
            return (clicked, "clicked the words of \(id) at \(point)" + (lastClick.isEmpty ? "" : "; the click was " + lastClick))
        }
        if let answer = step.chooseFolderAnswer {
            let folder = answer.replacingOccurrences(of: "{home}", with: NSHomeDirectory())
            place.chooseFolder = { [weak self] start, _, answer in
                self?.chooserStart = start
                answer(folder.isEmpty ? nil : folder)
            }
            return (true, folder.isEmpty ? "the folder chooser answers Cancel" : "the folder chooser answers \(folder)")
        }
        if let wanted = step.chooseFolderAsked {
            let folder = wanted.replacingOccurrences(of: "{home}", with: NSHomeDirectory())
            return (chooserStart == folder, "the folder chooser opened at \(chooserStart ?? "nothing, never asked"); \(folder) wanted")
        }
        if let wanted = step.terminalsNote {
            let panel = shell.channels.terminalsPanel
            let says = await waitUntil(step.seconds ?? 5) { (panel.macNote ?? "") == wanted }
            return (says, "This Mac's rows have \(panel.macNote.map { "“\($0)”" } ?? "nothing") under them; “\(wanted)” wanted")
        }
        if let title = step.fileMenuItem {
            guard let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu, let index = file.items.firstIndex(where: { $0.title == title }) else {
                return (false, "the File menu has no \(title)")
            }
            guard shell.validateMenuItem(file.items[index]) else { return (false, "File ▸ \(title) is off") }
            file.performActionForItem(at: index)
            return (true, "chose File ▸ \(title)")
        }
        if let title = step.fileMenuSend {
            guard let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu, let item = file.items.first(where: { $0.title == title }) else {
                return (false, "the File menu has no \(title)")
            }
            guard shell.validateMenuItem(item), let action = item.action else { return (false, "File ▸ \(title) is off") }
            return (NSApp.sendAction(action, to: item.target, from: item), "sent File ▸ \(title)'s action as the menu sends it once its tracking is over")
        }
        if let wanted = step.terminalsFolded {
            let panel = shell.channels.terminalsPanel
            let folded = { panel.folded.map(\.rawValue).sorted() }
            let says = await waitUntil(step.seconds ?? 5) { folded() == wanted.sorted() }
            return (says, "Terminals' side panel has \(folded()) folded; \(wanted) wanted")
        }
        if let title = step.terminalRowDoubleClick {
            guard let session = macRow(titled: title), let (content, point) = await middle(of: ShellIDs.terminal(session), within: step.seconds ?? 5) else {
                return (false, "no row of \(title) is shown: \(place.rows.map(\.title))")
            }
            return (await click(content, at: point, count: 2), "double-clicked the row \(title)")
        }
        if let title = step.terminalRowRightClick {
            guard let session = macRow(titled: title) else { return (false, "no row of \(title) is shown: \(place.rows.map(\.title))") }
            return await rightClickUntilMenu(on: ShellIDs.terminal(session), within: step.seconds ?? 5)
        }
        if let wanted = step.terminalRowOffers, let title = wanted.first {
            guard let session = macRow(titled: title) else { return (false, "the side panel lists no \(title): \(place.rows.map(\.title))") }
            let offered = { self.actionNames(of: ShellIDs.terminal(session)) }
            let says = await waitUntil(step.seconds ?? 5) { offered() == wanted.dropFirst().sorted() }
            return (says, "the row \(title) offers \(offered().map { "\($0)" } ?? "nothing, not in the window"); \(wanted.dropFirst().sorted()) wanted")
        }
        if let titles = step.terminalRows {
            let said = await waitUntil(step.seconds ?? 10) { place.rows.map(\.title) == titles }
            return (said, "the side panel lists \(place.rows.map { "\($0.title) (\($0.detail))" }); \(titles) wanted")
        }
        if let titles = step.cloudRows {
            let panel = shell.channels.terminalsPanel
            let listed = { panel.cloud.rows.map(\.listedTitle) }
            let said = await waitUntil(step.seconds ?? 10) { listed() == titles }
            return (said, "the side panel lists Cloud sessions \(listed()) (\(panel.cloud.state)); \(titles) wanted")
        }
        if let wanted = step.cloudHeads {
            let cloud = shell.channels.terminalsPanel.cloud
            let heads = { cloud.sandboxes.map { group in group.said + (group.stands.map { ": \($0)" } ?? "") } }
            let says = await waitUntil(step.seconds ?? 10) { heads() == wanted }
            return (says, "the side panel heads Cloud sandboxes \(heads()) (\(cloud.state)); \(wanted) wanted")
        }
        if let wanted = step.cloudRefusal, wanted.count == 2 {
            let cloud = shell.channels.terminalsPanel.cloud
            let said = { cloud.group(wanted[0])?.refusal?.problem.lines.joined(separator: " ") ?? "" }
            let says = await waitUntil(step.seconds ?? 10) { said() == wanted[1] }
            return (says, "under \(wanted[0])'s head the side panel says “\(said())”; “\(wanted[1])” wanted")
        }
        if let workspace = await performNewWorkspace(step) {
            return workspace
        }
        if let wanted = step.terminalMarks {
            let marks = { place.rows.map { $0.ended ? "ended" : $0.program.family.rawValue } }
            let said = await waitUntil(step.seconds ?? 10) { marks() == wanted }
            return (said, "the side panel's rows of this Mac show \(marks()) (\(place.rows.map(\.title))); \(wanted) wanted")
        }
        if let wanted = step.cloudMarks {
            let panel = shell.channels.terminalsPanel
            let marks = { panel.cloud.rows.map(\.program.family.rawValue) }
            let said = await waitUntil(step.seconds ?? 10) { marks() == wanted }
            return (said, "the side panel's Cloud rows show \(marks()); \(wanted) wanted")
        }
        if let wanted = step.terminalWants, wanted.count == 2 {
            let said = { self.macRow(titled: wanted[0]).map { self.wants($0, row: ShellIDs.terminal($0)) } }
            let says = await waitUntil(step.seconds ?? 10) { said() == [wanted[1]] }
            return (says, "the row \(wanted[0]) says \(said().map { "\($0)" } ?? "nothing, not listed: \(place.rows.map(\.title))") because its terminal wants the person; “\(wanted[1])” wanted")
        }
        if let wanted = step.cloudWants, wanted.count == 2 {
            let said = { self.cloudRow(of: wanted[0]).map { self.wants($0.id, row: ShellIDs.cloudTerminal($0.id)) } }
            let says = await waitUntil(step.seconds ?? 10) { said() == [wanted[1]] }
            return (says, "the Cloud row of \(wanted[0]) says \(said().map { "\($0)" } ?? "nothing, not listed") because its terminal wants the person; “\(wanted[1])” wanted")
        }
        if let count = step.terminalsRail {
            let said = { self.shell.model.terminalsWanting > 0 ? "\(self.shell.model.terminalsWanting)" : "" }
            let says = await waitUntil(step.seconds ?? 10) { said() == count }
            return (says, "the rail's Terminals says “\(said())”; “\(count)” wanted")
        }
        if let asks = step.doorAsks, asks.count == 3 {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            let said = { self.cloudRow(of: asks[0]).map { self.wants($0.id, row: ShellIDs.cloudTerminal($0.id)) } }
            let deadline = ContinuousClock.now + .seconds(step.seconds ?? 10)
            while said() != [asks[2]], ContinuousClock.now < deadline {
                door.print(asks[0], asks[1])
                try? await Task.sleep(for: .milliseconds(200))
            }
            return (said() == [asks[2]], "the Cloud row of \(asks[0]) says \(said().map { "\($0)" } ?? "nothing, not listed") once its program asked; “\(asks[2])” wanted")
        }
        if let wanted = step.terminalAlerts, wanted.count == 2 {
            let alerts = shell.alerts
            let stand = { [alerts.sounds, alerts.notifies].map { $0 ? "on" : "off" } }
            let says = await waitUntil(step.seconds ?? 5) { stand() == wanted }
            return (says, "a terminal that wants the person plays a sound: \(stand()[0]), notifies: \(stand()[1]); \(wanted) wanted")
        }
        if let title = step.terminalsSaying {
            let said = { place.saying?.title ?? "" }
            let says = await waitUntil(step.seconds ?? 10) { said() == title }
            return (says, "the place says \(said().isEmpty ? "nothing in a terminal's place" : "“\(said())”"); its listing \(place.listing)")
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
        if let wanted = step.mayEndAProgram {
            let said = await waitUntil(step.seconds ?? 10) { self.pane?.mayEndAProgram == wanted }
            return (said, "the chosen terminal says ending it \(pane?.mayEndAProgram == true ? "may" : "may not") end a program")
        }
        if step.blink == true {
            return await blinks()
        }
        if let state = step.otherHost {
            return await otherHost(state)
        }
        if let sized = step.doorSizes, sized.count == 3, let columns = Int32(sized[1]), let rows = Int32(sized[2]) {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            door.hold(sized[0])
            door.size(sized[0], TerminalSize(columns: columns, rows: rows))
            door.holdWrite(sized[0])
            return (true, "\(sized[0]) held at \(columns)x\(rows), its keyboard elsewhere")
        }
        if let told = step.doorProgram, told.count == 3 {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            let panel = shell.channels.terminalsPanel, cloud = shell.terminals
            let session = { cloud.cloud?.session ?? "" }
            let mark = { () -> String in
                guard case .listed = panel.cloud.state else { return "not listed" }
                return panel.cloud.rows.first { $0.thread == cloud.cloud?.thread && $0.session == session() }?.program.family.rawValue ?? "no row"
            }
            let deadline = ContinuousClock.now + .seconds(step.seconds ?? 10)
            while mark() != told[2], ContinuousClock.now < deadline {
                if !session().isEmpty { door.program(session(), told[0], told[1]) }
                try? await Task.sleep(for: .milliseconds(200))
            }
            let phase = cloud.cloudPane?.session.map { "\($0.state.phase)" } ?? "no pane"
            return (mark() == told[2], "\(session())'s row shows \(mark()) with \(told[0]) \(told[1]) reported in front (its pane \(phase), \(door.attaches(to: session())) attaches at the door); \(told[2]) wanted")
        }
        if let name = step.doorReleases {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            door.leaveKeyboard(name)
            return (true, "\(name)'s keyboard let go")
        }
        if step.oneAttachment == true {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            let name = { self.pane?.session?.state.session ?? "" }
            let once = await waitUntil(step.seconds ?? 10) {
                guard let pane = self.pane, !name().isEmpty else { return false }
                return door.attaches(to: name()) == 1 && door.left(name()) == 0 && pane.attaches == 1 && pane.session?.state.phase == .attached
            }
            return (once, "\(name().isEmpty ? "no session" : name()): attached \(door.attaches(to: name())) times at the door, left it \(door.left(name())) times, its pane attached \(pane?.attaches ?? 0) times; \(terminalsSaid)")
        }
        if let name = step.doorTakenBack {
            return await doorTakenBack(name, within: step.seconds ?? 10)
        }
        if step.ptyFollows == true {
            return await ptyFollows(within: step.seconds ?? 10)
        }
        if step.winchOnTake == true {
            return await winchOnTake(within: step.seconds ?? 10)
        }
        if let wanted = step.terminalSettles {
            return await settles(wanted, within: step.seconds ?? 10)
        }
        if let lines = step.reattach {
            return await reattach(holding: lines, within: step.seconds ?? 20)
        }
        if let pattern = step.kill {
            let pkill = Process()
            pkill.executableURL = URL(filePath: "/usr/bin/pkill")
            pkill.arguments = ["-U", String(getuid()), "-f", pattern]
            try? pkill.run()
            pkill.waitUntilExit()
            return (pkill.terminationStatus <= 1, "pkill -U \(getuid()) -f \(pattern) exited \(pkill.terminationStatus)" + (pkill.terminationStatus == 1 ? " (none was running)" : ""))
        }
        return nil
    }

    /// The side panel's terminals, as one line, for a step's detail.
    var terminalsSaid: String {
        let place = shell.terminals
        return "the terminals \(place.rows.map(\.title)), \(place.model.chosen.flatMap { chosen in place.rows.first { $0.session == chosen }?.title } ?? "none") chosen"
    }

    /// Whether the host holds, live, only sessions of this Mac's that a terminal holds, waiting up to `seconds` for ends still under
    /// way; else each it holds that no terminal does, named. Such a session comes back as a terminal at the next launch: the
    /// listing brings back every live session of this Mac's the app opened.
    func heldAtHost(within seconds: Double) async -> (Bool, String) {
        let place = shell.terminals, held = Set(place.panes.keys)
        let deadline = ContinuousClock.now + .seconds(seconds)
        var unheld = ["none: the host did not answer"]
        repeat {
            guard let listed = try? await SessionListing.sessions(at: place.host.address, timeout: 2) else {
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            let live = listed.filter { $0.live && $0.name.hasPrefix(Place.thisMacSessions) }
            unheld = live.filter { !held.contains($0.name) }.map { "\($0.name) (\($0.command.joined(separator: " ")), \($0.attached) attached)" }
            if unheld.isEmpty { return (true, "the host holds \(live.count) live sessions of this Mac's, each a terminal's") }
            try? await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        return (false, "the host holds live sessions of this Mac's no terminal holds: \(unheld.joined(separator: ", ")); the terminals hold \(held.sorted())")
    }

    /// The sessions the host lists, each live or not.
    private func listedLive() async -> [String: Bool] {
        let sessions = (try? await SessionListing.sessions(at: shell.terminals.host.address, timeout: 2)) ?? []
        return Dictionary(sessions.map { ($0.name, $0.live) }) { first, _ in first }
    }

    /// The chosen terminal's cursor blinks: two frames a blink apart differ only in the cursor's
    /// cell. Unfocused, its display link goes idle, no blink is due, and the cursor shows.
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
        let rate = await wakeups(of: view, for: 5)
        shell.window.makeFirstResponder(nil)
        let idle = await waitUntil(2) { view.drawingState.contains("display link paused") && view.drawingState.contains("not awaiting a drawable") }
        let still = idle && !view.isBlinking && view.cursorOn
        shell.window.makeFirstResponder(view)
        print("blink: \(rate.said)")
        let linkSlept = rate.linkFires < Self.idleLinkFires
        return (
            inside > 0 && outside == 0 && still && linkSlept,
            "a blink apart, \(inside) pixels differ inside the cursor's cell and \(outside) outside it; unfocused, "
                + (still ? "its link idle, no blink due, the cursor shown" : "idle \(idle), a blink due \(view.isBlinking), the cursor shown \(view.cursorOn)")
                + (linkSlept ? "; blinking, its display link slept" : "; blinking, its display link fired \(rate.linkFires) a second") + "; \(rate.said)"
        )
    }

    /// A blinking idle terminal draws each half-blink on a drawable it asks for at once, so its display
    /// link does not fire; the old way fired it twice a half-blink, 4 a second.
    static let idleLinkFires = 0.5

    /// `view`'s idle cost a second over `seconds`: the blink's timer wakeups, the display refreshes and the frames committed; then
    /// how its refreshes ended, and how many a second its display link fired (`linkFires`).
    private func wakeups(of view: TerminalView, for seconds: Double) async -> (said: String, linkFires: Double) {
        let counts = { (view.blinkWakeups, view.refreshes, Self.committed(view)) }
        let outcomes = { (view.refreshOutcomes, view.linkFires) }
        let before = counts(), outcomesBefore = outcomes()
        try? await Task.sleep(for: .seconds(seconds))
        let after = counts(), outcomesAfter = outcomes()
        let by = RefreshOutcome.allCases.map { outcome in
            "\(outcome)" + String(format: " %.1f", Double(outcomesAfter.0[outcome.rawValue] - outcomesBefore.0[outcome.rawValue]) / seconds)
        }.joined(separator: ", ")
        let fires = Double(outcomesAfter.1 - outcomesBefore.1) / seconds
        let said = String(format: "%.1f blink wakeups, %.1f display refreshes and %.1f frames a second", Double(after.0 - before.0) / seconds, Double(after.1 - before.1) / seconds, Double(after.2 - before.2) / seconds)
            + String(format: "; its refreshes a second, %.1f asked for by the display link, ending: ", fires) + by
        return (said, fires)
    }

    /// Another copy of Sail's host and this app, as `ci/drive` staged it before the launch, which
    /// listed this Mac's host as it opened: "kept" (it has a client, so the app asked nothing of it,
    /// ended nothing and said what holds it, in Terminals' place), "free" (the host serving lists no
    /// session with a client: a client that quit has been seen to leave), "ended" (every live
    /// session of that host is ended, so it holds nothing). Of a host from before the handover:
    /// "replaced" (no client and nothing live: the app ended it without a word, and the host it
    /// started serves, the only one), "used" (a live session and no client: the app ended nothing
    /// and said nothing, the host lists the session and replays its bytes). Of one that hands over:
    /// "handed" (no client: asked, it became this build's copy without a word, the only host, and
    /// the app started none), "carried" (so handed over, it still lists its live session, whose
    /// bytes replay). A host handed over is told from one ended and started again by who started
    /// it: this build's copy serves, the only host, and the app started none of them, where it
    /// started the one that replaced a host it ended. Of the previous release's, staged from before the handover: "released"
    /// (the app kept it, the only host, and it lists the session `ci/drive` made on it, ``releasedSession``, live).
    private func otherHost(_ state: String) async -> (Bool, String) {
        let place = shell.terminals, host = place.host
        func serving() -> String { host.servingProcess()?.executable ?? "none" }
        let ours = { serving().contains("/Application Support/Sail/Host/") && !serving().contains("/other-build/") }
        let other = { serving().contains("/other-build/") }
        let listed = { place.listing == .listed && place.tells == nil }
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
        case "used", "released": reached = await waitUntil(20) { listed() && other() }
        case "kept":
            reached = await waitUntil(20) {
                guard case let .failed(why, _) = place.listing else { return false }
                return why.contains(LocalHost.inUse(attached: 1)) && place.tells == nil && other()
            }
        case "replaced": reached = await waitUntil(30) { listed() && ours() && host.startedPID != nil }
        case "handed", "carried": reached = await waitUntil(30) { listed() && ours() && host.startedPID == nil }
        default: return (false, "no other-host state \(state)")
        }
        var kept = (true, "")
        if state == "used" {
            kept = await keptSession(of: host, printed: "p7-kept-marker")
        } else if state == "carried" {
            kept = await keptSession(of: host, printed: "p8-kept-marker")
        } else if state == "released" {
            let listed = (try? await SessionListing.sessions(at: host.address, timeout: 1)) ?? []
            let live = listed.contains { $0.name == Self.releasedSession && $0.live }
            kept = (live, "; the host lists \(listed.map { "\($0.name) live \($0.live) attached \($0.attached)" }.joined(separator: ", "))")
        }
        var hosts = await Self.processes(matching: "_pty-host --local")
        let settled = ContinuousClock.now + .seconds(10)
        while hosts.count != 1, ContinuousClock.now < settled {
            try? await Task.sleep(for: .milliseconds(200))
            hosts = await Self.processes(matching: "_pty-host --local")
        }
        return (
            reached && hosts.count == 1 && kept.0,
            "serving: \(serving()), \(host.startedPID == nil ? "which the app did not start" : "which the app started"); the place tells: \(place.tells ?? "nothing"); "
                + "the listing: \(place.listing); the place says: \(place.saying?.title ?? "nothing"); hosts: \(hosts)\(kept.1)"
        )
    }

    /// The terminal the steps act on at its view's size, its screen and its pty both: `stty size` typed at its prompt prints the
    /// rows and columns its view fits, once the size has held long enough to be given to the pty.
    private func ptyFollows(within seconds: Double) async -> (Bool, String) {
        guard let pane else { return (false, "no terminal") }
        let screen = { (try? pane.session?.screen.frame())?.size }
        guard await waitUntil(seconds, { screen() != nil && screen() == pane.terminal.grid }), let size = screen() else {
            return (false, "the screen \(screen().map { "\($0.columns)x\($0.rows)" } ?? "none") never took the view's \(pane.terminal.grid.map { "\($0.columns)x\($0.rows)" } ?? "none")")
        }
        // A Cloud session's pty is the runner door's, read there; this Mac's is its shell's, asked with `stty size`.
        if pane.place.onRunner {
            guard let door = GoldenDesk.door, let name = pane.session?.state.session else { return (false, "no runner serves the drive") }
            let pty = { door.ptySize(name) }
            let follows = await waitUntil(seconds) { pty().map { Int($0.columns) == size.columns && Int($0.rows) == size.rows } ?? false }
            return (follows, "the view and the screen \(size.columns)x\(size.rows); the door's pty \(pty().map { "\($0.columns)x\($0.rows)" } ?? "none")")
        }
        // The view's size reaches the pty once it has held for the session's resize hold: asked again until it says it, or the time
        // is up. The keys go to the terminal for it, as a click in it gives them.
        shell.window.makeFirstResponder(pane.terminal)
        let said = "\(size.rows) \(size.columns)", until = ContinuousClock.now + .seconds(seconds)
        var read = false
        while !read, ContinuousClock.now < until {
            for character in "stty size\r" {
                key(character)
                await Task.yield()
            }
            read = await waitUntil(1) { self.drawnLines.last { $0.range(of: #"^\d+ \d+$"#, options: .regularExpression) != nil } == said }
        }
        return (read, "the view and the screen \(size.columns)x\(size.rows); the pty says \(read ? said : "otherwise: \(self.drawnLines.suffix(4))")")
    }

    /// ``Step/winchOnTake``: a second client of this Mac's host attaches to the chosen terminal's session taking its keyboard, with
    /// no view of its own, so it gives the pty no size; the terminal then takes the keyboard back, its view the pty's size. The
    /// `WINCHED` lines the program prints are counted from before the take, once what the motions before it owe the pty has come
    /// (``heardAtRest(within:)``): one more, and only one, once the terminal writes again.
    private func winchOnTake(within seconds: Double) async -> (Bool, String) {
        guard let pane, let mine = pane.session, let size = (try? mine.screen.frame())?.size else { return (false, "no terminal") }
        let winched = { self.drawnLines.count { $0 == "WINCHED" } }
        let before = await heardAtRest(within: seconds).winches
        guard let screen = try? Screen(size: size, scrollbackBytes: 0, palette: .dark) else { return (false, "no screen at \(size)") }
        let other = TerminalSession(attach: mine.state.session, write: true, door: .local(shell.terminals.host.address), screen: screen)
        let took = Mutex(false)
        let heard = Task {
            for await event in other.events {
                if case .writerChanged(_, yours: true) = event { took.withLock { $0 = true } }
            }
        }
        defer {
            other.close()
            heard.cancel()
        }
        other.start()
        guard await waitUntil(seconds, { took.withLock { $0 } }) else { return (false, "the other client never took the keyboard: \(other.state.phase)") }
        guard mine.takeWrite() else { return (false, "the terminal has no connection to take the keyboard back on") }
        let once = await waitUntil(seconds) { winched() > before }
        try? await Task.sleep(for: .seconds(1))
        let after = winched()
        return (
            once && after == before + 1,
            "taken by another client and back at \(size.columns)x\(size.rows), the pty's own size: the program said WINCHED \(after - before) times; "
                + "the screen's last lines \(drawnLines.suffix(4))"
        )
    }

    /// ``Step/doorTakenBack``: once the sizes the door hears have held still for a second, someone else takes `name`'s keyboard at
    /// the door and lets it go, and, a second on, a key takes it back; the sizes the door hears from the key on are the app's, as
    /// the pty's own size once, and the pty is left at it. Those heard while the keyboard was elsewhere are said, not judged.
    private func doorTakenBack(_ name: String, within seconds: Double) async -> (Bool, String) {
        guard let door = GoldenDesk.door, let pty = door.ptySize(name) else { return (false, "the drive's runner door holds no size for \(name)") }
        var heardSoFar = door.resizes(of: name).count
        let still = ContinuousClock.now + .seconds(seconds)
        repeat {
            heardSoFar = door.resizes(of: name).count
            try? await Task.sleep(for: .seconds(1))
        } while door.resizes(of: name).count != heardSoFar && ContinuousClock.now < still
        door.takeKeyboard(name, by: "someone")
        door.leaveKeyboard(name)
        try? await Task.sleep(for: .seconds(1))
        let elsewhere = door.resizes(of: name).dropFirst(heardSoFar).map { "\($0.columns)x\($0.rows)" }
        let before = door.resizes(of: name).count
        key("x")
        let heard = await waitUntil(seconds) { door.resizes(of: name).count > before }
        try? await Task.sleep(for: .seconds(1))
        let sizes = door.resizes(of: name).dropFirst(before)
        return (
            heard && Array(sizes) == [pty] && door.ptySize(name) == pty,
            "the pty at \(pty.columns)x\(pty.rows); while the keyboard was elsewhere the door heard \(elsewhere); taken back, it heard \(sizes.map { "\($0.columns)x\($0.rows)" }); "
                + "the pty now \(door.ptySize(name).map { "\($0.columns)x\($0.rows)" } ?? "none")"
        )
    }

    /// The terminal shown (a Cloud one in Terminals, else the one the steps act on) settled as `wanted` says: its screen the
    /// size its view fits and, at the door, the pty's too ("view"); or the door's pty size, its view's left aside ("pty").
    private func settles(_ wanted: String, within seconds: Double) async -> (Bool, String) {
        let shown = { self.shell.channels.terminalsChosen ? self.shell.terminals.cloudPane ?? self.pane : self.pane }
        let sizes = { () -> (screen: GridSize?, view: GridSize?, pty: TerminalSize?) in
            guard let pane = shown(), let session = pane.session else { return (nil, nil, nil) }
            return ((try? session.screen.frame())?.size, pane.terminal.grid, GoldenDesk.door?.ptySize(session.state.session))
        }
        let settled = await waitUntil(seconds) {
            let now = sizes()
            guard let screen = now.screen else { return false }
            let pty = now.pty.map { GridSize(columns: Int($0.columns), rows: Int($0.rows)) }
            return wanted == "pty" ? screen == pty && screen != now.view : screen == now.view && (now.pty == nil || pty == screen)
        }
        let now = sizes()
        return (settled, "the screen \(now.screen.map { "\($0.columns)x\($0.rows)" } ?? "none"), the view fits \(now.view.map { "\($0.columns)x\($0.rows)" } ?? "none"), the door's pty \(now.pty.map { "\($0.columns)x\($0.rows)" } ?? "not at the door"); \(wanted) wanted")
    }

    /// The session `ci/drive` makes on the previous release's host for the released-host runs: one of this Mac's, so the app
    /// opens it as a terminal.
    static let releasedSession = "mac-released"

    /// The chosen terminal's session detached and attached again (``Step/reattach``); then each of `lines` drawn exactly once.
    private func reattach(holding lines: [String], within seconds: Double) async -> (Bool, String) {
        guard let session = pane?.session else { return (false, "no terminal is chosen") }
        session.detach()
        let detached = await waitUntil(10) { session.state.phase == .detached }
        session.attach()
        let attached = await waitUntil(seconds) { session.state.phase == .attached }
        let drawn = await waitUntil(10) { lines.allSatisfy { line in self.drawnLines.count { $0 == line } == 1 } }
        let counts = lines.map { line in "\(line) \(drawnLines.count { $0 == line }) times" }.joined(separator: ", ")
        return (
            detached && attached && drawn,
            "detached \(detached), attached again \(attached) (\(session.state.phase)); the screen draws \(counts)"
        )
    }

    /// That the host the app kept, or had handed over, lists the session `ci/drive` staged on it
    /// (`kept`, in its host-used and host-handed runs) as live with no client, and replays the
    /// `marker` it printed to a client that attaches.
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
}
