import AppKit
import Foundation
import Observation
import SailAPI
import SailLook

/// The window's state, its one source of truth (DESIGN-SYSTEM.md section 4): the destination the rail chose and the section shown,
/// the places visited (``History``), the company, the Inbox's count, who is signed in, whether the side panel is put away and how
/// wide it is. The SwiftUI shell reads it; the AppKit panes are driven from it and write to it what a click in them changes.
///
/// A view re-evaluates only for a value it read that changed (Observation tells no change for an equal value written), so an
/// agent's streaming words or a stream's event, which change none of these, re-evaluate no part of the shell.
@Observable
@MainActor
package final class ShellModel {
    /// What the card shows: the destination's side panel and main surface, or the Account.
    package enum Section: Equatable, Sendable {
        case work, account
    }

    /// What ⌘\ says and does now: whether it hides the side panel (else shows it), and why it does nothing where it is off.
    package struct SidebarCommand: Equatable, Sendable {
        package let hides: Bool
        package let reason: String?

        package var enabled: Bool {
            reason == nil
        }

        package static func off(_ reason: String) -> Self {
            Self(hides: false, reason: reason)
        }
    }

    /// The look the window is drawn in, the appearance's.
    package var look = Look.light
    /// The destination the rail chose last: Channels at first.
    package var destination = Destination.home
    package var section = Section.work
    /// No one is signed in and no held session is being checked: the rail offers Terminals alone, and the card shows the welcome
    /// while Terminals is not chosen.
    package var welcoming = false
    /// Someone is signed in, as the control plane last said, and the launch's check is not waited on.
    package var signedIn = false
    /// The company signed in to, as the server names it.
    package var company = Company.unnamed
    /// The company's logo, once read: the rail's tile shows its monogram while there is none.
    package var logo: NSImage?
    /// Whether the server names a logo, read or not: Configure's Company offers to remove it.
    package var logoSet = false
    /// Whether the person signed in is an admin, who names the company and sets its logo.
    package var admin = false
    /// The Inbox's open count.
    package var inboxCount = 0
    /// How many terminals want the person (``TerminalAlerts``).
    package var terminalsWanting = 0
    /// Who is signed in, as the account's menu says them.
    package var account = UserMenuContent.signedOut
    /// The Appearance chosen.
    package var theme = Appearance.auto
    /// The band's search field is the jump field (⌘K, or a press on it).
    package var searching = false
    /// A sheet asks over the window: ⌘\ does nothing meanwhile.
    package var sheetUp = false
    /// Whether Back and Forward lead somewhere the window can still show.
    package var canGoBack = false
    package var canGoForward = false
    /// The side panel put away by ⌘\, whichever destination's shows, kept while the app runs.
    package var sidePanelHidden = false
    /// The side panel's width as the person dragged it, one for every destination's, kept on this Mac.
    package private(set) var sidePanelWidth: Double
    /// The places the window showed, for Back, Forward and the jump field. No view reads it.
    @ObservationIgnored package var history = History()

    @ObservationIgnored private let remembered: RememberedWidth

    package init(defaults: UserDefaults) {
        remembered = RememberedWidth(key: Self.sidePanelKey, span: Self.sidePanelSpan, defaults: defaults)
        sidePanelWidth = remembered.width
    }

    /// The side panel's width: 232 pt until the person drags it, between 200 and 360.
    package static let sidePanelSpan = PaneWidth(least: 200, standard: ShellMeasure.sidePanel, most: 360)
    /// The defaults key the side panel's width is kept under.
    package static let sidePanelKey = "channels.sidebar.width"

    /// The destinations the rail offers.
    package var offered: [Destination] {
        Destination.offered(signedIn: signedIn)
    }

    /// The company the rail's tile says: none while no one is signed in.
    package var railCompany: Company? {
        signedIn ? company : nil
    }

    /// Whether Name this company is offered: to an admin, while the server names none.
    package var namesCompany: Bool {
        admin && !company.named
    }

    /// The welcome shows in the card: signed out, while Terminals is not chosen.
    package var welcomes: Bool {
        welcoming && destination != .terminals
    }

    /// The destination the rail shows chosen: none while the Account or the welcome shows.
    package var chosen: Destination? {
        section == .work && !welcomes ? destination : nil
    }

    /// The side panel shows: a destination is chosen that lays one beside its main surface, and it is not put away.
    package var showsSidePanel: Bool {
        chosen?.hasSidePanel == true && !sidePanelHidden
    }

    /// What ⌘\ does now: nothing, with its reason, over a sheet, in the Account, where no destination shows or one with no side
    /// panel does.
    package var sidebarCommand: SidebarCommand {
        if sheetUp { return .off(ShellWords.sheetOpen) }
        if section != .work { return .off(ShellWords.accountHasNoSidebar) }
        guard let chosen else { return .off(ShellWords.noSidebar) }
        guard chosen.hasSidePanel else { return .off(ShellWords.hasNoSidebar(chosen.title)) }
        return SidebarCommand(hides: !sidePanelHidden, reason: nil)
    }

    /// ⌘\: the side panel put away, or shown again, where ⌘\ is on.
    package func toggleSidePanel() {
        guard sidebarCommand.enabled else { return }
        sidePanelHidden.toggle()
    }

    /// The side panel as its divider, dragged `by` points across the window from where the drag began at `from` wide, leaves it:
    /// in whole points, between its least and most, mirrored right to left. Kept on this Mac only once the drag ends
    /// (``keepSidePanelWidth()``).
    package func dragSidePanel(from: Double, by: Double, rightToLeft: Bool) {
        sidePanelWidth = Self.sidePanelSpan.dragged(from: from, by: by, edge: .trailing, rightToLeft: rightToLeft)
    }

    /// The side panel's width as it is now, kept on this Mac: a drag ended.
    package func keepSidePanelWidth() {
        remembered.keep(sidePanelWidth)
    }

    /// The side panel nudged `steps` (VoiceOver's increment, negative its decrement), kept on this Mac.
    package func nudgeSidePanel(_ steps: Int) {
        sidePanelWidth = Self.sidePanelSpan.nudged(from: sidePanelWidth, steps: steps)
        keepSidePanelWidth()
    }

    /// The side panel at its standard width again, nothing kept: a double-click on its divider.
    package func resetSidePanel() {
        remembered.forget()
        sidePanelWidth = Self.sidePanelSpan.standard
    }
}
