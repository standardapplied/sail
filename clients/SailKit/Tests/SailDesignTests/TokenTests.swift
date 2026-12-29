import Foundation
import SailDesign
import SailVT
import Testing

/// The look's tokens are the design's table (`sail-plan/DESIGN-SYSTEM.md`, section 3), value for
/// value, in both looks and under Increase Contrast; every text pair a control draws is AA (4.5:1),
/// and every line that must be seen, the focus ring among them, 3:1.
@Suite struct TokenTests {
    static func hex(_ rgb: RGB) -> String {
        String(format: "%02X%02X%02X", rgb.red, rgb.green, rgb.blue)
    }

    static func said(_ tint: Tint) -> String {
        tint.alpha == 1 ? hex(tint.rgb) : hex(tint.rgb) + String(format: "@%.3f", tint.alpha)
    }

    static func table(_ look: Look) -> [String: String] {
        [
            "chrome": hex(look.chrome), "panel": hex(look.panel), "surface": hex(look.surface), "surfacePop": hex(look.surfacePop), "field": said(look.field),
            "canvas": hex(look.canvas), "terminal": hex(look.terminal),
            "text": said(look.text), "textSecondary": said(look.textSecondary), "textTertiary": said(look.textTertiary),
            "separator": said(look.separator), "separatorStrong": said(look.separatorStrong), "separatorDashed": said(look.separatorDashed),
            "gridLine": said(look.gridLine), "fillPressed": said(look.fillPressed), "fillChosen": said(look.fillChosen), "fillHover": said(look.fillHover),
            "fillWell": said(look.fillWell), "fillWellStrong": said(look.fillWellStrong), "focus": said(look.focus), "focusSoft": said(look.focusSoft),
            "textSelection": said(look.textSelection), "textSelectionQuiet": said(look.textSelectionQuiet),
            "accent": hex(look.accent), "onAccent": hex(look.onAccent),
            "error": hex(look.error), "errorHover": hex(look.errorHover), "errorPressed": hex(look.errorPressed), "onError": hex(look.onError), "errorSoft": said(look.errorSoft),
            "inverse": hex(look.inverse), "onInverse": hex(look.onInverse),
            "ink": hex(look.ink), "diffAdd": said(look.diffAdd), "diffDel": said(look.diffDel),
        ]
    }

    /// DESIGN-SYSTEM.md section 3.1, the new column, light.
    static let light: [String: String] = [
        "chrome": "EAEDEF", "panel": "F8FAFC", "surface": "FFFFFF", "surfacePop": "FFFFFF", "field": "FFFFFF", "canvas": "FFFFFF", "terminal": "FFFFFF",
        "text": "0E1217", "textSecondary": "4E5359", "textTertiary": "62676C",
        "separator": "0E1217@0.090", "separatorStrong": "0E1217@0.150", "separatorDashed": "0E1217@0.300", "gridLine": "0E1217@0.090",
        "fillPressed": "0E1217@0.130", "fillChosen": "0E1217@0.075", "fillHover": "0E1217@0.045", "fillWell": "0E1217@0.040", "fillWellStrong": "0E1217@0.080",
        "focus": "0E1217", "focusSoft": "0E1217@0.200", "textSelection": "0E1217@0.150", "textSelectionQuiet": "0E1217@0.075",
        "accent": "D73626", "onAccent": "FFFFFF",
        "error": "B21F41", "errorHover": "A11738", "errorPressed": "900D30", "onError": "FFFFFF", "errorSoft": "B21F41@0.200",
        "inverse": "0E1217", "onInverse": "F6F1E9",
        "ink": "0E1217", "diffAdd": "0A7E3A@0.100", "diffDel": "B21F41@0.100",
    ]

    /// DESIGN-SYSTEM.md section 3.1, the new column, dark.
    static let dark: [String: String] = [
        "chrome": "0A0E11", "panel": "101419", "surface": "151A1F", "surfacePop": "1D2227", "field": "F6F1E9@0.030", "canvas": "151A1F", "terminal": "0E1216",
        "text": "F6F1E9", "textSecondary": "F6F1E9@0.720", "textTertiary": "F6F1E9@0.580",
        "separator": "F6F1E9@0.080", "separatorStrong": "F6F1E9@0.140", "separatorDashed": "F6F1E9@0.320", "gridLine": "F6F1E9@0.080",
        "fillPressed": "F6F1E9@0.140", "fillChosen": "F6F1E9@0.090", "fillHover": "F6F1E9@0.050", "fillWell": "F6F1E9@0.040", "fillWellStrong": "F6F1E9@0.090",
        "focus": "F6F1E9", "focusSoft": "F6F1E9@0.200", "textSelection": "F6F1E9@0.200", "textSelectionQuiet": "F6F1E9@0.100",
        "accent": "FC4926", "onAccent": "0A0E11",
        "error": "EA808A", "errorHover": "F39098", "errorPressed": "D9717B", "onError": "0A0E11", "errorSoft": "EA808A@0.200",
        "inverse": "F6F1E9", "onInverse": "0E1217",
        "ink": "F6F1E9", "diffAdd": "5BBD74@0.160", "diffDel": "EA808A@0.160",
    ]

