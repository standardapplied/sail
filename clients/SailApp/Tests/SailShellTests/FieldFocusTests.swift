import AppKit
@testable import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailVT
import SailWorkbench
import Testing

/// Every field shows it holds the keys by one thin accent edge inside its box and nothing outside
/// it, no halo; read from the real fields' pixels at 1x and 2x in both looks: the files panel's
/// name box, a tab's rename, the welcome's sign-in field and the key field the New Session panel
/// asks for.
@MainActor @Suite(.serialized) struct FieldFocusTests {
    init() {
        ExitWatch.install()
    }

    /// The pixel `point` points from the top left of `view` drawn at `scale` on nothing, and its
    /// alpha.
    static func pixel(_ view: NSView, at point: NSPoint, scale: Double) throws -> (rgb: RGB, alpha: Double) {
        let colour = try ChatPaneTests.drawn(view, scale: scale).colorAt(x: Int(Double(point.x) * scale), y: Int(Double(point.y) * scale))
        return (try #require(FilePaneTests.rgb(colour)), Double(colour?.alphaComponent ?? 0))
    }

    /// `field`, in its key window: with the keys, its box's top and bottom edges at the middle, at
    /// 1x and 2x: the accent, the bottom as whole as the top, the fill 1.5 pt inside and inside its
    /// editor past the text, and nothing drawn 1.5 pt outside the box on any side; the keys gone,
    /// the resting edge again.
    static func expectAccentFocus(_ field: SailTextField, look: Look, _ scene: String) throws {
        let window = try #require(field.window)
        #expect(window.isKeyWindow, "\(scene): not in a key window")
        let box = field.box, ground = field.paint.fill.rgb
        let top = NSPoint(x: box.midX, y: box.minY + 0.25), bottom = NSPoint(x: box.midX, y: box.maxY - 0.25), inside = NSPoint(x: box.midX, y: box.minY + 1.5)
        let text = field.field.frame, past = NSPoint(x: text.maxX - 2, y: text.midY)
        let outside = [NSPoint(x: box.midX, y: box.minY - 1.5), NSPoint(x: box.midX, y: box.maxY + 1.5), NSPoint(x: box.minX - 1.5, y: box.midY), NSPoint(x: box.maxX + 1.5, y: box.midY)]
        _ = window.makeFirstResponder(nil)
        let rest = try pixel(field, at: top, scale: 2).rgb
        let editing = window.makeFirstResponder(field.field)
        #expect(editing && field.field.currentEditor() != nil, "\(scene): the field did not take the keys")
        for scale in [1.0, 2.0] {
            let edge = try pixel(field, at: top, scale: scale).rgb, foot = try pixel(field, at: bottom, scale: scale).rgb
            #expect(JoinedTabTests.near(edge, look.accent) && JoinedTabTests.near(foot, look.accent), "\(scene) at \(scale)x: the focused edge is \(edge) on top and \(foot) at the bottom, not the accent \(look.accent)")
            #expect(JoinedTabTests.near(try pixel(field, at: inside, scale: scale).rgb, ground), "\(scene) at \(scale)x: 1.5 pt inside the edge is not the fill: the edge is not 1 pt")
            let within = try pixel(field, at: past, scale: scale).rgb
            #expect(JoinedTabTests.near(within, ground), "\(scene) at \(scale)x: inside the editor is \(within), not the fill \(ground): the editor draws a ground of its own")
            for point in outside {
                let found = try pixel(field, at: point, scale: scale)
                #expect(found.alpha < 0.05, "\(scene) at \(scale)x: \(found) is drawn 1.5 pt outside the box at \(point): a halo")
            }
        }
        _ = window.makeFirstResponder(nil)
        #expect(try pixel(field, at: top, scale: 2).rgb == rest && !JoinedTabTests.near(rest, look.accent), "\(scene): the edge kept the accent after the keys went")
    }

    /// The files panel's name box (New File, New Folder, Rename), both directions.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theNameBoxInFocusIsTheAccent(_ name: String, _ look: Look) throws {
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let row = NameRow(name: "notes.md", voice: "New name", depth: 1, direction: direction, look: look, mono: try LabelFont(directory: LookTests.fonts))
            let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 40), styleMask: [.titled], backing: .buffered, defer: false)
            row.frame = NSRect(x: 0, y: 0, width: 260, height: row.height(in: 260))
            window.contentView = row
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            row.layoutSubtreeIfNeeded()
            try Self.expectAccentFocus(row.field, look: look, "\(name) name box\(direction == .rightToLeft ? " right to left" : "")")
        }
    }

    /// The welcome's sign-in field, the address.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theSignInFieldInFocusIsTheAccent(_ name: String, _ look: Look) throws {
        let (welcome, window) = try WelcomeViewTests.shown(RecordedServer([]), look: look)
        defer { window.orderOut(nil) }
        try Self.expectAccentFocus(welcome.addressField, look: look, "\(name) sign-in field")
    }

    /// The key field the New Session panel's sign-in asks for, its sheet's content in a key window
    /// as the sheet is when shown.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theNewSessionKeyFieldInFocusIsTheAccent(_ name: String, _ look: Look) throws {
        let sheet = try LoginSheetTests.sheet(try LoginSheetTests.model(), look: look)
        let content = try #require(sheet.contentView)
        sheet.orderOut(nil)
        let window = KeyWindow(contentRect: NSRect(origin: .zero, size: content.frame.size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = content
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        content.layoutSubtreeIfNeeded()
        try Self.expectAccentFocus(sheet.field, look: look, "\(name) New Session key field")
    }

    /// A tab's rename: the pill's 1 pt edge, on its left side's middle, at 1x and 2x: the accent,
    /// as every field with the keys, with the surface 1.5 pt inside it.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aTabsRenameInFocusIsTheAccent(_ name: String, _ look: Look) throws {
        let shell = try WorkbenchLookTests.shell(look)
        shell.select(.sessions)
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let strip = shell.thisMac.strip
        strip.show(WorkbenchLookTests.items(), selected: TabID(1))
        strip.layoutSubtreeIfNeeded()
        let tab = try #require(strip.tabs.first)
        tab.rename()
        #expect(tab.field?.currentEditor() != nil, "\(name): the rename did not take the keys")
        let ground = look.surface, pill = tab.pill.frame, middle = Double(tab.bounds.height) / 2
        for scale in [1.0, 2.0] {
            let drawn = try JoinedTabTests.drawn(tab, scale: scale)
            let edge = drawn.at(TabButton.foot + Double(pill.minX) + 0.25, middle), inside = drawn.at(TabButton.foot + Double(pill.minX) + 1.5, middle)
            #expect(JoinedTabTests.near(edge, look.accent), "\(name) at \(scale)x: the rename's edge \(edge) is not the accent \(look.accent)")
            #expect(JoinedTabTests.near(inside, ground), "\(name) at \(scale)x: 1.5 pt inside the rename's edge is \(inside), not the surface: the edge is not 1 pt")
        }
    }
}
