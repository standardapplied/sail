import AppKit
import SailControls
import SailLook
import SailFiles
import SailKitTestSupport
import SailMeasures
import SailShell
import SailSurface
import SailTerminal
import SailTerminalWire
import Synchronization

/// The drive's steps on a workspace tab's files panel, against the drive's runner door, which plays
/// the workspace's folders (``FakeRunnerDoor/setFolder(_:_:truncated:)``) and holds, silences, ends
/// or drops its files connections as a step says. Keys and clicks are a person's: ⌃⌘S and the
/// arrows by `press`, rows and the line's button by a click sent through the app.
extension Driver {
    static let filesRoot = FileTree().root.shown

    /// An entry as a step spells it: a trailing "/" a folder.
    nonisolated static func fileEntry(_ spelled: String) -> FileEntry {
        let folder = spelled.hasSuffix("/")
        return FileEntry(
            name: FileName(folder ? String(spelled.dropLast()) : spelled), kind: .known(folder ? .folder : .file), target: .known(.none), size: folder ? 0 : 1,
            mtimeNanos: 0, mode: folder ? 0o755 : 0o644
        )
    }

    nonisolated static func berths(_ count: Int) -> [FileEntry] {
        (0 ..< count).map { fileEntry(String(format: "berth-%04d.json", $0)) }
    }

    static func filesPath(_ folder: String) -> String {
        folder.isEmpty ? filesRoot : filesRoot + "/" + folder
    }

    var filesShown: FilesShown? {
        workbench.filesOnScreen
    }

    /// Waits for a state of the files panel, or a figure's moment, for all of `seconds`, a failure
    /// earlier in the run notwithstanding: Still listing comes at 6 s and Can't reach after the
    /// reconnect's minute, so the drive's 3 s after a failure would fail every state behind one, and
    /// one run shows them all.
    private func waitForState(_ seconds: Double, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    /// The pointer moved to `point` in `view` with `modifiers` held, as AppKit hands the view a
    /// move over its tracking area.
    private static func hover(_ view: NSView, at point: NSPoint, modifiers: NSEvent.ModifierFlags) {
        guard let window = view.window, let moved = NSEvent.mouseEvent(
            with: .mouseMoved, location: clickPoint(point, in: view), modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
        ) else { return }
        view.mouseMoved(with: moved)
    }

    func performFiles(_ step: Step) async -> (Bool, String)? {
        WorkbenchView.filesMeasuring = true
        if let done = await performFile(step) { return done }
        if let done = await performChange(step) { return done }
        if let done = await performDrop(step) { return done }
        let asks = [step.filesFolder, step.filesRefuse, step.filesNew, step.filesClick, step.filesDoubleClick, step.filesChosen, step.filesButton, step.filesShot].contains { $0 != nil }
            || step.filesRows != nil || step.filesSays != nil || step.filesHold != nil || step.filesTicks != nil || step.filesEnd != nil
            || step.filesDrop != nil || step.filesBudgets != nil || step.filesReconnects != nil || step.filesFlood != nil
        if let kept = step.filesWaits {
            return (true, "a files connection's waits are \(kept.rawValue); \(filesWaits.keep(kept))")
        }
        guard asks else { return nil }
        guard let door = GoldenDesk.door else { return (false, "the drive's runner door could not listen") }
        if let folder = step.filesFolder {
            let entries = step.filesCount.map(Self.berths) ?? (step.filesEntries ?? []).map(Self.fileEntry)
            door.setFolder(Self.filesPath(folder), entries)
            return (true, "\(Self.filesPath(folder)) holds \(entries.count) entries")
        }
        if let folder = step.filesRefuse {
            door.refuseFolder(Self.filesPath(folder), .notPermitted, saying: "The workspace's user may not open \(folder).")
            return (true, "")
        }
        if let rows = step.filesRows {
            let found = await waitForState(step.seconds ?? 10) { self.filesShown?.list.numberOfRows == rows }
            let keys = shell.window.firstResponder.map { "\(type(of: $0))" } ?? "nothing"
            return (found, "the panel shows \(filesShown.map { "\($0.list.numberOfRows) rows: \($0.rows.prefix(12).map(\.name))" } ?? "nothing"); its line: \(filesShown?.words ?? "none"); chosen \(filesShown?.list.chosen ?? "nothing"); the keys with \(keys)")
        }
        if step.filesReconnects == true {
            // Admitted on the app's side too: the door counts its admission before the app hears it,
            // and a save sent between the two is said "not connected" and stays unsaved.
            let before = door.filesAdmitted, heard = filesShown?.admittedAt ?? 0
            let again = await waitForState(step.seconds ?? 10) { door.filesAdmitted > before && (self.filesShown?.admittedAt ?? 0) > heard }
            return (again, "files connections admitted \(before) then \(door.filesAdmitted), the app's admission heard \(again ? "after" : "never after") the drop")
        }
        if let words = step.filesSays {
            let found = await waitForState(step.seconds ?? 10) {
                guard let shown = self.filesShown else { return false }
                if let not = step.filesSaysNot, shown.words?.hasSuffix(not) == true { return false }
                if let ending = step.filesSaysEnding, shown.words?.hasSuffix(ending) != true { return false }
                return words.isEmpty ? shown.words == nil : shown.words?.hasPrefix(words) == true
            }
            return (found, "the line says \(filesShown?.words ?? "nothing")")
        }
        if let name = step.filesNew {
            let found = await waitForState(step.seconds ?? 10) { self.filesShown?.new.contains { $0.hasSuffix("/" + name) } == true }
            return (found, "marked new: \(filesShown?.new.sorted() ?? [])")
        }
        if let name = step.filesClick {
            guard let shown = filesShown, let id = shown.rows.first(where: { $0.name == name && $0.kind != .note })?.path.key else { return (false, "no row \(name)") }
            guard await clickName(id, in: shown) else { return (false, "the click on \(name) was not sent") }
            let chosen = await waitForState(5) { self.filesShown?.list.chosen == id }
            return (chosen, "chosen: \(filesShown?.list.chosen ?? "nothing")")
        }
        if let name = step.filesChosen {
            let found = await waitForState(step.seconds ?? 5) {
                guard let shown = self.filesShown, let chosen = shown.list.chosen, let responder = self.shell.window.firstResponder as? NSView else { return false }
                return chosen.hasSuffix("/" + name) && responder.isDescendant(of: shown.list)
            }
            let keys = shell.window.firstResponder.map { "\(type(of: $0))" } ?? "nothing"
            return (found, "chosen \(filesShown?.list.chosen ?? "nothing"), the keys with \(keys)")
        }
        if let name = step.filesDoubleClick {
            guard let shown = filesShown, let row = shown.rows.first(where: { $0.name == name && $0.kind != .note }) else { return (false, "no row \(name)") }
            let open = row.expanded
            guard await clickName(row.path.key, in: shown, twice: true) else { return (false, "the double-click on \(name) was not sent") }
            let toggled = await waitForState(5) { self.filesShown?.rows.first { $0.path == row.path }?.expanded == !open }
            return (toggled, "\(name) \(filesShown?.rows.first { $0.path == row.path }?.expanded == true ? "open" : "shut") after a double-click on its name")
        }
        if let title = step.filesButton {
            guard let button = filesShown?.button, !button.isHiddenOrHasHiddenAncestor, button.title == title else {
                return (false, "the line offers \(filesShown?.button.title ?? "nothing")")
            }
            return (await click(button, at: NSPoint(x: button.bounds.midX, y: button.bounds.midY)), "clicked \(title)")
        }
        if let hold = step.filesHold {
            if hold { door.holdListings() } else { door.releaseListings() }
            return (true, "")
        }
        if let ticks = step.filesTicks {
            door.tick(ticks)
            return (true, "")
        }
        if let end = step.filesEnd {
            guard end.count == 2 else { return (false, "filesEnd takes a record and a code") }
            door.endFiles(saying: end[0], code: end[1])
            return (true, "")
        }
        if step.filesDrop == true {
            door.dropFiles()
            return (true, "")
        }
        if let name = step.filesShot {
            return await filesShot(name)
        }
        if step.filesFlood == true {
            return await filesFlood(door)
        }
        return await filesBudgets(door)
    }

    /// The real use: the workspace tab's terminal flooding with an agent's output at panes4's load
    /// (``paneLoad``, 3 s of it) while the files panel beside it is open and the watch brings ten
    /// entries and lists a folder again. Gated: the flood's ours (its longest output wait and the
    /// main thread's longest hold, less the machine's share) at panes4's 100 ms; its drawable wait in
    /// its longest commit gap at ``drawableWaitBound``; a change heard to its row drawn at the
    /// spec's 120 ms ceiling (budget 50) by ``TimingGate``'s rule. Said: the main thread's longest
    /// hold.
    private func filesFlood(_ door: FakeRunnerDoor) async -> (Bool, String) {
        guard let view = pane, filesShown != nil else { return (false, "no workspace terminal with its files panel open") }
        let root = Self.filesRoot, marker = "flood-files-end"
        var names = ["src/", "README.md", "Package.swift"]
        door.setFolder(root, names.map(Self.fileEntry))
        door.setFolder(root + "/src", ["tide.ts"].map(Self.fileEntry))
        guard await waitForState(10, { self.filesShown?.list.numberOfRows == names.count }) else { return (false, "the root never showed: \(filesShown?.words ?? "")") }
        let before = Self.committed(view.terminal)
        view.terminal.resetLatency()
        mainThread.reset()
        let seconds = 3.0
        door.flood(view.name, lines: Self.paneLoad.lines, width: 150, every: Self.paneLoad.period, blocks: Int(seconds / Self.paneLoad.period), then: marker)
        let toChanged = TimingGate(name: "a change heard to its row drawn p95", statistic: .p95, tries: 10, budget: 50, ceiling: 120)
        var failure = ""
        let changes = await tried(toChanged.tries) { () async -> [String: Taken]? in
            let index = names.count - 3, name = "artifact-\(index).o"
            names.append(name)
            door.setFolder(root, names.map(Self.fileEntry))
            if index == 5 { door.setFolder(root + "/src", ["tide.ts", "quay.ts"].map(Self.fileEntry)) }
            let path = root + "/" + name
            guard await waitForState(5, { self.filesShown?.newDrawn[path] != nil }), let heard = filesShown?.changeHeard[root], let drawn = filesShown?.newDrawn[path] else {
                failure = "under the flood, \(name) drew no new row: \(filesShown?.rows.map(\.name) ?? [])"
                return nil
            }
            try? await Task.sleep(for: .milliseconds(200))
            return [toChanged.name: ((drawn - heard) * 1000, Span(heard, drawn))]
        }
        guard let changes else { return (false, failure) }
        guard await waitForState(60, { Self.shows(view, marker) }) else { return (false, "the flood never reached its end") }
        let figures = view.terminal.latency, judged = flood(figures), frames = Self.committed(view.terminal) - before
        let held = max(mainThread.longest - Heartbeat.interval * 1000, 0)
        let step = self.judged([toChanged], changes), change = step.verdicts[0]
        let budgets = [
            "the flood's ours <= 100 ms in its \(frames) frames (\(judged.said))": frames > 0 && judged.ours <= 100,
            "its drawable wait in its longest commit gap <= \(Int(Self.drawableWaitBound)) ms (\(Self.ms(figures.longestGapFetching)) ms)": figures.longestGapFetching <= Self.drawableWaitBound,
            change.said: change.met,
        ]
        let missed = budgets.filter { !$0.value }.keys.sorted()
        let said = "ours \(Self.ms(judged.ours)) ms, longest gap between commits \(Self.ms((figures.longestBetweenCommits?.length ?? 0) * 1000)) ms, "
            + "drawable wait \(Self.ms(figures.longestGapFetching)) ms, \(change.said), \(step.said), the main thread's longest hold \(Self.ms(held)) ms"
        print("files under a flood: \(said)")
        door.setFolder(root, ["src/", "README.md", "Package.swift"].map(Self.fileEntry))
        return (missed.isEmpty, (missed.isEmpty ? "within every budget" : "missed: \(missed.joined(separator: "; "))") + "; " + said)
    }

    /// Clicks the tree row of `path` on its name, as a person chooses a row, clear of the folder's
    /// disclosure, which a press in its slot opens instead; found by its path as
    /// ``Driver/click(modifiers:count:on:)`` asks for it: before macOS 27 once, so a double-click's
    /// second click lands on the row found for the first; on macOS 27 as each click is taken, so it
    /// lands on that path's row then, the same row unless a relist remade it.
    private func clickName(_ path: String, in shown: FilesShown, twice: Bool = false) async -> Bool {
        let list = shown.list
        return await click(count: twice ? 2 : 1) {
            list.layoutSubtreeIfNeeded()
            guard let rows = self.filesShown.flatMap({ $0.list === list ? $0.rows : nil }), let index = rows.firstIndex(where: { $0.path.key == path }) else { return nil }
            let rect = list.rect(ofRow: index), depth = Double(rows[index].depth)
            let name = RowStyle.tree.margin + RowStyle.tree.leading + depth * RowStyle.indent + 12 + 4 + 8
            return (list, NSPoint(x: Double(rect.minX) + name, y: Double(rect.midY)))
        }
    }

    /// How long the drive leaves the menu bar between two ⌃⌘S: AppKit sleeps before a menu item's key
    /// equivalent repeated sooner (NSMENU_IS_THROTTLING_REPEATED_MENU_ITEM_INVOCATIONS, about 50 ms
    /// on round five's run), which no person pressing it once meets.
    static let menuRest = 0.6

    /// The rows scrolled end to end as a fast flick scrolls them: a wheel event of 20 rows a frame,
    /// each frame given its 16 ms to draw before the next, so the main thread's longest hold is the
    /// app's own drawing, not the drive's wheel events piled into one turn.
    func flick(_ view: NSScrollView, to fraction: Double) async -> (Bool, String) {
        guard let document = view.documentView else { return (false, "the scroll view holds nothing") }
        let room = Double(document.frame.height) - Double(view.contentSize.height)
        guard room > 0 else { return (false, "nothing to scroll") }
        let wanted = room * min(max(fraction, 0), 1), step = 20 * RowStyle.tree.height
        var frames = 0
        while abs(Double(view.contentView.bounds.minY) - wanted) > 0.5 {
            let left = wanted - Double(view.contentView.bounds.minY), before = view.contentView.bounds.minY
            let delta = Int32((left > 0 ? -min(step, left) : min(step, -left)).rounded(left > 0 ? .down : .up))
            guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0),
                  let event = NSEvent(cgEvent: wheel) else { return (false, "no scroll-wheel event") }
            view.scrollWheel(with: event)
            guard view.contentView.bounds.minY != before else { return (false, "the wheel moved nothing at \(before) of \(room) pt") }
            frames += 1
            try? await Task.sleep(for: .milliseconds(16))
        }
        return (true, "scrolled to \(Int(view.contentView.bounds.minY)) of \(Int(room)) pt in \(frames) frames")
    }

