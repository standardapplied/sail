import AppKit
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminalView
import Testing

/// The calm look, counted by token so it cannot erode: what is turned over to ink is the one primary
/// action in view, never what is chosen; the focus marks only what holds the keys; and, paper and
/// ink, no area is filled grey at rest but the one tile under a list's chosen row.
@MainActor @Suite struct CalmTests {
    init() {
        ExitWatch.install()
    }

    struct Count: Equatable, CustomStringConvertible {
        var focus = 0, error = 0, accent = 0, offPrimary = 0, inverse = 0, chosen = 0
        var neutral = 0.0

        init(_ marks: [Mark]) {
            for mark in marks {
                switch mark {
                case .focusLine: focus += 1
                case .errorFill, .errorInk: error += 1
                case .accentFill: accent += 1
                case .offPrimary: offPrimary += 1
                case .inverseFill: inverse += 1
                case let .neutralFill(area): neutral += area
                case .chosenTile: chosen += 1
                }
            }
        }

        var description: String {
            "\(focus) focus lines, \(error) error marks, \(accent) accent fills, \(offPrimary) off primaries, \(inverse) turned over to ink, \(chosen) chosen tiles, \(neutral) pt² of neutral fill"
        }
    }

    /// The welcome and the Account pane, in either look: every button is the library's (a system
    /// button's dark bezel is a grey slab the count cannot see), no grey is filled, and the one
    /// accent fill is the welcome's primary, refused too; signed in, Sign Out is outlined and none is,
    /// and the one grey is the header's disc, filled as the page draws it.
    @Test(arguments: [Look.light, .dark])
    func theWelcomeAndTheAccountPaneAreCalm(_ look: Look) async throws {
        let (welcome, window) = try WelcomeViewTests.shown(RecordedServer([]), look: look)
        defer { window.orderOut(nil) }
        let system = Support.found(NSButton.self, in: welcome).filter { !($0 is SailButton) && !($0 is LinkButton) }.map(\.title)
        #expect(system.isEmpty, "the welcome holds system buttons: \(system)")
        let out = Count(marks(in: welcome))
        #expect(out.neutral == 0 && out.accent == 1, "signed out: \(out)")
        welcome.addressField.field.stringValue = "sail.example.com"
        welcome.reach(nil)
        await welcome.flow.underWay?.value
        welcome.layoutSubtreeIfNeeded()
        let refused = Count(marks(in: welcome))
        #expect(!welcome.welcome.said.isEmpty && refused.neutral == 0 && refused.accent == 1, "refused, a row is tinted or filled: \(refused)")
        let pane = try AccountPaneTests.pane(remembering: "uday", Held(RecordedServer([try Exchange("whoami")]), holding: "nothing is held"))
        let paneWindow = AccountPaneTests.shown(pane, look: look)
        defer { paneWindow.orderOut(nil) }
        await pane.flow.refresh()
        pane.layoutSubtreeIfNeeded()
        #expect(pane.flow.standing != nil && !pane.signOut.isHiddenOrHasHiddenAncestor && pane.signOut.kind == .secondary, "not signed in, or Sign Out is not the outlined secondary")
        let signedIn = Count(marks(in: pane))
        #expect(signedIn.neutral == AccountPane.disc * AccountPane.disc && signedIn.accent == 0, "signed in: \(signedIn)")
    }

