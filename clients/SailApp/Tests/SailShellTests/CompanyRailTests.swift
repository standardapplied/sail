import AppKit
import Foundation
import SailAPI
import SailControls
import SailLook
@testable import SailShell
import Testing

/// The Company Rail and the side panel's title as who is signed in moves them, in a shell never shown: the company's tile, its
/// monogram and its name on hover from ``Company/of(_:)``, Configure only while someone is signed in, the avatar's disc, the
/// buttons' places on the rail, the Theme's words, and the side panel's title in the design's `title` style.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct CompanyRailTests {
    /// The control plane the person signs in to: its company the host's words past its service's, Harbor Works.
    static let plane = try! ControlPlane(address: "https://app.harbor-works.com")

    /// Uday signed in to ``plane``.
    static let uday = SignedIn(
        controlPlane: plane, fde: "uday", until: Date(timeIntervalSinceNow: 3600),
        whoami: .success(Whoami(fde: "uday", name: "uday", displayName: "Uday", role: .known(.admin), capabilities: []))
    )

    /// Signed out, the rail shows no company and no Configure, only Theme and the avatar's outline, and the side panel is titled Sail;
    /// signed in, the company's tile shows its monogram and says its name, Configure shows, the avatar is the person's initial, and
    /// the side panel is titled by the company; signed out again, all of it goes.
    @Test func theCompanyAndConfigureShowOnlyWhileSomeoneIsSignedIn() throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        let rail = shell.rail
        #expect(rail.company == nil && rail.tile.isHidden && rail.configure.isHidden && !rail.theme.isHidden && !rail.account.isHidden)
        #expect(rail.avatar == .person && shell.channels.sidebar.company == nil && shell.channels.sidebar.heading.stringValue == ShellApp.title)
        shell.flow.show(Self.uday)
        #expect(rail.company == Company(name: "app.harbor-works.com", monogram: "HW"))
        #expect(!rail.tile.isHidden && rail.tile.monogram == "HW" && rail.tile.tip == "app.harbor-works.com" && rail.tile.accessibilityLabel() == "app.harbor-works.com")
        #expect([rail.tile, rail.configure, rail.theme, rail.account].allSatisfy { $0.tooltip?.beside == true }, "a rail item's tooltip hangs under it")
        #expect(!rail.configure.isHidden && rail.configure.tip == "Configure" && rail.theme.tip == "Theme" && rail.account.tip == "Account")
        #expect(rail.avatar == .initial("U"))
        #expect(shell.channels.sidebar.company == "app.harbor-works.com" && shell.channels.sidebar.heading.stringValue == "app.harbor-works.com")
        #expect(shell.channels.sidebar.heading.font == NSFont.interface(.panelTitle), "the side panel's title is not the design's title style")
        shell.flow.show(nil)
        #expect(rail.company == nil && rail.tile.isHidden && rail.configure.isHidden && rail.avatar == .person)
        #expect(shell.channels.sidebar.heading.stringValue == ShellApp.title)
    }

    /// The tile's monogram is the company's: the first letters of its host's first two words past a service's label, the first two
    /// letters of one word, the first two characters of an address.
    @Test(arguments: [
        ("https://app.harbor-works.com", "HW"), ("https://sail.acme.io", "AC"), ("https://www.northwind.example.com", "NE"),
        ("https://lighthouse.dev", "LI"), ("http://127.0.0.1:7979", "12"),
    ])
    func theTileSaysTheCompanysMonogram(address: String, monogram: String) throws {
        let plane = try ControlPlane(address: address), rail = Rail(look: .light)
        rail.company = Company.of(plane)
        #expect(rail.tile.monogram == monogram && rail.tile.tip == plane.named)
    }

    /// The company's tile shows the side panel and its place, from the Account.
    @Test func theTileShowsTheWork() throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(Self.uday)
        shell.show(.account)
        try #require(shell.section == .account && shell.channels.isHidden)
        Support.press(shell.rail.tile)
        #expect(shell.section == .work && !shell.channels.isHidden && shell.account.isHidden)
    }

    /// Where a button `side` wide starts, from the rail's leading edge: centred across the rail less its hairline, on a whole point,
    /// so it is crisp on a 1x screen and a menu hung from it, standing on whole points as a window does, lines up with it.
    static func centred(_ side: Double) -> Double {
        ((Rail.width - Look.hairline - side) / 2).rounded(.down)
    }

    /// The tile stands centred at the rail's top; the avatar at its foot, Theme over it and Configure over Theme, a gap apart, each
    /// centred across the rail less its hairline, on a whole point; signed out, Theme stands where Configure is not, over the avatar.
    @Test(arguments: [false, true])
    func theButtonsStandAtTheRailsTopAndFoot(signedIn: Bool) throws {
        let rail = Rail(look: .light)
        if signedIn { rail.company = Company.of(Self.plane) }
        rail.frame = NSRect(x: 0, y: 0, width: Rail.width, height: 600)
        rail.layoutSubtreeIfNeeded()
        let control = ButtonSize.small.height
        let avatar = rail.account.frame
        #expect(near(avatar.size, NSSize(width: ShellMeasure.avatar, height: ShellMeasure.avatar)) && near(avatar.maxY, 600 - Rail.bottom) && near(avatar.minX, Self.centred(ShellMeasure.avatar)))
        let theme = rail.theme.alignmentRect(forFrame: rail.theme.frame)
        #expect(near(theme.maxY, avatar.minY - Rail.gap) && near(theme.height, control) && near(theme.minX, Self.centred(control)), "Theme at \(theme)")
        guard signedIn else { return #expect(rail.configure.isHidden && rail.tile.isHidden) }
        let configure = rail.configure.alignmentRect(forFrame: rail.configure.frame), tile = rail.tile.frame
        #expect(near(configure.maxY, theme.minY - Rail.gap) && near(configure.minX, Self.centred(control)), "Configure at \(configure)")
        #expect(near(tile.minY, Rail.top) && near(tile.size, NSSize(width: ShellMeasure.tile, height: ShellMeasure.tile)) && near(tile.minX, Self.centred(ShellMeasure.tile)), "the tile at \(tile)")
    }

    /// Right to left the rail is mirrored: its hairline down its left edge, the company's bar at its right edge beside the tile,
    /// and each button centred across the rail less its hairline, on a whole point, from the right.
    @Test func rightToLeftTheRailIsMirrored() throws {
        let rail = Rail(look: .light)
        rail.company = Company.of(Self.plane)
        rail.userInterfaceLayoutDirection = .rightToLeft
        rail.frame = NSRect(x: 0, y: 0, width: Rail.width, height: 600)
        rail.layoutSubtreeIfNeeded()
        for (button, side) in [(rail.tile, ShellMeasure.tile), (rail.account, ShellMeasure.avatar)] as [(NSView, Double)] {
            #expect(near(button.frame.maxX, Rail.width - Self.centred(side)), "\(button) at \(button.frame)")
        }
        let theme = rail.theme.alignmentRect(forFrame: rail.theme.frame)
        #expect(near(theme.maxX, Rail.width - Self.centred(ButtonSize.small.height)), "Theme at \(theme)")
        let bitmap = try #require(rail.bitmapImageRepForCachingDisplay(in: rail.bounds))
        rail.cacheDisplay(in: rail.bounds, to: bitmap)
        let scale = Double(bitmap.pixelsWide) / Rail.width, row = Int(300 * scale)
        let ground = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: row))
        let lined = (0 ..< bitmap.pixelsWide).filter { bitmap.colorAt(x: $0, y: row) != ground }
        #expect(lined == Array(0 ..< Int(Look.hairline * scale)), "the hairline's pixels across the rail's middle: \(lined)")
        let bar = try Support.ink(in: rail, NSRect(x: 43, y: Rail.top + ShellMeasure.tile / 2, width: Rail.width - 43, height: 1))
        #expect(bar == (Rail.width - ShellMeasure.indicator) ... Rail.width, "the company's bar at \(String(describing: bar))")
    }

    /// The Theme offers Light, Dark and System, in that order; choosing one keeps it and gives it to the app.
    @Test func theThemesWordsAndAChoiceKept() throws {
        #expect(Appearance.allCases.map(\.said) == ["Light", "Dark", "System"])
        let shell = try Support.shell(.light)
        var set: [NSAppearance?] = []
        shell.setAppearance = { set.append($0) }
        shell.choose(.dark)
        #expect(Appearance.stored(in: shell.defaults) == .dark && set.map { $0?.name } == [Appearance.dark.appearance?.name])
        shell.choose(.auto)
        #expect(Appearance.stored(in: shell.defaults) == .auto && set.count == 2 && set.last.map { $0 == nil } == true)
    }

    /// Theme's menu says Light, Dark and System, the one kept ticked, each choosing itself; Configure's says the chosen channel's
    /// Environment, off with its reason while no channel is chosen.
    @Test func theThemeAndConfigureMenusSayTheirItems() throws {
        let shell = try Support.shell(.light)
        shell.setAppearance = { _ in }
        shell.choose(.dark)
        let theme = shell.themeMenu()
        #expect(theme.items.map(\.title) == ["Light", "Dark", "System"] && theme.items.map(\.state) == [.off, .on, .off])
        let system = try #require(theme.items.last)
        _ = shell.perform(system.action, with: system)
        #expect(Appearance.stored(in: shell.defaults) == .auto)
        let environment = try #require(shell.configureMenu().items.first)
        #expect(environment.title == "Environment" && !shell.validateMenuItem(environment) && environment.toolTip == "Choose a channel first.")
    }
}

/// Measured sizes agree within half a point.
func near(_ a: NSSize, _ b: NSSize) -> Bool {
    near(a.width, b.width) && near(a.height, b.height)
}
