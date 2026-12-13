import Foundation
import SailDesign
import SailVT
import Testing

/// The look's tokens are the design's table, value for value, in both looks and under Increase
/// Contrast; every text pair a control draws is AA (4.5:1), and bold text on a filled button 3:1.
@Suite struct TokenTests {
    static func hex(_ rgb: RGB) -> String {
        String(format: "%02X%02X%02X", rgb.red, rgb.green, rgb.blue)
    }

    static func said(_ tint: Tint) -> String {
        tint.alpha == 1 ? hex(tint.rgb) : hex(tint.rgb) + String(format: "@%.2f", tint.alpha)
    }

    static func table(_ look: Look) -> [String: String] {
        [
            "canvas": hex(look.canvas), "surface": hex(look.surface), "surfacePop": hex(look.surfacePop), "chrome": hex(look.chrome), "chromeWash": hex(look.chromeWash),
            "text": said(look.text), "textSecondary": said(look.textSecondary), "textTertiary": said(look.textTertiary),
            "separator": said(look.separator), "separatorStrong": said(look.separatorStrong), "gridLine": said(look.gridLine),
            "accent": hex(look.accent), "accentHover": hex(look.accentHover), "accentPressed": hex(look.accentPressed),
            "onAccent": hex(look.onAccent), "textSelection": said(look.textSelection), "textSelectionQuiet": said(look.textSelectionQuiet),
            "fillPressed": said(look.fillPressed), "fillChosen": said(look.fillChosen), "fillHover": said(look.fillHover),
            "focusHalo": said(look.focusHalo), "error": hex(look.error), "errorHover": hex(look.errorHover), "errorPressed": hex(look.errorPressed),
            "onError": hex(look.onError), "warning": hex(look.warning), "success": hex(look.success), "info": hex(look.info),
            "ink": hex(look.ink), "onInk": hex(look.onInk),
        ]
    }

    static let light: [String: String] = [
        "canvas": "F8FAFC", "surface": "FDFFFF", "surfacePop": "FFFFFF", "chrome": "EFF1F3", "chromeWash": "E5E7EA", "text": "0E1217", "textSecondary": "383E43",
        "textTertiary": "6D7277", "separator": "0E1217@0.12", "separatorStrong": "0E1217@0.22", "gridLine": "0E1217@0.06", "accent": "FC4926",
        "accentHover": "D73626", "accentPressed": "B92C1E", "onAccent": "FFFFFF", "textSelection": "FC4926@0.20", "textSelectionQuiet": "FC4926@0.10",
        "fillPressed": "0E1217@0.12", "fillChosen": "0E1217@0.07", "fillHover": "0E1217@0.04", "focusHalo": "FC4926@0.42", "error": "B91C3C",
        "errorHover": "9F1834", "errorPressed": "89152C", "onError": "FFFFFF", "warning": "9D4260", "success": "256E4A", "info": "17646F",
        "ink": "0E1217", "onInk": "F8FAFC",
    ]

    static let dark: [String: String] = [
        "canvas": "0A0E11", "surface": "12171B", "surfacePop": "161C21", "chrome": "1B1E20", "chromeWash": "2B2E2F", "text": "F6F1E9", "textSecondary": "F6F1E9@0.78",
        "textTertiary": "F6F1E9@0.55", "separator": "F6F1E9@0.14", "separatorStrong": "F6F1E9@0.24", "gridLine": "F6F1E9@0.07", "accent": "FC4926",
        "accentHover": "FF7350", "accentPressed": "E23E1D", "onAccent": "0A0E11", "textSelection": "FC4926@0.30", "textSelectionQuiet": "FC4926@0.15",
        "fillPressed": "F6F1E9@0.12", "fillChosen": "F6F1E9@0.07", "fillHover": "F6F1E9@0.04", "focusHalo": "FC4926@0.55", "error": "F2788D",
        "errorHover": "D06779", "errorPressed": "B35968", "onError": "0A0E11", "warning": "D08FA6", "success": "86B89A", "info": "7FBFCA",
        "ink": "F6F1E9", "onInk": "0A0E11",
    ]

