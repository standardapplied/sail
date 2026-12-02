import AppKit
import SailAPI
import SailControls
import SailFiles
import SailLook
import SailTerminal
import SailWorkbench

/// A tab's drops (``Drops``, one per tab) and the one status strip that says the selected tab's,
/// floating over the foot of the tab's view across its width, with the files panel closed too. A
/// terminal under it keeps its whole frame, covered at its foot, so a drop never resizes one under
/// a running program; a chat, an open file and the files panel end above it while it shows
/// (``clear(_:of:)``), so nothing of theirs is covered: laying them out again costs nothing. A
/// tab's drops run on whichever tab is selected, and end with the tab.
extension WorkbenchView {
    func drops(of tab: TabID) -> Drops {
        if let made = tabDrops[tab] { return made }
        let made = Drops(quiet: .seconds(Look.Timing.dropQuiet), holds: .seconds(Look.Timing.dropSaid), start: { [weak self] request in
            let tickets: (any TicketSource)? = self.flatMap { bench in bench.signedIn().map { SignedInTickets(for: $0.handle, current: bench.signedIn) } }
            return FileDrop(project: request.project, workspace: request.workspace, door: .runner(tickets ?? FilesPanel.Unsigned()), target: .folder(request.folder), sources: request.sources, on: .mac)
        }, sleep: dropWait)
        made.onChange = { [weak self] in self?.dropsChanged(in: tab) }
        tabDrops[tab] = made
        return made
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
        case let .failed(again): StatusStrip.Line(words: said.words, wrong: true, action: again ? "Try Again" : nil, closes: true)
        }
    }

    /// The strip's action: Stop while the selected tab's drop runs, Try Again once it failed.
    func dropActed() {
        guard let drops = model.selected.flatMap({ tabDrops[$0] }) else { return }
        if case .copying = drops.said?.kind { drops.stop() } else { drops.tryAgain() }
    }

    func dropClosed() {
        model.selected.flatMap { tabDrops[$0] }?.close()
    }

    // MARK: What the drive reads

    /// What the strip says now; nil while it is hidden.
    package var statusSaid: String? {
        status.isHidden ? nil : status.line?.words
    }

    /// The strip's button titled `title` while it shows: its action, or Close.
    package func statusButton(_ title: String) -> NSButton? {
        [status.action, status.close].first { !status.isHidden && !$0.isHidden && $0.title == title }
    }
}
