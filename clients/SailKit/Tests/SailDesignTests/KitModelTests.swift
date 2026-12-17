#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import SailDesign
import Testing

/// The kit's behaviour that needs no window (DESIGN-SYSTEM.md sections 5 and 6): where a menu opens, how its keys walk it, how a
/// strip of tabs moves, and how a list row's state resolves to its look.
@Suite struct KitModelTests {
    static let window = CGRect(x: 0, y: 0, width: 1000, height: 700)
    static let box = CGSize(width: 220, height: 200)

    func place(_ trigger: CGRect, _ kind: MenuPlacement.Trigger, size: CGSize = box, rightToLeft: Bool = false) -> MenuPlacement {
        MenuPlacement(size: size, trigger: trigger, kind, window: Self.window, rightToLeft: rightToLeft)
    }

    @Test func aSidePanelMenuOpensBesideItsTriggerItsFirstRowLevelWithIt() {
        let opened = place(CGRect(x: 200, y: 100, width: 20, height: 20), .side)
        #expect(opened.frame == CGRect(x: 224, y: 96, width: 220, height: 200) && opened.corner == .topLeft)
    }

    /// A channel row's ⋯ halfway down a side panel in a short window: beside it, its first row level with it, growing down.
    @Test func aRowsMenuMidPanelHangsLevelWithItsRow() {
        let opened = MenuPlacement(size: CGSize(width: 200, height: 129), trigger: CGRect(x: 252, y: 138, width: 20, height: 20), .side, window: CGRect(x: 0, y: 0, width: 1024, height: 646))
        #expect(opened.frame == CGRect(x: 276, y: 134, width: 200, height: 129) && opened.corner == .topLeft)
    }

    @Test func withNoRoomBelowItGrowsUpFromTheTriggersBottom() {
        let opened = place(CGRect(x: 200, y: 600, width: 20, height: 20), .side)
        #expect(opened.frame == CGRect(x: 224, y: 424, width: 220, height: 200) && opened.corner == .bottomLeft)
    }

    @Test func withNoRoomBesideItGoesUnderThenOver() {
        let under = place(CGRect(x: 900, y: 100, width: 20, height: 20), .side)
        #expect(under.frame == CGRect(x: 772, y: 124, width: 220, height: 200) && under.corner == .topLeft, "leading edges aligned, then clamped 8 in")
        let over = place(CGRect(x: 700, y: 600, width: 20, height: 20), .side, size: CGSize(width: 400, height: 200))
        #expect(over.frame.maxY == 596 && over.corner == .bottomLeft)
    }

    @Test func rightToLeftASidePanelMenuOpensToTheLeft() {
        let opened = place(CGRect(x: 700, y: 100, width: 20, height: 20), .side, rightToLeft: true)
        #expect(opened.frame == CGRect(x: 476, y: 96, width: 220, height: 200) && opened.corner == .topRight)
    }

    @Test func aHeaderMenuHangsUnderItsButtonAlignedByRoom() {
        #expect(place(CGRect(x: 100, y: 10, width: 80, height: 28), .header).frame == CGRect(x: 100, y: 42, width: 220, height: 200))
        let trailing = place(CGRect(x: 900, y: 10, width: 80, height: 28), .header)
        #expect(trailing.frame == CGRect(x: 760, y: 42, width: 220, height: 200) && trailing.corner == .topRight)
        let over = place(CGRect(x: 100, y: 600, width: 80, height: 28), .header)
        #expect(over.frame == CGRect(x: 100, y: 396, width: 220, height: 200) && over.corner == .bottomLeft)
    }

    @Test func aRightClickOpensAtThePointerFlippingByRoom() {
        #expect(place(CGRect(x: 300, y: 300, width: 0, height: 0), .pointer).frame == CGRect(x: 300, y: 300, width: 220, height: 200))
        let flipped = place(CGRect(x: 900, y: 650, width: 0, height: 0), .pointer)
        #expect(flipped.frame == CGRect(x: 680, y: 450, width: 220, height: 200) && flipped.corner == .bottomRight)
    }

    @Test func aSubmenuOpensBesideItsParentElseOnTheOtherSide() {
        let parent = CGRect(x: 100, y: 100, width: 220, height: 300)
        #expect(place(CGRect(x: 104, y: 160, width: 212, height: 28), .submenu(parent: parent)).frame == CGRect(x: 324, y: 156, width: 220, height: 200))
        let wide = CGRect(x: 700, y: 100, width: 220, height: 300)
        let other = place(CGRect(x: 704, y: 160, width: 212, height: 28), .submenu(parent: wide))
        #expect(other.frame == CGRect(x: 476, y: 156, width: 220, height: 200) && other.corner == .topRight)
    }

