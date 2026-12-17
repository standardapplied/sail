import AppKit
@testable import SailControls
import SailDesign
import SailLook
import SwiftUI
import Testing

/// A row's folder gives way to its title (DESIGN-SYSTEM.md section 6, ListRow), as VoiceOver finds them in a window never ordered
/// in: the title whole while it fits alone, the folder cut from its head a part at a time to what room is left; a title too long
/// even alone is cut, the folder dropped whole. The application's assistive flag is set and put back, so it runs alone.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct RowPathTests {
    static let width = 240.0

    /// The words VoiceOver finds in the row, each with its width.
    static func texts(_ title: String, _ path: String) -> [(words: String, width: Double)] {
        walked(Kit.ListRow(title, glyph: .mark(.line(.terminal), said: nil), accessory: .path(path))).texts
    }

    /// What VoiceOver finds in `row`: what it calls the row, and its words, each with its width.
    static func walked(_ row: Kit.ListRow) -> (said: String?, texts: [(words: String, width: Double)]) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: row.frame(width: Self.width).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        NSApp.accessibilitySetValue(true, forAttribute: SectionHeadMenuTests.assistive)
        defer { NSApp.accessibilitySetValue(false, forAttribute: SectionHeadMenuTests.assistive) }
        window.layoutIfNeeded()
        window.displayIfNeeded()
        var found: [(String, Double)] = []
        var said: String?
        func walk(_ node: AnyObject, _ depth: Int) {
            guard depth < 64 else { return }
            // The row is a button on some systems and a plain element on others: what it is called is its label either way.
            if said == nil, let role = node.accessibilityRole?(), role != .staticText, role != .window, let label = node.accessibilityLabel?(), !label.isEmpty { said = label }
            if node.accessibilityRole?() == .staticText, let words = node.perform(#selector(NSAccessibilityProtocol.accessibilityValue))?.takeUnretainedValue() as? String {
                found.append((words, Double(node.accessibilityFrame?().width ?? 0)))
            }
            for child in node.accessibilityChildren?() ?? [] {
                walk(child as AnyObject, depth + 1)
            }
        }
        walk(window, 0)
        return (said, found)
    }

    static func natural(_ words: String) -> Double {
        Double((words as NSString).size(withAttributes: [.font: NSFont.interface(.label)]).width)
    }

    /// A row's mark is said after its title, unless the title says it already; a mark saying nothing adds nothing.
    @Test func aMarkIsSaidAfterTheTitle() {
        #expect(Self.walked(Kit.ListRow("Home", glyph: .mark(.line(.claudeCode), said: "Claude Code"))).said == "Home, Claude Code")
        #expect(Self.walked(Kit.ListRow("Claude Code", glyph: .mark(.line(.claudeCode), said: "Claude Code"))).said == "Claude Code")
        #expect(Self.walked(Kit.ListRow("Home", glyph: .mark(.line(.terminal), said: nil))).said == "Home")
    }

    @Test func aFolderGivesWayToTheTitleFromItsHead() throws {
        let path = "/private/tmp/sail-split/deep/er/still"
        #expect(Self.texts("deep", "~/Projects/sail").map(\.words) == ["deep", "~/Projects/sail"], "a folder with room was cut")
        let title = "sail-website redesign"
        let long = Self.texts(title, path)
        try #require(long.count == 2, "\(long)")
        #expect(long[0].words == title && long[0].width >= Self.natural(title) - 1, "the title was cut: \(long)")
        #expect(PathCut.ways(path).dropFirst().contains(long[1].words), "the folder was not cut from its head a part at a time: \(long)")
        let alone = String(repeating: "A title too long ", count: 4)
        let cut = Self.texts(alone, path)
        #expect(cut.count == 1 && cut.first.map { $0.words == alone && $0.width < Self.natural(alone) } == true, "the folder was not dropped whole: \(cut)")
    }
}
