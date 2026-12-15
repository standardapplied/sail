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
            "fillWell": said(look.fillWell), "fillWellStrong": said(look.fillWellStrong), "focusHalo": said(look.focusHalo),
            "textSelection": said(look.textSelection), "textSelectionQuiet": said(look.textSelectionQuiet), "link": hex(look.link),
            "error": hex(look.error), "errorHover": hex(look.errorHover), "errorPressed": hex(look.errorPressed), "onError": hex(look.onError),
            "inverse": hex(look.inverse), "inverseHover": hex(look.inverseHover), "inversePressed": hex(look.inversePressed), "onInverse": hex(look.onInverse),
            "ink": hex(look.ink), "diffAdd": said(look.diffAdd), "diffDel": said(look.diffDel),
        ]
    }

    static let light: [String: String] = [
        "chrome": "ECECEC", "panel": "F6F6F6", "surface": "FFFFFF", "surfacePop": "FFFFFF", "field": "FFFFFF", "canvas": "FFFFFF", "terminal": "18181A",
        "text": "191919", "textSecondary": "565656", "textTertiary": "6C6C6C",
        "separator": "191919@0.090", "separatorStrong": "191919@0.150", "separatorDashed": "191919@0.300", "gridLine": "191919@0.090",
        "fillPressed": "191919@0.130", "fillChosen": "191919@0.075", "fillHover": "191919@0.045", "fillWell": "191919@0.040", "fillWellStrong": "191919@0.080",
        "focusHalo": "4482AD", "textSelection": "191919@0.150", "textSelectionQuiet": "191919@0.075", "link": "2F6690",
        "error": "B3261E", "errorHover": "A1221B", "errorPressed": "8F1E18", "onError": "FFFFFF",
        "inverse": "191919", "inverseHover": "2F2F30", "inversePressed": "454547", "onInverse": "F5F7FF",
        "ink": "191919", "diffAdd": "2E7D4F@0.100", "diffDel": "B3261E@0.100",
    ]

    static let dark: [String: String] = [
        "chrome": "121212", "panel": "191919", "surface": "1E1E1E", "surfacePop": "262626", "field": "FFFFFF@0.030", "canvas": "1E1E1E", "terminal": "141416",
        "text": "F5F7FF", "textSecondary": "F5F7FF@0.720", "textTertiary": "F5F7FF@0.550",
        "separator": "FFFFFF@0.080", "separatorStrong": "FFFFFF@0.140", "separatorDashed": "FFFFFF@0.320", "gridLine": "FFFFFF@0.080",
        "fillPressed": "FFFFFF@0.140", "fillChosen": "FFFFFF@0.090", "fillHover": "FFFFFF@0.050", "fillWell": "FFFFFF@0.040", "fillWellStrong": "FFFFFF@0.090",
        "focusHalo": "86B8D4", "textSelection": "FFFFFF@0.200", "textSelectionQuiet": "FFFFFF@0.100", "link": "9CC7DF",
        "error": "F2938A", "errorHover": "DC877F", "errorPressed": "C77B73", "onError": "191919",
        "inverse": "F5F7FF", "inverseHover": "DFE1E8", "inversePressed": "C9CBD1", "onInverse": "191919",
        "ink": "FFFFFF", "diffAdd": "7DBE93@0.160", "diffDel": "F2938A@0.160",
    ]

    @Test(arguments: [("light", Look.light, TokenTests.light, false), ("dark", Look.dark, TokenTests.dark, true)])
    func everyTokenIsTheTables(_ name: String, _ look: Look, _ wanted: [String: String], _ dark: Bool) {
        let found = Self.table(look)
        #expect(Set(found.keys) == Set(wanted.keys))
        for (token, value) in wanted {
            #expect(found[token] == value, "\(name) \(token) is \(found[token] ?? "missing"), not \(value)")
        }
        #expect(look.isDark == dark && !look.increasedContrast && look.contrasted().increasedContrast)
        var terminal = look.palette
        terminal.selection = nil
        terminal.idleCursor = nil
        #expect(terminal == (dark ? Palette.dark : Palette.light), "\(name): the terminal's colours are its palette's")
    }

    /// The terminal is light words on obsidian in both looks, its cursor the words' ink and no colour; what a program prints in
    /// its sixteen colours is content, Mast's dark set in both, and a program is told the scheme is dark in both.
    @Test(arguments: [("light", Palette.light, "18181A"), ("dark", Palette.dark, "141416")])
    func theTerminalIsObsidianInBothLooks(_ name: String, _ palette: Palette, _ ground: String) {
        #expect(Self.hex(palette.background) == ground && Self.hex(palette.foreground) == "F5F7FF" && palette.cursor == palette.foreground && palette.isDark, "\(name)")
        #expect(Self.contrast(palette.foreground, palette.background) >= 7, "\(name): the words are \(Self.contrast(palette.foreground, palette.background)):1")
        #expect(palette.ansi.map(Self.hex) == [
            "12171B", "E07B6F", "86B89A", "D2A24C", "93B3D7", "D08FA6", "7FBFCA", "C9C4BC", "4A5560", "F0968A", "A3D1B3", "E6BA69", "AEC8E8", "E3A8BC", "9CD4DE", "F6F1E9",
        ])
    }

    /// The design's type table (`DESIGN-SYSTEM.md`, Typography), a style a line: its face, size over
    /// line height, weight, and its letter spacing in ems where it has one. The serif's titles are
    /// `display`, its heading the design's `title` at the serif's one weight; the interface's are
    /// `title`, `body`, `heading` (label-strong) and `small`, nothing under it; the key hint keeps the step
    /// under `code` that a keycap is measured round.
    static let type = [
        "display serif 22/28 500", "page-title serif 22/28 500", "title serif 22/28 500", "heading serif 15/22 500",
        "title sans 15/22 600", "body sans 13/20 400", "label sans 13/20 400", "label-strong sans 13/20 600", "small sans 12/18 400", "micro sans 12/18 400", "rail-label sans 10/12 500", "rail-symbol sans 17/20 500",
        "eyebrow mono 12/18 500 0.2em", "code mono 12/18 400", "key mono 11/14 400",
    ]

    /// The design's spacing and size tables (`tokens.json`, and `clients/DESIGN.md` for the status
    /// strip), a step a line.
    static let spaces = ["space-xs 4", "space-s 8", "space-m 12", "space-l 16", "space-xl 20", "space-xxl 24", "space-x3l 32"]
    static let sizes = [
        "control-row 20", "control-small 28", "control-regular 32", "control-large 36", "row-tree 24", "row-side 28", "row-two-line 52",
        "bar 44", "strip 32", "tile-s 20", "tile-m 28",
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
        #expect(abs(TextStyle.eyebrow.kern - 2.4) < 1e-9 && TextStyle.label.kern == 0 && TextStyle.label.weighted(.semibold) == .labelStrong)
    }

    /// The grounds are four and plain values, not blends: the chrome under the band and the rail, the panel under the side panel,
    /// the main ground under the page, the raised one under what floats; the card's edge is the line
    /// in both looks; and the ink reads at 14:1 and more on each.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark), ("light contrasted", Look.light.contrasted()), ("dark contrasted", Look.dark.contrasted())])
    func theGroundsAreThePanelTheMainAndTheRaised(_ name: String, _ look: Look) {
        #expect(look.panel != look.surface && look.canvas == look.surface, "\(name): the panel is the page, or the canvas is not")
        #expect(look.cardEdge == look.separator && look.gridLine == look.separator, "\(name): the sheet's edge or a data row's line is not the line")
        for (groundName, ground) in [("chrome", look.chrome), ("panel", look.panel), ("surface", look.surface), ("surfacePop", look.surfacePop)] {
            #expect(Self.contrast(look.text.rgb, ground) >= 14, "\(name): text on the \(groundName) is \(Self.contrast(look.text.rgb, ground)):1")
            let channels = [ground.red, ground.green, ground.blue].map(Int.init)
            #expect(channels.max() == channels.min(), "\(name): the \(groundName) \(Self.hex(ground)) is tinted, not grey")
        }
    }

    /// Paper and ink in the tokens: every neutral strength is the look's one ink, the lines three steps, the wells two; the wells
    /// and a person's initial beside a handle are outlines and ink, never filled; and the one colour that is not ink, the danger,
    /// is the only one with a hue among the tokens a page draws, the link's and the focus's apart, which are blue and nothing else.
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
        for (token, rgb) in [("text", look.text.rgb), ("inverse", look.inverse), ("onInverse", look.onInverse), ("panel", look.panel), ("surfacePop", look.surfacePop)] {
            #expect(Self.saturation(rgb) < 0.1, "\(name) \(token) \(Self.hex(rgb)) is a colour")
        }
        #expect(Self.saturation(look.error) > 0.4 && abs(Self.hue(look.error) - 4) < 10, "\(name): the danger is \(Self.hex(look.error))")
        for blue in [look.link, look.focusHalo.rgb] {
            #expect(Self.hue(blue) > 190 && Self.hue(blue) < 215, "\(name): \(Self.hex(blue)) is not the link's and the focus's blue")
        }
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

    /// The terminal's selection and idle cursor are fixed, opaque colours of its own inks over its obsidian, the dark look's in
    /// both looks: selected text keeps 4.5:1 on any program's colours, as it is drawn in its own.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theTerminalsSelectionIsFixedAndReadable(_ name: String, _ look: Look) throws {
        let selection = try #require(look.palette.selection)
        #expect(selection.background == Self.over(Look.terminalSelection, look.palette.background) && selection.foreground == look.palette.foreground)
        #expect(Look.terminalSelection == Look.dark.textSelection)
        #expect(Self.contrast(selection.foreground, selection.background) >= 4.5, "\(name) selected text is \(Self.contrast(selection.foreground, selection.background)):1")
        #expect(look.palette.idleCursor == Self.over(Tint(look.palette.foreground, alpha: Look.terminalIdle.rest), look.palette.background))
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

    /// The user menu's turned-over marks (its highlight, its avatar, the chosen Appearance): the
    /// design's `pri` under its `pri-ink`, at least 15:1; the rail's user button while its menu is
    /// open is outlined in the secondary ink, never filled. A thing turned over is drawn in the other
    /// look, whose ground is this one's `inverse`.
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

    /// Increase Contrast reaches the terminal: its idle cursor is its foreground at the contrasted strength over its background.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func increaseContrastReachesTheTerminalsIdleCursor(_ name: String, _ look: Look) {
        let strong = look.contrasted()
        #expect(strong.palette.idleCursor == Self.over(Tint(strong.palette.foreground, alpha: Look.terminalIdle.contrasted), strong.palette.background), "\(name): the contrasted idle cursor is \(String(describing: strong.palette.idleCursor))")
        #expect(strong.palette.idleCursor != look.palette.idleCursor)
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
            "separator": dark ? "FFFFFF@0.320" : "191919@0.300", "separatorStrong": dark ? "FFFFFF@0.500" : "191919@0.450",
            "separatorDashed": dark ? "FFFFFF@0.500" : "191919@0.450", "gridLine": dark ? "FFFFFF@0.320" : "191919@0.300",
            "textTertiary": Self.said(look.textSecondary),
        ]
        let before = Self.table(look), after = Self.table(strong)
        for (token, value) in after {
            #expect(value == changed[token] ?? before[token], "\(name) contrasted \(token) is \(value)")
        }
        #expect(strong.focusHalo.alpha == 1 && look.focusHalo.alpha == 1)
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
            ("text", look.text), ("textSecondary", look.textSecondary), ("textTertiary", look.textTertiary), ("error", Tint(look.error)), ("link", Tint(look.link)),
        ]
        for (groundName, ground) in grounds {
            for (textName, text) in texts {
                let ratio = Self.contrast(Self.over(text, ground), ground)
                #expect(ratio >= 4.5, "\(name) \(textName) on \(groundName) is \(String(format: "%.2f", ratio)):1")
            }
        }
        let pressed = Self.over(look.fillPressed, look.surface)
        #expect(Self.contrast(Self.over(look.text, pressed), pressed) >= 4.5, "\(name) a pressed button's label")
        for fill in [look.inverse, look.inverseHover, look.inversePressed] {
            #expect(Self.contrast(look.onInverse, fill) >= 4.5, "\(name) onInverse on \(Self.hex(fill))")
        }
        for fill in [look.error, look.errorHover, look.errorPressed] {
            #expect(Self.contrast(look.onError, fill) >= 4.5, "\(name) onError on \(Self.hex(fill))")
        }
        for (groundName, ground) in [("panel", look.panel), ("surface", look.surface)] {
            #expect(Self.contrast(look.focusHalo.rgb, ground) >= 3, "\(name) the focus ring on the \(groundName) is \(Self.contrast(look.focusHalo.rgb, ground)):1")
        }
        let tooltip = Self.over(TooltipStyle.keyInk(look), look.inverse)
        #expect(Self.contrast(Self.over(TooltipStyle.ink(look), look.inverse), look.inverse) >= 4.5 && Self.contrast(tooltip, look.inverse) >= 4.5, "\(name): a tooltip's words")
    }

    /// The table's own pairs, at the ratios its values give: they hold the AA bounds above, and these are their worth, so a
    /// change of a value shows here first. The two under 4.5:1 are the tertiary ink on what the design lays under it most:
    /// on the chosen tile over the page in light (4.53:1) it holds, on a well over the panel (4.49:1) it does not.
    @Test func theTablesPairsAreTheirRatios() {
        func ratio(_ ink: Tint, on ground: RGB) -> Double {
            (Self.contrast(Self.over(ink, ground), ground) * 100).rounded() / 100
        }
        let light = Look.light, dark = Look.dark
        #expect([ratio(light.text, on: light.surface), ratio(light.text, on: light.panel), ratio(light.textTertiary, on: light.surface), ratio(light.textTertiary, on: light.panel)] == [17.58, 16.27, 5.25, 4.86])
        #expect([ratio(dark.text, on: dark.surface), ratio(dark.text, on: dark.panel), ratio(dark.textTertiary, on: dark.surface), ratio(dark.textTertiary, on: dark.panel)] == [15.58, 16.44, 5.58, 5.73])
        #expect([ratio(Tint(light.onInverse), on: light.inverse), ratio(Tint(light.error), on: light.surface), ratio(Tint(light.link), on: light.surface)] == [16.44, 6.54, 6.13])
        #expect([ratio(Tint(dark.onInverse), on: dark.inverse), ratio(Tint(dark.error), on: dark.surface), ratio(Tint(dark.link), on: dark.surface)] == [16.44, 7.4, 9.25])
        #expect([ratio(light.focusHalo, on: light.surface), ratio(light.focusHalo, on: light.panel), ratio(dark.focusHalo, on: dark.surface), ratio(dark.focusHalo, on: dark.panel)] == [4.16, 3.85, 7.8, 8.22])
        #expect(ratio(light.textTertiary, on: Self.over(light.fillWell, light.panel)) == 4.49)
    }

    /// The contract's opacity table, and its motion: one strength for what is dimmed, one for a
    /// scrim, which is ink in both looks; every duration a view takes, by what it times.
    @Test func dimmingAndMotionAreTheTables() {
        #expect(Look.dim == 0.45 && Look.scrim == 0.3)
        #expect(Self.said(Look.light.scrim) == "191919@0.300" && Self.said(Look.dark.scrim) == "000000@0.300")
        #expect([Look.Timing.fade, Look.Timing.slide, Look.Timing.turn, Look.Timing.pulse, Look.Timing.skeletonDelay, Look.Timing.tooltipDelay, Look.Timing.tooltipWarm, Look.Timing.said] == [0.12, 0.18, 0.7, 1.2, 0.15, 0.4, 1, 1.5])
        #expect([Look.Timing.stagger, Look.Timing.progress, Look.Timing.draw, Look.Timing.drawn, Look.Timing.held, Look.Timing.updated, Look.Timing.changed, Look.Timing.told] == [0.2, 3, 1.8, 0.45, 0.7, 3, 10, 10])
        #expect([Look.Timing.endingSaid, Look.Timing.keep, Look.Timing.second, Look.Timing.ages, Look.Timing.latency, Look.Timing.past] == [0.2, 0.3, 1, 15, 0.5, 0.01])
    }

    /// The contract's shadow table, each layer as its CSS says it (y, blur, spread, colour), in the look's ink, and how far the
    /// deeper look's reaches: the room a tooltip and a popover keep around them.
    @Test func theTwoShadowsAreTheTables() {
        func said(_ shadow: Look.Shadow, _ look: Look) -> [String] {
            shadow.layers(look).map { "0 \(Int($0.y)) \(Int($0.blur)) \($0.spread) \(Self.said($0.color))" }
        }
        #expect(Look.Shadow.allCases == [.raised, .floating])
        #expect(said(.raised, .light) == ["0 6 18 0.0 191919@0.140", "0 1 2 0.0 191919@0.100"])
        #expect(said(.raised, .dark) == ["0 8 22 0.0 000000@0.550", "0 1 2 0.0 000000@0.500"])
        #expect(said(.floating, .light) == ["0 0 0 0.5 191919@0.050", "0 4 10 0.0 191919@0.070", "0 14 36 0.0 191919@0.140"])
        #expect(said(.floating, .dark) == ["0 0 0 1.0 000000@0.500", "0 6 14 0.0 000000@0.350", "0 18 44 0.0 000000@0.500"])
        #expect(Look.Shadow.raised.reach == 30 && Look.Shadow.floating.reach == 62)
    }

    /// The contract's corner table: a control's 7, what floats 10, a box on a page 12, the chat box 14, a mark's 4 in a line of
    /// text, half a mark's for a state mark, half the short side for a disc. What stands within 8 pt inside a box's edge takes
    /// the box's corner less its inset and never less than its own step; farther in, its own. A ring round a box takes the
    /// box's corner and its reach.
    @Test func cornersComeFromOneFamily() {
        #expect([Look.Corner.control, Look.Corner.panel, Look.Corner.box, Look.Corner.chatBox, Look.Corner.mark, Look.Corner.stateMark, Look.Corner.tile] == [7, 10, 12, 14, 4, 2, 8])
        #expect([Look.Corner.full(6), Look.Corner.full(28)] == [3, 14])
        #expect([Look.Corner.inside(Look.Corner.panel, inset: Look.hairline), Look.Corner.inside(Look.Corner.box, inset: 8), Look.Corner.inside(Look.Corner.box, inset: 12)] == [9, 7, 7])
        #expect(Look.Corner.inside(Look.Corner.control, inset: 4, own: Look.Corner.mark) == 4)
        #expect(Look.Corner.box + StateMarkPaint.ringReach == 15)
    }
}
