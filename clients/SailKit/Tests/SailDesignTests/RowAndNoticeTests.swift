#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import SailDesign
import SailVT
import Testing

/// Rows, tiles, banners, empty tiles and where a tooltip goes, as the component sheet draws them.
@Suite struct RowAndNoticeTests {
    /// On paper no row is filled at rest: chosen, it has the bar and its name at full weight; under
    /// the pointer, its name at full weight and its actions; the create row open has the bar; refused,
    /// nothing; under way, its progress line.
    /// The files tree's row, as the files mockup's third pass draws it: 24 pt, 6 pt in from both
    /// sides with 5 pt corners, its content 4 pt in and 12 pt further each level, 9 pt from its
    /// trailing end (its ⋯ under the bar's), the 2 x 14 bar.
    @Test func theTreeRowIsTheFilesMockups() {
        let tree = RowStyle.tree
        #expect([tree.height, tree.head, tree.margin, tree.leading, tree.trailing, tree.radius, tree.bar] == [24, 24, 6, 4, 9, 5, 14] && !tree.hairline)
        #expect(RowStyle.indent == 12)
    }

    @Test func eachRowStateIsTheSheets() {
        let rest = RowPaint(RowState())
        #expect(!rest.bar && !rest.strong && !rest.actions && rest.fill(.light) == nil)
        let hovered = RowPaint(RowState(hovered: true))
        #expect(!hovered.bar && hovered.strong && hovered.actions)
        for chosen in [RowPaint(RowState(chosen: true)), RowPaint(RowState(chosen: true, emphasized: true, hovered: true))] {
            #expect(chosen.bar && chosen.strong && chosen.actions, "the chosen row is not found by its bar and its weight")
        }
        #expect(RowPaint.naming.bar && !RowPaint.refused.bar && !RowPaint.refused.actions && RowPaint.creating.progress && RowPaint.creating.actions)
    }

