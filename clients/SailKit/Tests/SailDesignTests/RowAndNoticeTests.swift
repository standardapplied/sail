#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import SailDesign
import SailVT
import Testing

/// Rows, tiles, banners, empty tiles and where a tooltip goes, as the component sheet draws them.
@Suite struct RowAndNoticeTests {
    /// The files tree's row, as the files mockup's third pass draws it: 24 pt, 6 pt in from both
    /// sides in a control's corners, its content 4 pt in and 12 pt further each level, 9 pt from its
    /// trailing end (its ⋯ under the bar's).
    @Test func theTreeRowIsTheFilesMockups() {
        let tree = RowStyle.tree
        #expect([tree.height, tree.head, tree.margin, tree.leading, tree.trailing, tree.radius] == [24, 24, 6, 4, 10, 7] && !tree.hairline)
        #expect(RowStyle.indent == 12)
    }

    /// No row is filled at rest: chosen, it is on the chosen tile with its name at full weight;
    /// under the pointer, its name at full weight and its actions; a still row (the create row open
    /// for a name, refused or not), nothing; under way, its progress line.
    @Test func eachRowStateIsTheSheets() {
        let rest = RowPaint(RowState())
        #expect(!rest.chosen && !rest.strong && !rest.actions && rest.fill(.light) == nil)
        let hovered = RowPaint(RowState(hovered: true))
        #expect(!hovered.chosen && hovered.strong && hovered.actions)
        for chosen in [RowPaint(RowState(chosen: true)), RowPaint(RowState(chosen: true, hovered: true))] {
            #expect(chosen.chosen && chosen.strong && chosen.actions, "the chosen row is not found by its tile and its weight")
        }
        #expect(!RowPaint.still.chosen && !RowPaint.still.strong && !RowPaint.still.actions && RowPaint.creating.progress && RowPaint.creating.actions)
    }

