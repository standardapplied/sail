import AppKit
import SailControls
import SailLook
import SwiftUI

/// The band across the window's top (DESIGN-SYSTEM.md section 4), global only: the window's toolbar in the compact unified style,
/// so AppKit lays it in the title bar's row beside the window buttons, its empty part the title bar's (a drag moves the window, a
/// double-click does what System Settings says), in full screen too, mirrored right to left. Its items are SwiftUI: the sidebar
/// toggle at its leading end; Back, Forward and the search line (``SearchLine``, which ⌘K turns into the jump field, AppKit's)
/// centred on the window. Nothing contextual stands in it and it does not say the place.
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

/// The band's leading control: the sidebar toggle (⌘\), saying what it will do, and why it is off where it does nothing.
package struct SidebarToggle: View {
    let shell: ShellModel
    let actions: any ShellActions

    package init(shell: ShellModel, actions: any ShellActions) {
        self.shell = shell
        self.actions = actions
    }

    package var body: some View {
        let command = shell.sidebarCommand
        Kit.IconButton(.line(.sidebar), tip: command.hides ? ShellWords.hideSidebar : ShellWords.showSidebar, shortcut: ShellApp.sidebarKey, offBecause: command.reason) { actions.sidebar() }
            .accessibilityIdentifier(ShellIDs.sidebar)
            .environment(\.look, shell.look)
    }
}

/// Back and Forward, on where they lead somewhere, then the search line, as wide as reads well and giving way where the window is
/// narrow.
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
        HStack(spacing: Look.Space.xs) {
            Kit.IconButton(.line(.back), tip: ShellWords.back, shortcut: ShellApp.backKey, offBecause: shell.canGoBack ? nil : ShellWords.back) { actions.back() }
                .accessibilityIdentifier(ShellIDs.back)
            Kit.IconButton(.line(.right), tip: ShellWords.forward, shortcut: ShellApp.forwardKey, offBecause: shell.canGoForward ? nil : ShellWords.forward) { actions.forward() }
                .accessibilityIdentifier(ShellIDs.forward)
            SearchLineHost(line: line, company: shell.company.name, look: shell.look)
                .frame(minWidth: SearchLine.least, idealWidth: Look.readableWidth, maxWidth: Look.readableWidth)
                .frame(height: SearchLine.height)
                .padding(.leading, Look.Space.xs)
        }
        .environment(\.look, shell.look)
    }
}

/// The search line, AppKit's, hosted in the band: it says the company it searches. Drawn offscreen, where no AppKit view draws, its
/// tile alone stands in its place.
private struct SearchLineHost: View {
    let line: SearchLine
    let company: String
    let look: Look
    @Environment(\.drawsOffscreen) private var offscreen

    var body: some View {
        if offscreen {
            RoundedRectangle(cornerRadius: Look.Corner.control).fill(Color(look.fillHover))
        } else {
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
