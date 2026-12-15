import AppKit
import Foundation
import SailAPI
import SailControls
import SailLook
@testable import SailShell
import Testing

/// The rail's avatar opens the user menu, which orders its panel in: a suite that shows a window, run where windows may show.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct RailMenuTests {
    /// The avatar pressed opens the user menu over it, saying who is signed in and where, the avatar drawn held while it is open;
    /// pressed again, it closes, and the avatar is let go.
    @Test func theAvatarOpensAndClosesTheUserMenu() throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(CompanyRailTests.admin)
        defer { shell.userMenu.close() }
        Support.press(shell.rail.account)
        #expect(shell.userMenu.isOpen && shell.rail.menuOpen && shell.rail.account.held)
        #expect(shell.userMenu.content == shell.flow.menuContent && shell.userMenu.content.items == [.account, .changeServer, .signOut])
        Support.press(shell.rail.account)
        #expect(!shell.userMenu.isOpen && !shell.rail.menuOpen && !shell.rail.account.held)
    }
}