    /// A chosen row is on the chosen tile, under the pointer or not; one under the pointer alone on
    /// the hover fill (Mast's `--surface-hover`); at rest, still or under way, none is filled.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aChosenRowIsOnTheTileAndAHoveredOneOnTheHoverFill(_ name: String, _ look: Look) {
        #expect(RowPaint(RowState(hovered: true)).fill(look) == look.fillHover, "\(name): the row under the pointer is not on the hover fill")
        for paint in [RowPaint(RowState(chosen: true)), RowPaint(RowState(chosen: true, hovered: true))] {
            #expect(paint.fill(look) == look.fillChosen, "\(name): \(paint) is not on the chosen tile")
        }
        for paint in [RowPaint(RowState()), .still, .creating] {
            #expect(paint.fill(look) == nil, "\(name): \(paint) is filled")
        }
    }

    /// A row's fill made solid on the surface is the colour the row shows there, opaque: the hover
    /// fill's 4.5 % and the chosen tile's 7.5 % of ink laid on the surface in light, 5 % and 9 % in
    /// dark; at rest, the surface.
    @Test(arguments: [("light", Look.light, RGB(0xF4F4F5), RGB(0xEDEDEE)), ("dark", Look.dark, RGB(0x202529), RGB(0x292D31))])
    func aRowsFillMadeSolidIsWhatItShowsOnItsGround(_ name: String, _ look: Look, _ hover: RGB, _ chosen: RGB) {
        #expect(RowPaint(RowState(hovered: true)).solid(look, on: look.surface) == hover, "\(name): hover")
        #expect(RowPaint(RowState(chosen: true, hovered: true)).solid(look, on: look.surface) == chosen, "\(name): chosen")
        #expect(RowPaint(RowState()).solid(look, on: look.surface) == look.surface, "\(name): rest")
    }

    @Test func theTwoRowStylesAreTheSheets() {
        let sidebar = RowStyle.sidebar, list = RowStyle.list
        #expect([sidebar.height, sidebar.margin, sidebar.leading, sidebar.radius] == [28, 6, 6, 7])
        #expect(list.head == 34 && sidebar.head == 28)
        #expect(sidebar.trailing == 6 && RowStyle.disclosure == 12 && RowStyle.gap == 8 && RowStyle.actionGap == 4)
        #expect([list.height, list.margin, list.leading, list.trailing, list.radius] == [52, 0, 20, 12, 0])
        #expect(list.hairline && !sidebar.hairline)
    }

    /// Every project's tile is the same outlined well (the owner, 19 Nov 2026): no fill, the strong
    /// hairline, the letter quiet; the chosen project's is outlined and lettered in full ink.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func everyTileIsTheSameOutlinedWell(_ name: String, _ look: Look) {
        let tile = TilePaint(look: look), chosen = TilePaint(look: look, chosen: true)
        #expect(tile.fill == nil && tile.ring == look.separatorStrong && tile.ink == look.textSecondary, "\(name)")
        #expect(chosen.fill == nil && chosen.ring == look.text && chosen.ink == look.text, "\(name): the chosen well")
        #expect([TilePaint.side, TilePaint.large, TilePaint.radius] == [20, 28, 7] && TilePaint.letter == TextStyle.code.weighted(.semibold))
    }

    /// Every banner is the neutral well under the line, never a tint (F5F6F6 in light, 1E2327 in
    /// dark): information and a warning say themselves by their glyph and words in ink; an error by
    /// its glyph and title in the danger colour, and nothing else of it.
    @Test(arguments: [("light", Look.light, RGB(0xF5F6F6)), ("dark", Look.dark, RGB(0x1E2327))])
    func eachBannerToneIsTheSheets(_ name: String, _ look: Look, _ well: RGB) {
        for tone in BannerTone.allCases {
            let paint = BannerPaint(tone, look: look), error = tone == .error
            #expect(paint.fill == well && paint.edge == look.separator, "\(name) \(tone)")
            #expect(paint.mark == (error ? Tint(look.error) : look.textSecondary) && paint.title == (error ? Tint(look.error) : look.text), "\(name) \(tone)")
        }
        #expect(BannerTone.allCases.map(\.icon) == [.info, .warning, .error])
        let quiet = BannerPaint(quiet: look)
        #expect(quiet.fill == look.surface && quiet.edge == look.separator && quiet.mark == look.textSecondary && quiet.title == look.text, "\(name): information is drawn quietly")
    }

    @Test func anEmptyTileIsDashedOnlyWhenSomethingIsMissing() {
        let look = Look.dark
        let empty = EmptyTilePaint(missing: false, look: look), missing = EmptyTilePaint(missing: true, look: look)
        #expect(!empty.dashed && empty.edge == look.separator && missing.dashed && missing.edge == look.separatorDashed)
        #expect(empty.grid == look.gridLine && empty.fill == Tint(look.surface) && EmptyTilePaint.size == 56 && EmptyTilePaint.grid == 8)
    }

    static let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    static let chip = CGSize(width: 120, height: 28)
    /// A window larger than the screen, so only the screen bounds the chip.
    static let wide = CGRect(x: -100, y: -100, width: 1200, height: 1000)

    @Test func aTooltipGoesUnderItsAnchorCentred() {
        let place = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 400, y: 500, width: 32, height: 32), window: Self.wide, screen: Self.screen, beside: false)
        #expect(place.side == .below && place.frame == CGRect(x: 356, y: 466, width: 120, height: 28))
    }

    @Test func aTooltipWithNoRoomBelowGoesAbove() {
        let place = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 400, y: 10, width: 32, height: 32), window: Self.wide, screen: Self.screen, beside: false)
        #expect(place.side == .above && place.frame.minY == 48)
    }

    /// Exactly enough room below the control is room: the chip goes below.
    @Test func exactlyEnoughRoomBelowIsRoom() {
        let place = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 400, y: 34, width: 32, height: 32), window: Self.wide, screen: Self.screen, beside: false)
        #expect(place.side == .below && place.frame.minY == 0)
    }

    /// At the screen's edge the chip is kept inside.
    @Test func aTooltipIsClampedToTheScreen() {
        let place = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 975, y: 500, width: 24, height: 24), window: Self.wide, screen: Self.screen, beside: false)
        #expect(place.frame.maxX == 1000)
        let left = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 0, y: 500, width: 10, height: 24), window: Self.wide, screen: Self.screen, beside: false)
        #expect(left.frame.minX == 0)
    }

    /// A chip too tall for the room above and below its control stays inside the screen, over it.
    @Test func aChipTooTallForEitherSideStaysOnTheScreen() {
        let place = TooltipPlacement(chip: CGSize(width: 900, height: 700), anchor: CGRect(x: 400, y: 300, width: 32, height: 32), window: Self.wide, screen: Self.screen, beside: false)
        #expect(place.side == .above && place.frame == CGRect(x: 0, y: 100, width: 900, height: 700))
    }

    /// The tooltip's look, value for value (DESIGN-SYSTEM.md section 5, Tooltip): the card turned over to ink, 24 pt tall with
    /// 3 over and under its `small` words and 8 beside, its key 8 after them in `key` at 60% of its ink, 280 at most, 6 from its
    /// control; its shadow and its timing are the scales' (`TokenTests`).
    @Test func theTooltipIsItsStyle() {
        #expect([TooltipStyle.radius, TooltipStyle.vertical, TooltipStyle.horizontal, TooltipStyle.gap, TooltipStyle.height, TooltipStyle.widest] == [7, 3, 8, 6, 24, 280])
        #expect(TooltipStyle.words == .small && TooltipStyle.key == .key && TooltipStyle.hintGap == 8)
        #expect(TooltipStyle.rise == 2)
        for look in [Look.light, .dark] {
            #expect(TooltipStyle.ground(look) == Tint(look.inverse))
            #expect(TooltipStyle.ink(look) == Tint(look.onInverse) && TooltipStyle.keyInk(look) == Tint(look.onInverse, alpha: 0.6))
        }
    }

    /// The toast's measures, value for value, as the mock draws it.
    @Test func theToastIsItsMeasures() {
        #expect([ToastMeasure.width, ToastMeasure.inset, ToastMeasure.between, ToastMeasure.beside, ToastMeasure.over, ToastMeasure.gap] == [340, 16, 8, 12, 10, 10])
        #expect(ToastMeasure.most == 3 && ToastMeasure.rows == 4 && ToastMeasure.words == .label && ToastMeasure.detail == .small && ToastMeasure.rise == 8)
    }

    @Test func aFoldedTilesTooltipGoesBesideIt() {
        let place = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 70, y: 600, width: 32, height: 32), window: Self.wide, screen: Self.screen, beside: true)
        #expect(place.side == .right && place.frame == CGRect(x: 108, y: 602, width: 120, height: 28))
    }

    /// Right to left a rail item's chip goes to its left.
    @Test func aBesideTooltipGoesLeftRightToLeft() {
        let place = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 900, y: 600, width: 32, height: 32), window: Self.wide, screen: Self.screen, beside: true, rightToLeft: true)
        #expect(place.side == .left && place.frame == CGRect(x: 774, y: 602, width: 120, height: 28))
    }

    /// Beside its anchor the chip still stays on the screen, across and up.
    @Test func aBesideTooltipIsClampedToTheScreen() {
        let across = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 950, y: 400, width: 32, height: 32), window: Self.wide, screen: Self.screen, beside: true)
        #expect(across.frame.maxX == 1000 && across.frame.minY == 402)
        let up = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 70, y: 785, width: 20, height: 20), window: Self.wide, screen: Self.screen, beside: true)
        #expect(up.frame.maxY == 800 && up.frame.minX == 96)
        let down = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 70, y: -10, width: 20, height: 20), window: Self.wide, screen: Self.screen, beside: true)
        #expect(down.frame.minY == 0)
    }

    /// The chip stays 8 pt inside its window, as the design keeps it, before the screen's edge.
    @Test func aTooltipStaysEightPointsInsideItsWindow() {
        let window = CGRect(x: 100, y: 100, width: 600, height: 500)
        let place = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 640, y: 400, width: 24, height: 24), window: window, screen: Self.screen, beside: false)
        #expect(place.frame.maxX == 692)
        let left = TooltipPlacement(chip: Self.chip, anchor: CGRect(x: 104, y: 400, width: 24, height: 24), window: window, screen: Self.screen, beside: false)
        #expect(left.frame.minX == 108)
        #expect(TooltipPlacement.windowInset == 8)
    }

    /// The conversation's own paints are the tokens, never a tint: a card that needs the person
    /// on the strong line with no ring round it, a failed card the well under the line, a card's
    /// foot and a harness's chip the well, a link's underline `line-3`.
    @Test(arguments: [Look.light, .dark])
    func theConversationsPaintsAreTheTokens(_ look: Look) {
        #expect(ConversationPaint.needsEdge(look) == look.separatorStrong && ConversationPaint.needsRing(look).alpha == 0)
        #expect(ConversationPaint.failedFill(look) == look.fillWell && ConversationPaint.failedEdge(look) == look.separator && ConversationPaint.foot(look) == look.fillWell)
        #expect(ConversationPaint.chipFill(look) == look.fillWell && ConversationPaint.chipEdge(look) == look.separator && ConversationPaint.linkUnderline(look) == look.separatorDashed)
    }

    /// The one state mark's table (clients/DESIGN.md, Marks): 8 pt, 2 pt corners, a hairline when
    /// hollow; needs you is the ink in a 3 pt ring of the selection's tint, new is the ink hollow.
    @Test(arguments: [Look.light, .dark])
    func theStateMarkIsOneShape(_ look: Look) {
        #expect([StateMarkPaint.side, StateMarkPaint.radius, StateMarkPaint.line, StateMarkPaint.ringReach] == [8, 2, 1, 3])
        let needs = StateMarkPaint.needsYou(look), new = StateMarkPaint.new(look)
        #expect(needs == StateMarkPaint(ink: look.text, ring: look.textSelection) && !needs.hollow && needs.room == 14)
        #expect(new == StateMarkPaint(ink: look.text, hollow: true) && new.ring == nil && new.room == 8)
        #expect(StateMarkPaint.failed(look).ink == Tint(look.error) && StateMarkPaint.ended(look).ink == look.separatorStrong && StateMarkPaint.unsaved(look).ink == look.text)
        #expect([StateMarkPaint.failed(look), .ended(look), .unsaved(look)].allSatisfy { !$0.hollow && $0.ring == nil })
        for state in RunState.allCases {
            let paint = RunPaint(state, look: look)
            #expect(StateMarkPaint(state, look: look) == StateMarkPaint(ink: paint.square, hollow: paint.hollow), "\(state)")
        }
    }
}
