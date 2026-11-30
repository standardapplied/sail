import AppKit
import SailWorkbench

/// What the drive reads of the bar (``WorkbenchView/barShown``).
package struct BarShown {
    package let files: NSButton
    package let words: String
    package let held: Bool
    package let hidden: Bool
    package let bounds: NSRect
    package let parts: [NSRect]
    package let panel: Double?
    package let panelBelow: Double?
    package let under: Bool
}

/// The bar over the tabs (``ChatHeader``), one for the workbench: the selected tab's focused pane
/// said in one quiet line, its workspace's files and the tab's menu at its trailing end. Every tab
/// shows it, This Mac's too with Files off, so a terminal never moves as the selection does; split
/// panes share it, saying the focused one.
extension WorkbenchView {
    /// The bar made for the look now, its buttons wired.
    func makeBar() -> ChatHeader {
        let bar = ChatHeader(ink: ChatInk(look: look, mono: labels))
        bar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: ChatHeader.height)
        bar.autoresizingMask = [.width]
        bar.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        bar.isHidden = model.tabs.isEmpty
        bar.files.target = self
        bar.files.action = #selector(toggleFiles(_:))
        bar.more.target = self
        bar.more.action = #selector(openTabMenu)
        return bar
    }

    /// The bar says the selected tab's focused pane, and the files panel's header while it shows.
    func showBar() {
        bar.isHidden = model.tabs.isEmpty
        guard let tab = model.selectedTab else { return }
        let words = barWords(of: tab)
        bar.show(place: words.place, state: words.state, mark: words.mark)
        bar.showFiles(filesCommand, shown: filesPanelShown)
        bar.panel = filesPanelShown && tabViews[tab.id]?.files != nil ? FilesPanel.width : nil
    }

    /// A chat's own words; a workspace's terminal its workspace and project; one of this Mac's the
    /// Mac's name and the folder it opened in.
    func barWords(of tab: Tab) -> (place: String, state: String?, mark: TabMark) {
        if let chat = chats[tab.focused] { return chat.headerWords }
        switch model.panes[tab.focused]?.place {
        case let .workspace(project, name): return ("\(name) · \(project)", nil, .none)
        case let .thisMac(folder): return ("\(nameOfThisMac()) · \((folder as NSString).abbreviatingWithTildeInPath)", nil, .none)
        case nil: return ("", nil, .none)
        }
    }

    /// What the drive reads of the bar: Files and what it says, the line's, Files' and ⋯'s boxes in
    /// the bar (their alignment rects: a button's frame holds its halo's room past its box, so two
    /// buttons 4 pt apart overlap by their frames), the panel's header's width and the shown panel's under it, and whether the selected
    /// tab's room starts under the bar.
    package var barShown: BarShown {
        layoutSubtreeIfNeeded()
        let files = bar.files, view = model.selectedTab.flatMap { tabViews[$0.id] }
        let panel = view?.files.flatMap { $0.isHidden ? nil : Double($0.frame.width) }
        return BarShown(
            files: files, words: files.why ?? files.title, held: files.held, hidden: bar.isHidden, bounds: bar.bounds,
            parts: [bar.place, files, bar.more].filter { !$0.isHidden }.map { $0.alignmentRect(forFrame: $0.frame) }, panel: bar.panel, panelBelow: panel,
            under: view.map { $0.frame.minY >= bar.frame.maxY - 0.5 } ?? false
        )
    }

    /// ⋯ opens the selected tab's menu under itself.
    @objc func openTabMenu() {
        guard let tab = model.selectedTab else { return }
        let more = bar.more, box = more.alignmentRect(forFrame: more.frame)
        tabMenu(for: tab.id).popUp(positioning: nil, at: NSPoint(x: box.minX, y: box.maxY + 2), in: bar)
    }
}
