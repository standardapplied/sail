import AppKit
import SailAPI
import SailChat
import SailControls
import SailFiles
import SailLook
import SailTerminal
import SailTerminalWire
import SailWorkbench

/// A tab's drops and downloads (``Drops``, its stage's: ``FilesStage/drops``), each a job said by
/// one toast, and the one stack of toasts (``ToastStack``) that says the selected tab's, laid over
/// the tab's room and standing its toasts in the room's bottom trailing corner: over the files
/// panel's foot while it is open, over the pane's corner while it is closed. It floats: nothing
/// under it is framed, laid out or drawn again as a toast comes, changes or goes. A tab's jobs run
/// on whichever tab is selected and are shown when theirs is, and end with the tab. A drop into a
/// terminal's session is typed at that terminal's prompt once it landed.
extension WorkbenchView {
    /// The drops of tab `tab`, made at the first ask; none while it has no view.
    func drops(of tab: TabID) -> Drops? {
        tabViews[tab]?.stage.dropsMade()
    }

    func dropsChanged(in _: FilesStage) {
        showDrops()
    }

    func drop(_ request: DropRequest, landedAs names: [FileName], in _: FilesStage) {
        guard let paths = request.typed(names) else { return }
        panes.values.first { $0.holds(request) }?.type(paths)
    }

    /// The runner's door as whoever is signed in to `bench` at each ticket; no one, it admits none.
    static func filesDoor(_ bench: WorkbenchView?) -> Door {
        FilesStage.door(bench?.filesTickets)
    }

    /// What a chat's box holds to send (``ChatAttachments``): each chip its own drop into the chat's
    /// folder, beside the tab's drops and not among them, so a terminal's drop and a chat's upload
    /// in one workspace each say their own progress, the chip and the toast; a chip removed once it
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
        model.tab(holding: id).flatMap { drops(of: $0.id) }
    }

    /// The app quits: the drops of every tab are ended.
    func endDrops() {
        tabViews.values.forEach { $0.stage.endDrops() }
    }

    /// The stack over the selected tab's room shows that tab's jobs now; another tab's come with
    /// their tab, at once.
    func showDrops() {
        toasts.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        if toasts.frame != roomFrame { toasts.frame = roomFrame }
        let tab = model.selected, other = tab != toastsOf
        toastsOf = tab
        if other { toasts.show([], atOnce: true) }
        let jobs = (tab.flatMap { tabViews[$0]?.stage.drops?.jobs } ?? []).map { ToastStack.Item(id: $0.id, says: Self.says($0.said)) }
        toasts.show(updateReady.map { [ToastStack.Item(id: Self.updateToast, says: Self.ready($0))] + jobs } ?? jobs, atOnce: other)
    }

    /// The id of the toast that says a release is ready, which no job's takes.
    static let updateToast = -1

    /// Release `version` is staged: Restart opens it now, and Sail opens as it next time anyway.
    static func ready(_ version: String) -> Toast.Says {
        Toast.Says(.done, words: "Sail \(version) is ready", detail: "It opens next time Sail starts.", action: "Restart")
    }

    static func says(_ said: DropSaid) -> Toast.Says {
        switch said.kind {
        case let .copying(fraction): Toast.Says(.working(fraction), words: said.words, detail: said.detail, action: "Stop")
        case .copied: Toast.Says(.done, words: said.words, detail: said.detail)
        case .downloaded: Toast.Says(.done, words: said.words, detail: said.detail, action: FilesPanel.showInFinder)
        case let .failed(again): Toast.Says(.failed, words: said.words, detail: said.detail, action: again ? "Try Again" : nil)
        }
    }

    /// The action of the toast of the selected tab's job `id`: Stop while it runs, Show in Finder
    /// once a download is here, Try Again once it failed.
    func dropActed(_ id: Int) {
        Self.act(id, in: model.selected.flatMap { tabViews[$0]?.stage.drops }, showInFinder: showInFinder)
    }

    /// The action of job `id`'s toast among `drops`, a tab's or a thread's: Stop while it runs, Show in Finder (by
    /// `showInFinder`) once a download is here, Try Again once it failed.
    static func act(_ id: Int, in drops: Drops?, showInFinder: @MainActor ([String]) -> Void) {
        guard let drops, let job = drops.jobs.first(where: { $0.id == id }) else { return }
        switch job.said.kind {
        case .copying: drops.stop(id)
        case let .downloaded(paths): showInFinder(paths)
        case .failed: drops.tryAgain(id)
        case .copied: break
        }
    }

    /// The toast of the selected tab's job `id` was closed, or its result's time is up.
    func dropClosed(_ id: Int) {
        model.selected.flatMap { tabViews[$0]?.stage.drops }?.close(id)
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

    /// What each toast shown says, oldest first: its lines as one.
    package var toastsSaid: [String] {
        toasts.toasts.map { [$0.says.words, $0.says.detail, $0.counted].compactMap(\.self).joined(separator: " · ") }
    }

    /// The tab's room and each toast shown as it stands in it, oldest first: how far its
    /// trailing edge and its foot are in from the room's.
    package var toastsStand: (room: CGSize, toasts: [(trailing: Double, foot: Double, width: Double, height: Double)]) {
        layoutSubtreeIfNeeded()
        let room = roomFrame, rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        return (room.size, toasts.toasts.map { toast in
            let box = convert(toast.frame, from: toasts)
            return (Double(rightToLeft ? box.minX - room.minX : room.maxX - box.maxX), Double(room.maxY - box.maxY), Double(box.width), Double(box.height))
        })
    }

    /// Where the selected tab's content stands: the tab's view, each of its panes, a chat's
    /// conversation and box, its open file and its files panel. What a toast never moves.
    package var contentStands: [NSRect] {
        guard let tab = model.selectedTab, let view = tabViews[tab.id] else { return [] }
        layoutSubtreeIfNeeded()
        let leaves = tab.layout.leaves.flatMap { id in [panes[id]?.frame, chats[id]?.frame, chats[id]?.rows.frame, chats[id]?.composer.frame] }
        return ([view.frame] + leaves + [view.stage.pane?.frame, view.stage.panel?.frame]).compactMap(\.self)
    }

    /// The button titled `title` of the newest toast that shows one: its action, or Close.
    package func toastButton(_ title: String) -> NSButton? {
        toasts.toasts.reversed().lazy.flatMap { [$0.action, $0.close] }.first { !$0.isHidden && $0.title == title }
    }
}