    /// The file pane's steps: an agent's write, opening from the tree, what it shows, typing, the
    /// one line, Compare and the sheet.
    /// The pictures the script's image files hold, each made here by the system's own encoders.
    static func picture(_ name: String) -> [UInt8]? {
        func drawn(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage? {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.setShouldAntialias(false)
            draw(context)
            return context.makeImage()
        }
        func file(_ type: String, _ frames: [CGImage?], delays: [Double] = []) -> [UInt8]? {
            let data = NSMutableData(), images = frames.compactMap(\.self)
            guard images.count == frames.count, let destination = CGImageDestinationCreateWithData(data, type as CFString, images.count, nil) else { return nil }
            if !delays.isEmpty { CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 1]] as CFDictionary) }
            for (index, image) in images.enumerated() {
                CGImageDestinationAddImage(destination, image, delays.isEmpty ? nil : [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delays[index]]] as CFDictionary)
            }
            return CGImageDestinationFinalize(destination) ? Array(data as Data) : nil
        }
        func fill(_ context: CGContext, _ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1, _ rect: CGRect) {
            context.setFillColor(red: red, green: green, blue: blue, alpha: alpha)
            context.fill(rect)
        }
        func chart(_ context: CGContext) {
            fill(context, 0.96, 0.96, 0.94, 1, CGRect(x: 0, y: 0, width: 640, height: 400))
            for edge in [CGRect(x: 0, y: 0, width: 640, height: 1), CGRect(x: 0, y: 399, width: 640, height: 1), CGRect(x: 0, y: 0, width: 1, height: 400), CGRect(x: 639, y: 0, width: 1, height: 400)] { fill(context, 0.8, 0.1, 0.1, 1, edge) }
            for line in stride(from: 40, to: 300, by: 2) { fill(context, 0.1, 0.1, 0.1, 1, CGRect(x: line, y: 40, width: 1, height: 120)) }
            for line in stride(from: 200, to: 360, by: 2) { fill(context, 0.1, 0.1, 0.1, 1, CGRect(x: 40, y: line, width: 260, height: 1)) }
            for bar in 0 ..< 6 { fill(context, 0.1, 0.35, 0.7, 1, CGRect(x: 340 + bar * 44, y: 40, width: 32, height: 60 + bar * 48)) }
        }
        switch name {
        case "chart": return file("public.png", [drawn(640, 400, chart)])
        case "cut": return file("public.png", [drawn(640, 400, chart)]).map { Array($0.dropLast($0.count / 3)) }
        case "clear":
            return file("public.png", [drawn(480, 320) { context in
                fill(context, 0.9, 0.3, 0.1, 1, CGRect(x: 40, y: 40, width: 200, height: 240))
                fill(context, 0.1, 0.4, 0.8, 0.5, CGRect(x: 160, y: 100, width: 280, height: 160))
            }])
        case "photo":
            return file("public.jpeg", [drawn(4000, 3000) { context in
                for band in 0 ..< 100 { fill(context, Double(band) / 100, 0.45, 1 - Double(band) / 100, 1, CGRect(x: band * 40, y: 0, width: 40, height: 3000)) }
                for ring in 0 ..< 6 { fill(context, 0.98, 0.9, 0.6, 1, CGRect(x: 400 + ring * 560, y: 1200, width: 360, height: 600)) }
            }])
        case "huge":
            return file("public.png", [CGContext(data: nil, width: 11600, height: 11400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage()])
        case "moving":
            let frames = [0.15, 0.5, 0.85].enumerated().map { index, ink in
                drawn(240, 240) { context in
                    fill(context, 0.95, 0.95, 0.95, 1, CGRect(x: 0, y: 0, width: 240, height: 240))
                    fill(context, ink, 0.3, 1 - ink, 1, CGRect(x: 20 + index * 70, y: 90, width: 60, height: 60))
                }
            }
            return file("com.compuserve.gif", frames, delays: [0.2, 0.2, 0.2])
        default: return nil
        }
    }

    private func performFile(_ step: Step) async -> (Bool, String)? {
        let pane = { self.workbench.filePaneShown }
        if let write = step.fileWrite, write.count == 2, let door = GoldenDesk.door {
            door.setFile(Self.filesPath(write[0]), Array(write[1].utf8))
            return (true, "\(write[0]) now holds \(write[1].utf8.count) bytes")
        }
        if let name = step.fileOpen {
            guard workbench.openFile(at: Self.filesPath(name)) else { return (false, "no file row \(name) to open") }
            let opened = await waitForState(step.seconds ?? 10) { pane()?.sliding == false }
            return (opened, "the file pane: \(pane().map { "\($0.text.utf8.count) bytes" } ?? "none")")
        }
        if let text = step.fileShows {
            let shown = await waitForState(step.seconds ?? 10) { pane()?.text == text && pane()?.editable == true }
            return (shown, "the file pane shows \(pane()?.text.debugDescription ?? "nothing")\(pane()?.editable == true ? "" : ", not yet typed in")")
        }
        if let typed = step.fileType {
            guard let editor = pane()?.editor, editor.isEditable else { return (false, "no file pane to type in") }
            shell.window.makeFirstResponder(editor)
            let end = (editor.string as NSString).length
            editor.insertText(typed, replacementRange: NSRange(location: end, length: 0))
            return (true, "typed \(typed.debugDescription)")
        }
        if let words = step.fileNote {
            let said = await waitForState(step.seconds ?? 10) { (pane()?.note ?? "") == words }
            return (said, "the file pane's line says \(pane()?.note ?? "nothing")")
        }
        if let unsaved = step.fileUnsaved {
            let found = await waitForState(step.seconds ?? 10) { pane()?.clean == !unsaved }
            return (found, "the file pane is \(pane()?.clean == true ? "clean" : "unsaved"); its line: \(pane()?.note ?? "none")")
        }
        if let offers = step.fileCompare {
            guard workbench.compareFile() else { return (false, "no Compare to press: \(pane()?.note ?? "no line")") }
            let up = await waitForState(step.seconds ?? 5) { self.workbench.sheetOffers == offers }
            return (up, "the sheet offers \(workbench.sheetOffers)")
        }
        if let title = step.fileSheet {
            let pressed = workbench.sheetUp
            guard workbench.pressSheet(title) else { return (false, "the sheet offers no \(title): \(workbench.sheetOffers)") }
            let gone = await waitForState(step.seconds ?? 5) { self.workbench.sheetUp !== pressed }
            return (gone, "pressed \(title)")
        }
        if let heading = step.fileSheetSays {
            let says = await waitForState(step.seconds ?? 5) { self.workbench.sheetHeading == heading }
            return (says, "the sheet says \(workbench.sheetHeading ?? "nothing, none is up")")
        }
        if let text = step.fileTheirs {
            let held = await waitForState(step.seconds ?? 10) { pane()?.theirs == text }
            return (held, "the file pane holds for Compare \(pane()?.theirs?.debugDescription ?? "nothing")")
        }
        if let holds = step.fileHolds, holds.count == 2, let door = GoldenDesk.door {
            let path = Self.filesPath(holds[0]), wanted = Array(holds[1].utf8)
            let held = await waitForState(step.seconds ?? 10) { door.file(path) == wanted }
            return (held, "\(holds[0]) holds \(door.file(path).map { String(decoding: $0, as: UTF8.self).debugDescription } ?? "nothing")")
        }
        if step.fileSaveWhileLoading == true, let door = GoldenDesk.door { return await fileSaveWhileLoading(door) }
        if let text = step.terminalPrints, let door = GoldenDesk.door {
            guard let terminal = self.pane else { return (false, "no workspace terminal focused") }
            door.print(terminal.name, text + "\r\n")
            let shown = await waitForState(step.seconds ?? 10) { terminal.terminal.cell(of: text) != nil }
            return (shown, shown ? "the terminal shows \(text.debugDescription)" : "the terminal never showed \(text.debugDescription)")
        }
        if let text = step.fileCommandClick {
            guard let terminal = self.pane, let cell = terminal.terminal.cell(of: text) else { return (false, "the workspace terminal shows no \(text.debugDescription)") }
            return (await click(terminal.terminal, at: terminal.terminal.point(of: cell), modifiers: .command), "⌘-clicked \(text.debugDescription) at column \(cell.x + 1), row \(cell.y + 1)")
        }
        if let pair = step.urlCommandClick, pair.count == 2 {
            guard let view = self.pane?.terminal, let cell = view.cell(of: pair[0]) else { return (false, "the workspace terminal shows no \(pair[0].debugDescription)") }
            var opened: [String] = []
            let browser = view.openURL
            view.openURL = { opened.append($0.absoluteString) }
            defer { view.openURL = browser }
            let clicked = await click(view, at: view.point(of: cell), modifiers: .command)
            let done = await waitForState(step.seconds ?? 5) { !opened.isEmpty }
            return (clicked && done && opened == [pair[1]], "⌘-clicked \(pair[0].debugDescription) at column \(cell.x + 1), row \(cell.y + 1): opened \(opened)")
        }
        if let shown = step.urlCommandHover, shown.count == 2 {
            guard let view = self.pane?.terminal, let cell = view.cell(of: shown[0]) else { return (false, "the workspace terminal shows no \(shown[0].debugDescription)") }
            if let card = self.pane?.status.says { return (false, "the terminal's card says \(card.debugDescription) over the address") }
            let window = shell.window.windowNumber
            var rows: [Int] = []
            let (shot, said) = await inBothLooks(shown[1]) { file in
                Self.hover(view, at: view.point(of: cell), modifiers: .command)
                guard await self.waitForState(step.seconds ?? 5, { (view.shownLink?.spans.count ?? 0) > 1 }) else { return }
                rows.append(view.shownLink?.spans.count ?? 0)
                await self.drawnAndCommitted()
                await self.captureIfAsked(.window(window), to: file)
            }
            Self.hover(view, at: view.point(of: cell), modifiers: [])
            let gone = await waitForState(step.seconds ?? 5) { view.shownLink == nil }
            return (shot && rows.count == 2 && gone, "⌘ over \(shown[0].debugDescription) underlined the address on \(rows) rows; the underline \(gone ? "gone" : "kept") without ⌘; \(said)")
        }
        if let line = step.fileAtLine {
            let lines = { self.workbench.fileLines }
            let there = await waitForState(step.seconds ?? 10) { pane()?.editable == true && lines()?.at == line && lines()?.caret == line }
            return (there, "the file pane: the band at \(lines()?.at.map(String.init) ?? "no line"), the caret on line \(lines()?.caret ?? 0)")
        }
        if let name = step.filesRowShown ?? step.filesRowGone {
            let shown = step.filesRowShown != nil
            let path = FileName(Self.filesPath(name)), named = { (row: FileTree.Row) in name.contains("/") ? row.path == path : row.name == name }
            let there = await waitForState(step.seconds ?? 10) { (self.filesShown?.rows.contains(where: named) == true) == shown }
            return (there, "the tree's rows: \(filesShown?.rows.prefix(12).map(\.name) ?? [])")
        }
        if let words = step.terminalSays {
            let said = await waitForState(step.seconds ?? 10) { self.pane?.status.says == words }
            return (said, "the terminal's card says \(self.pane?.status.says ?? "nothing")")
        }
        if step.fileSave == true {
            guard workbench.saveFile() else { return (false, "no file pane to save") }
            return (true, "⌘S")
        }
        if let offers = step.fileSheetUp {
            let up = await waitForState(step.seconds ?? 5) { self.workbench.sheetOffers == offers }
            return (up, "the sheet offers \(workbench.sheetOffers)")
        }
        if let refusal = step.fileRefuseSave, refusal.count == 2, let kind = FileRefusal(rawValue: refusal[0]), let door = GoldenDesk.door {
            door.refuseNextSave(kind, saying: refusal[1])
            return (true, "the next save is refused \(refusal[0])")
        }
        if let name = step.fileRemove, let door = GoldenDesk.door {
            door.removeFile(Self.filesPath(name))
            return (true, "\(name) deleted on the workspace")
        }
        if step.fileLookSwitch == true { return await fileLookSwitch() }
        if step.fileBudgets == true, let door = GoldenDesk.door { return await fileBudgets(door) }
        if let write = step.imageWrite, write.count == 2, let door = GoldenDesk.door {
            if write[1].isEmpty {
                door.removeFile(Self.filesPath(write[0]))
                return (true, "\(write[0]) is gone")
            }
            guard let bytes = Self.picture(write[1]) else { return (false, "no picture named \(write[1]) could be made here") }
            door.setFile(Self.filesPath(write[0]), bytes)
            return (true, "\(write[0]) now holds \(bytes.count) bytes")
        }
        if let says = step.imageSays, says.count == 2 {
            let was = says[1].isEmpty ? -1 : zoomSaid
            let drawn = await waitForState(step.seconds ?? 10) {
                guard let shown = pane(), let line = shown.facts else { return false }
                return shown.image.isDrawn && line.hasPrefix(says[0]) && line.hasSuffix(says[1]) && (shown.image.percent == nil) == says[1].isEmpty && shown.image.zoom != was
            }
            guard drawn, let image = pane()?.image else { return (false, "the image's line says \(pane()?.facts ?? pane()?.sentence ?? "nothing")") }
            let shown = image.shown, scale = Double(shell.window.backingScaleFactor), inWindow = image.convert(shown, to: nil)
            let whole = [inWindow.minX, inWindow.minY].allSatisfy { abs(Double($0) * scale - (Double($0) * scale).rounded()) < 0.001 }
            let centred = abs(Double(shown.midX - image.bounds.midX)) <= 0.5 / scale + 0.001 && abs(Double(shown.midY - image.bounds.midY)) <= 0.5 / scale + 0.001
            let roomy = image.bounds.insetBy(dx: Look.Space.l - 0.5, dy: Look.Space.l - 0.5).contains(shown)
            let fitted = says[1].isEmpty
            zoomSaid = fitted ? -1 : image.zoom
            return (!fitted || whole && centred && roomy, "\(pane()?.facts ?? ""): shown at \(shown) of \(image.bounds.size) at \(scale)x, zoom \(image.zoom)\(whole ? "" : ", NOT on whole pixels")\(centred ? "" : ", NOT centred")\(roomy ? "" : ", NOT inside its room")")
        }
        if step.imageClick == true {
            guard let image = pane()?.image, image.isDrawn else { return (false, "no image to click") }
            let clicked = await click(image, at: NSPoint(x: image.bounds.midX, y: image.bounds.midY))
            return (clicked && shell.window.firstResponder === image, "clicked the image; \(whereKeysGo)")
        }
        if let frame = step.imagePlaying {
            let reduced = Motion.shared.reduced, held = pane()?.image.playing
            Motion.shared.reduced = false
            let there = await waitForState(step.seconds ?? 10) { pane()?.image.playing == frame }
            Motion.shared.reduced = reduced
            return (there && (!reduced || held == 0), "the image is on frame \(pane()?.image.playing ?? -1); Reduce Motion \(reduced ? "on here: it stood on frame \(held ?? -1) until motion was let, and is put back" : "off here")")
        }
        if let name = step.imageShot {
            return await filesShot(name) { pane()?.image.scrolls.flashScrollers() }
        }
        if let words = step.fileSentence {
            let said = await waitForState(step.seconds ?? 10) { pane()?.sentence?.hasPrefix(words) == true }
            return (said, "the file pane says \(pane()?.sentence ?? pane()?.facts ?? "nothing")")
        }
        if step.fileClose == true {
            guard workbench.closeFile() else { return (false, "no file pane to close") }
            let gone = await waitForState(step.seconds ?? 5) { pane() == nil }
            return (gone, gone ? "the file pane closed" : "the file pane stayed: \(pane()?.clean == false ? "unsaved" : "clean")")
        }
        return nil
    }

    /// B1: a 4 MB file opened, and ⌘S pressed while the view still takes it a slice a turn: the
    /// save refuses in words, nothing goes on the wire and the workspace's file stays whole; once
    /// in, it is typed in, still as it was. The pane closed after, the root as it was.
    private func fileSaveWhileLoading(_ door: FakeRunnerDoor) async -> (Bool, String) {
        let pane = { self.workbench.filePaneShown }, name = "slow.ts", path = Self.filesPath(name)
        let line = "export const tide = \"" + String(repeating: "~", count: 90) + "\";\n"
        let slow = Array(String(repeating: line, count: 4 * 1024 * 1024 / line.utf8.count).utf8)
        let found = door.folder(Self.filesRoot) ?? []
        door.setFolder(Self.filesRoot, found + [Self.fileEntry("slow.ts")])
        door.setFile(path, slow)
        defer {
            door.removeFile(path)
            door.setFolder(Self.filesRoot, found)
        }
        guard await waitForState(10, { self.filesShown?.rows.contains { $0.name == name } == true }) else { return (false, "the root never listed \(name)") }
        let writes = { door.filesReceived.filter { if case .filesWrite = $0 { true } else { false } }.count }, before = writes()
        guard workbench.openFile(at: path) else { return (false, "no row \(name) to open") }
        guard await waitForState(10, { (pane()?.text.isEmpty == false) && pane()?.editable == false }) else {
            return (false, "\(name) was never seen loading: \(pane().map { "\($0.text.utf8.count) bytes, editable \($0.editable)" } ?? "no pane")")
        }
        let shownWhenSaved = pane()?.text.utf8.count ?? 0
        guard workbench.saveFile() else { return (false, "no file pane to save") }
        let words = "\(name) is still loading. Nothing was saved."
        let refused = pane()?.note == words
        guard await waitForState(10, { pane()?.editable == true }) else { return (false, "\(name) was never whole") }
        let whole = pane()?.text.utf8.count ?? 0
        guard await waitForState(1, { writes() > before }) == false else { return (false, "⌘S while loading put a write on the wire") }
        let kept = door.file(path) == slow
        guard workbench.closeFile(), await waitForState(5, { pane() == nil }) else { return (false, "\(name) did not close") }
        let said = "⌘S with \(shownWhenSaved) of \(slow.count) bytes in the view: the line said \(refused ? words.debugDescription : "something else"); whole after: \(whole) bytes; the workspace's file \(kept ? "unchanged" : "changed")"
        return (refused && kept && whole == slow.count, said)
    }

    /// The look switched to dark and back with the file open beside the terminal: nothing over the
    /// terminal against ``OverTerminals``' rule before or after either switch, and no bitmap given to
    /// the large layers over it meanwhile.
    private func fileLookSwitch() async -> (Bool, String) {
        guard let (terminal, _) = workbench.fileAndTerminal, let root = shell.window.contentView?.superview else { return (false, "no file open beside a terminal") }
        var broken = OverTerminals.misses(over: terminal.terminal, of: terminal, in: root).map { "before: \($0)" }
        let painting = PaintWatch()
        painting.watch(OverTerminals.largeLayers(over: terminal.terminal, of: terminal, in: root))
        let start = NSApp.appearance
        for (name, look) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            NSApp.appearance = NSAppearance(named: look)
            _ = await lookDrawn()
            broken += OverTerminals.misses(over: terminal.terminal, of: terminal, in: root).map { "after \(name): \($0)" }
        }
        NSApp.appearance = start
        painting.stop()
        if painting.paints > 0 { broken.append("\(painting.paints) bitmaps given to what lies over the terminal") }
        return (broken.isEmpty, broken.isEmpty ? "nothing over the terminal, nothing painted over it, through dark and light" : broken.joined(separator: "; "))
    }

    /// The spec's figures for the file pane, app side, the door answering at once: a 5 MB file to its
    /// first screen drawn and to typing possible, the main thread's costliest turn while it loads, a
    /// key to its glyph drawn; a clean pane's change to its new text drawn; ⌘S of 100 KB to the dot
    /// gone. Each by ``TimingGate``'s rule over its tries (``tried(_:_:)``), its budget said.
    private func fileBudgets(_ door: FakeRunnerDoor) async -> (Bool, String) {
        let line = "export const tide = { at: 42, height: 1.25, rounding: \"minutes\" };\n"
        let big = Array(String(repeating: line, count: 5_000_000 / line.utf8.count).utf8)
        let hundred = Array(String(repeating: line, count: 100_000 / line.utf8.count).utf8)
        door.setFolder(Self.filesRoot, ["big.ts", "hundred.ts", "src/", "README.md", "Package.swift"].map(Self.fileEntry))
        door.setFile(Self.filesPath("big.ts"), big)
        door.setFile(Self.filesPath("hundred.ts"), hundred)
        guard await waitForState(10, { self.filesShown?.list.numberOfRows == 5 }) else { return (false, "the root never listed big.ts") }
        let pane = { self.workbench.filePaneShown }
        func closed() async -> Bool {
            if pane() != nil { _ = workbench.closeFile() }
            return await waitForState(5) { pane() == nil }
        }
        let firstScreen = TimingGate(name: "a 5 MB file chosen to its first screen drawn p95", statistic: .p95, tries: 3, budget: 60, ceiling: 150)
        let typing = TimingGate(name: "the same file to typing possible p95", statistic: .p95, tries: 3, budget: 400, ceiling: 1000)
        // The costliest load turn is CoreText shaping glyphs and the layer's draw, not the 32 KiB
        // slice appended (1.5 ms at most): halving the slice did not lower its p95 (#525). These two
        // CPU figures gate at two 60 Hz frames, 32 ms: over 11 runs on hosted runners (main and
        // unrelated branches, 2026-11-21/22) the load turn read 9.4 to 17.6 ms and the key 7.2 to
        // 16.7 ms, and a 16 ms ceiling failed main itself at 17.6. The 16 and 8 ms marks are said,
        // never gated; what regresses for real is caught by the pane's structural tests
        // (`aKeyNeverReadsTheWholeText`, `aSliceIsLaidOutOnce`) and by 32 ms itself.
        let hold = TimingGate(name: "loading it: the main thread's own CPU in its costliest turn, the least of three", statistic: .least, tries: 3, budget: 8, mark: 16, ceiling: 32)
        let key = TimingGate(name: "a key typed in a 5 MB file to its glyph drawn, the least of three", statistic: .least, tries: 3, budget: 8, mark: 16, ceiling: 32)
        let change = TimingGate(name: "a clean pane's change to the new text drawn p95", statistic: .p95, tries: 5, budget: 80, ceiling: 200)
        let save = TimingGate(name: "⌘S of 100 KB to the dot gone p95", statistic: .p95, tries: 5, budget: 40, ceiling: 100)
        var loadingPhases = "", keyPhases = "", failure = ""
        func phases() -> String {
            PanePhases.phases.sorted { $0.value.total > $1.value.total }.map { "\($0.key) \(Self.ms($0.value.total * 1000)) ms in all, \(Self.ms($0.value.longest * 1000)) ms at most" }.joined(separator: ", ")
        }
        let loads = await tried(hold.tries) { () async -> [String: Taken]? in
            guard await closed() else {
                failure = "the file pane would not close: unsaved"
                return nil
            }
            mainTurns.reset()
            mainThread.reset()
            PanePhases.resetPhases()
            let opened = CACurrentMediaTime()
            guard workbench.openFile(at: Self.filesPath("big.ts")) else {
                failure = "no row big.ts"
                return nil
            }
            guard await waitForState(10, { (pane()?.editor.textStorage?.length ?? 0) > 0 }), let editor = pane()?.editor else {
                failure = "big.ts showed nothing"
                return nil
            }
            editor.displayIfNeeded()
            let drawn = CACurrentMediaTime()
            guard await waitForState(10, { pane()?.editable == true }) else {
                failure = "big.ts was never whole"
                return nil
            }
            let whole = CACurrentMediaTime(), held = mainTurns.longestCPU
            if held > 16 { tellLongestHold("loading a 5 MB file") }
            loadingPhases = phases()
            shell.window.makeFirstResponder(editor)
            PanePhases.resetPhases()
            mainThread.reset()
            let typed = CACurrentMediaTime()
            editor.insertText("x", replacementRange: NSRange(location: 0, length: 0))
            PanePhases.timed("view: displayed after the key") { editor.displayIfNeeded() }
            let shown = CACurrentMediaTime()
            if (shown - typed) * 1000 > 16 { tellLongestHold("a key in a 5 MB file") }
            keyPhases = phases()
            editor.undoManager?.undo()
            return [
                firstScreen.name: ((drawn - opened) * 1000, Span(opened, drawn)), typing.name: ((whole - opened) * 1000, Span(opened, whole)),
                hold.name: (held, Span(opened, whole)), key.name: ((shown - typed) * 1000, Span(typed, shown)),
            ]
        }
        guard let loads else { return (false, failure) }
        guard await closed(), workbench.openFile(at: Self.filesPath("hundred.ts")), await waitForState(10, { pane()?.editable == true }) else { return (false, "hundred.ts never opened") }
        var index = 0
        let changes = await tried(change.tries) { () async -> [String: Taken]? in
            let changed = hundred + Array("// change \(index)\n".utf8)
            index += 1
            let heard = CACurrentMediaTime()
            door.setFile(Self.filesPath("hundred.ts"), changed)
            let wanted = String(decoding: changed, as: UTF8.self)
            guard await waitForState(10, { pane()?.text == wanted }) else {
                failure = "a change to a clean pane was not shown"
                return nil
            }
            pane()?.editor.displayIfNeeded()
            let drawn = CACurrentMediaTime()
            return [change.name: ((drawn - heard) * 1000, Span(heard, drawn))]
        }
        guard let changes else { return (false, failure) }
        index = 0
        let saves = await tried(save.tries) { () async -> [String: Taken]? in
            guard let editor = pane()?.editor else {
                failure = "hundred.ts closed before its saves"
                return nil
            }
            editor.insertText("// saved \(index)\n", replacementRange: NSRange(location: 0, length: 0))
            index += 1
            let saved = CACurrentMediaTime()
            _ = workbench.saveFile()
            guard await waitForState(10, { pane()?.clean == true }) else {
                failure = "a save of hundred.ts never cleared the dot: \(pane()?.note ?? "")"
                return nil
            }
            let cleared = CACurrentMediaTime()
            return [save.name: ((cleared - saved) * 1000, Span(saved, cleared))]
        }
        guard let saves else { return (false, failure) }
        _ = await closed()
        door.setFolder(Self.filesRoot, ["src/", "README.md", "Package.swift"].map(Self.fileEntry))
        let tries = loads.merging(changes) { one, _ in one }.merging(saves) { one, _ in one }
        let step = judged([firstScreen, typing, hold, key, change, save], tries)
        let cpu = step.verdicts.filter { $0.name == hold.name || $0.name == key.name }
        func all(_ gate: TimingGate) -> String {
            let values = tries[gate.name]?.map(\.value) ?? []
            return "\(Self.ms(Percentiles(milliseconds: values).p95)) ms over \(values.count) tries"
        }
        let marks = cpu.map { verdict in
            "\(verdict.name) \(Self.ms(verdict.value)) ms, \(verdict.value <= 8 ? "within" : verdict.value <= 16 ? "over the 8 ms mark, within" : "over") the 16 ms mark"
        }
        print("file figures: \((step.verdicts.map(\.said) + [step.said]).joined(separator: "; ")); loading p95 \(all(hold)) and a key p95 \(all(key)); the marks, said and never gated: \(marks.joined(separator: "; "))")
        print("file figures, where the last load's time went: \(loadingPhases)")
        print("file figures, where the last key's time went: \(keyPhases)")
        let verdict = Self.line(step)
        return (verdict.ok, verdict.said + "; loading p95 \(all(hold)), a key p95 \(all(key)) (reported); " + marks.joined(separator: "; ") + " (reported)")
    }

    /// What the main thread was doing in its longest hold since the heartbeat's reset, as the
    /// sampler saw it: printed, so a hold over its ceiling names its own cause.
    private func tellLongestHold(_ phase: String) {
        guard let gap = mainThread.stalls.longest() else { return }
        mainStacks.told(gap).forEach { print("files, \(phase), the main thread's longest hold: \($0)") }
    }

    /// The steps of making, renaming, moving, deleting and revealing in the tree.
    private func performChange(_ step: Step) async -> (Bool, String)? {
        if let act = step.filesAct, act.count == 2 {
            return (workbench.filesAct(act[1], on: act[0]), "\(act[1]) on \(act[0])")
        }
        if let act = step.filesMenuAct, act.count == 2 {
            return await filesMenuAct(act[1], on: act[0], within: step.seconds ?? 5)
        }
        if let name = step.filesName {
            return (workbench.filesName(name), "typed \(name) and ⏎")
        }
        if let words = step.filesNameSays {
            let said = await waitForState(step.seconds ?? 10) { self.workbench.filesNameSays == words }
            return (said, "the name field says \(workbench.filesNameSays ?? "nothing: none is open")")
        }
        if step.filesNameClick == true {
            guard let box = workbench.filesNameBox else { return (false, "no name field is open") }
            guard await click(box, at: NSPoint(x: box.bounds.midX, y: box.bounds.midY)) else { return (false, "the click was not made") }
            let held = await waitForState(step.seconds ?? 2) { self.workbench.filesNameHoldsKeys }
            return (held, "the name field clicked; \(whereKeysGo)")
        }
        if let drop = step.filesDropInto, drop.count == 2 {
            return (workbench.filesDrop([drop[0]], into: drop[1]), "\(drop[0]) dropped into \(drop[1].isEmpty ? "the root" : drop[1])")
        }
        if let name = step.filesHover {
            guard workbench.filesHover(name) else { return (false, "no row \(name) to hold the pointer over") }
            guard !name.isEmpty else { return (true, "the pointer given back") }
            let shown = await waitForState(step.seconds ?? 5) { self.workbench.filesActionsShown(name) }
            return (shown, "\(name) under the pointer, its ⋯ \(shown ? "shown" : "not shown")")
        }
        if let shown = step.filesMenu, shown.count == 2 {
            guard workbench.filesMenu(shown[0]) != nil else { return (false, "\(shown[0]) offers no menu") }
            return await framesInBothLooks(shown[1]) { file in await self.captureFilesMenu(shown[0], to: file) }
        }
        if let shown = step.filesMenuOfAll, shown.count > 2 {
            let names = Array(shown.dropFirst())
            guard workbench.filesChoose(names) else { return (false, "not every row of \(names.joined(separator: ", ")) is shown") }
            return await framesInBothLooks(shown[0]) { file in
                _ = self.workbench.filesChoose(names)
                await self.captureFilesMenu(names[0], to: file)
            }
        }
        if let shot = step.fileMenuShot {
            guard let menu = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu else { return (false, "the app has no File menu") }
            return await framesInBothLooks(shot) { file in await self.capture(menu, at: NSPoint(x: 40, y: 40), in: self.workbench, to: file) }
        }
        if let root = step.filesRoot {
            let said = await waitForState(step.seconds ?? 10) { self.workbench.barShown.folder == root }
            return (said, "the panel's head says \(workbench.barShown.folder)")
        }
        if let root = step.filesUp {
            let up = workbench.barShown.up
            guard !up.isHidden, up.isEnabled, await click(up, at: NSPoint(x: up.bounds.midX, y: up.bounds.midY)) else { return (false, "Up One Level is hidden, off or in no window") }
            let said = await waitForState(step.seconds ?? 10) { self.workbench.barShown.folder == root }
            return (said, "up one level, the panel's head says \(workbench.barShown.folder)")
        }
        if let by = step.filesWiden {
            guard let edge = workbench.filesOnScreen?.edge, let before = workbench.barShown.panelBelow else { return (false, "no files panel shown") }
            let start = clickPoint(NSPoint(x: edge.bounds.midX, y: edge.bounds.midY), in: edge), outward = workbench.userInterfaceLayoutDirection == .rightToLeft ? by : -by
            mouse(.leftMouseDown, at: start, clicks: 1)
            mouse(.leftMouseDragged, at: NSPoint(x: Double(start.x) + outward, y: Double(start.y)), clicks: 1)
            mouse(.leftMouseUp, at: NSPoint(x: Double(start.x) + outward, y: Double(start.y)), clicks: 1)
            let after = workbench.barShown.panelBelow ?? 0
            return (abs(after - before - by) <= 0.5, "the panel's edge dragged \(by) pt out: \(before) pt wide, then \(after)")
        }
        if let title = step.filesAsks {
            let asked = await waitForState(step.seconds ?? 5) { self.workbench.filesQuestion == title }
            return (asked, "the question asks \(workbench.filesQuestion ?? "nothing")")
        }
        if let answer = step.filesAnswer {
            return (workbench.filesAnswer(answer), "answered \(answer)")
        }
        if let text = step.terminalTyped, let door = GoldenDesk.door {
            guard let terminal = pane else { return (false, "no workspace terminal focused") }
            let text = text.replacingOccurrences(of: "<session>", with: terminal.name)
            let wanted = Array(text.utf8)
            let typed = await waitForState(step.seconds ?? 10) { door.typed(into: terminal.name).suffix(wanted.count).elementsEqual(wanted) }
            let all = door.typed(into: terminal.name), broken = all.contains(0x0A) || all.contains(0x0D)
            if typed { door.print(terminal.name, text) }
            return (typed && !broken, "the terminal was typed \(String(decoding: all.suffix(120), as: UTF8.self).debugDescription)")
        }
        return nil
    }

    /// `title` chosen from row `name`'s ⋯ menu as a person chooses it: a click on the row, a click on
    /// its ⋯, the item chosen while AppKit tracks the menu; then the name field holds the keys.
    private func filesMenuAct(_ title: String, on name: String, within seconds: Double) async -> (Bool, String) {
        guard let (list, id) = workbench.filesRow(named: name), await clickRow(id, in: list) else { return (false, "no row \(name) to click") }
        let more = { Self.more(id, holding: title, in: list) }
        guard more() != nil else { return (false, "\(name)'s ⋯ menu has no \(title)") }
        let tracked = MenuTracked(titled: title)
        guard await click(on: { more().map { ($0, NSPoint(x: $0.bounds.midX, y: $0.bounds.midY)) } }) else {
            tracked.abandon()
            return (false, "\(name)'s ⋯ could not be clicked")
        }
        guard await tracked.chosen(within: seconds, by: self) else { return (false, "the click on \(name)'s ⋯ opened no menu") }
        let held = await waitForState(seconds) { self.workbench.filesNameHoldsKeys }
        return (held, "chose \(title) from \(name)'s menu; the name field \(held ? "holds" : "never held") the keys")
    }

    /// Row `name`'s context menu popped up at its row as a right-click shows it, the whole screen
    /// taken a moment later (the menu is a window of its own), then the menu closed.
    private func captureFilesMenu(_ name: String, to file: URL) async {
        guard let (menu, row) = workbench.filesMenu(name) else { return }
        await capture(menu, at: NSPoint(x: 40, y: Double(row.bounds.maxY)), in: row, to: file)
    }

    private func capture(_ menu: NSMenu, at point: NSPoint, in view: NSView, to file: URL) async {
        guard let shot = Shot.begin(.menu, to: file) else { return }
        menu.perform(#selector(NSMenu.cancelTracking), with: nil, afterDelay: 2.5, inModes: [.common])
        menu.popUp(positioning: nil, at: point, in: view)
        await shot.taken()
    }

    /// The window in both looks, then with the workbench and the panel laid out right to left, as a
    /// right-to-left Mac lays them out, in both again.
    private func filesShot(_ name: String, before: @MainActor () -> Void = {}) async -> (Bool, String) {
        guard Shot.everyFrame else { return Self.noFrame }
        let window = shell.window.windowNumber
        let (ok, said) = await inBothLooks(name) { file in
            before()
            await self.capture(.window(window), to: file)
        }
        let bench = workbench
        func direct(_ direction: NSUserInterfaceLayoutDirection) {
            bench.userInterfaceLayoutDirection = direction
            bench.setFrameSize(bench.frame.size)
        }
        direct(.rightToLeft)
        let (mirrored, saidMirrored) = await inBothLooks(name + "-rtl") { file in
            before()
            await self.capture(.window(window), to: file)
        }
        direct(.leftToRight)
        return (ok && mirrored, said + "; " + saidMirrored)
    }

    /// The spec's figures, app side, with the door answering at once, each by ``TimingGate``'s rule
    /// over its tries (``tried(_:_:)``), p95 over ten or the least of three:
    /// ⌃⌘S to the first rows drawn; a 5,000-entry folder's whole listing heard to its rows drawn;
    /// the main thread's longest hold scrolling those rows end to end and back by the wheel; a
    /// change heard to the new row drawn with its cue; the main thread's longest hold while 2,000
    /// changes land in a shown folder. Each budget is said; the list's structure gates as it is.
    private func filesBudgets(_ door: FakeRunnerDoor) async -> (Bool, String) {
        /// The main thread's longest hold since the heartbeat's reset: its longest gap less the
        /// 10 ms the heartbeat waits between ticks.
        func held() -> Double {
            max(mainThread.longest - Heartbeat.interval * 1000, 0)
        }
        let root = Self.filesRoot
        let base = ["berths/", "src/", "README.md", "Package.swift"]
        door.setFolder(root, base.map(Self.fileEntry))
        door.setFolder(root + "/berths", Self.berths(5000))
        guard await waitForState(10, { self.filesShown?.list.numberOfRows == base.count }) else { return (false, "the panel never showed the root: \(filesShown?.words ?? "")") }
        // The two scroll gates sit at three 60 Hz frames, 48 ms, 40 and the tighter marks said: over
        // 14 runs on hosted runners (main and unrelated branches, 2026-11-21/22) the scroll's longest
        // turn read 10.8 to 35.6 ms and its costliest turn's CPU 10.6 to 32.2 ms, inside a 40 ms
        // ceiling's reach. The burst's two figures read 12.3 to 24.0 ms over the same runs, under
        // its 40. Every other ceiling here and in `p-figures` is at least twice the worst those runs
        // read.
        let toFirstRows = TimingGate(name: "⌃⌘S to the first rows drawn p95", statistic: .p95, tries: 10, budget: 50, ceiling: 120)
        let toListed = TimingGate(name: "a 5,000-entry listing heard to its rows drawn p95", statistic: .p95, tries: 10, budget: 60, ceiling: 150)
        let toChanged = TimingGate(name: "a change heard to the new row and its cue drawn p95", statistic: .p95, tries: 10, budget: 50, ceiling: 120)
        let scrollCPU = TimingGate(name: "scrolling the 5,000 rows end to end and back, the least of three: the main thread's own CPU in its most costly turn", statistic: .least, tries: 3, budget: 24, mark: 40, ceiling: 48)
        let burstCPU = TimingGate(name: "2,000 changes in a burst, the least of three: the main thread's own CPU in its most costly turn", statistic: .least, tries: 3, budget: 24, ceiling: 40)
        let scrollWall = TimingGate(name: "scrolling the 5,000 rows end to end and back, the least of three: the main thread's longest turn on the wall clock", statistic: .least, tries: 3, budget: 24, mark: 40, ceiling: 48)
        let burstWall = TimingGate(name: "2,000 changes in a burst, the least of three: the main thread's longest turn on the wall clock", statistic: .least, tries: 3, budget: 24, ceiling: 40)
        var toOpen: [Double] = [], toAdmitted: [Double] = [], toListing: [Double] = []
        var worstOpen = 0.0, failure = ""
        let openings = await tried(toFirstRows.tries) { () async -> [String: Taken]? in
            press("s", ["control", "command"])
            guard await waitForState(5, { self.filesShown == nil }) else {
                failure = "⌃⌘S did not put the panel away"
                return nil
            }
            _ = await waitForState(Self.menuRest) { false }
            mainThread.reset()
            let asked = CACurrentMediaTime()
            press("s", ["control", "command"])
            guard await waitForState(5, { (self.filesShown?.lastDrawn.at ?? 0) > asked && (self.filesShown?.list.numberOfRows ?? 0) > 0 }) else {
                failure = "⌃⌘S drew no rows: \(filesShown?.words ?? "no panel")"
                return nil
            }
            let drawn = filesShown?.lastDrawn.at ?? asked, opened = drawn - asked
            if opened > worstOpen, opened * 1000 > 50 {
                worstOpen = opened
                tellLongestHold("⌃⌘S to the first rows, \(Self.ms(opened * 1000)) ms")
            }
            if let shown = filesShown, let open = shown.openedAt, let admitted = shown.admittedAt, let listing = shown.listingHeard?.at {
                toOpen.append(open - asked)
                toAdmitted.append(admitted - open)
                toListing.append(listing - admitted)
            }
            return [toFirstRows.name: (opened * 1000, Span(asked, drawn))]
        }
        guard let openings else { return (false, failure) }
        let berths = root + "/berths"
        let listings = await tried(toListed.tries) { () async -> [String: Taken]? in
            guard let shown = filesShown, await clickName(berths, in: shown), await waitForState(5, { self.filesShown?.list.chosen == berths }) else {
                failure = "berths could not be chosen"
                return nil
            }
            press("arrowRight", [])
            guard await waitForState(10, { (self.filesShown?.list.numberOfRows ?? 0) >= 5000 + base.count }),
                  let heard = filesShown?.listingHeard, heard.path == berths,
                  await waitForState(5, { (self.filesShown?.lastDrawn.at ?? 0) > heard.at })
            else {
                failure = "→ on berths drew no 5,000 rows: \(filesShown?.list.numberOfRows ?? 0)"
                return nil
            }
            let drawn = filesShown?.lastDrawn.at ?? heard.at
            press("arrowLeft", [])
            guard await waitForState(5, { self.filesShown?.list.numberOfRows == base.count }) else {
                failure = "← did not shut berths"
                return nil
            }
            return [toListed.name: ((drawn - heard.at) * 1000, Span(heard.at, drawn))]
        }
        guard let listings else { return (false, failure) }
        guard let shown = filesShown, await clickName(berths, in: shown) else { return (false, "berths could not be chosen to scroll") }
        press("arrowRight", [])
        guard await waitForState(10, { (self.filesShown?.list.numberOfRows ?? 0) >= 5000 + base.count }), let scroll = filesShown?.scroll else { return (false, "berths did not open to scroll") }
        var scrolls: [Double] = [], scrollsCPU: [Double] = [], scrollTurns: [Double] = [], scrollsBeforeCommit: [Double] = [], wheel: [String] = [], scrolledWell = true, drawsPerEntered: [Double] = [], namesPerDraw: [Double] = []
        let drawsAtStart = filesShown?.draws ?? 0, cpuAtStart = filesShown?.drawCPU.total ?? 0, madeAtStart = filesShown?.list.madeCPU ?? (rows: 0, nanoseconds: 0)
        let cellsAtStart = (made: filesShown?.list.rowsMade ?? 0, reused: filesShown?.list.rowsReused ?? 0)
        let scrollTries = await tried(scrollCPU.tries) { () async -> [String: Taken]? in
            let drawsBefore = filesShown?.draws ?? 0, namesBefore = filesShown?.namesBuilt ?? 0
            mainThread.reset()
            mainTurns.reset()
            let began = CACurrentMediaTime()
            let down = await flick(scroll, to: 1), up = await flick(scroll, to: 0)
            let span = Span(began, CACurrentMediaTime())
            scrolls.append(held())
            scrollsCPU.append(mainTurns.longestCPU)
            scrollTurns.append(mainTurns.longest)
            scrollsBeforeCommit.append(mainTurns.costliestBeforeCommit)
            if max(mainTurns.longestCPU, mainTurns.longest) > 24 { tellLongestHold("scrolling the 5,000 rows") }
            scrolledWell = scrolledWell && down.0 && up.0
            wheel += [down.1, up.1]
            let visible = Double(scroll.contentSize.height) / RowStyle.tree.height
            let entered = 2 * Double(filesShown?.list.numberOfRows ?? 0) + visible
            let draws = Double((filesShown?.draws ?? 0) - drawsBefore), names = Double((filesShown?.namesBuilt ?? 0) - namesBefore)
            drawsPerEntered.append(draws / max(entered, 1))
            namesPerDraw.append(names / max(draws, 1))
            return [scrollCPU.name: (mainTurns.longestCPU, span), scrollWall.name: (mainTurns.longest, span)]
        }
        guard let scrollTries else { return (false, failure) }
        let drawn = (filesShown?.draws ?? 0) - drawsAtStart, drawCPU = filesShown?.drawCPU ?? (total: 0, most: 0)
        let madeNew = ((filesShown?.list.rowsMade ?? 0) - cellsAtStart.made) - ((filesShown?.list.rowsReused ?? 0) - cellsAtStart.reused)
        let perRow = drawn > 0 ? Double(drawCPU.total - cpuAtStart) / Double(drawn) / 1000 : 0
        let made = filesShown?.list.madeCPU ?? (rows: 0, nanoseconds: 0), madeRows = made.rows - madeAtStart.rows
        let perMade = madeRows > 0 ? Double(made.nanoseconds - madeAtStart.nanoseconds) / Double(madeRows) / 1000 : 0
        press("arrowLeft", [])
        _ = await waitForState(5) { self.filesShown?.list.numberOfRows == base.count }
        var names = base
        let changes = await tried(toChanged.tries) { () async -> [String: Taken]? in
            let name = "tide-\(names.count - base.count).ts"
            names.append(name)
            door.setFolder(root, names.map(Self.fileEntry))
            let path = root + "/" + name
            guard await waitForState(5, { self.filesShown?.newDrawn[path] != nil }), let heard = filesShown?.changeHeard[root], let drawn = filesShown?.newDrawn[path] else {
                failure = "the change to \(name) drew no new row: \(filesShown?.rows.map(\.name) ?? [])"
                return nil
            }
            return [toChanged.name: ((drawn - heard) * 1000, Span(heard, drawn))]
        }
        guard let changes else { return (false, failure) }
        var bursts: [Double] = [], burstsCPU: [Double] = [], burstTurns: [Double] = [], landed = true, burstFills = 0, burstMade = 0, burstAllowed = 0, round = 0
        let burstTries = await tried(burstCPU.tries) { () async -> [String: Taken]? in
            door.setFolder(root, names.map(Self.fileEntry))
            _ = await waitForState(10) { self.filesShown?.list.numberOfRows == names.count }
            let list = filesShown?.list, fills = list?.fills ?? 0, made = list?.rowsMade ?? 0, allowed = list?.appliedRows ?? 0
            mainThread.reset()
            mainTurns.reset()
            let began = CACurrentMediaTime(), prefix = "burst-\(round)-"
            round += 1
            let final = names + (0 ..< 2000).map { "\(prefix)\($0).log" }
            DispatchQueue(label: "files.burst").async { [names] in
                for count in 0 ... 2000 {
                    door.setFolder(root, (names + (0 ..< count).map { "\(prefix)\($0).log" }).map(Self.fileEntry))
                }
            }
            landed = await waitForState(30) { self.filesShown?.list.numberOfRows == final.count } && landed
            let span = Span(began, CACurrentMediaTime())
            bursts.append(held())
            burstsCPU.append(mainTurns.longestCPU)
            burstTurns.append(mainTurns.longest)
            if max(mainTurns.longestCPU, mainTurns.longest) > 24 { tellLongestHold("2,000 changes in a burst") }
            burstFills += (list?.fills ?? 0) - fills
            burstMade += (list?.rowsMade ?? 0) - made
            burstAllowed += (list?.appliedRows ?? 0) - allowed
            return [burstCPU.name: (mainTurns.longestCPU, span), burstWall.name: (mainTurns.longest, span)]
        }
        guard let burstTries else { return (false, failure) }
        let screenful = Int((Double(filesShown?.scroll.contentSize.height ?? 0) / RowStyle.tree.height).rounded(.up)) + 1
        let structure = [
            "the scrolls made \(madeNew) rows new, the rest taken from the list's pool (a screenful, \(screenful), and 4 more allowed)": madeNew <= screenful + 4,
            "the bursts made \(burstMade) row views for \(burstAllowed) rows inserted or changed and \(burstFills) fills of a screenful (\(screenful)) each (no more allowed)":
                burstMade <= burstAllowed + burstFills * screenful,
            "each scroll drew at most \(String(format: "%.2f", drawsPerEntered.max() ?? 0)) rows per row that entered view (at most 1.1 allowed)": (drawsPerEntered.max() ?? .infinity) <= 1.1,
            "each scroll built at most \(String(format: "%.2f", namesPerDraw.max() ?? 0)) names per row drawn (at most 1 allowed)": (namesPerDraw.max() ?? .infinity) <= 1,
        ]
        func tries(_ figures: [Double]) -> String {
            "\(figures.map { Self.ms($0) }) ms (least \(Self.ms(figures.min() ?? 0)), worst \(Self.ms(figures.max() ?? 0)))"
        }
        let byGate = [openings, listings, scrollTries, changes, burstTries].reduce(into: [String: [Taken]]()) { all, some in all.merge(some) { one, _ in one } }
        let gates = [toFirstRows, toListed, toChanged, scrollCPU, burstCPU, scrollWall, burstWall]
        let step = judged(gates, byGate)
        let value = Dictionary(uniqueKeysWithValues: step.verdicts.map { ($0.name, $0.value) })
        let scrolled = value[scrollCPU.name] ?? .infinity, bursting = value[burstCPU.name] ?? .infinity
        let frame120 = 1000 / 120.0
        let promotion = "marks 40 ms, 24 ms, 16 ms and a 120 Hz frame's 8.3 ms, said and never gated: the costliest scroll turn \(Self.ms(scrolled)) ms, \(scrolled <= 40 ? "within" : "over") 40 ms, takes \(String(format: "%.1f", scrolled / frame120)) of them, the costliest burst turn \(String(format: "%.1f", bursting / frame120))"
        let rowCost = "a tree row's draw on the main thread \(String(format: "%.1f", perRow)) µs on average and \(String(format: "%.1f", Double(drawCPU.most) / 1000)) µs at most, over \(drawn) rows drawn in the scrolls, 20 rows entering a turn"
        let scrollFigures = "scrolling, the main thread's own CPU in its most costly turn \(tries(scrollsCPU)), its longest turn on the wall clock \(tries(scrollTurns)), its longest hold by the heartbeat \(tries(scrolls))"
        let burst = "bursts, CPU \(tries(burstsCPU)), longest turn \(tries(burstTurns)), hold \(tries(bursts))"
        let commits = zip(scrollsCPU, scrollsBeforeCommit).map { "\(Self.ms($1)) before its commit and \(Self.ms($0 - $1)) in it" }
        let split = "each try's costliest scroll turn split where Core Animation's commit begins: \(commits.joined(separator: ", ")) ms; "
            + "a row made or made over by the list (its row view and cell, configure included) \(String(format: "%.1f", perMade)) µs on average, over \(madeRows) in the scrolls"
        print("files, each try: \(scrollFigures); \(burst); \(promotion); \(rowCost); \(split); rows taken again from the list's pool \(filesShown?.list.rowsReused ?? 0); "
            + structure.keys.sorted().joined(separator: "; "))
        door.setFolder(root, base.map(Self.fileEntry))
        _ = await waitForState(10) { self.filesShown?.list.numberOfRows == base.count }
        let over = zip(gates, step.verdicts).filter { !step.machine.starved && $1.met && $1.value > $0.budget }.map { gate, _ in "\(gate.name) over its \(Int(gate.budget)) ms budget" }
        let verdict = Self.line(step, missed: structure.filter { !$0.value }.map(\.key).sorted())
        func p95(_ samples: [Double]) -> String {
            Self.ms(Percentiles(milliseconds: samples.map { $0 * 1000 }).p95)
        }
        print("files, ⌃⌘S to the first rows split p95: the key to the connection asked \(p95(toOpen)) ms, the ticket and connect to admitted \(p95(toAdmitted)) ms, "
            + "admitted to the root's whole listing heard \(p95(toListing)) ms, of \(toOpen.count) tries")
        print("files figures: \((step.verdicts.map(\.said) + [step.said]).joined(separator: "; ")); the wheel: \(wheel.joined(separator: ", ")); the bursts landed: \(landed)")
        return (verdict.ok && scrolledWell && landed, verdict.said + (over.isEmpty ? "" : "; \(over.joined(separator: "; "))"))
    }
}

/// A files connection's waits between its attempts, in the drive's hands: real until a step holds
/// them, so a state between two attempts stays to be read and shot, and then passed with no time
/// spent. The connection's patience is the sum of the waits it asked for and the time its attempts
/// took (``FilesSession``), so its minute of waits passes in the time of its attempts alone.
final class FilesWaits: Sendable {
    enum Kept: String, Decodable {
        case real, held, passed
    }

    private let state = Mutex((kept: Kept.real, passed: 0, asked: Duration.zero))

    /// Keeps the waits as `kept` from now on, and says what passed unspent since the last time.
    func keep(_ kept: Kept) -> String {
        state.withLock { state in
            defer { state = (kept, 0, .zero) }
            return "\(state.passed) waits of \(state.asked) in all passed unspent until now"
        }
    }

    func sleep(_ length: Duration) async throws {
        guard state.withLock({ $0.kept }) != .real else { return try await Task.sleep(for: length) }
        while state.withLock({ $0.kept }) == .held {
            try await Task.sleep(for: .milliseconds(10))
        }
        state.withLock { state in
            state.passed += 1
            state.asked += length
        }
    }
}