    @Test(arguments: [("light", Look.light, TokenTests.light, false), ("dark", Look.dark, TokenTests.dark, true)])
    func everyTokenIsTheTables(_ name: String, _ look: Look, _ wanted: [String: String], _ dark: Bool) {
        let found = Self.table(look)
        #expect(Set(found.keys) == Set(wanted.keys))
        for (token, value) in wanted {
            #expect(found[token] == value, "\(name) \(token) is \(found[token] ?? "missing"), not \(value)")
        }
        #expect(look.isDark == dark && !look.increasedContrast && look.contrasted().increasedContrast)
        #expect(look.palette == (dark ? Palette.dark : Palette.light), "\(name): the terminal's colours are its palette's")
    }

    /// The terminal follows the look (DESIGN-SYSTEM.md section 3.3): dark words on white in the light look, light words on obsidian
    /// in the dark, the cursor the words' ink, a program told the look's scheme; its selection and idle cursor fixed, opaque colours;
    /// its sixteen colours the design's, value for value, and the words, the idle cursor and each of the sixteen at least 4.5:1 on
    /// the ground, selected words on the selection too.
    @Test(arguments: [
        ("light", Palette.light, ["0E1217", "FFFFFF", "DBDBDC", "62676C"], [
            "6D7277", "B6322B", "0A7E3A", "886108", "016ABE", "A43687", "117780", "5F6469", "0E1217", "A40007", "00672C", "6F4F07", "00569D", "930975", "076169", "383E43",
        ], false),
        ("dark", Palette.dark, ["F6F1E9", "0E1216", "414344", "94999E"], [
            "858A8F", "EF7F72", "5BBD74", "D29922", "5EA8F9", "DE80C0", "17BAC8", "D4D0CA", "94999E", "FDA296", "7CD591", "E9B452", "8EC2FD", "F59CD8", "2AD5E5", "F6F1E9",
        ], true),
    ])
    func theTerminalFollowsTheLook(_ name: String, _ palette: Palette, _ inks: [String], _ ansi: [String], _ dark: Bool) throws {
        let selection = try #require(palette.selection), idle = try #require(palette.idleCursor)
        #expect([palette.foreground, palette.background, selection.background, idle].map(Self.hex) == inks, "\(name)")
        #expect(palette.cursor == palette.foreground && selection.foreground == palette.foreground && palette.isDark == dark, "\(name)")
        #expect(palette.ansi.map(Self.hex) == ansi, "\(name)")
        for ink in [palette.foreground, idle] + palette.ansi {
            #expect(Self.contrast(ink, palette.background) >= 4.5, "\(name): \(Self.hex(ink)) is \(String(format: "%.2f", Self.contrast(ink, palette.background))):1 on the ground")
        }
        #expect(Self.contrast(selection.foreground, selection.background) >= 4.5, "\(name): selected words are \(Self.contrast(selection.foreground, selection.background)):1")
    }

    /// The design's type table (`DESIGN-SYSTEM.md`, Typography), a style a line: its face, size over
    /// line height, weight, and its letter spacing in ems where it has one. The serif's titles are
    /// `display`, its heading the design's `title` at the serif's one weight; the interface's are
    /// `title`, `body`, `heading` (label-strong) and `small`, nothing under it; the key hint keeps the step
    /// under `code` that a keycap is measured round.
    static let type = [
        "display serif 22/28 500", "page-title serif 22/28 500", "title serif 22/28 500", "heading serif 15/22 500",
        "title sans 15/22 600", "body sans 13/20 400", "label sans 13/20 500", "label-strong sans 13/20 600", "small sans 12/18 400", "micro sans 12/18 400", "rail-label sans 10/12 600", "rail-symbol sans 17/20 500",
        "eyebrow mono 11/16 500 0.08em", "code mono 12/18 400", "key mono 11/14 400",
    ]