    @Test func aPopUpHangsUnderItsButtonElseOver() {
        #expect(place(CGRect(x: 50, y: 50, width: 120, height: 28), .popUp).frame.minY == 82)
        #expect(place(CGRect(x: 50, y: 650, width: 120, height: 28), .popUp).frame.maxY == 646)
    }

    @Test func aBoxTallerThanTheWindowIsCutToItLessItsMargins() {
        let opened = place(CGRect(x: 100, y: 100, width: 20, height: 20), .side, size: CGSize(width: 220, height: 900))
        #expect(opened.frame == CGRect(x: 124, y: 8, width: 220, height: 684))
    }

    static let items: [MenuItem] = [
        .head("Thread"), .row(MenuChoice("new", "New thread", shortcut: "⌘N")), .row(MenuChoice("rename", "Rename")),
        .row(MenuChoice("archive", "Archive", offBecause: "Only an admin can archive it")), .separator,
        .row(MenuChoice("notify", "Notifications", submenu: [.row(MenuChoice("all", "All"))])), .row(MenuChoice("leave", "Leave channel", destructive: true)),
    ]

    @Test func openedByTheKeysTheValueInForceOrTheFirstRowIsHighlightedByThePointerNone() {
        #expect(MenuKeys(Self.items, byKeys: true).highlighted == "new" && MenuKeys(Self.items, byKeys: false).highlighted == nil)
        let valued: [MenuItem] = [.row(MenuChoice("light", "Light")), .row(MenuChoice("dark", "Dark", checked: true))]
        #expect(MenuKeys(valued, byKeys: true).highlighted == "dark")
    }

    @Test func upAndDownSkipDisabledRowsAndDoNotWrap() {
        var keys = MenuKeys(Self.items, byKeys: false)
        var walked: [String?] = []
        for key in [MenuKeys.Key.down, .down, .down, .down, .down, .up, .home, .up, .end] {
            _ = keys.press(key, at: 0)
            walked.append(keys.highlighted)
        }
        #expect(walked == ["new", "rename", "notify", "leave", "leave", "notify", "new", "new", "leave"])
        keys.point(at: "archive")
        #expect(keys.highlighted == nil, "a disabled row takes no highlight")
    }

    @Test func typedLettersJumpWithinASecondAndStartAgainAfterIt() {
        var keys = MenuKeys(Self.items, byKeys: false)
        _ = keys.press(.typed("n"), at: 10)
        #expect(keys.highlighted == "new")
        _ = keys.press(.typed("o"), at: 10.5)
        #expect(keys.highlighted == "notify")
        _ = keys.press(.typed("r"), at: 12)
        #expect(keys.highlighted == "rename")
    }

    @Test func returnChoosesOrOpensASubmenuAndEscapeAndLeftCloseOneLevel() {
        var keys = MenuKeys(Self.items, byKeys: true)
        #expect(keys.press(.choose, at: 0) == .choose(Self.items[1].choice!))
        _ = keys.press(.end, at: 0)
        _ = keys.press(.up, at: 0)
        #expect(keys.press(.forward, at: 0) == .openSubmenu(Self.items[5].choice!) && keys.press(.choose, at: 0) == .openSubmenu(Self.items[5].choice!))
        #expect(keys.press(.backward, at: 0) == .closeSubmenu && keys.press(.escape, at: 0) == .close)
        _ = keys.press(.home, at: 0)
        #expect(keys.press(.forward, at: 0) == MenuKeys.Effect.none, "→ on a row with no submenu does nothing")
    }

    @Test func pastTenRowsTypingFilters() {
        let many = (0 ..< 12).map { MenuItem.row(MenuChoice("r\($0)", "Row \($0)")) } + [.row(MenuChoice("zfs", "zfs pool"))]
        var keys = MenuKeys(many, byKeys: true)
        #expect(keys.filters && !MenuKeys(Self.items, byKeys: true).filters)
        for letter in "zf" {
            _ = keys.press(.typed(letter), at: 0)
        }
        #expect(keys.filter == "zf" && keys.items.compactMap(\.choice).map(\.id) == ["zfs"] && keys.highlighted == "zfs")
        _ = keys.press(.delete, at: 0)
        _ = keys.press(.delete, at: 0)
        #expect(keys.items == many)
        let tall: Double = 288, short: Double = 181
        #expect(MenuMeasure.height(many) == tall, "ten rows show, then it scrolls")
        #expect(MenuMeasure.height(Self.items) == short)
        #expect(MenuMeasure.textStart(icons: true) == 34 && MenuMeasure.textStart(icons: false) == 10)
    }