    @Test(arguments: [("light", Look.light, TokenTests.light), ("dark", Look.dark, TokenTests.dark)])
    func everyTokenIsTheTables(_ name: String, _ look: Look, _ wanted: [String: String]) {
        let found = Self.table(look)
        #expect(Set(found.keys) == Set(wanted.keys))
        for (token, value) in wanted {
            #expect(found[token] == value, "\(name) \(token) is \(found[token] ?? "missing"), not \(value)")
        }
        var mast = look.palette
        mast.selection = nil
        mast.idleCursor = nil
        #expect(mast == (name == "dark" ? Palette.dark : Palette.light), "\(name): the terminal's colours are Mast's")
    }

    /// The design's type table (`tokens.json`), a style a line: its face, size over line height,
    /// weight, and its letter spacing in ems where it has one.
    static let type = [
        "display serif 30/36 500", "page-title serif 26/32 500", "title serif 22/28 500", "heading serif 18/24 500",
        "body sans 14/22 400", "label sans 13/18 400", "label-strong sans 13/18 600", "small sans 12/16 400", "micro sans 11/14 400",
        "eyebrow mono 10/14 500 0.2em", "code mono 12/18 400", "key mono 11/14 400",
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
        #expect([RowStyle.tree, .sidebar, .list, .touch].map(\.height) == [Look.Size.rowTree, Look.Size.rowSide, Look.Size.rowTwoLine, Look.Size.rowTwoLine])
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
        #expect(TextStyle.eyebrow.kern == 2 && TextStyle.label.kern == 0 && TextStyle.label.weighted(.semibold) == .labelStrong)
    }

    /// The chrome is the look's own ink over its canvas, never a colour of its own: 4 % of the ink in
    /// light (#EFF1F3 exactly: the owner's light chrome of 1 Dec, a step off the card as his frame's
    /// #F4F4F4 is off its white), 7 % in dark (about the design's #1B1F23), and the tab count's
    /// wash twice that; mixed here by hand, so a token set by value fails, and so does a change of
    /// the ink or the canvas the chrome does not follow.
    @Test(arguments: [("light", Look.light, 0.04), ("dark", Look.dark, 0.07), ("light contrasted", Look.light.contrasted(), 0.04), ("dark contrasted", Look.dark.contrasted(), 0.07)])
    func theChromeIsTheLooksInkOverItsCanvas(_ name: String, _ look: Look, _ ink: Double) {
        func mix(_ strength: Double) -> String {
            let over = [(look.canvas.red, look.text.rgb.red), (look.canvas.green, look.text.rgb.green), (look.canvas.blue, look.text.rgb.blue)]
            return over.map { String(format: "%02X", Int((Double($0.0) + (Double($0.1) - Double($0.0)) * strength + 0.5).rounded(.down))) }.joined()
        }
        #expect(Self.hex(look.chrome) == mix(ink), "\(name): the chrome is \(Self.hex(look.chrome)), not the ink at \(ink) over the canvas, \(mix(ink))")
        #expect(Self.hex(look.chromeWash) == mix(2 * ink), "\(name): the wash is \(Self.hex(look.chromeWash)), not the ink at \(2 * ink) over the canvas, \(mix(2 * ink))")
        let design = look.palette.isDark ? RGB(0x1B1F23) : RGB(0xEFF1F3)
        let off = [abs(Int(look.chrome.red) - Int(design.red)), abs(Int(look.chrome.green) - Int(design.green)), abs(Int(look.chrome.blue) - Int(design.blue))].max() ?? 0
        #expect(off <= (look.palette.isDark ? 3 : 0), "\(name): the chrome \(Self.hex(look.chrome)) is \(off) off the design's \(Self.hex(design))")
        let channels = [look.chrome.red, look.chrome.green, look.chrome.blue].map(Int.init)
        #expect((channels.max() ?? 0) - (channels.min() ?? 0) <= 5, "\(name): the chrome \(Self.hex(look.chrome)) is tinted, not grey")
    }