    /// The design's spacing and size tables (`tokens.json`, and `clients/DESIGN.md` for the status
    /// strip), a step a line.
    static let spaces = ["space-xs 4", "space-s 8", "space-m 12", "space-l 16", "space-xl 20", "space-xxl 24", "space-x3l 32"]
    static let sizes = [
        "control-row 20", "control-small 28", "control-regular 32", "control-large 36", "row-tree 24", "row-side 28", "row-two-line 52",
        "bar 44", "strip 32", "tile-s 20", "tile-m 28", "band 40", "rail 52", "rail-tile 32", "avatar 28", "head 28", "menu-head 24", "menu-separator 9", "row-line 32",
    ]

    @Test func everySpaceAndSizeIsTheTables() {
        #expect(Look.Space.named.map { "\($0.name) \(Int($0.value))" } == Self.spaces, "the spacing steps are not the design's table")
        #expect(Look.Size.named.map { "\($0.name) \(Int($0.value))" } == Self.sizes, "the sizes are not the design's table")
        #expect(Look.Space.named.allSatisfy { $0.value.truncatingRemainder(dividingBy: 4) == 0 }, "a step off the 4-point scale")
        #expect([ButtonSize.row, .small, .regular, .large].map(\.height) == [Look.Size.controlRow, Look.Size.controlSmall, Look.Size.controlRegular, Look.Size.controlLarge])
        #expect([FieldSize.row, .small, .regular, .large].map(\.height) == [Look.Size.controlRow, Look.Size.controlSmall, Look.Size.controlRegular, Look.Size.controlLarge])
        #expect([RowStyle.tree, .sidebar, .list].map(\.height) == [Look.Size.rowTree, Look.Size.rowSide, Look.Size.rowTwoLine])
        #expect(RowStyle.line.height == Look.Size.controlRegular, "DESIGN.md: a one-line list row is a regular control's 32")
        #expect(StatusGlyph.side == 16 && StatusGlyph.least == 14 && StatusGlyph.width * StatusGlyph.side / StatusGlyph.box == 1.5 && StatusGlyph.turn == 2.4 && Look.Timing.glyphTurn == StatusGlyph.turn, "DESIGN.md: the state glyphs")
        #expect([TilePaint.side, TilePaint.large] == [Look.Size.tileS, Look.Size.tileM])
    }

    /// The phone's own steps for its cards (DESIGN-SYSTEM.md, "Cards on the iPhone"), named beside the design's table.
    @Test func thePhonesCardStepsAreTheSpecs() {
        #expect(Look.Corner.touchCard == 24)
        let sizes = [Look.Size.touchGlyphBox, Look.Size.touchRowAvatar, Look.Size.touchLine, Look.Size.touchHeroAvatar, Look.Size.touchLineGap]
        #expect(sizes == [24, 24, 48, 80, 2])
    }

    @Test func everyTypeStyleIsTheTables() {
        let serif = TextStyle<TextFace.Serif>.named.map { "\($0.name) serif \(Self.said($0.style))" }
        let sans = TextStyle<TextFace.Sans>.named.map { "\($0.name) sans \(Self.said($0.style))" }
        let mono = TextStyle<TextFace.Mono>.named.map { "\($0.name) mono \(Self.said($0.style))" }
        #expect(serif + sans + mono == Self.type, "the type styles are not the design's table")
    }

    static func said<Face>(_ style: TextStyle<Face>) -> String {
        let weight = switch style.weight {
        case .regular: 400
        case .medium: 500
        case .semibold: 600
        }
        return "\(Int(style.size))/\(Int(style.lineHeight)) \(weight)" + (style.tracking == 0 ? "" : " \(style.tracking)em")
    }

    /// A style at another weight keeps everything else, and its letter spacing in points is its
    /// ems of its size.
    @Test func aStyleChangesItsWeightAlone() {
        for weight in TextWeight.allCases {
            let heavier = TextStyle.eyebrow.weighted(weight)
            #expect(heavier.weight == weight && Self.said(heavier.weighted(.medium)) == Self.said(.eyebrow))
        }
        #expect(abs(TextStyle.eyebrow.kern - 0.88) < 1e-9 && TextStyle.label.kern == 0 && TextStyle.label.weighted(.semibold) == .labelStrong)
    }

    /// The grounds are four and plain values, not blends: the chrome under the band and the rail, the panel under the side panel,
    /// the main ground under the page, the raised one under what floats, cool paper greys (blue a step over red); the card's edge is
    /// the line in both looks; and the ink reads at 14:1 and more on each.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark), ("light contrasted", Look.light.contrasted()), ("dark contrasted", Look.dark.contrasted())])
    func theGroundsAreThePanelTheMainAndTheRaised(_ name: String, _ look: Look) {
        #expect(look.panel != look.surface && look.canvas == look.surface, "\(name): the panel is the page, or the canvas is not")
        #expect(look.cardEdge == look.separator && look.gridLine == look.separator, "\(name): the sheet's edge or a data row's line is not the line")
        for (groundName, ground) in [("chrome", look.chrome), ("panel", look.panel), ("surface", look.surface), ("surfacePop", look.surfacePop)] {
            #expect(Self.contrast(look.text.rgb, ground) >= 14, "\(name): text on the \(groundName) is \(Self.contrast(look.text.rgb, ground)):1")
            #expect(ground == RGB(0xFFFFFF) || ground.blue > ground.red, "\(name): the \(groundName) \(Self.hex(ground)) is not a cool grey")
        }
    }

