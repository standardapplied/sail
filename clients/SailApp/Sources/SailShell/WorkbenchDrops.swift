import AppKit
import SailAPI
import SailChat
import SailControls
import SailFiles
import SailLook
import SailTerminal
import SailTerminalWire
import SailWorkbench

/// A tab's drops and downloads (``Drops``, one per tab) and the one status strip that says the selected tab's,
/// floating over the foot of the tab's view across its width, with the files panel closed too. A
/// terminal under it keeps its whole frame, covered at its foot, so a drop never resizes one under
/// a running program; a chat, an open file and the files panel end above it while it shows
/// (``clear(_:of:)``), so nothing of theirs is covered: laying them out again costs nothing. A
/// tab's drops run on whichever tab is selected, and end with the tab. A drop into a terminal's
/// session is typed at that terminal's prompt once it landed.
extension WorkbenchView {
    func drops(of tab: TabID) -> Drops {
        if let made = tabDrops[tab] { return made }
        let made = Drops(quiet: .seconds(Look.Timing.dropQuiet), holds: .seconds(Look.Timing.dropSaid), start: { [weak self] in FileDrop($0, door: Self.filesDoor(self), on: .mac) }, fetch: { [weak self] in FileDownload($0, door: Self.filesDoor(self), on: .mac) }, sleep: dropWait)
        made.onChange = { [weak self] in self?.dropsChanged(in: tab) }
        made.onLanded = { [weak self] request, names in
            guard let paths = request.typed(names) else { return }
            self?.panes.values.first { $0.holds(request) }?.type(paths)
        }
        tabDrops[tab] = made
        return made
    }

    /// The runner's door as whoever is signed in to `bench` at each ticket; no one, it admits none.
    static func filesDoor(_ bench: WorkbenchView?) -> Door {
        let tickets: (any TicketSource)? = bench.flatMap { bench in bench.signedIn().map { SignedInTickets(for: $0.handle, current: bench.signedIn) } }
        return .runner(tickets ?? FilesPanel.Unsigned())
    }

    /// What a chat's box holds to send (``ChatAttachments``): each chip its own drop into the chat's
    /// folder, beside the tab's drops and not among them, so a terminal's drop and a chat's upload
    /// in one workspace each say their own progress, the chip and the strip; a chip removed once it
    /// landed has its file removed over a files connection of its own, closed at the answer.
    func attachments(in place: Place) -> ChatAttachments {
        ChatAttachments(start: { [weak self] in FileDrop($0, door: Self.filesDoor(self), on: .mac) }, delete: { [weak self] path in
            let names = place.names
            let session = FilesSession(project: names.project, workspace: names.name, door: Self.filesDoor(self))
            session.start()
            Task {
                for await event in session.events {
                    switch event {
                    case .admitted: session.send([.filesRemove(id: 1, path: FileName(path))])
                    case .frame(.filesDone), .frame(.filesRefused), .phase(.unreachable), .phase(.stopped), .phase(.gone), .phase(.refused), .phase(.limited): return session.close()
                    case .frame, .phase: continue
                    }
                }
            }
        })
    }

    /// The drops of the tab that holds pane `id` now, where its uploads run and are said.
    func drops(holding id: PaneID) -> Drops? {
        model.tab(holding: id).map { drops(of: $0.id) }
    }

    /// `frame`, in `tab`'s view, ending above the strip while it says the tab's drops: where a chat,
    /// an open file and the files panel stand. A terminal is never given this.
    func clear(_ frame: NSRect, of tab: TabID) -> NSRect {
        guard tabDrops[tab]?.said != nil else { return frame }
        return NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(min(Double(frame.maxY), Double(room.height) - StatusStrip.height) - Double(frame.minY), 0))
    }

    private func dropsChanged(in tab: TabID) {
        showDrops()
        if let view = tabViews[tab] { layoutAgain(view) }
    }

    /// The drops of every tab that is gone are ended.
    func endDropsOfClosedTabs() {
        for (id, drops) in tabDrops where !model.tabs.contains(where: { $0.id == id }) {
            drops.end()
            tabDrops[id] = nil
        }
    }

    /// The app quits: the drops of every tab are ended.
    func endDrops() {
        tabDrops.values.forEach { $0.end() }
        tabDrops = [:]
    }

    /// The strip says what the selected tab's drops say now, over the foot of the tab's room.
    func showDrops() {
        status.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        status.show(model.selected.flatMap { tabDrops[$0]?.said }.map(Self.line))
        let frame = NSRect(x: 0, y: WorkbenchBar.height + Double(room.height) - StatusStrip.height, width: Double(room.width), height: StatusStrip.height)
        if status.frame != frame { status.frame = frame }
        if statusShadow.frame != frame { statusShadow.frame = frame }
        statusShadow.isHidden = status.isHidden
    }

    static func line(_ said: DropSaid) -> StatusStrip.Line {
        switch said.kind {
        case let .copying(fraction): StatusStrip.Line(words: said.words, progress: fraction, action: "Stop")
        case .copied: StatusStrip.Line(words: said.words)
        case .downloaded: StatusStrip.Line(words: said.words, action: FilesPanel.showInFinder)
        case let .failed(again): StatusStrip.Line(words: said.words, wrong: true, action: again ? "Try Again" : nil, closes: true)
        }
    }

    /// The strip's action: Stop while the selected tab's drop or download runs, Show in Finder
    /// once a download is here, Try Again once one failed.
    func dropActed() {
        guard let drops = model.selected.flatMap({ tabDrops[$0] }) else { return }
        switch drops.said?.kind {
        case .copying: drops.stop()
        case let .downloaded(paths): showInFinder(paths)
        case .failed, .copied, nil: drops.tryAgain()
        }
    }

    func dropClosed() {
        model.selected.flatMap { tabDrops[$0] }?.close()
    }

    // MARK: What the drive reads

    /// The focused terminal with a drag of the files at `paths` over it, or (none) with the drag
    /// gone: whether its edge then shows as a drag there has it.
    package func terminalTarget(files paths: [String]) -> Bool {
        guard let pane = model.selectedTab.flatMap({ panes[$0.focused] }) else { return false }
        let board = Self.dragged(paths)
        defer { board.releaseGlobally() }
        _ = pane.drag(over: paths.isEmpty ? nil : board)
        return pane.dropEdge.isHidden == paths.isEmpty
    }

    /// Files of this Mac at `paths` dropped on the focused terminal, as a drag from Finder drops
    /// them.
    package func terminalDrop(files paths: [String]) -> Bool {
        let board = Self.dragged(paths)
        defer { board.releaseGlobally() }
        return model.selectedTab.flatMap { panes[$0.focused] }?.take(board, dropped: true) ?? false
    }

    static func dragged(_ paths: [String]) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("sail-drop-\(UUID().uuidString)"))
        board.clearContents()
        board.writeObjects(paths.map { URL(filePath: $0) as NSURL })
        return board
    }

    /// What the strip says now; nil while it is hidden.
    package var statusSaid: String? {
        status.isHidden ? nil : status.line?.words
    }

    /// The strip's button titled `title` while it shows: its action, or Close.
    package func statusButton(_ title: String) -> NSButton? {
        [status.action, status.close].first { !status.isHidden && !$0.isHidden && $0.title == title }
    }
}