    /// A5: this Mac's Terminals, three terminals attached through a host, the chosen one holding the keys: every cursor is ink, the
    /// one with the keys too, so the place draws no mark, and nothing it draws (its header, a card) adds a mark or grey. A6: once
    /// that terminal has ended, its card's Open a New One is the one fill turned over to ink.
    @Test(arguments: [Look.light, .dark])
    func theTerminalsPageHasNoMarks(_ look: Look) async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let (terminals, plain) = try await TerminalsAtADoor.opened(3, at: door, look: look)
        plain.contentView = nil
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = terminals
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        terminals.layoutSubtreeIfNeeded()
        let chosen = try #require(terminals.chosen)
        #expect(window.makeFirstResponder(chosen.terminal) && chosen.terminal.holdsTheKeys, "the chosen terminal holds no keys")
        let page = Count(marks(in: window))
        #expect(page == Count([]), "the terminals page draws \(page)")
        chosen.terminal.inert = true
        let card = Card(look: look)
        card.frame = NSRect(x: 0, y: 0, width: Card.width, height: 80)
        card.show("This terminal ended while you were away.", tone: .warning, button: "Open a new one", second: "Close")
        let ended = Count(marks(in: window)) + Count(marks(in: card))
        #expect(ended == Count([.accentFill]), "an ended terminal and its card draw \(ended)")
    }

    /// Minor 1: the count reads tokens, not exemptions: the chrome itself is the tone of a ground
    /// the page has (a banner's well in light, the inverse's ink in dark), so it is no mark, and one
    /// step off it is grey; ink at any strength under full is grey; a fill in any of the inverse's tokens is turned
    /// over to ink and a line of them no mark; the focus's line is a mark; a field's ground is none;
    /// the error's tones are error marks.
    @Test(arguments: [Look.light, .dark])
    func theCountReadsEveryTokenOfTheInverseAndTheFocusAndNoneOfTheChromeAsGround(_ look: Look) {
        #expect(look.marks(fill: Tint(look.chrome), area: 100).isEmpty && look.marks(fill: Tint(look.panel), area: 100).isEmpty)
        #expect(look.marks(fill: Tint(look.ink, alpha: 0.05), area: 100) == [.neutralFill(100)] && look.marks(fill: look.fillWell, area: 100) == [.neutralFill(100)])
        #expect(look.marks(fill: look.fillChosen, area: 100) == [.chosenTile] && look.marks(fill: look.fillHover, area: 100) == [.neutralFill(100)])
        for accent in [look.accent, look.accentHover, look.accentPressed] {
            #expect(look.marks(fill: Tint(accent), area: 100) == [.accentFill])
        }
        #expect(look.marks(line: Tint(look.inverse)).isEmpty && look.marks(fill: Tint(look.inverse), area: 100) == [.inverseFill])
        #expect(look.marks(line: look.focus) == [.focusLine] && look.marks(fill: look.field, area: 100).isEmpty)
        for error in [look.error, look.errorHover, look.errorPressed] {
            #expect(look.marks(line: Tint(error)) == [.errorInk] && look.marks(fill: Tint(error), area: 100) == [.errorFill])
        }
        #expect(look.marks(fill: Tint(look.surface), area: 100).isEmpty && look.marks(fill: Tint(look.canvas), area: 100).isEmpty)
    }
}

extension CalmTests {
    /// The terminal's cards (#486): information quiet on the paper, its fill the surface; a warning
    /// or an error on the neutral well, which is no grey a page adds; one primary at most, and the error ink only on an error.
    @Test(arguments: [Look.light, .dark])
    func everyCardIsQuietOrInItsTone(_ look: Look) {
        let said: [(String, BannerTone, String?)] = [
            ("Connecting to dock on the runner", .info, nil), ("No one holds the keyboard.", .info, "Take keyboard"),
            ("Reconnecting to dock on the runner…", .info, "Reconnect now"), ("This terminal ended: Workspace dock of harbor was stopped by ana.", .warning, "Open a new one"),
            ("The runner restarted, which ends every session it held.", .warning, "Open again"), ("The terminal screen could not be made.", .error, "Try again"),
        ]
        for (words, tone, button) in said {
            let card = Card(look: look)
            card.frame = NSRect(x: 0, y: 0, width: Card.width, height: 80)
            card.show(words, tone: tone, button: button)
            let count = Count(marks(in: card))
            #expect(count.neutral == 0 && count.accent == (button == nil ? 0 : 1), "\(words): \(count)")
            #expect(count.error == (tone == .error ? 1 : 0), "\(words): \(count)")
            if tone == .info { #expect(card.bannerPaint.fill == look.surface && card.bannerPaint.edge == look.separator, "\(words) is not quiet on the paper") }
        }
    }
}

extension CalmTests.Count {
    static func + (one: Self, other: Self) -> Self {
        var sum = one
        sum.focus += other.focus
        sum.error += other.error
        sum.inverse += other.inverse
        sum.accent += other.accent
        sum.offPrimary += other.offPrimary
        sum.chosen += other.chosen
        sum.neutral += other.neutral
        return sum
    }
}