    /// Paper and ink in the tokens: every neutral strength is the look's one ink, the lines three steps, the wells two; the wells
    /// and a person's initial beside a handle are outlines and ink, never filled; the focus is the ink, as flare is left to what
    /// needs you (owner, 24 Dec); the accent is flare at hue 30 or so, and the danger crimson stands apart from it by hue (section
    /// 3.1, "Why danger moves").
    @Test(arguments: [("light", Look.light), ("dark", Look.dark), ("light contrasted", Look.light.contrasted()), ("dark contrasted", Look.dark.contrasted())])
    func paperAndInkFillNothingAtRest(_ name: String, _ look: Look) {
        let neutral: [(String, Tint)] = [
            ("fillPressed", look.fillPressed), ("fillChosen", look.fillChosen), ("fillHover", look.fillHover), ("fillWell", look.fillWell), ("fillWellStrong", look.fillWellStrong),
            ("separator", look.separator), ("separatorStrong", look.separatorStrong), ("separatorDashed", look.separatorDashed), ("textSelection", look.textSelection),
        ]
        for (token, tint) in neutral {
            #expect(tint.rgb == look.ink && tint.alpha < 1, "\(name) \(token) is \(Self.said(tint))")
        }
        #expect(look.separator.alpha < look.separatorStrong.alpha && look.separatorStrong.alpha <= look.separatorDashed.alpha && look.fillWell.alpha < look.fillWellStrong.alpha)
        for (role, mark) in [("well", look.well), ("wellChosen", look.wellChosen), ("avatar", look.avatar)] {
            #expect(mark.fill == nil, "\(name): \(role) is filled")
            let ink = Self.over(mark.ink, look.surface)
            #expect(Self.contrast(ink, look.surface) >= 4.5, "\(name): \(role)'s ink is \(Self.contrast(ink, look.surface)):1")
        }
        #expect(look.wellChosen.edge == look.text && look.well.edge == look.separatorStrong, "\(name): the chosen well is not told apart by its ink outline")
        #expect(look.focus == Tint(look.ink) && look.focusSoft == Tint(look.ink, alpha: 0.2) && look.errorSoft == Tint(look.error, alpha: 0.2))
        #expect(Self.saturation(look.accent) > 0.6 && Self.hue(look.accent) > 5 && Self.hue(look.accent) < 15, "\(name): the accent is \(Self.hex(look.accent))")
        #expect(Self.saturation(look.error) > 0.4 && Self.hue(look.error) > 340, "\(name): the danger is \(Self.hex(look.error))")
    }

    /// Hover, chosen and pressed are three steps a person tells apart on every ground a chosen thing stands on (the chrome under
    /// the side panel, the page, what floats): the chosen tile at least 1.15:1 off its ground and 1.06:1 off hover (1.160 and
    /// 1.064 on the light page, the least of each), a press 1.1:1 off the tile (1.121 on the light panel); the chosen name reads
    /// on its tile at 4.5:1.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark), ("light contrasted", Look.light.contrasted()), ("dark contrasted", Look.dark.contrasted())])
    func hoverChosenAndPressedAreThreeStepsOnEveryGround(_ name: String, _ look: Look) {
        for (groundName, ground) in [("panel", look.panel), ("surface", look.surface), ("surfacePop", look.surfacePop)] {
            let tile = Self.over(look.fillChosen, ground), hover = Self.over(look.fillHover, ground), pressed = Self.over(look.fillPressed, ground)
            let steps = (tile: Self.contrast(tile, ground), hover: Self.contrast(hover, ground), apart: Self.contrast(tile, hover), press: Self.contrast(pressed, tile))
            #expect(steps.tile >= 1.15 && steps.apart >= 1.06 && steps.press >= 1.1 && steps.hover < steps.tile, "\(name) on the \(groundName): the tile is \(steps.tile):1 off it and \(steps.apart):1 off hover, hover \(steps.hover):1, a press \(steps.press):1 off the tile")
            #expect(Self.contrast(Self.over(look.text, tile), tile) >= 4.5, "\(name) on the \(groundName): the chosen name on the tile")
        }
    }

