import AppKit
import SailFiles
import SailKitTestSupport
import SailShell
import SailTerminalWire

/// The drive's steps on Files: the open thread's, against the drive's runner door, which plays the workspace's folders
/// (``FakeRunnerDoor/setFolder(_:_:truncated:)``) and files, and ends its files connections as a step says; or, while Terminals
/// shows, the Files beside its terminal, this Mac's read from its disk: the tree's rows, a file opened from it, typed in, saved and
/// closed, a row's action, a file dropped on the tree and one downloaded from it.
extension Driver {
    static let filesRoot = FileTree().root.shown
    /// Where the drive's downloads land on this Mac.
    static let downloads = FileManager.default.temporaryDirectory.appending(path: "sail-drive-downloads")

    /// An entry as a step spells it: a trailing "/" a folder.
    nonisolated static func fileEntry(_ spelled: String) -> FileEntry {
        let folder = spelled.hasSuffix("/")
        return FileEntry(
            name: FileName(folder ? String(spelled.dropLast()) : spelled), kind: .known(folder ? .folder : .file), target: .known(.none), size: folder ? 0 : 1,
            mtimeNanos: 0, mode: folder ? 0o755 : 0o644
        )
    }

    static func filesPath(_ folder: String) -> String {
        folder.isEmpty ? filesRoot : filesRoot + "/" + folder
    }

    /// The Files shown: beside the terminal Terminals shows while it shows, else the open thread's.
    var filesHere: (any FilesShowing)? {
        shell.channels.terminalsChosen ? shell.terminals.filesShowing : shell.channels.pane.filesShowing
    }

    var filesShown: FilesShown? {
        filesHere?.filesOnScreen
    }

    /// `name` as a path of the Files shown: a path as it is; else under the tree's root, the workspace's on the runner.
    func filesPath(here name: String) -> String {
        if name.hasPrefix("/") { return name }
        return shell.channels.terminalsChosen ? (filesShown?.root ?? "") + "/" + name : Self.filesPath(name)
    }

