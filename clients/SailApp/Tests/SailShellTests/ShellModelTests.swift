import AppKit
import Foundation
import Observation
import Synchronization
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
import SailSession
@testable import SailShell
import Testing

/// The shell's model, the window's one state, with no window: the destinations offered, the side panel each destination lays and
/// ⌘\'s rules, the side panel's width kept, and that what a stream's event or an agent's words change re-evaluates no part of the
/// SwiftUI shell.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ShellModelTests {
    static func model() -> (ShellModel, UserDefaults) {
        let defaults = Support.defaults()
        return (ShellModel(defaults: defaults), defaults)
    }

    /// Signed out, Terminals alone is offered and no company is said; signed in, every destination and the company.
    @Test func signedOutOffersTerminalsOnly() {
        let (model, _) = Self.model()
        model.company = Company.named("Harbor Works")
        #expect(model.offered == [.terminals] && model.railCompany == nil)
        model.signedIn = true
        #expect(model.offered == [.home, .inbox, .terminals] && model.railCompany == Company.named("Harbor Works"))
    }

    /// Home and Terminals lay their side panels, the Inbox none; the Account and the welcome none, the rail choosing nothing there.
    @Test(arguments: Destination.allCases)
    func eachDestinationLaysItsOwnSidePanel(_ destination: Destination) {
        let (model, _) = Self.model()
        model.destination = destination
        #expect(model.chosen == destination && model.sidePanel == (destination == .inbox ? nil : destination) && model.showsSidePanel == (destination != .inbox))
        model.section = .account
        #expect(model.chosen == nil && model.sidePanel == nil && !model.showsSidePanel)
        model.section = .work
        model.welcoming = true
        #expect(model.welcomes == (destination != .terminals) && model.chosen == (destination == .terminals ? .terminals : nil))
    }

    /// ⌘\ hides the side panel and shows it again where one shows; off, with why, in the Inbox, the account and under a sheet,
    /// where it changes nothing.
    @Test func sidebarCommandRules() {
        let (model, _) = Self.model()
        #expect(model.sidebarCommand(sheet: false) == ShellModel.SidebarCommand(hides: true, reason: nil))
        model.toggleSidePanel(sheet: false)
        #expect(model.sidePanelHidden && !model.showsSidePanel && model.sidebarCommand(sheet: false) == ShellModel.SidebarCommand(hides: false, reason: nil))
        model.toggleSidePanel(sheet: true)
        #expect(model.sidePanelHidden, "⌘\\ acted under a sheet")
        model.toggleSidePanel(sheet: false)
        model.destination = .inbox
        #expect(model.sidebarCommand(sheet: false) == .off(ShellWords.noSidebar))
        model.toggleSidePanel(sheet: false)
        #expect(!model.sidePanelHidden, "⌘\\ acted in the Inbox")
        model.destination = .terminals
        model.section = .account
        #expect(model.sidebarCommand(sheet: false) == .off(ShellWords.accountHasNoSidebar) && model.sidebarCommand(sheet: true) == .off(ShellWords.sheetOpen))
    }

    /// The side panel's width is dragged in whole points between its least and most, kept on this Mac, read back by the next
    /// launch, and put back to its standard; one kept as no number is the standard.
    @Test func theSidePanelsWidthIsKeptWithinItsSpan() {
        let (model, defaults) = Self.model()
        #expect(model.sidePanelWidth == 232)
        model.resizeSidePanel(to: 287.6)
        #expect(model.sidePanelWidth == 288 && ShellModel(defaults: defaults).sidePanelWidth == 288)
        model.resizeSidePanel(to: 10)
        #expect(model.sidePanelWidth == 200)
        model.resizeSidePanel(to: 900)
        #expect(model.sidePanelWidth == 360)
        model.resetSidePanel()
        #expect(model.sidePanelWidth == 232 && defaults.object(forKey: ShellModel.sidePanelKey) == nil)
        defaults.set(Double.nan, forKey: ShellModel.sidePanelKey)
        #expect(ShellModel(defaults: defaults).sidePanelWidth == 232)
    }

    /// Every value a part of the SwiftUI shell reads: the rail's, the band's, the card's and both side panels'.
    static func readEverything(_ shell: ShellApp) {
        let model = shell.model, channels = shell.channels.channelsPanel, terminals = shell.channels.terminalsPanel
        _ = (model.look, model.destination, model.section, model.welcoming, model.signedIn, model.company, model.namesCompany, model.inboxCount)
        _ = (model.account, model.theme, model.channelChosen, model.canGoBack, model.canGoForward, model.sidePanelHidden, model.sidePanelWidth)
        _ = (channels.rows, channels.chosen, channels.newThreadOff, channels.createsChannels, terminals.mac, terminals.rows, terminals.chosen)
        _ = shell.companies.asking
    }

    /// The performance rule: what an agent's streaming words, a thread's messages and its stream's events change (the store's
    /// `.spoken`, `.messages`, `.thread`) reaches the shell by the panes' change path and changes no value the shell's views read, so
    /// none of them is evaluated again; the person's read, which changes the Inbox's count, does.
    @Test func aStreamEventReevaluatesNoPartOfTheShell() async throws {
        let shell = try await CompanyTests.read(as: AccountPaneTests.someone, server: "Harbor Works", inbox: 3)
        shell.showWork()
        shell.settle()
        let told = Told()
        withObservationTracking { Self.readEverything(shell) } onChange: { told.count() }
        for changed: SessionStore.Changed in [.spoken, .messages, .thread, [.spoken, .messages, .thread], []] {
            shell.channels.changed(changed)
        }
        shell.settle()
        #expect(told.times == 0, "a stream's event re-evaluated the shell")
        shell.model.inboxCount = 4
        #expect(told.times == 1)
    }
}

/// How many times an observation was told of a change.
final class Told: Sendable {
    private let told = Mutex(0)

    var times: Int {
        told.withLock { $0 }
    }

    func count() {
        told.withLock { $0 += 1 }
    }
}
