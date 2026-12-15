import AppKit
import SailAPI
import SailKitTestSupport
@testable import SailShell
import Testing

/// Every control of the shell the drive presses is an element VoiceOver finds by its identifier, in a window never shown, and a
/// press of it does what a click does. It sets the application's assistive flag, which it puts back, so it runs alone.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct ShellAccessibilityTests {
    static func found(_ shell: ShellApp, _ ids: [String]) -> [String] {
        NSApp.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        defer { NSApp.accessibilitySetValue(false, forAttribute: ShellIDs.assistive) }
        shell.window.displayIfNeeded()
        return ids.filter { ShellIDs.element($0, in: shell.window) != nil }
    }

    /// Signed out: Terminals and the account on the rail, and the band's controls; signed in, the company, every destination,
    /// Configure and the account, and Home's side panel's actions.
    @Test func theShellsControlsAreElements() throws {
        let shell = try Support.shell(.light)
        shell.showWork()
        let band = [ShellIDs.sidebar, ShellIDs.back, ShellIDs.forward, ShellIDs.search]
        let rail = [ShellIDs.company] + Destination.allCases.map(ShellIDs.destination) + [ShellIDs.configure, ShellIDs.account]
        #expect(Self.found(shell, rail + band) == [ShellIDs.destination(.terminals), ShellIDs.account] + band)
        shell.flow.show(AccountPaneTests.someone)
        shell.show(.home)
        #expect(Self.found(shell, rail + [ShellIDs.newThread, ShellIDs.newChannel, ShellIDs.sidePanelDivider]) == rail + [ShellIDs.newThread, ShellIDs.newChannel, ShellIDs.sidePanelDivider])
    }

    /// The rail's Inbox pressed as VoiceOver presses it shows the Inbox.
    @Test func aPressIsAClick() throws {
        let shell = try Support.shell(.light)
        shell.flow.show(AccountPaneTests.someone)
        shell.show(.home)
        NSApp.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        defer { NSApp.accessibilitySetValue(false, forAttribute: ShellIDs.assistive) }
        shell.window.displayIfNeeded()
        let inbox = try #require(ShellIDs.element(ShellIDs.destination(.inbox), in: shell.window))
        #expect(inbox.accessibilityPerformPress?() == true && shell.model.chosen == .inbox)
    }
}
