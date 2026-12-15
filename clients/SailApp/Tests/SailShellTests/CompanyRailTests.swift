import AppKit
import Foundation
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
import SailSession
@testable import SailShell
import Testing

/// The rail and the company as who is signed in and the server move them, in a shell never shown: the company's tile, named by
/// the server and never by a host, with `Sail` while it names none; Name this company offered to an admin alone; the destinations
/// offered, the chosen one and the Inbox's count; the buttons' places on the rail, mirrored right to left; the Theme in the account
/// menu; and the naming sent and refused.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct CompanyRailTests {
    /// Uday signed in, an admin.
    static let admin = SignedIn(
        controlPlane: AccountFlowTests.plane, fde: "uday", until: Date(timeIntervalSinceNow: 3600),
        whoami: .success(Whoami(fde: "uday", name: "uday", displayName: "Uday", role: .known(.admin), capabilities: [.known(.read), .known(.write), .known(.admin)]))
    )

    /// A shell signed in as `who`, the person read with the server named `name`, `inbox` open.
    static func read(as who: SignedIn, server name: String?, inbox: Int = 0) async throws -> ShellApp {
        try await reading(as: who, server: name, inbox: inbox).shell
    }

    /// ``read(as:server:inbox:)``, and the desk the store asks.
    static func reading(as who: SignedIn, server name: String?, inbox: Int = 0) async throws -> (shell: ShellApp, desk: StreamDesk) {
        let (shell, desk, _) = try ChannelsViewTests.shell()
        shell.flow.show(who)
        let me = try #require(await desk.asked.next())
        try #require(me.line == "GET /v1/me")
        me.answer(try Wire.answer("me", seq: 0) { me in
            var server: [String: Any] = ["id": "00000000000000000000000000000001"]
            if let name { server["name"] = name }
            me["server"] = server
            me["inbox_open"] = inbox
        })
        let store = try #require(shell.sessions)
        for _ in 0 ..< 10000 where store.me == nil {
            await Task.yield()
        }
        try #require(store.me != nil)
        return (shell, desk)
    }

    /// Signed out, the rail shows no company, no Configure and Terminals alone; signed in, the company the server names, its
    /// monogram on the tile and its name on hover, in Home's title and in the search line, and every destination; signed out
    /// again, all of it goes.
    @Test func theCompanyIsTheServersAndShowsOnlyWhileSomeoneIsSignedIn() async throws {
        let shell = try await Self.read(as: AccountPaneTests.someone, server: "Harbor Works", inbox: 3)
        let rail = shell.rail
        #expect(rail.facts.company == Company(name: "Harbor Works", monogram: "HW", named: true) && rail.facts.destinations == Destination.allCases)
        #expect(!rail.tile.isHidden && rail.tile.monogram == "HW" && rail.tile.tip == "Harbor Works" && rail.tile.accessibilityLabel() == "Harbor Works")
        #expect(!rail.configure.isHidden && rail.configure.tip == "Configure" && rail.account.tip == "Account" && rail.avatar == .initial("U"))
        #expect(shell.channels.homePanel.heading.stringValue == "Harbor Works" && shell.band.line.words == "Search Harbor Works")
        #expect(shell.channels.homePanel.heading.font == NSFont.interface(.panelTitle), "the side panel's title is not the design's title style")
        #expect(rail.facts.counts[.inbox] == 3 && rail.button(.inbox)?.said == "Inbox, 3 open" && rail.button(.home)?.said == "Home")
        shell.flow.show(nil)
        #expect(rail.facts.company == nil && rail.tile.isHidden && rail.configure.isHidden && rail.avatar == .person && rail.facts.destinations == [.terminals])
    }

    /// A company the server names none of is Sail, its monogram S; an admin is offered Name this company in Home's title, anyone
    /// else reads Sail.
    @Test(arguments: [true, false])
    func anUnnamedCompanyIsSailAndOnlyAnAdminIsOfferedAName(admin: Bool) async throws {
        let shell = try await Self.read(as: admin ? Self.admin : AccountPaneTests.someone, server: nil)
        #expect(shell.rail.facts.company == .unnamed && shell.rail.tile.monogram == "S" && shell.band.line.words == "Search Sail")
        let home = shell.channels.homePanel
        #expect(home.namesCompany == admin && home.nameCompany.isHidden == !admin && home.heading.isHidden == admin)
        #expect(home.heading.stringValue == "Sail")
    }

    /// The company's tile shows the side panel and its place, from the Account.
    @Test func theTileShowsTheWork() throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountPaneTests.someone)
        shell.show(.account)
        try #require(shell.section == .account && shell.channels.isHidden)
        Support.press(shell.rail.tile)
        #expect(shell.section == .work && !shell.channels.isHidden && shell.account.isHidden)
    }

    /// Where a button `side` wide starts, from the rail's leading edge: centred across it, on a whole point, so it is crisp on a
    /// 1x screen and a menu hung from it, standing on whole points as a window does, lines up with it.
    static func centred(_ side: Double) -> Double {
        ((Rail.width - side) / 2).rounded(.down)
    }

    /// The tile at the rail's top, the destinations under it in order a gap apart, the avatar at its foot and Configure over it;
    /// signed out, Terminals at the top where the tile is not. Right to left each stands as far from the right.
    @Test(arguments: [(false, false), (true, false), (true, true)])
    func theButtonsStandAtTheRailsTopAndFoot(signedIn: Bool, rightToLeft: Bool) throws {
        let rail = Rail(look: .light)
        rail.show(Rail.Facts(company: signedIn ? Company.named("Harbor Works") : nil, destinations: Destination.offered(signedIn: signedIn), chosen: nil))
        if rightToLeft { rail.userInterfaceLayoutDirection = .rightToLeft }
        rail.frame = NSRect(x: 0, y: 0, width: Rail.width, height: 600)
        rail.layoutSubtreeIfNeeded()
        func x(_ box: NSRect, _ side: Double) -> Bool {
            near(rightToLeft ? Rail.width - box.maxX : box.minX, Self.centred(side))
        }
        let avatar = rail.account.frame, control = ButtonSize.small.height
        #expect(near(avatar.size, NSSize(width: ShellMeasure.avatar, height: ShellMeasure.avatar)) && near(avatar.maxY, 600 - Rail.bottom) && x(avatar, ShellMeasure.avatar))
        let tile = rail.tile.frame, side = ShellMeasure.destination
        var top = signedIn ? Rail.top + ShellMeasure.tile + Rail.belowTile : Rail.top
        if signedIn { #expect(near(tile.minY, Rail.top) && near(tile.size, NSSize(width: ShellMeasure.tile, height: ShellMeasure.tile)) && x(tile, ShellMeasure.tile)) }
        #expect(rail.destinations.map(\.destination) == Destination.offered(signedIn: signedIn))
        for button in rail.destinations {
            #expect(near(button.frame.minY, top) && near(button.frame.size, NSSize(width: side, height: side)) && x(button.frame, side), "\(button.destination) at \(button.frame)")
            top += side + ShellMeasure.destinationGap
        }
        guard signedIn else { return #expect(rail.configure.isHidden && rail.tile.isHidden) }
        let configure = rail.configure.alignmentRect(forFrame: rail.configure.frame)
        #expect(near(configure.maxY, avatar.minY - Rail.gap) && near(configure.height, control) && x(configure, control), "Configure at \(configure)")
    }

    /// A destination says its name, and a count over nothing is no badge; the badge stands at the icon's trailing corner; chosen, it
    /// says so to VoiceOver.
    @Test func aDestinationSaysItsNameItsCountAndWhetherItIsChosen() {
        let inbox = DestinationButton(.inbox, look: .light)
        inbox.frame = NSRect(x: 0, y: 0, width: ShellMeasure.destination, height: ShellMeasure.destination)
        #expect(inbox.said == "Inbox" && inbox.arrangement.badge == nil && inbox.accessibilityRole() == .radioButton && inbox.accessibilityValue() as? Int == 0)
        inbox.count = 0
        #expect(inbox.said == "Inbox" && inbox.arrangement.badge == nil)
        inbox.count = 12
        let laid = inbox.arrangement, badge = laid.badge ?? .zero
        #expect(inbox.said == "Inbox, 12 open" && inbox.accessibilityLabel() == "Inbox, 12 open")
        #expect(near(badge.maxX, laid.icon.maxX + DestinationButton.badgeReach) && badge.width >= DestinationButton.badge)
        inbox.chosen = true
        #expect(inbox.accessibilityValue() as? Int == 1)
        let terminals = DestinationButton(.terminals, look: .light)
        terminals.count = 2
        #expect(terminals.said == "Terminals, 2")
    }

    /// The account menu lists, under who is signed in and the control plane, Account, the themes under their eyebrow with the one
    /// kept ticked, then Change server and Sign out; signed out, Sign in and the themes. Choosing a theme keeps it and gives it to
    /// the app.
    @Test func theThemeIsTheAccountMenus() throws {
        let shell = try Support.shell(.light)
        var set: [NSAppearance?] = []
        shell.setAppearance = { set.append($0) }
        shell.choose(.dark)
        let menu = shell.userMenu
        menu.open(from: shell.rail.account, saying: shell.flow.menuContent, theme: Appearance.stored(in: shell.defaults), withKeys: false)
        defer { menu.close() }
        #expect(menu.entries == [.item(.signIn), .theme(.light), .theme(.dark), .theme(.auto)] && menu.theme == .dark)
        let rows = menu.picker.list.items
        #expect(rows.map(\.row.title) == ["Sign in", "Light", "Dark", "System"] && rows.map(\.row.current) == [nil, false, true, false])
        #expect(rows.map(\.head) == [nil, UserMenu.themeHead, nil, nil] && rows.map(\.divided) == [true, true, false, false])
        let signedIn = UserMenuContent.signedIn(handle: "uday", whoami: nil, server: "sail.example.com", unreachable: false, refreshing: false)
        menu.update(signedIn)
        #expect(menu.entries == [.item(.account), .theme(.light), .theme(.dark), .theme(.auto), .item(.changeServer), .item(.signOut)])
        #expect(menu.identity.content.server == "sail.example.com")
        menu.onTheme(.auto)
        #expect(Appearance.stored(in: shell.defaults) == .auto && set.count == 2 && set.last.map { $0 == nil } == true && !menu.isOpen)
    }

    /// Configure's menu says the chosen channel's Environment, off with its reason while no channel is chosen.
    @Test func configureSaysTheEnvironment() throws {
        let shell = try Support.shell(.light)
        let environment = try #require(shell.configureMenu().items.first)
        #expect(environment.title == "Environment" && !shell.validateMenuItem(environment) && environment.toolTip == "Choose a channel first.")
    }

    /// Name this company sends the name typed, trimmed, and the server's answer names the company at once, though the read of the
    /// person is older, and stays its name as the store rewrites the rest of the person (a count told by the stream); a refusal is
    /// said under the name in the server's words, the sheet kept.
    @Test func namingTheCompanySendsItAndSaysARefusal() async throws {
        let (shell, desk) = try await Self.reading(as: Self.admin, server: nil)
        let naming = shell.companies
        var sent: [HTTPRequest] = []
        var answer: Result<Me.Server, SailError> = .failure(.refused(Refusal(code: .known(.badRequest), message: "A name is 1 to 64 characters.", action: nil)))
        naming.send = { endpoint throws(SailError) in
            sent.append(endpoint.request)
            return try answer.get()
        }
        Support.press(shell.channels.homePanel.nameCompany)
        let sheet = try #require(naming.sheet)
        let field = try #require(sheet.field)
        #expect(sheet.title.stringValue == CompanyWords.nameCompany && !sheet.confirm.isEnabled && shell.window.attachedSheet != nil)
        Support.type("  Harbor Works ", into: field)
        #expect(sheet.confirm.isEnabled)
        Support.press(sheet.confirm)
        await naming.sending?.value
        #expect(sent.map(\.body) == [Data(#"{"name":"Harbor Works"}"#.utf8)] && sent.first?.method == .patch && sent.first?.path == "/v1/server")
        #expect(naming.sheet === sheet && field.error == "A name is 1 to 64 characters." && field.isEnabled && shell.rail.facts.company == .unnamed)
        answer = .success(Me.Server(id: "00000000000000000000000000000001", name: "Harbor Works"))
        Support.press(sheet.confirm)
        await naming.sending?.value
        #expect(naming.sheet == nil && shell.rail.facts.company == Company.named("Harbor Works") && shell.channels.homePanel.heading.stringValue == "Harbor Works")
        #expect(!shell.channels.homePanel.namesCompany && shell.band.line.words == "Search Harbor Works")
        let opened = try #require(await desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: 0), try Wire.frame("inbox-removed", id: 1) { $0["object"] = ["id": "00000000-0000-7000-8000-000000000031", "inbox_open": 2] })
        let store = try #require(shell.sessions)
        for _ in 0 ..< 10000 where store.me?.inboxOpen != 2 {
            await Task.yield()
        }
        try #require(store.me?.inboxOpen == 2, "the stream's count never came")
        #expect(shell.rail.facts.company == Company.named("Harbor Works") && shell.rail.facts.counts[.inbox] == 2)
    }
}

/// Measured sizes agree within half a point.
func near(_ a: NSSize, _ b: NSSize) -> Bool {
    near(a.width, b.width) && near(a.height, b.height)
}