    /// The rail's words on the chrome: a destination's name in the secondary ink at rest, in full ink on its chosen tile, and
    /// the chrome a step darker than the panel the card holds, so the card stands on it with one line.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark), ("light contrasted", Look.light.contrasted()), ("dark contrasted", Look.dark.contrasted())])
    func theRailsWordsReadOnTheChrome(_ name: String, _ look: Look) {
        let chosen = Self.over(look.fillChosen, look.chrome)
        for (ink, ground, said) in [(look.textSecondary, look.chrome, "at rest"), (look.text, chosen, "chosen")] {
            let ratio = Self.contrast(Self.over(ink, ground), ground)
            #expect(ratio >= 4.5, "\(name): a destination's name \(said) is \(String(format: "%.2f", ratio)):1")
        }
        #expect(Self.contrast(look.chrome, look.panel) > 1 && Self.luminance(look.chrome) < Self.luminance(look.panel), "\(name): the chrome is not under the panel")
    }

    /// Selected text is the text's ink on the ink's own tint, never a colour: AAA (7:1) on the page and the panel, the tint off
    /// the ground (1.35:1 in light, 1.89:1 in dark), and its quiet form for a view without the keys the same ink at half the
    /// strength, still off the ground and plainly quieter.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func selectedTextIsTheInksTintAndReadsAtSevenToOne(_ name: String, _ look: Look) {
        #expect(look.textSelection.rgb == look.ink && look.textSelectionQuiet == Tint(look.ink, alpha: look.textSelection.alpha / 2), "\(name): the selection is not the ink's")
        for (groundName, ground) in [("surface", look.surface), ("panel", look.panel)] {
            let selected = Self.over(look.textSelection, ground), quiet = Self.over(look.textSelectionQuiet, ground)
            for (form, tint) in [("selected", selected), ("quiet", quiet)] {
                let ratio = Self.contrast(Self.over(look.text, tint), tint)
                #expect(ratio >= 7, "\(name) text on the \(form) selection over the \(groundName) is \(String(format: "%.2f", ratio)):1")
            }
            #expect(Self.contrast(selected, ground) >= 1.3, "\(name): the selection over the \(groundName) is \(String(format: "%.3f", Self.contrast(selected, ground))):1 off it")
            #expect(Self.contrast(quiet, ground) >= 1.1 && Self.contrast(selected, quiet) >= 1.1, "\(name): the quiet selection is not between the ground and the tint")
        }
    }

    /// The Account view's header disc, as the page's `.av` draws it: the one initial on the hover
    /// fill (`--hover`, Mast's `--surface-hover`) under a hairline ring (`--sep`), the initial in ink.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theAccountsHeaderDiscIsTheHoverFillUnderAHairline(_ name: String, _ look: Look) {
        #expect(look.headerAvatar == InkMark(fill: look.fillHover, ink: look.text, edge: look.separator), "\(name): \(look.headerAvatar)")
    }

    /// What is turned over to ink: `inverse` under `on-inverse`, at least 15:1; the rail's user button while its menu is open is
    /// outlined in the secondary ink, never filled. A thing turned over is drawn in the other look, whose ground is this one's
    /// `inverse`.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theMenusTurnedOverMarksAreInkAndPaper(_ name: String, _ look: Look) throws {
        let highlight = look.menuHighlight
        let fill = try #require(highlight.fill)
        #expect(fill == Tint(look.inverse) && highlight.ink == Tint(look.onInverse) && look.menuAvatar == highlight, "\(name)")
        #expect(Self.contrast(look.inverse, look.onInverse) >= 15, "\(name): \(Self.contrast(look.inverse, look.onInverse)):1")
        #expect(look.inverse == look.text.rgb && look.onInverse == (look.isDark ? Look.light : Look.dark).text.rgb)
        #expect(look.turnedOver == (look.isDark ? Look.light : Look.dark) && look.contrasted().turnedOver == look.turnedOver.contrasted())
        #expect(look.turnedOver.text.rgb == look.onInverse && look.turnedOver.inverse == look.onInverse)
        #expect(look.railOpen.fill == nil && look.railOpen.edge == look.textSecondary && look.railOpen.ink == look.text)
    }

    /// The primary's steps, turned over to ink: pressed is `ink-2`, as the iPhone's card buttons have drawn it, and under the pointer half the way
    /// there; each step is told from the one before it on every ground, so a hover and a press are seen, in every look.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark), ("light contrasted", Look.light.contrasted()), ("dark contrasted", Look.dark.contrasted())])
    func thePrimarysStepsWalkFromTheInkToInkTwo(_ name: String, _ look: Look) {
        #expect(look.inversePressed == look.textSecondary, "\(name)")
        for (groundName, ground) in [("panel", look.panel), ("surface", look.surface), ("surfacePop", look.surfacePop)] {
            let rest = look.inverse, hover = Self.over(look.inverseHover, ground), pressed = Self.over(look.inversePressed, ground)
            let apart = (hover: Self.contrast(rest, hover), pressed: Self.contrast(hover, pressed))
            #expect(apart.hover > 1.1 && apart.pressed > 1.1, "\(name) on the \(groundName): the steps are \(apart)")
            #expect((Self.luminance(rest) < Self.luminance(hover)) == !look.isDark && (Self.luminance(hover) < Self.luminance(pressed)) == !look.isDark, "\(name) on the \(groundName): the steps do not walk toward the ground")
        }
    }

    /// Increase Contrast leaves the terminal's inks as the design sets them, each 4.5:1 on its ground already.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func increaseContrastLeavesTheTerminalsInks(_ name: String, _ look: Look) {
        #expect(look.contrasted().palette == look.palette, "\(name)")
    }

    static func hue(_ rgb: RGB) -> Double {
        let (r, g, b) = (Double(rgb.red) / 255, Double(rgb.green) / 255, Double(rgb.blue) / 255)
        let high = max(r, g, b), low = min(r, g, b), span = high - low
        guard span > 0 else { return 0 }
        let sector = high == r ? (g - b) / span : high == g ? (b - r) / span + 2 : (r - g) / span + 4
        return (sector * 60 + 360).truncatingRemainder(dividingBy: 360)
    }

    static func saturation(_ rgb: RGB) -> Double {
        let channels = [rgb.red, rgb.green, rgb.blue].map { Double($0) / 255 }
        let high = channels.max() ?? 0, low = channels.min() ?? 0
        return high == 0 ? 0 : (high - low) / high
    }

    /// Increase Contrast strengthens the lines, the tertiary ink to the secondary, and the idle cursor; the focus ring is opaque
    /// already, and nothing else moves.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func increaseContrastStrengthensLinesAndTertiaryText(_ name: String, _ look: Look) {
        let strong = look.contrasted()
        let dark = name == "dark"
        let changed = [
            "separator": dark ? "F6F1E9@0.320" : "0E1217@0.300", "separatorStrong": dark ? "F6F1E9@0.500" : "0E1217@0.450",
            "separatorDashed": dark ? "F6F1E9@0.500" : "0E1217@0.450", "gridLine": dark ? "F6F1E9@0.320" : "0E1217@0.300",
            "textTertiary": Self.said(look.textSecondary),
        ]
        let before = Self.table(look), after = Self.table(strong)
        for (token, value) in after {
            #expect(value == changed[token] ?? before[token], "\(name) contrasted \(token) is \(value)")
        }
        #expect(strong.focus == look.focus && look.focus.alpha == 1)
    }

    static func luminance(_ rgb: RGB) -> Double {
        func channel(_ value: UInt8) -> Double {
            let linear = Double(value) / 255
            return linear <= 0.04045 ? linear / 12.92 : pow((linear + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(rgb.red) + 0.7152 * channel(rgb.green) + 0.0722 * channel(rgb.blue)
    }

    static func contrast(_ one: RGB, _ other: RGB) -> Double {
        let (light, dark) = (max(luminance(one), luminance(other)), min(luminance(one), luminance(other)))
        return (light + 0.05) / (dark + 0.05)
    }

    static func over(_ tint: Tint, _ base: RGB) -> RGB {
        tint.rgb.blended(toward: base, by: 1 - tint.alpha)
    }

    /// Text on every ground a control puts it on: the panel, the page and what floats, each ink at 4.5:1 and the danger's
    /// words too; the link's words on the page and the panel; text on a press; on its fill each filled button's label at
    /// 4.5:1, at rest, hovered and pressed; and the focus ring, a line that must be seen, at 3:1 on the page and the panel.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark), ("light contrasted", Look.light.contrasted()), ("dark contrasted", Look.dark.contrasted())])
    func everyTextOnEveryGroundIsFourAndAHalfToOne(_ name: String, _ look: Look) {
        let grounds: [(String, RGB)] = [("panel", look.panel), ("surface", look.surface), ("surfacePop", look.surfacePop)]
        let texts: [(String, Tint)] = [
            ("text", look.text), ("textSecondary", look.textSecondary), ("textTertiary", look.textTertiary), ("error", Tint(look.error)),
        ]
        for (groundName, ground) in grounds {
            for (textName, text) in texts {
                let ratio = Self.contrast(Self.over(text, ground), ground)
                #expect(ratio >= 4.5, "\(name) \(textName) on \(groundName) is \(String(format: "%.2f", ratio)):1")
            }
        }
        let pressed = Self.over(look.fillPressed, look.surface)
        #expect(Self.contrast(Self.over(look.text, pressed), pressed) >= 4.5, "\(name) a pressed button's label")
        #expect(Self.contrast(look.onAccent, look.accent) >= 4.5, "\(name) onAccent on the accent, a badge's digits")
        #expect(Self.contrast(look.onInverse, look.inverse) >= 15, "\(name) onInverse on inverse")
        for (groundName, ground) in grounds {
            for (stepName, step) in [("inverseHover", look.inverseHover), ("inversePressed", look.inversePressed)] {
                let fill = Self.over(step, ground)
                #expect(Self.contrast(look.onInverse, fill) >= 4.5, "\(name) onInverse on \(stepName) over the \(groundName) is \(String(format: "%.2f", Self.contrast(look.onInverse, fill))):1")
            }
        }
        for fill in [look.error, look.errorHover, look.errorPressed] {
            #expect(Self.contrast(look.onError, fill) >= 4.5, "\(name) onError on \(Self.hex(fill))")
        }
        for (groundName, ground) in [("panel", look.panel), ("surface", look.surface)] {
            #expect(Self.contrast(look.focus.rgb, ground) >= 3, "\(name) the focus ring on the \(groundName) is \(Self.contrast(look.focus.rgb, ground)):1")
        }
        let tooltip = Self.over(TooltipStyle.keyInk(look), look.inverse)
        #expect(Self.contrast(Self.over(TooltipStyle.ink(look), look.inverse), look.inverse) >= 4.5 && Self.contrast(tooltip, look.inverse) >= 4.5, "\(name): a tooltip's words")
    }

    /// Section 3.1's contrast claims, recomputed from the tokens: each holds at least the ratio the spec states (rounded as it
    /// rounds them), so a change of a value that breaks a claim fails here. On a selected row `ink-3` would be 4.68:1, which is why
    /// such a row's tertiary words step up to `ink-2`.
    @Test func theSpecsContrastClaimsHold() {
        func ratio(_ ink: Tint, on ground: RGB) -> Double {
            (Self.contrast(Self.over(ink, ground), ground) * 100).rounded() / 100
        }
        let light = Look.light, dark = Look.dark
        let lightSelected = Self.over(light.fillChosen, light.panel), lightHover = Self.over(light.fillHover, light.panel)
        #expect(ratio(Tint(light.onAccent), on: light.accent) == 4.72 && ratio(Tint(dark.onAccent), on: dark.accent) == 5.65)
        #expect([light.chrome, light.panel, light.surface, lightSelected].map { ratio(light.focus, on: $0) } == [15.98, 17.96, 18.79, 15.41])
        #expect([dark.chrome, dark.panel, dark.surface, dark.surfacePop].map { ratio(dark.focus, on: $0) } == [17.23, 16.44, 15.57, 14.25])
        #expect([light.chrome, light.panel, light.surface].map { ratio(Tint(light.accent), on: $0) } == [4.02, 4.52, 4.72])
        #expect([light.chrome, light.panel, lightHover].map { ratio(light.textTertiary, on: $0) } == [4.86, 5.46, 4.99])
        #expect(ratio(light.textTertiary, on: lightSelected) == 4.68 && ratio(light.textSecondary, on: lightSelected) >= 4.5)
        #expect([dark.chrome, dark.panel, dark.surface, dark.surfacePop].allSatisfy { ratio(dark.textTertiary, on: $0) >= 5.16 })
        #expect([light.chrome, light.panel, light.surface].allSatisfy { (5.6 ... 6.7).contains(ratio(Tint(light.error), on: $0)) })
        #expect([dark.chrome, dark.panel, dark.surface].allSatisfy { (6.1 ... 7.4).contains(ratio(Tint(dark.error), on: $0)) })
        for look in [light, dark] {
            #expect([look.error, look.errorHover, look.errorPressed].allSatisfy { ratio(Tint(look.onError), on: $0) >= 4.5 })
        }
    }

    /// The contract's opacity table, and its motion: one strength for what is dimmed, one for a
    /// scrim, which is ink in both looks; every duration a view takes, by what it times.
    @Test func dimmingAndMotionAreTheTables() {
        #expect(Look.dim == 0.45 && Look.scrim == 0.3 && Look.reconnectDim == 0.4 && Look.breath == 0.35)
        #expect(Self.said(Look.light.scrim) == "0E1217@0.300" && Self.said(Look.dark.scrim) == "000000@0.300")
        #expect([Look.Timing.fade, Look.Timing.slide, Look.Timing.turn, Look.Timing.pulse, Look.Timing.skeletonDelay, Look.Timing.tooltipDelay, Look.Timing.tooltipWarm, Look.Timing.said] == [0.12, 0.18, 0.7, 1.2, 0.15, 0.4, 1, 1.5])
        #expect([Look.Timing.stagger, Look.Timing.progress, Look.Timing.draw, Look.Timing.drawn, Look.Timing.held, Look.Timing.updated, Look.Timing.changed, Look.Timing.told] == [0.2, 3, 1.8, 0.45, 0.7, 3, 10, 10])
        #expect([Look.Timing.endingSaid, Look.Timing.keep, Look.Timing.second, Look.Timing.ages, Look.Timing.latency, Look.Timing.past] == [0.2, 0.3, 1, 15, 0.5, 0.01])
        #expect([Look.Timing.actionsOut, Look.Timing.tooltipIn, Look.Timing.tooltipOut, Look.Timing.menuIn, Look.Timing.menuOut, Look.Timing.submenuDelay, Look.Timing.submenuIn] == [0.08, 0.1, 0.06, 0.12, 0.08, 0.15, 0.1])
        #expect([Look.Timing.fold, Look.Timing.chevron, Look.Timing.panel, Look.Timing.drawer, Look.Timing.toastIn, Look.Timing.toastOut, Look.Timing.typeAhead] == [0.16, 0.12, 0.2, 0.22, 0.18, 0.12, 1])
        #expect(Look.Timing.slowSaid == 3 && Look.Ease.breathe == (0.45, 0, 0.55, 1))
        #expect([Look.Timing.frame, Look.Timing.blink, Look.Timing.typingPause, Look.Timing.minute, Look.Timing.bellRest] == [1.0 / 60, 0.5, 0.25, 60, 1])
        #expect(Look.Ease.mechanical == (0.16, 1, 0.3, 1) && Look.Ease.menuScale == 0.97 && Look.Ease.tooltipTravel == 2 && Look.Ease.toastRise == 8)
    }

    /// The contract's shadow table, each layer as its CSS says it (y, blur, spread, colour), in the look's ink, and how far the
    /// deeper look's reaches: the room a tooltip and a popover keep around them.
    @Test func theTwoShadowsAreTheTables() {
        func said(_ shadow: Look.Shadow, _ look: Look) -> [String] {
            shadow.layers(look).map { "0 \(Int($0.y)) \(Int($0.blur)) \($0.spread) \(Self.said($0.color))" }
        }
        #expect(Look.Shadow.allCases == [.raised, .floating])
        #expect(said(.raised, .light) == ["0 6 18 0.0 0E1217@0.140", "0 1 2 0.0 0E1217@0.100"])
        #expect(said(.raised, .dark) == ["0 8 22 0.0 000000@0.550", "0 1 2 0.0 000000@0.500"])
        #expect(said(.floating, .light) == ["0 0 0 0.5 0E1217@0.050", "0 4 10 0.0 0E1217@0.070", "0 14 36 0.0 0E1217@0.140"])
        #expect(said(.floating, .dark) == ["0 0 0 1.0 000000@0.500", "0 6 14 0.0 000000@0.350", "0 18 44 0.0 000000@0.500"])
        #expect(Look.Shadow.raised.reach == 30 && Look.Shadow.floating.reach == 62)
    }

    /// The contract's corner table: a control's 7, what floats 10, a box on a page 12, the chat box 14, a mark's 4 in a line of
    /// text, half a mark's for a state mark, half the short side for a disc. What stands within 8 pt inside a box's edge takes
    /// the box's corner less its inset and never less than its own step; farther in, its own. A ring round a box takes the
    /// box's corner and its reach.
    @Test func cornersComeFromOneFamily() {
        #expect([Look.Corner.control, Look.Corner.panel, Look.Corner.box, Look.Corner.chatBox, Look.Corner.mark, Look.Corner.stateMark, Look.Corner.tile, Look.Corner.thumb] == [7, 10, 12, 14, 4, 2, 8, 5])
        #expect([Look.Corner.full(6), Look.Corner.full(28)] == [3, 14])
        #expect([Look.Corner.inside(Look.Corner.panel, inset: Look.hairline), Look.Corner.inside(Look.Corner.box, inset: 8), Look.Corner.inside(Look.Corner.box, inset: 12)] == [9, 7, 7])
        #expect(Look.Corner.inside(Look.Corner.control, inset: 4, own: Look.Corner.mark) == 4)
        #expect(Look.Corner.box + StateMarkPaint.ringReach == 15)
    }
}