    @Test func tabsMoveAndChoosePastDisabledTabsMirroredRightToLeft() {
        let tabs = [(id: "open", enabled: true), (id: "snoozed", enabled: false), (id: "done", enabled: true)]
        #expect(TabsKeys.next(after: "open", forward: true, in: tabs) == "done")
        #expect(TabsKeys.next(after: "done", forward: true, in: tabs) == "done", "no wrap")
        #expect(TabsKeys.next(after: "done", forward: false, in: tabs) == "open")
        #expect(TabsKeys.next(after: "open", forward: true, rightToLeft: true, in: tabs) == "open" && TabsKeys.next(after: "open", forward: false, rightToLeft: true, in: tabs) == "done")
    }

    /// A tab's tooltip names the sibling views' key that reaches it from the chosen one, as Window ▸ Show Previous View and Show
    /// Next View step, round the ends: the one after names ⇧⌘], the one before ⇧⌘[, the next where two tabs make both reach it.
    @Test func aTabNamesTheSiblingKeyThatReachesIt() {
        #expect((0 ..< 3).map { TabsKeys.step(to: $0, from: 0, of: 3) } == [nil, .next, .previous])
        #expect((0 ..< 3).map { TabsKeys.step(to: $0, from: 2, of: 3) } == [.next, .previous, nil])
        #expect((0 ..< 2).map { TabsKeys.step(to: $0, from: 0, of: 2) } == [nil, .next])
        #expect((0 ..< 4).map { TabsKeys.step(to: $0, from: 0, of: 4) } == [nil, .next, nil, .previous])
        #expect(TabsKeys.step(to: 0, from: 0, of: 1) == nil)
    }

    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aRowsStateResolvesToTheTablesLook(_ name: String, _ look: Look) {
        let rest = RowLook(ListRowState(), look: look)
        #expect(rest.fill == nil && rest.title == look.textSecondary && rest.weight == .medium && rest.detail == look.textTertiary && !rest.actions && rest.opacity == 1)
        #expect(RowLook(ListRowState(emphasised: true), look: look).title == look.text && RowLook(ListRowState(emphasised: true), look: look).weight == .semibold)
        let hovered = RowLook(ListRowState(hovered: true), look: look)
        #expect(hovered.fill == look.fillHover && hovered.title == look.text && hovered.weight == .medium && hovered.actions)
        #expect(RowLook(ListRowState(hovered: true, pressed: true), look: look).fill == look.fillPressed)
        let selected = RowLook(ListRowState(selected: true), look: look)
        #expect(selected.fill == look.fillChosen && selected.title == look.text && selected.weight == .medium && selected.detail == look.textSecondary)
        #expect(RowLook(ListRowState(selected: true, windowActive: false), look: look).fill == look.fillHover)
        let off = RowLook(ListRowState(hovered: true, pressed: true, off: true), look: look)
        #expect(off.fill == nil && off.opacity == Look.dim && !off.actions && off.title == look.textSecondary)
        #expect(RowLook(ListRowState(dragged: true), look: look).opacity == Look.dim)
    }

    @Test func rowsChosenTogetherAreOneBlock() {
        let chosen = [false, true, true, true, false, true]
        #expect(chosen.indices.map { RowBlock.of($0, in: chosen) } == [.alone, .first, .middle, .last, .alone, .alone])
    }

    @Test func theKitsMeasuresAreTheSpecs() {
        #expect([ListRowMeasure.tileInset, ListRowMeasure.contentInset, ListRowMeasure.glyph, ListRowMeasure.glyphGap, ListRowMeasure.level] == [6, 6, 16, 8, 24])
        #expect([ListRowMeasure.oneLine, ListRowMeasure.twoLine, ListRowMeasure.mainOneLine, ListRowMeasure.mainInset, ListRowMeasure.dot] == [28, 52, 32, 20, 6])
        #expect([SectionMeasure.head, SectionMeasure.inset, SectionMeasure.chevron, SectionMeasure.slot, SectionMeasure.above, SectionMeasure.subHeadAbove, SectionMeasure.titleRow] == [28, 12, 10, 20, 8, 4, 44])
        #expect([TabsMeasure.between, TabsMeasure.margin, TabsMeasure.underline, TabsMeasure.panel, TabsMeasure.header] == [16, 8, 2, 32, 44])
        #expect([MenuMeasure.padding, MenuMeasure.least, MenuMeasure.most, MenuMeasure.row, MenuMeasure.head, MenuMeasure.divider] == [4, 200, 360, 28, 24, 9])
        #expect(Symbol.allCases.allSatisfy { !$0.rawValue.hasSuffix(".fill") }, "a symbol is an outline")
    }
}
