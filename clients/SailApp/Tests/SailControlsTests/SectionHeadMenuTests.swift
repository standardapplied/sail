import AppKit
@testable import SailControls
import SailDesign
import SailLook
import SwiftUI
import Testing

/// A side panel section head's action that carries a menu (This Mac's `+`), as VoiceOver reaches it in a window never ordered in:
/// the head is one header saying its title alone, its action one of the head's named as a menu, which opens the kit's own menu
/// beside the action's slot at the head's trailing end, its rows as given, a choice told and the menu gone. The application's
/// assistive flag is set and put back, so it runs alone.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct SectionHeadMenuTests {
    static let assistive = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    static let width = 240.0

    static func find(_ id: String, in node: AnyObject, depth: Int = 0) -> AnyObject? {
        guard depth < 64 else { return nil }
        if node.accessibilityIdentifier?() == id { return node }
        for child in node.accessibilityChildren?() ?? [] {
            if let found = find(id, in: child as AnyObject, depth: depth + 1) { return found }
        }
        return nil
    }

    @Test func aHeadsMenuActionOpensTheKitsMenuBesideItsSlot() async throws {
        var chosen: [String] = []
        let items: [MenuItem] = [.row(MenuChoice("plain", "New terminal", shortcut: "⌘T")), .row(MenuChoice("folder", "New terminal in folder…"))]
        let section = Kit.Section("This Mac", action: .menu(.symbol(.plus), tip: "New terminal", items: items) { chosen.append($0) }, folded: .constant(false), identifier: "head") {
            Kit.ListRow("Home", glyph: .none)
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: section.frame(width: Self.width).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        window.contentView = host
        NSApp.accessibilitySetValue(true, forAttribute: Self.assistive)
        defer { NSApp.accessibilitySetValue(false, forAttribute: Self.assistive) }
        window.layoutIfNeeded()
        window.displayIfNeeded()
        let head = try #require(Self.find("head", in: window))
        #expect(head.accessibilityLabel?() == "This Mac", "the head says \(head.accessibilityLabel?() ?? "nothing"): its action's words joined it")
        let actions = head.accessibilityCustomActions?() ?? []
        #expect(actions.map(\.name) == [KitWords.menu("New terminal")] && KitWords.menu("New terminal") == "New terminal menu")
        let open = try #require(actions.first)
        #expect(open.handler?() == true)
        try #require(await waitUntil { MenuPresenter.shown?.isOpen == true }, "the head's action opened no menu")
        let menu = try #require(MenuPresenter.shown)
        #expect(menu.items == items)
        let placed = try #require(menu.placed)
        let slotEnd = Self.width - (SectionMeasure.inset - Look.Space.xs)
        #expect(placed.minX >= slotEnd && placed.minX <= slotEnd + MenuMeasure.gap + 1, "the menu stands at \(placed), not beside the slot ending at \(slotEnd)")
        #expect(placed.minY < SectionMeasure.head, "the menu stands at \(placed), not level with the head")
        menu.pick("folder")
        #expect(chosen == ["folder"])
        #expect(await waitUntil { MenuPresenter.shown == nil }, "the menu stayed after its choice")
    }

    private func waitUntil(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