    /// Only the row under the pointer is filled, with the hover fill (Mast's `--surface-hover`),
    /// chosen or not; at rest, chosen, or drawn by a paint of its own, none is.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func onlyTheRowUnderThePointerIsFilled(_ name: String, _ look: Look) {
        for state in [RowState(hovered: true), RowState(chosen: true, emphasized: true, hovered: true)] {
            #expect(RowPaint(state).fill(look) == look.fillHover, "\(name): \(state) is not filled")
        }
        for paint in [RowPaint(RowState()), RowPaint(RowState(chosen: true, emphasized: true)), .naming, .refused, .creating] {
            #expect(paint.fill(look) == nil, "\(name): \(paint) is filled")
        }
    }

    /// M1: the chosen row's bar says whether its list holds the keys, as macOS's selection does: in
    /// the accent while it does, in the quiet `barIdle` while it does not; the create row's bar is
    /// in the accent, its field holding the keys.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theBarSaysWhichListHoldsTheKeys(_ name: String, _ look: Look) {
        let keys = RowPaint(RowState(chosen: true, emphasized: true)), away = RowPaint(RowState(chosen: true))
        #expect(keys.bar && keys.keys && away.bar && !away.keys, "\(name): the bar does not tell the keys")
        #expect(keys.barInk(look) == Tint(look.accent) && away.barInk(look) == look.barIdle && look.barIdle.rgb != look.accent, "\(name): \(keys.barInk(look)), \(away.barInk(look))")
        #expect(RowPaint.naming.keys && RowPaint.naming.barInk(look) == Tint(look.accent))
    }

    @Test func theTwoRowStylesAreTheSheets() {
        let sidebar = RowStyle.sidebar, list = RowStyle.list
        #expect([sidebar.height, sidebar.margin, sidebar.leading, sidebar.radius, sidebar.bar] == [30, 6, 6, 5, 14])
        #expect(list.head == 34 && sidebar.head == 30 && Look.Tracking.eyebrow == 0.2)
        #expect(sidebar.trailing == 6 && RowStyle.disclosure == 12 && RowStyle.gap == 7)
        #expect([list.height, list.margin, list.leading, list.trailing, list.radius, list.bar] == [52, 0, 20, 12, 0, 24])
        #expect(list.hairline && !sidebar.hairline && RowStyle.barWidth == 2)
    }

    /// Every project's tile is the same outlined well (the owner, 19 Nov 2026): no fill, the strong
    /// hairline, the letter quiet; the chosen project's is outlined and lettered in full ink.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func everyTileIsTheSameOutlinedWell(_ name: String, _ look: Look) {
        let tile = TilePaint(look: look), chosen = TilePaint(look: look, chosen: true)
        #expect(tile.fill == nil && tile.ring == look.separatorStrong && tile.ink == look.textSecondary, "\(name)")
        #expect(chosen.fill == nil && chosen.ring == look.text && chosen.ink == look.text, "\(name): the chosen well")
        #expect([TilePaint.side, TilePaint.points, TilePaint.radius] == [20, 11, 4])
    }

    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func eachBannerToneIsTheSheets(_ name: String, _ look: Look) {
        let inks: [BannerTone: RGB] = [.info: look.info, .warning: look.warning, .error: look.error]
        for tone in BannerTone.allCases {
            let paint = BannerPaint(tone, look: look)
            let ink = inks[tone] ?? look.text.rgb
            #expect(paint.fill == look.surface.blended(toward: ink, by: 0.08) && paint.edge == Tint(ink, alpha: 0.35) && paint.mark == Tint(ink), "\(name) \(tone)")
        }
        #expect(BannerTone.allCases.map(\.icon) == [.info, .warning, .error])
        let quiet = BannerPaint(quiet: look)
        #expect(quiet.fill == look.surface && quiet.edge == look.separator && quiet.mark == look.textSecondary, "\(name): information is drawn quietly")
    }

    @Test func anEmptyTileIsDashedOnlyWhenSomethingIsMissing() {
        let look = Look.dark
        let empty = EmptyTilePaint(missing: false, look: look), missing = EmptyTilePaint(missing: true, look: look)
        #expect(!empty.dashed && empty.edge == look.separator && missing.dashed && missing.edge == look.separatorStrong)
        #expect(empty.grid == look.gridLine && empty.fill == Tint(look.surface) && EmptyTilePaint.size == 56 && EmptyTilePaint.grid == 8)
    }

    static let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    static let chip = CGSize(width: 120, height: 28)
    /// A window larger than the screen, so only the screen bounds the chip.
    static let wide = CGRect(x: -100, y: -100, width: 1200, height: 1000)

    @Test func aTooltipGoesUnderItsAnchorCentred() {
        let place = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 400, y: 500, width: 32, height: 32), window: Self.wide, screen: Self.screen, beside: false)
        #expect(place.side == .below && place.frame == CGRect(x: 356, y: 468, width: 120, height: 28) && place.arrow == 60)
    }

    @Test func aTooltipWithNoRoomBelowGoesAbove() {
        let place = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 400, y: 10, width: 32, height: 32), window: Self.wide, screen: Self.screen, beside: false)
        #expect(place.side == .above && place.frame.minY == 46)
    }

    /// Exactly enough room below the control is room: the chip goes below.
    @Test func exactlyEnoughRoomBelowIsRoom() {
        let place = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 400, y: 32, width: 32, height: 32), window: Self.wide, screen: Self.screen, beside: false)
        #expect(place.side == .below && place.frame.minY == 0)
    }

    /// At the screen's edge the chip is kept inside and its arrow still points at the anchor.
    @Test func aTooltipIsClampedToTheScreenItsArrowOnTheAnchor() {
        let place = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 975, y: 500, width: 24, height: 24), window: Self.wide, screen: Self.screen, beside: false)
        #expect(place.frame.maxX == 1000 && place.arrow == 107)
        let left = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 0, y: 500, width: 10, height: 24), window: Self.wide, screen: Self.screen, beside: false)
        #expect(left.frame.minX == 0 && left.arrow == TooltipPlacement.arrowInset)
    }

    /// The tooltip's look, value for value: the card on each look's own pop surface, its hairline,
    /// words and key in that look's inks; its timing.
    @Test func theTooltipIsItsStyle() {
        #expect([TooltipStyle.radius, TooltipStyle.top, TooltipStyle.bottom, TooltipStyle.horizontal, TooltipStyle.gap] == [8, 6, 7, 11, 4])
        #expect([TooltipStyle.words.points, TooltipStyle.key.points, TooltipStyle.hintGap, TooltipStyle.slant] == [13, 11, 10, 12])
        #expect(TooltipStyle.shadows == [TooltipStyle.Shadow(y: 1, blur: 2, alpha: 0.08), TooltipStyle.Shadow(y: 3, blur: 8, alpha: 0.10)])
        #expect([TooltipStyle.delay, TooltipStyle.warm, TooltipStyle.fade, TooltipStyle.rise] == [0.4, 1, 0.12, 2])
        for look in [Look.light, .dark] {
            #expect(TooltipStyle.ground(look) == Tint(look.surfacePop) && TooltipStyle.edge(look) == look.separator)
            #expect(TooltipStyle.ink(look) == look.text && TooltipStyle.keyInk(look) == look.textTertiary)
        }
    }

    @Test func aFoldedTilesTooltipGoesBesideIt() {
        let place = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 70, y: 600, width: 32, height: 32), window: Self.wide, screen: Self.screen, beside: true)
        #expect(place.side == .right && place.frame == CGRect(x: 106, y: 602, width: 120, height: 28) && place.arrow == 14)
    }

    /// Right to left a rail item's chip goes to its left, the arrow on the chip's right edge.
    @Test func aBesideTooltipGoesLeftRightToLeft() {
        let place = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 900, y: 600, width: 32, height: 32), window: Self.wide, screen: Self.screen, beside: true, rightToLeft: true)
        #expect(place.side == .left && place.frame == CGRect(x: 776, y: 602, width: 120, height: 28) && place.arrow == 14)
    }

    /// Beside its anchor the chip still stays on the screen, across and up, its arrow on the anchor.
    @Test func aBesideTooltipIsClampedToTheScreen() {
        let across = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 950, y: 400, width: 32, height: 32), window: Self.wide, screen: Self.screen, beside: true)
        #expect(across.frame.maxX == 1000 && across.frame.minY == 402)
        let up = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 70, y: 785, width: 20, height: 20), window: Self.wide, screen: Self.screen, beside: true)
        #expect(up.frame.maxY == 800 && up.frame.minX == 94 && up.arrow == 23)
        let down = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 70, y: -10, width: 20, height: 20), window: Self.wide, screen: Self.screen, beside: true)
        #expect(down.frame.minY == 0 && down.arrow == TooltipPlacement.arrowInset / 2)
    }

    /// The chip stays 10 pt inside its window, as the design keeps it, before the screen's edge.
    @Test func aTooltipStaysTenPointsInsideItsWindow() {
        let window = CGRect(x: 100, y: 100, width: 600, height: 500)
        let place = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 640, y: 400, width: 24, height: 24), window: window, screen: Self.screen, beside: false)
        #expect(place.frame.maxX == 690 && place.arrow == 82)
        let left = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 104, y: 400, width: 24, height: 24), window: window, screen: Self.screen, beside: false)
        #expect(left.frame.minX == 110 && left.arrow == TooltipPlacement.arrowInset)
        #expect(TooltipPlacement.windowInset == 10)
    }
}
