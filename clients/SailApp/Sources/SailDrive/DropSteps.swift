import AppKit
import Foundation
import SailControls
import SailKitTestSupport
import SailLook
import SailShell

/// The steps that drop files of this Mac on the files panel or a terminal and read the tab's status strip: the
/// door held in the middle of a drop so its strip can be shot, a drop said done held said so its
/// strip can be shot in both looks, a drop refused, and the strip's buttons clicked as a person does.
extension Driver {
    static let dropSaid = Duration.seconds(Look.Timing.dropSaid)

    /// A file of `name` and 600 KiB made on this Mac to be dropped: where it is, nil when it could
    /// not be made.
    private static func dropFile(_ name: String) -> String? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-drive-drops")
        let file = folder.appending(path: name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 7, count: 600 << 10).write(to: file)
        } catch {
            return nil
        }
        return file.path
    }

    func performDrop(_ step: Step) async -> (Bool, String)? {
        if let target = step.filesTarget, target.count == 2 {
            var drawn = true
            let (taken, said) = await inBothLooks(target[1]) { file in
                drawn = self.workbench.filesTarget(target[0]) && drawn
                await self.capture(.window(self.shell.window.windowNumber), to: file)
            }
            return (workbench.filesTarget("") && drawn && taken, drawn ? said : "no row \(target[0]) to draw as a drag's target")
        }
        if let drop = step.filesDropFile, drop.count == 2 {
            guard let file = Self.dropFile(drop[0]) else { return (false, "\(drop[0]) could not be made on this Mac") }
            return (workbench.filesDrop(files: [file], on: drop[1]), "\(drop[0]) dropped on \(drop[1].isEmpty ? "the empty area" : drop[1])")
        }
        if let name = step.terminalTarget {
            guard let dragged = Self.dropFile("dragged.png") else { return (false, "no file to drag could be made on this Mac") }
            var drawn = true
            let (taken, said) = await inBothLooks(name) { file in
                drawn = self.workbench.terminalTarget(files: [dragged]) && drawn
                await self.capture(.window(self.shell.window.windowNumber), to: file)
            }
            return (workbench.terminalTarget(files: []) && drawn && taken, drawn ? said : "a drag of files over the terminal showed no edge")
        }
        if let name = step.terminalDropFile {
            guard let file = Self.dropFile(name) else { return (false, "\(name) could not be made on this Mac") }
            return (workbench.terminalDrop(files: [file]), "\(name) dropped on the terminal")
        }
        if let held = step.dropHeld {
            guard let door = GoldenDesk.door else { return (false, "the drive's runner door could not listen") }
            if held {
                let waits = dropWaits, said = Self.dropSaid
                workbench.dropWait = { length in
                    if length == said { await waits.sleep(length) } else { try await Task.sleep(for: length) }
                }
                dropPause = DropPause(door)
                return (true, "the door holds the next drop at its first bytes")
            }
            if let paused = dropPause {
                guard await waitUntil(step.seconds ?? 10, { paused.reached }) else { return (false, "no drop reached the door") }
                paused.go()
                dropPause = nil
                return (true, "the door reads on")
            }
            await dropWaits.end(Self.dropSaid)
            return (true, "a drop said done is said no longer")
        }
        if let words = step.dropRefused {
            guard let door = GoldenDesk.door else { return (false, "the drive's runner door could not listen") }
            door.refuseNextDrop(.noSpace, saying: words)
            return (true, "")
        }
        if let words = step.stripSays {
            let said = await waitUntil(step.seconds ?? 10) { (self.workbench.statusSaid ?? "") == words }
            return (said, "the strip says \(workbench.statusSaid ?? "nothing")")
        }
        if let title = step.stripClick {
            guard let button = workbench.statusButton(title) else { return (false, "the strip shows no \(title)") }
            return (await click(button, at: NSPoint(x: button.bounds.midX, y: button.bounds.midY)), "clicked \(title)")
        }
        return nil
    }
}
