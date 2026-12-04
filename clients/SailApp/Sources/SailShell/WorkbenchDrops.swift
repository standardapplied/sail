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
/// floating over the foot of the tab's view across its width, with the files panel closed too.
/// Nothing under it is framed or laid out again as it comes and goes: a terminal, an open file
/// and the files panel keep their whole frames, covered at their foot, and over a chat it stands
/// above the chat's box (``stripLift``), over the conversation's foot, so the box and Send are
/// never under it. A tab's drops run on whichever tab is selected, and end with the tab. A drop into a terminal's
/// session is typed at that terminal's prompt once it landed.
extension WorkbenchView {
    func drops(of tab: TabID) -> Drops {
        if let made = tabDrops[tab] { return made }
        let made = Drops(quiet: .seconds(Look.Timing.dropQuiet), holds: .seconds(Look.Timing.dropSaid), start: { [weak self] in FileDrop($0, door: Self.filesDoor(self), on: .mac) }, fetch: { [weak self] in FileDownload($0, door: Self.filesDoor(self), on: .mac) }, sleep: dropWait)
        made.onChange = { [weak self] in self?.showDrops() }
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

    /// How far over the selected tab's foot the strip stands: the tallest box of the chats that
    /// show at that foot, none under an open file that covers them; nothing elsewhere.
    private var stripLift: Double {
        guard let tab = model.selectedTab, let view = tabViews[tab.id], view.filePane.map({ $0.isHidden || !$0.covering }) ?? true else { return 0 }
        return tab.layout.leaves.compactMap { chats[$0] }.filter { !$0.isHidden && Double($0.frame.maxY) >= Double(room.height) }.map(\.boxHeld).max() ?? 0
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
        let frame = NSRect(x: 0, y: WorkbenchBar.height + max(Double(room.height) - stripLift - StatusStrip.height, 0), width: Double(room.width), height: StatusStrip.height)
        if status.frame != frame { status.frame = frame }
        if status.raised.frame != frame { status.raised.frame = frame }
        status.show(model.selected.flatMap { tabDrops[$0]?.said }.map(Self.line))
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

    /// What the strip shows now, its last words while it leaves; nil once it is gone.
    package var statusSaid: String? {
        status.drawn?.words
    }

    /// Where the selected tab's content stands: the tab's view, each of its panes, a chat's
    /// conversation and box, its open file and its files panel. What the strip never moves.
    package var contentStands: [NSRect] {
        guard let tab = model.selectedTab, let view = tabViews[tab.id] else { return [] }
        layoutSubtreeIfNeeded()
        let leaves = tab.layout.leaves.flatMap { id in [panes[id]?.frame, chats[id]?.frame, chats[id]?.rows.frame, chats[id]?.composer.frame] }
        return ([view.frame] + leaves + [view.filePane?.frame, view.files?.frame]).compactMap(\.self)
    }

    /// The strip's button titled `title` while it shows: its action, or Close.
    package func statusButton(_ title: String) -> NSButton? {
        [status.action, status.close].first { status.line != nil && !$0.isHidden && $0.title == title }
    }
}