    /// Paper and ink in the tokens, on the ink's grey chrome: the chrome's text reads at 14:1 and more; the
    /// only neutral fills are the pressed one, the loading placeholders and the Account view's header
    /// disc; the wells and a person's initial beside a handle are outlines and ink, never filled;
    /// the card has an outline only in dark; the accent's only tints are the focus halo and selected text; errors are crimson, at
    /// least 20 degrees of hue from the accent.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark), ("light contrasted", Look.light.contrasted()), ("dark contrasted", Look.dark.contrasted())])
    func paperAndInkFillNothingAtRest(_ name: String, _ look: Look) {
        #expect(Self.contrast(look.text.rgb, look.chrome) >= 14, "\(name): text on the chrome is \(Self.contrast(look.text.rgb, look.chrome)):1")
        #expect(look.chrome != look.canvas, "\(name): the chrome is the canvas")
        #expect(look.cardEdge == (look.palette.isDark ? look.separator : nil), "\(name): the card's outline is \(String(describing: look.cardEdge))")
        for (token, tint) in [("fillPressed", look.fillPressed), ("fillChosen", look.fillChosen), ("fillHover", look.fillHover)] {
            #expect(tint.rgb == look.ink && tint.alpha <= 0.12, "\(name) \(token) is \(Self.said(tint))")
        }
        #expect(look.fillHover.alpha < look.fillChosen.alpha && look.fillChosen.alpha < look.fillPressed.alpha, "\(name): pressing a chosen row does not show")
        for (role, mark) in [("well", look.well), ("wellChosen", look.wellChosen), ("avatar", look.avatar)] {
            #expect(mark.fill == nil, "\(name): \(role) is filled")
            let ink = Self.over(mark.ink, look.surface)
            #expect(Self.contrast(ink, look.surface) >= 4.5, "\(name): \(role)'s ink is \(Self.contrast(ink, look.surface)):1")
        }
        #expect(look.wellChosen.edge == look.text && look.well.edge == look.separatorStrong, "\(name): the chosen well is not told apart by its ink outline")
        let accentTints = [look.textSelection, look.focusHalo].filter { $0.rgb == look.accent }
        #expect(accentTints.count == 2 && look.textSelection.alpha < 1)
        let apart = abs(Self.hue(look.error) - Self.hue(look.accent))
        #expect(min(apart, 360 - apart) >= 20, "\(name) error is \(String(format: "%.1f", min(apart, 360 - apart)))° from the accent")
    }

    /// The three neutral fills are the look's ink at 4, 7 and 12 % (the owner's 7 % for what is
    /// chosen, 3 Dec), so on every ground a chosen thing stands on (the chrome under the rail, the
    /// canvas, the panel's surface, what floats) hover, the chosen tile and a press are three
    /// steps a person tells apart: the tile at least 1.15:1 off its ground and 1.06:1 off hover
    /// (1.153 and 1.065 on the light canvas, the least of each; 1.156 and 1.076 on the dark), a
    /// press 1.1:1 off the tile (1.109 on the light surface). It is never the accent.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark), ("light contrasted", Look.light.contrasted()), ("dark contrasted", Look.dark.contrasted())])
    func hoverChosenAndPressedAreThreeStepsOnEveryGround(_ name: String, _ look: Look) {
        #expect([look.fillHover, look.fillChosen, look.fillPressed] == [0.04, 0.07, 0.12].map { Tint(look.ink, alpha: $0) } && look.fillChosen.rgb != look.accent, "\(name): the fills are \([look.fillHover, look.fillChosen, look.fillPressed].map(Self.said))")
        for (groundName, ground) in [("chrome", look.chrome), ("canvas", look.canvas), ("surface", look.surface), ("surfacePop", look.surfacePop)] {
            let tile = Self.over(look.fillChosen, ground), hover = Self.over(look.fillHover, ground), pressed = Self.over(look.fillPressed, ground)
            let steps = (tile: Self.contrast(tile, ground), hover: Self.contrast(hover, ground), apart: Self.contrast(tile, hover), press: Self.contrast(pressed, tile))
            #expect(steps.tile >= 1.15 && steps.apart >= 1.06 && steps.press >= 1.1 && steps.hover < steps.tile, "\(name) on the \(groundName): the tile is \(steps.tile):1 off it and \(steps.apart):1 off hover, hover \(steps.hover):1, a press \(steps.press):1 off the tile")
            #expect(Self.contrast(Self.over(look.text, tile), tile) >= 4.5, "\(name) on the \(groundName): the chosen name on the tile")
        }
    }

