import AppKit
import SailControls
import SailDesign
import SailPanels
@testable import SailShell
import SwiftUI
import Testing

/// The SwiftUI shell's icon-only controls say what they are on hover with the app's tooltip, the one card every AppKit view's
/// `tip` shows, never SwiftUI's `.help`, which is the system's: the rail's, the band's and a side panel's header actions; and a
/// SwiftUI view's tooltip rests while SwiftUI says the pointer is over it, and only then. In windows never shown.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ShellTooltipTests {
    /// What every view under `view` says on the app's tooltip, in the order they stand.
    static func said(under view: NSView) -> [String] {
        [view.tooltip?.text].compactMap(\.self) + view.subviews.flatMap(said)
    }

    /// What `content` says on the app's tooltip, hosted as a window's content and laid out.
    static func said(hosting content: some View, in shell: ShellApp) -> [String] {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 60), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content.environment(\.look, shell.model.look))
        window.contentView?.layoutSubtreeIfNeeded()
        return said(under: window.contentView ?? NSView())
    }

    /// Signed in: the company, each destination and the account name themselves on the rail; Home's New thread and New channel
    /// say why they are off, or their names; the band's sidebar toggle, Back and Forward say theirs, and the search line its own.
    @Test func theShellsIconOnlyControlsSayWhatTheyAreOnTheAppsTooltip() throws {
        let shell = try Support.shell(.light)
        shell.flow.show(AccountModelTests.someone)
        shell.show(.home)
        let content = try #require(shell.window.contentView)
        content.layoutSubtreeIfNeeded()
        let said = Self.said(under: content)
        let rail = [shell.model.railCompany?.name].compactMap(\.self) + shell.model.offered.map(\.title) + [RailWords.account]
        #expect(rail.allSatisfy(said.contains), "the shell's tooltips say \(said); \(rail) wanted among them")
        let header = [shell.channels.channelsPanel.newThreadOff ?? ChannelWords.newThread, shell.channels.channelsPanel.createsChannels ? ChannelWords.newChannel : PanelWords.notReached]
        #expect(header.allSatisfy(said.contains), "the shell's tooltips say \(said); \(header) wanted among them")
        let band = Self.said(hosting: HStack { SidebarToggle(shell: shell.model, actions: shell); BandPlaces(shell: shell.model, actions: shell, line: shell.line) }, in: shell)
        let toggle = shell.model.sidebarCommand
        let back = shell.model.canGoBack ? ShellWords.back : ShellWords.nowhereBack, forward = shell.model.canGoForward ? ShellWords.forward : ShellWords.nowhereForward
        #expect(band == [toggle.reason ?? (toggle.hides ? ShellWords.hideSidePanel : ShellWords.showSidePanel), back, forward, ShellWords.jump])
    }

    /// A SwiftUI view's tooltip, on its anchor behind the view: told the pointer is over the view, it rests and its card is due;
    /// told it left, it is put away.
    @Test func aSwiftUIViewsTooltipRestsWhileSwiftUISaysThePointerIsOverIt() throws {
        let anchor = TipAnchor(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        anchor.tell("Back", key: "⌘[", beside: true, over: false)
        let tooltip = try #require(anchor.tooltip)
        #expect(tooltip.text == "Back" && tooltip.beside && tooltip.hover?.inside == false && tooltip.wake == nil)
        anchor.tell("Back", key: "⌘[", beside: true, over: true)
        #expect(tooltip.hover?.inside == true && tooltip.wake != nil, "the pointer over the view did not rest its tooltip")
        anchor.tell("Back", key: "⌘[", beside: true, over: false)
        #expect(tooltip.hover?.inside == false && tooltip.wake == nil, "the pointer gone left its tooltip resting")
    }
}
