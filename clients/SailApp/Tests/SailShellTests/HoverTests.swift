import AppKit
import SailAPI
@testable import SailControls
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// Every clickable control the shell draws by hand answers the pointer as the shared controls do:
/// the hover fill under it (a quiet button's, Mast's `--surface-hover`), the pressed fill while
/// held where it has a press of its own, an ink edge on a bordered one; nothing while disabled.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct HoverTests {
    static func pointer(_ type: NSEvent.EventType) throws -> NSEvent {
        try #require(NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    }

    /// A tab under the pointer stands on the hover fill, its title in ink; it leaves both behind.
    @Test(arguments: [Look.light, .dark])
    func aTabUnderThePointerStandsOnTheHoverFill(_ look: Look) throws {
        let tab = TabButton(id: TabID(1), look: look)
        tab.show(TabStrip.Item(id: TabID(1), title: "harbor · dock", zoomed: false), selected: false, look: look)
        #expect(tab.drawnInk.fill == nil && tab.layer?.backgroundColor == NSColor.clear.cgColor && tab.label.textColor == NSColor(look.textSecondary))
        tab.mouseEntered(with: try Self.pointer(.mouseEntered))
        #expect(tab.drawnInk.fill == look.fillHover && tab.layer?.backgroundColor == NSColor(look.fillHover).cgColor && tab.label.textColor == NSColor(look.text))
        tab.mouseExited(with: try Self.pointer(.mouseExited))
        #expect(tab.drawnInk.fill == nil && tab.label.textColor == NSColor(look.textSecondary))
    }

    /// The strip's + and a tab's × take a quiet button's fills, under the pointer and pressed.
    @Test func theStripsButtonsTakeAQuietButtonsFills() throws {
        let look = Look.dark, strip = TabStrip(look: look, mono: try LabelFont(directory: LookTests.fonts))
        for button in [strip.add, strip.count, TabButton(id: TabID(1), look: look).close] {
            button.paint(look)
            #expect(button.layer?.backgroundColor == NSColor.clear.cgColor)
            button.mouseEntered(with: try Self.pointer(.mouseEntered))
            #expect(button.layer?.backgroundColor == NSColor(look.fillHover).cgColor, "\(button.toolTip ?? "")")
            button.isHighlighted = true
            #expect(button.layer?.backgroundColor == NSColor(look.fillPressed).cgColor)
            button.isHighlighted = false
            button.mouseExited(with: try Self.pointer(.mouseExited))
            #expect(button.layer?.backgroundColor == NSColor.clear.cgColor)
        }
    }

    /// A rail item under the pointer takes the hover fill on its wash and its icon in ink; the
    /// chosen one keeps its own wash.
    @Test func aRailItemUnderThePointerTakesTheHoverFill() throws {
        let look = Look.light, rail = Rail(look: look)
        rail.show(.workspaces)
        let sessions = try #require(rail.button(.sessions) as? RailButton), workspaces = try #require(rail.button(.workspaces) as? RailButton)
        #expect(rail.wash(.sessions)?.layer?.backgroundColor == NSColor.clear.cgColor)
        sessions.mouseEntered(with: try Self.pointer(.mouseEntered))
        workspaces.mouseEntered(with: try Self.pointer(.mouseEntered))
        #expect(rail.wash(.sessions)?.layer?.backgroundColor == NSColor(look.fillHover).cgColor, "the item under the pointer is not washed")
        #expect(rail.wash(.workspaces)?.layer?.backgroundColor == NSColor(Tint(look.chromeWash)).cgColor, "the chosen item lost its wash")
        sessions.mouseExited(with: try Self.pointer(.mouseExited))
        #expect(rail.wash(.sessions)?.layer?.backgroundColor == NSColor.clear.cgColor)
    }

    /// A New Session row under the pointer stands on the hover fill, as a list's row does.
    @Test func aNewSessionRowUnderThePointerStandsOnTheHoverFill() throws {
        let look = Look.light
        let row = NewSessionRow(.shell, name: "Shell", line: "", tile: .icon(.terminal), chosen: false, off: false, look: look, mono: try LabelFont(directory: LookTests.fonts), direction: .leftToRight)
        #expect(row.fill == nil)
        row.mouseEntered(with: try Self.pointer(.mouseEntered))
        #expect(row.fill == look.fillHover)
    }

    /// An agent's check under the pointer turns its edge to ink, as a bordered control's; disabled,
    /// it does not.
    @Test func anAgentsCheckUnderThePointerTurnsItsEdgeToInk() throws {
        let look = Look.light, check = AgentCheck("Claude Code", look: look)
        #expect(check.edge == look.separatorStrong)
        check.mouseEntered(with: try Self.pointer(.mouseEntered))
        #expect(check.edge == look.text)
        check.isEnabled = false
        #expect(check.edge == look.separatorStrong, "a disabled check answers the pointer")
    }
}
