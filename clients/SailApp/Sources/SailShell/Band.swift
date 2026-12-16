import AppKit
import SailControls
import SailLook
import SwiftUI

/// The band across the window's top (DESIGN-SYSTEM.md section 4), global only: the window's toolbar in the compact unified style,
/// so AppKit lays it in the title bar's row beside the window buttons, its empty part the title bar's (a drag moves the window, a
/// double-click does what System Settings says), in full screen too, mirrored right to left. Its items are SwiftUI: the sidebar
/// toggle at its leading end; Back, Forward and the kit's search field centred on the window, which ⌘K or a press turns into the jump
/// field (``SearchLine``, AppKit's, under it). Nothing contextual stands in it and it does not say the place.
@MainActor
final class Band: NSObject, NSToolbarDelegate {
    static let sidebarItem = NSToolbarItem.Identifier("sail.band.sidebar"), placesItem = NSToolbarItem.Identifier("sail.band.places")

    let toolbar = NSToolbar(identifier: "sh.standardapplied.sail.band")
    private let sidebar: NSView
    private let places: NSView

    init(shell: ShellModel, actions: any ShellActions, line: SearchLine) {
        sidebar = Self.hosted(SidebarToggle(shell: shell, actions: actions))
        places = Self.hosted(BandPlaces(shell: shell, actions: actions, line: line))
        super.init()
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.allowsDisplayModeCustomization = false
        toolbar.displayMode = .iconOnly
        toolbar.centeredItemIdentifiers = [Self.placesItem]
    }

    private static func hosted(_ view: some View) -> NSView {
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = [.intrinsicContentSize]
        return hosting
    }

    func toolbarDefaultItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.sidebarItem, .flexibleSpace, Self.placesItem, .flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar _: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.view = identifier == Self.sidebarItem ? sidebar : places
        item.isBordered = false
        return item
    }
}

/// The band's leading control: the sidebar toggle (⌘\), the kit's IconButton, on while the side panel shows, saying what it will do,
/// and why it is off where it does nothing.
package struct SidebarToggle: View {
    let shell: ShellModel
    let actions: any ShellActions

    package init(shell: ShellModel, actions: any ShellActions) {
        self.shell = shell
        self.actions = actions
    }

    package var body: some View {
        let command = shell.sidebarCommand
        Kit.IconButton(.symbol(.sidebar), tip: command.hides ? ShellWords.hideSidePanel : ShellWords.showSidePanel, shortcut: ShellApp.sidebarKey, on: shell.showsSidePanel, offBecause: command.reason) {
            actions.sidebar()
        }
            .accessibilityIdentifier(ShellIDs.sidebar)
            .environment(\.look, shell.look)
    }
}

/// Back and Forward, the kit's IconButtons, on where they lead somewhere, then the kit's search field (``Kit/SearchField``), as wide
/// as reads well and giving way where the window is narrow, centred on the window as the same room is kept after it; while it is the jump field, the AppKit field under it shows in its place.
package struct BandPlaces: View {
    let shell: ShellModel
    let actions: any ShellActions
    let line: SearchLine

    package init(shell: ShellModel, actions: any ShellActions, line: SearchLine) {
        self.shell = shell
        self.actions = actions
        self.line = line
    }

    package var body: some View {
        HStack(spacing: BandMeasure.arrowGap) {
            Kit.IconButton(.symbol(.chevronBack), tip: ShellWords.back, shortcut: ShellApp.backKey, offBecause: shell.canGoBack ? nil : ShellWords.nowhereBack) { actions.back() }
                .accessibilityIdentifier(ShellIDs.back)
            Kit.IconButton(.symbol(.chevronTrailing), tip: ShellWords.forward, shortcut: ShellApp.forwardKey, offBecause: shell.canGoForward ? nil : ShellWords.nowhereForward) {
                actions.forward()
            }
            .accessibilityIdentifier(ShellIDs.forward)
            ZStack {
                JumpFieldHost(line: line, company: shell.company.name)
                if !shell.searching {
                    Kit.SearchField(ShellWords.search(shell.company.name)) { actions.search() }
                        .tip(ShellWords.jump, key: KitWords.searchKey)
                        .accessibilityIdentifier(ShellIDs.search)
                }
            }
            .frame(minWidth: SearchLine.least, idealWidth: Look.readableWidth, maxWidth: Look.readableWidth)
            .frame(height: SearchLine.height)
            .padding(.leading, BandMeasure.beforeField - BandMeasure.arrowGap)
            Color.clear.frame(width: BandMeasure.arrows, height: SearchLine.height).accessibilityHidden(true)
        }
        .environment(\.look, shell.look)
    }
}

/// The jump field, AppKit's, hosted in the band under the kit's search field; drawn offscreen, where no AppKit view draws, nothing.
private struct JumpFieldHost: View {
    let line: SearchLine
    let company: String
    @Environment(\.drawsOffscreen) private var offscreen

    var body: some View {
        if !offscreen {
            Line(line: line, company: company)
        }
    }

    private struct Line: NSViewRepresentable {
        let line: SearchLine
        let company: String

        func makeNSView(context _: Context) -> SearchLine {
            line
        }

        func updateNSView(_ line: SearchLine, context _: Context) {
            line.company = company
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView _: SearchLine, context _: Context) -> CGSize? {
            proposal.replacingUnspecifiedDimensions()
        }
    }
}
