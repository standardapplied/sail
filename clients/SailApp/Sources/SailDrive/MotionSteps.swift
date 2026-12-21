import AppKit
import Foundation
import SailControls
import SailShell
import SailTerminalView

/// The drive's steps on panes in motion (DESIGN-SYSTEM.md section 3.6): what a terminal beside a pane hears as the pane moves, counted
/// from a mark (its grid's changes, the `WINCHED` lines a program that says each `SIGWINCH` printed, and, for a Cloud session, the
/// sizes the runner door heard), read once every motion has come to rest; Reduce Motion set as the system's setting would; and
/// frames across a motion slowed to be seen.
extension Driver {
    func performMotion(_ step: Step) async -> (Bool, String)? {
        if step.motionMark == true {
            motionMark = await heardAtRest(within: step.seconds ?? 5)
            return (true, "marked: \(said(motionMark))")
        }
        if let wanted = step.motionResized {
            return await resized(wanted, within: step.seconds ?? 10)
        }
        if let reduced = step.motionReduced {
            Motion.shared.reduced = reduced
            return (true, "motion \(reduced ? "reduced" : "as the system's")")
        }
        if let asked = step.motionFrames, asked.count == 2 {
            return await frames(asked[0], of: asked[1])
        }
        return nil
    }

    /// What the terminal the steps act on has heard once every motion rests and nothing more came for half a second: what an
    /// earlier motion owes the pty (its size, once it has held, and the `SIGWINCH` its program says when its own wait ends) may
    /// still be on its way when the step that moved the pane ends, and a count read then takes it for the next step's.
    func heardAtRest(within seconds: Double) async -> (grids: Int, winches: Int, door: Int?) {
        _ = await waitUntil(seconds) { Motion.resting }
        var before = counted()
        for _ in 0 ..< 10 {
            try? await Task.sleep(for: .milliseconds(500))
            let now = counted()
            if now == before { break }
            before = now
        }
        return before
    }

    /// What the terminal the steps act on has heard so far: its grid's changes, the `WINCHED` lines on its screen, and for a Cloud
    /// session the sizes the runner door heard for it.
    private func counted() -> (grids: Int, winches: Int, door: Int?) {
        let door = pane.flatMap { pane in pane.place.onRunner ? pane.session.flatMap { GoldenDesk.door?.resizes(of: $0.state.session).count } : nil }
        return (terminal.gridChanges, drawnLines.count { $0 == "WINCHED" }, door)
    }

    private func said(_ counts: (grids: Int, winches: Int, door: Int?)?) -> String {
        guard let counts else { return "nothing marked" }
        return "\(counts.grids) grid changes, \(counts.winches) WINCHED, \(counts.door.map { "\($0) sizes at the door" } ?? "no door")"
    }

    /// Once every motion has come to rest and the size has had time to reach the pty: the terminal's grid changed `wanted` times
    /// since the mark, and its program heard as many sizes (its `WINCHED` lines where one prints them, the door's sizes for a Cloud
    /// session), no more coming half a second after.
    private func resized(_ wanted: Int, within seconds: Double) async -> (Bool, String) {
        guard let mark = motionMark else { return (false, "no motionMark before") }
        guard await waitUntil(seconds, { Motion.resting }) else { return (false, "the motions did not come to rest") }
        let heard = { @MainActor () -> Bool in
            let now = self.counted()
            return now.grids - mark.grids == wanted && (now.door.map { $0 - (mark.door ?? 0) == wanted } ?? true)
                && (mark.winches == 0 && now.winches == 0 || now.winches - mark.winches == wanted)
        }
        let reached = await waitUntil(seconds) { heard() }
        try? await Task.sleep(for: .milliseconds(500))
        let now = counted()
        return (
            reached && heard(),
            "since the mark: \(now.grids - mark.grids) grid changes, \(now.winches - mark.winches) WINCHED, "
                + "\(now.door.map { "\($0 - (mark.door ?? 0)) sizes at the door" } ?? "no door"); \(wanted) wanted, the terminal at \(terminal.grid.map { "\($0.columns)x\($0.rows)" } ?? "none")"
        )
    }

    /// `action` ("sidebar", ⌘\; "files", the Files beside the terminal) with every motion slowed to be seen, the window taken at
    /// four moments across it as `name-1` to `name-4` beside the runs' window frames, then the pace put back; where no frame is
    /// asked for, `action` alone at the usual pace, so what follows finds the same place.
    private func frames(_ name: String, of action: String) async -> (Bool, String) {
        let act: @MainActor () -> Void
        switch action {
        case "sidebar": act = { self.shell.toggleSidebar(nil) }
        case "files": act = { self.shell.terminals.toggleFiles() }
        default: return (false, "no motion \(action)")
        }
        guard Shot.everyFrame else {
            act()
            let rested = await waitUntil(5) { Motion.resting }
            return (rested, "\(action) moved, no frame asked for")
        }
        let folder = out.deletingLastPathComponent().appending(path: "window")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Motion.shared.pace = Self.slowed
        defer { Motion.shared.pace = 1 }
        let began = ContinuousClock.now
        act()
        var taken: [String] = []
        for at in 1 ... 3 {
            let moment = began + .seconds(Double(at) * 0.2 * Self.slowed / 4)
            try? await Task.sleep(until: moment)
            let file = folder.appending(path: "\(name)-\(at).png")
            await capture(.window(shell.window.windowNumber), to: file)
            taken.append("\(file.lastPathComponent) at \(String(format: "%.2f", (ContinuousClock.now - began) / .seconds(1) / Self.slowed)) s")
        }
        let rested = await waitUntil(10) { Motion.resting }
        let last = folder.appending(path: "\(name)-4.png")
        await capture(.window(shell.window.windowNumber), to: last)
        taken.append("\(last.lastPathComponent) at rest")
        return (rested, taken.joined(separator: ", "))
    }

    /// How much slower a motion plays for its frames: a 200 ms one over 6 s, a frame taken in well under its quarter.
    private static let slowed = 30.0
}