    /// The terminal's selection and idle cursor are fixed, opaque colours from the look: selected
    /// text keeps 4.5:1 on any program's colours, as it is drawn in its own.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theTerminalsSelectionIsFixedAndReadable(_ name: String, _ look: Look) throws {
        let selection = try #require(look.palette.selection)
        #expect(selection.background == Self.over(look.textSelection, look.palette.background) && selection.foreground == look.palette.foreground)
        #expect(Self.contrast(selection.foreground, selection.background) >= 4.5, "\(name) selected text is \(Self.contrast(selection.foreground, selection.background)):1")
        #expect(look.palette.idleCursor == Self.over(look.textTertiary, look.palette.background))
    }

    /// Selected text is the text's ink on the accent's tint: AAA (7:1) on the surface and the canvas,
    /// the tint off the ground (1.25:1, what the contract's 0.20 gives in light), and its quiet form for a view without the keys the
    /// same accent at half the strength, still off the ground and plainly quieter.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func selectedTextIsTheAccentsTintAndReadsAtSevenToOne(_ name: String, _ look: Look) {
        #expect(look.textSelection.rgb == look.accent && look.textSelectionQuiet.rgb == look.accent, "\(name): the selection is not the accent's")
        for (groundName, ground) in [("surface", look.surface), ("canvas", look.canvas)] {
            let selected = Self.over(look.textSelection, ground), quiet = Self.over(look.textSelectionQuiet, ground)
            for (form, tint) in [("selected", selected), ("quiet", quiet)] {
                let ratio = Self.contrast(look.text.rgb, tint)
                #expect(ratio >= 7, "\(name) text on the \(form) selection over the \(groundName) is \(String(format: "%.2f", ratio)):1")
            }
            #expect(Self.contrast(selected, ground) >= 1.25, "\(name): the selection over the \(groundName) is \(String(format: "%.3f", Self.contrast(selected, ground))):1 off it")
            #expect(Self.contrast(quiet, ground) >= 1.1 && Self.contrast(selected, quiet) >= 1.1, "\(name): the quiet selection is not between the ground and the tint")
        }
    }

    /// The Account view's header disc, as the page's `.av` draws it: the one initial on the hover
    /// fill (`--hover`, Mast's `--surface-hover`) under a hairline ring (`--sep`), the initial in ink.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theAccountsHeaderDiscIsTheHoverFillUnderAHairline(_ name: String, _ look: Look) {
        #expect(look.headerAvatar == InkMark(fill: look.fillHover, ink: look.text, edge: look.separator), "\(name): \(look.headerAvatar)")
    }

    /// The user menu's turned-over marks (its highlight, its avatar, the chosen Appearance): ink on
    /// warm white in light, warm white on ink in dark, at least 15:1; the rail's user button while
    /// its menu is open is outlined in the secondary ink, never filled.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theMenusTurnedOverMarksAreInkAndPaper(_ name: String, _ look: Look) throws {
        let highlight = look.menuHighlight
        let fill = try #require(highlight.fill)
        #expect(fill == Tint(look.inverse) && highlight.ink == Tint(look.onInverse) && look.menuAvatar == highlight, "\(name)")
        #expect(Self.contrast(look.inverse, look.onInverse) >= 15, "\(name): \(Self.contrast(look.inverse, look.onInverse)):1")
        #expect(look.inverse == look.text.rgb && look.onInverse == (look.palette.isDark ? RGB(0x0E1217) : RGB(0xF6F1E9)))
        #expect(look.railOpen.fill == nil && look.railOpen.edge == look.textSecondary && look.railOpen.ink == look.text)
    }

    /// Increase Contrast reaches the terminal: its idle cursor is the contrasted tertiary ink over the
    /// terminal's background, as the look's own is.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func increaseContrastReachesTheTerminalsIdleCursor(_ name: String, _ look: Look) {
        let strong = look.contrasted()
        #expect(strong.palette.idleCursor == Self.over(strong.textTertiary, strong.palette.background), "\(name): the contrasted idle cursor is \(String(describing: strong.palette.idleCursor))")
    }

    static func hue(_ rgb: RGB) -> Double {
        let (r, g, b) = (Double(rgb.red) / 255, Double(rgb.green) / 255, Double(rgb.blue) / 255)
        let high = max(r, g, b), low = min(r, g, b), span = high - low
        guard span > 0 else { return 0 }
        let sector = high == r ? (g - b) / span : high == g ? (b - r) / span + 2 : (r - g) / span + 4
        return (sector * 60 + 360).truncatingRemainder(dividingBy: 360)
    }

    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func increaseContrastStrengthensEdgesTertiaryTextAndTheHalo(_ name: String, _ look: Look) {
        let strong = look.contrasted()
        let dark = name == "dark"
        let changed = [
            "separator": dark ? "F6F1E9@0.32" : "0E1217@0.30", "separatorStrong": dark ? "F6F1E9@0.50" : "0E1217@0.45",
            "gridLine": dark ? "F6F1E9@0.16" : "0E1217@0.15", "textTertiary": Self.said(look.textSecondary),
            "focusHalo": "FC4926",
        ]
        let before = Self.table(look), after = Self.table(strong)
        for (token, value) in after {
            #expect(value == changed[token] ?? before[token], "\(name) contrasted \(token) is \(value)")
        }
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

    /// Text on every ground a control puts it on: the canvas, the surface, a floating panel, a
    /// chosen row and a hovered one (each over the surface), and a field on a chosen row.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark), ("light contrasted", Look.light.contrasted()), ("dark contrasted", Look.dark.contrasted())])
    func everyTextOnEveryGroundIsFourAndAHalfToOne(_ name: String, _ look: Look) {
        let grounds: [(String, RGB)] = [
            ("canvas", look.canvas), ("surface", look.surface), ("surfacePop", look.surfacePop),
        ]
        let texts: [(String, Tint)] = [
            ("text", look.text), ("textSecondary", look.textSecondary), ("textTertiary", look.textTertiary), ("error", Tint(look.error)),
        ]
        for (groundName, ground) in grounds {
            for (textName, text) in texts {
                let ratio = Self.contrast(Self.over(text, ground), ground)
                #expect(ratio >= 4.5, "\(name) \(textName) on \(groundName) is \(String(format: "%.2f", ratio)):1")
            }
        }
        let selected = Self.over(look.textSelection, look.surface)
        #expect(Self.contrast(Self.over(look.text, selected), selected) >= 4.5, "\(name) selected text, drawn in the text ink")
        let pressed = Self.over(look.fillPressed, look.canvas)
        #expect(Self.contrast(Self.over(look.text, pressed), pressed) >= 4.5, "\(name) a pressed button's label")
    }

    /// A filled button's label is bold, so 3:1 holds it at rest, hovered and pressed; the tooltip's
    /// ink chip is 4.5:1.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func labelsOnFillsAreThreeToOneAndTheTooltipFourAndAHalf(_ name: String, _ look: Look) {
        for fill in [look.accent, look.accentHover, look.accentPressed] {
            #expect(Self.contrast(look.onAccent, fill) >= 3, "\(name) onAccent on \(Self.hex(fill))")
        }
        for fill in [look.error, look.errorHover, look.errorPressed] {
            #expect(Self.contrast(look.onError, fill) >= 3, "\(name) onError on \(Self.hex(fill))")
        }
        #expect(Self.contrast(look.onInk, look.ink) >= 4.5)
    }

    /// The contract's opacity table, and its motion: one strength for what is dimmed, one for a
    /// scrim, which is ink in both looks, as an unfocused pane's wash is its own ground; every duration a view takes, by what it times.
    @Test func dimmingAndMotionAreTheTables() {
        #expect(Look.dim == 0.45 && Look.scrim == 0.3 && Look.unfocused(Look.dark.canvas) == Tint(Look.dark.canvas, alpha: 0.3))
        #expect(Self.said(Look.light.scrim) == "0E1217@0.30" && Self.said(Look.dark.scrim) == "000000@0.30")
        #expect([Look.Timing.fade, Look.Timing.slide, Look.Timing.turn, Look.Timing.pulse, Look.Timing.skeletonDelay, Look.Timing.tooltipDelay, Look.Timing.tooltipWarm, Look.Timing.said] == [0.12, 0.18, 0.7, 1.2, 0.15, 0.4, 1, 1.5])
        #expect([Look.Timing.stagger, Look.Timing.progress, Look.Timing.draw, Look.Timing.drawn, Look.Timing.held, Look.Timing.updated, Look.Timing.changed, Look.Timing.told] == [0.2, 3, 1.8, 0.45, 0.7, 3, 10, 10])
        #expect([Look.Timing.endingSaid, Look.Timing.keep, Look.Timing.second, Look.Timing.ages, Look.Timing.latency, Look.Timing.past] == [0.2, 0.3, 1, 15, 0.5, 0.01])
    }

    /// The contract's shadow table, each layer as its CSS says it (y, blur, spread, colour), and
    /// how far the deeper look's reaches: the room a tooltip and a popover keep around them.
    @Test func theTwoShadowsAreTheTables() {
        func said(_ shadow: Look.Shadow, _ look: Look) -> [String] {
            shadow.layers(look).map { "0 \(Int($0.y)) \(Int($0.blur)) \($0.spread) \(Self.said($0.color))" }
        }
        #expect(Look.Shadow.allCases == [.raised, .floating])
        #expect(said(.raised, .light) == ["0 6 18 0.0 0E1217@0.14", "0 1 2 0.0 0E1217@0.10"])
        #expect(said(.raised, .dark) == ["0 8 22 0.0 000000@0.55", "0 1 2 0.0 000000@0.50"])
        #expect(said(.floating, .light) == ["0 0 0 0.5 0E1217@0.05", "0 4 10 0.0 0E1217@0.07", "0 14 36 0.0 0E1217@0.14"])
        #expect(said(.floating, .dark) == ["0 0 0 1.0 000000@0.50", "0 6 14 0.0 000000@0.35", "0 18 44 0.0 000000@0.50"])
        #expect(Look.Shadow.raised.reach == 30 && Look.Shadow.floating.reach == 62)
    }

    /// The contract's corner table: one family of a control's 6, a box's 10 and a mark's 4 in a
    /// line of text, half a mark's for a state mark, half the short side for a disc. What stands
    /// within 8 pt inside a box's edge takes the box's corner less its inset and never less than its
    /// own step; farther in, its own. A ring round a box takes the box's corner and its reach.
    @Test func cornersComeFromOneFamily() {
        #expect([Look.Corner.control, Look.Corner.panel, Look.Corner.mark, Look.Corner.stateMark] == [6, 10, 4, 2])
        #expect([Look.Corner.full(6), Look.Corner.full(28)] == [3, 14])
        #expect([Look.Corner.inside(Look.Corner.panel, inset: Look.hairline), Look.Corner.inside(Look.Corner.panel, inset: 8), Look.Corner.inside(Look.Corner.panel, inset: 12)] == [9, 6, 6])
        #expect(Look.Corner.inside(Look.Corner.control, inset: 4, own: Look.Corner.mark) == 4)
        #expect(Look.Corner.panel + StateMarkPaint.ringReach == 13)
    }
}