    /// Waits for a state of the files, for all of `seconds`, a failure earlier in the run
    /// notwithstanding, so one run shows every state behind one.
    private func waitForState(_ seconds: Double, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    func performFiles(_ step: Step) async -> (Bool, String)? {
        let pane = { self.filesHere?.filePaneShown }
        if let folder = step.filesFolder {
            guard let door = GoldenDesk.door else { return (false, "the drive's runner door could not listen") }
            let entries = (step.filesEntries ?? []).map(Self.fileEntry)
            door.setFolder(Self.filesPath(folder), entries)
            return (true, "\(Self.filesPath(folder)) holds \(entries.count) entries")
        }
        if let rows = step.filesRows {
            let found = await waitForState(step.seconds ?? 10) { self.filesShown?.list.numberOfRows == rows }
            let keys = shell.window.firstResponder.map { "\(type(of: $0))" } ?? "nothing"
            return (found, "the panel shows \(filesShown.map { "\($0.list.numberOfRows) rows: \($0.rows.prefix(12).map(\.name))" } ?? "nothing"); its line: \(filesShown?.words ?? "none"); chosen \(filesShown?.list.chosen ?? "nothing"); the keys with \(keys)")
        }
        if let end = step.filesEnd {
            guard let door = GoldenDesk.door else { return (false, "the drive's runner door could not listen") }
            guard end.count == 2 else { return (false, "filesEnd takes a record and a code") }
            door.endFiles(saying: end[0], code: end[1])
            return (true, "")
        }
        if let name = step.filesRowShown {
            let path = FileName(Self.filesPath(name)), named = { (row: FileTree.Row) in name.contains("/") ? row.path == path : row.name == name }
            let there = await waitForState(step.seconds ?? 10) { self.filesShown?.rows.contains(where: named) == true }
            return (there, "the tree's rows: \(filesShown?.rows.prefix(12).map(\.name) ?? [])")
        }
        if let act = step.filesAct, act.count == 2 {
            return (filesHere?.filesAct(act[1], on: act[0]) == true, "\(act[1]) on \(act[0])")
        }
        if let drop = step.filesDropFile, drop.count == 2 {
            guard let file = Self.dropFile(drop[0]) else { return (false, "\(drop[0]) could not be made on this Mac") }
            return (filesHere?.filesDrop(files: [file], on: drop[1]) == true, "\(drop[0]) dropped on \(drop[1].isEmpty ? "the empty area" : drop[1])")
        }
        if let file = step.downloadFile, file.count == 2, let size = Int(file[1]) {
            guard let door = GoldenDesk.door else { return (false, "the drive's runner door could not listen") }
            do {
                try? FileManager.default.removeItem(at: Self.downloads)
                try FileManager.default.createDirectory(at: Self.downloads, withIntermediateDirectories: true)
            } catch {
                return (false, "no scratch folder for downloads could be made on this Mac")
            }
            shell.filesSupply.downloadsFolder = Self.downloads.path
            shell.filesSupply.showInFinder = { _ in }
            door.setFile(Self.filesPath(file[0]), (0 ..< size << 10).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            door.setFolder(Self.filesRoot, (door.folder(Self.filesRoot) ?? []).filter { $0.name.shown != file[0] } + [Self.fileEntry(file[0])])
            return (true, "\(file[0]) of \(size) KiB is in the workspace; downloads land in \(Self.downloads.lastPathComponent), and Show in Finder is the drive's own")
        }
        if let write = step.fileWrite, write.count == 2 {
            guard let door = GoldenDesk.door else { return (false, "the drive's runner door could not listen") }
            door.setFile(Self.filesPath(write[0]), Array(write[1].utf8))
            return (true, "\(write[0]) now holds \(write[1].utf8.count) bytes")
        }
        if let name = step.fileOpen {
            guard filesHere?.openFile(at: filesPath(here: name)) == true else { return (false, "no file row \(name) to open") }
            let opened = await waitForState(step.seconds ?? 10) { pane().map { !$0.sliding && $0.settled && (!$0.holdsText || $0.editable) } == true }
            let said = pane().map { "\($0.text.utf8.count) bytes\($0.settled ? "" : ", still read")\($0.holdsText && !$0.editable ? ", not yet typed in" : "")" }
            return (opened, "the file pane: \(said ?? "none")")
        }
        if let text = step.fileShows {
            let shown = await waitForState(step.seconds ?? 10) { pane()?.text == text && pane()?.editable == true }
            return (shown, "the file pane shows \(pane()?.text.debugDescription ?? "nothing")\(pane()?.editable == true ? "" : ", not yet typed in")")
        }
        if let typed = step.fileType {
            guard await waitForState(step.seconds ?? 10, { pane()?.settled == true }) else { return (false, "the file's first read never settled") }
            guard let editor = pane()?.editor, editor.isEditable else { return (false, "no file pane to type in") }
            shell.window.makeFirstResponder(editor)
            let end = (editor.string as NSString).length
            editor.insertText(typed, replacementRange: NSRange(location: end, length: 0))
            return (true, "typed \(typed.debugDescription)")
        }
        if let wanted = step.fileTextHasKeys {
            let holds = { pane().map { $0.editor.window?.firstResponder === $0.editor } ?? false }
            let found = await waitForState(step.seconds ?? 5) { holds() == wanted }
            return (found, "the file's text \(holds() ? "holds" : "does not hold") the keys; the first responder is \(String(describing: shell.window.firstResponder))")
        }
        if let shown = step.fileFindBar {
            let found = await waitForState(step.seconds ?? 5) { pane()?.editor.enclosingScrollView?.isFindBarVisible == shown }
            return (found, "the file pane's find bar \(pane()?.editor.enclosingScrollView?.isFindBarVisible == true ? "shows" : "does not show")")
        }
        if let unsaved = step.fileUnsaved {
            let found = await waitForState(step.seconds ?? 10) { pane()?.clean == !unsaved }
            return (found, "the file pane is \(pane()?.clean == true ? "clean" : "unsaved"); its line: \(pane()?.note ?? "none")")
        }
        if let holds = step.fileHolds, holds.count == 2 {
            guard let door = GoldenDesk.door else { return (false, "the drive's runner door could not listen") }
            let path = Self.filesPath(holds[0]), wanted = Array(holds[1].utf8)
            let held = await waitForState(step.seconds ?? 10) { door.file(path) == wanted }
            return (held, "\(holds[0]) holds \(door.file(path).map { String(decoding: $0, as: UTF8.self).debugDescription } ?? "nothing")")
        }
        if step.fileClose == true {
            guard filesHere?.closeFile() == true else { return (false, "no file pane to close") }
            let gone = await waitForState(step.seconds ?? 5) { pane() == nil }
            return (gone, gone ? "the file pane closed" : "the file pane stayed: \(pane()?.clean == false ? "unsaved" : "clean")")
        }
        return nil
    }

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
}
