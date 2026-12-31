import AppKit
import SailAPI
import SailControls
import SailDesign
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

    /// Signed out: Terminals and the account on the rail, and the band's controls; signed in, the company, every destination
    /// and the account, and Home's side panel's actions.
    @Test func theShellsControlsAreElements() throws {
        let shell = try Support.shell(.light)
        shell.showWork()
        let band = [ShellIDs.sidebar, ShellIDs.back, ShellIDs.forward, ShellIDs.search]
        let rail = [ShellIDs.company] + Destination.allCases.map(ShellIDs.destination) + [ShellIDs.account]
        #expect(Self.found(shell, rail + band) == [ShellIDs.destination(.terminals), ShellIDs.account] + band)
        shell.flow.show(AccountModelTests.someone)
        shell.show(.home)
        #expect(Self.found(shell, rail + [ShellIDs.newThread, ShellIDs.channelsHead, ShellIDs.sidePanelDivider]) == rail + [ShellIDs.newThread, ShellIDs.channelsHead, ShellIDs.sidePanelDivider])
    }

    /// Home's title is the company's name as plain text, Sail while it has none, and New thread beside it; Name this company is a
    /// line of its own under them, for an admin of a company with no name alone, which a press of it opens Settings' Company on.
    @Test(arguments: [(true, nil), (false, nil), (true, "Harbor Works")] as [(Bool, String?)])
    func nameThisCompanyIsALineUnderTheTitleForAnAdminOfAnUnnamedCompany(admin: Bool, name: String?) async throws {
        let shell = try await CompanyTests.read(as: admin ? CompanyTests.admin : AccountModelTests.someone, server: name)
        shell.showWork()
        shell.show(.home)
        let offered = admin && name == nil
        #expect(Self.found(shell, [ShellIDs.nameCompany, ShellIDs.newThread]) == (offered ? [ShellIDs.nameCompany, ShellIDs.newThread] : [ShellIDs.newThread]))
        NSApp.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        defer { NSApp.accessibilitySetValue(false, forAttribute: ShellIDs.assistive) }
        shell.window.displayIfNeeded()
        let title = try #require(ShellIDs.element(ShellIDs.homeTitle, in: shell.window))
        let said = title.accessibilityLabel?() ?? nil
        #expect(said == name ?? "Sail", "Home's title says \(said ?? "nothing")")
        guard offered else { return }
        let line = try #require(ShellIDs.element(ShellIDs.nameCompany, in: shell.window)), brought = Support.unshown(shell)
        #expect(line.accessibilityLabel?() == CompanyWords.nameCompany && line.accessibilityPerformPress?() == true && brought.windows == [true] && shell.settings.model.place == ConfigurePlace(.company))
    }

    /// Settings' controls are elements of its window: the search field, a row a page and, in the page's head, Back and Forward; a row
    /// pressed shows its page, and Back pressed the one before.
    @Test func settingsControlsAreElements() async throws {
        let shell = try await CompanyTests.read(as: CompanyTests.admin, server: "Harbor Works"), settings = shell.settings
        Support.unshown(shell)
        shell.showSettings(nil)
        NSApp.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        defer { NSApp.accessibilitySetValue(false, forAttribute: ShellIDs.assistive) }
        let element = { (id: String) -> AnyObject? in
            settings.window.displayIfNeeded()
            return ShellIDs.element(id, in: settings.window)
        }
        let ids = [ShellIDs.settingsSidebar, ShellIDs.settingsSearch] + ConfigurePage.allCases.map(ShellIDs.settingsPage) + [ShellIDs.settingsBack, ShellIDs.settingsForward, ShellIDs.companyName]
        #expect(ids.filter { element($0) == nil } == [], "Settings lacks these")
        #expect(element(ShellIDs.settingsPage(.account))?.accessibilityPerformPress?() == true && settings.model.place == ConfigurePlace(.account))
        #expect(await Support.until { element(ShellIDs.accountSignOut) != nil })
        #expect(await Support.until { element(ShellIDs.settingsBack)?.isAccessibilityEnabled?() == true })
        #expect(element(ShellIDs.settingsBack)?.accessibilityPerformPress?() == true && settings.model.place == ConfigurePlace(.company))
    }

    /// The rail's Inbox pressed as VoiceOver presses it shows the Inbox.
    @Test func aPressIsAClick() throws {
        let shell = try Support.shell(.light)
        shell.flow.show(AccountModelTests.someone)
        shell.show(.home)
        NSApp.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        defer { NSApp.accessibilitySetValue(false, forAttribute: ShellIDs.assistive) }
        shell.window.displayIfNeeded()
        let inbox = try #require(ShellIDs.element(ShellIDs.destination(.inbox), in: shell.window))
        #expect(inbox.accessibilityPerformPress?() == true && shell.model.chosen == .inbox)
    }

    /// The account's menu opened from the rail's avatar takes a click on each of its rows, under a head whose Theme switch the
    /// keys reach: what stands under the row asks its box for no keys and takes the first click. Its Account, chosen, shows
    /// Settings on the Account.
    @Test func theAccountsMenusRowsTakeAClickAndAccountShowsTheAccount() async throws {
        let shell = try Support.shell(.light)
        shell.flow.show(AccountModelTests.someone)
        shell.show(.home)
        NSApp.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        defer { NSApp.accessibilitySetValue(false, forAttribute: ShellIDs.assistive) }
        shell.window.displayIfNeeded()
        let avatar = try #require(ShellIDs.element(ShellIDs.account, in: shell.window))
        try #require(avatar.accessibilityPerformPress?() == true)
        try #require(await Support.until { MenuPresenter.shown?.isShowing == true }, "the avatar opened no menu")
        let menu = try #require(MenuPresenter.shown), panel = try #require(shell.window.childWindows?.last)
        panel.displayIfNeeded()
        let theme = try #require(ShellIDs.element(ShellIDs.menuTheme, in: panel) as? any NSAccessibilityElementProtocol, "the menu's head holds no Theme switch")
        let track = theme.accessibilityFrame(), room = try #require(panel.contentView).bounds
        #expect(Double(track.width) > Double(room.width) / 2 && Double(track.height) < 40, "the Theme switch is found at \(track), not on its track across the menu, \(room.width) wide")
        for item in shell.model.account.items {
            let row = try #require(ShellIDs.element(item.rawValue, in: panel) as? any NSAccessibilityElementProtocol, "the menu has no \(item.rawValue)")
            let frame = row.accessibilityFrame()
            let under = try #require(panel.contentView?.hitTest(panel.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))))
            #expect(!under.needsPanelToBecomeKey && under.acceptsFirstMouse(for: nil), "a click on \(item.rawValue) is not handed to it")
        }
        let brought = Support.unshown(shell)
        menu.pick(UserMenuContent.Item.account.rawValue)
        #expect(brought.windows == [true] && shell.settings.model.place == ConfigurePlace(.account), "Account chosen left Settings at \(shell.settings.model.place)")
    }
}
