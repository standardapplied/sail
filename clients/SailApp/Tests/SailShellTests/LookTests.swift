import CryptoKit
import Foundation
import AppKit
import SailControls
import CoreText
import SailFiles
import SailControls
import SailAPI
import SailChat
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTestPasskey
import SailTerminalView
import SailVT
import Testing

/// S8 and scenario 19: every text-on-surface pair of the look is 4.5:1 or better, dark and light;
/// text on the accent fill, white in the light appearance, is large text and 3:1 or better; no
/// source of the app names the system's accent; and the window's chrome is the look's.
@Suite struct LookTests {
    init() {
        ExitWatch.install()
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

    @Test(arguments: [("dark", Look.dark), ("light", Look.light)])
    func everyTextOnEverySurfaceIsFourAndAHalfToOne(_ name: String, _ look: Look) {
        let surfaces = [("canvas", look.canvas), ("surface", look.surface)]
        let texts: [(String, Tint)] = [("text", look.text), ("textSecondary", look.textSecondary)]
        for (surfaceName, surface) in surfaces {
            for (textName, text) in texts {
                let ratio = Self.contrast(text.over(surface), surface)
                #expect(ratio >= 4.5, "\(name) \(textName) on \(surfaceName) is \(String(format: "%.2f", ratio)):1")
            }
        }
    }

    /// White on terracotta is 3.43:1, so the one pair under 4.5:1 is held to the large-text bound by
    /// name, and the only text drawn on an accent fill, the primary button's label, is bold (HIG
    /// Accessibility: bold text at any size, 3:1).
    @MainActor @Test func textOnTheAccentIsLargeTextAtThreeToOne() throws {
        #expect(Look.dark.accent == RGB(0xFC4926) && Look.light.accent == RGB(0xFC4926))
        #expect(Look.dark.onAccent == RGB(0x0A0E11) && Look.light.onAccent == RGB(0xFFFFFF))
        let dark = Self.contrast(Look.dark.onAccent, Look.dark.accent), light = Self.contrast(Look.light.onAccent, Look.light.accent)
        #expect(dark >= 4.5, "dark onAccent on accent is \(dark)")
        #expect(light >= 3 && light < 3.5, "light onAccent on accent is \(light)")
        for look in [Look.dark, Look.light] {
            let paint = ButtonPaint(.primary, ButtonState(), look: look)
            #expect(paint.strong, "the accent label is not large text")
            #expect(paint.fill == Tint(look.accent) && paint.label == Tint(look.onAccent))
        }
    }

    /// The Files panel's line is its words alone, in both looks: no square before them, quiet or
    /// bad, the words starting where the line's content does.
    @MainActor @Test func theFilesLineIsItsWordsAlone() throws {
        for look in [Look.dark, Look.light] {
            let files = FilesLineView(look: look)
            files.frame = NSRect(x: 0, y: 0, width: 320, height: 40)
            let band = NSRect(x: 0, y: 0, width: 320, height: FilesLineView.above + TextStyle.small.size * 1.25)
            for mark in [FilesLine.Mark.none, .bad] {
                files.show(FilesLine(words: "", mark: mark, dims: true), starting: false)
                #expect(try ChatPaneTests.ink(in: files, band) == nil, "\(mark): the line draws a mark without words")
                files.show(FilesLine(words: "Not live since 3:15 AM. Reconnecting.", mark: mark, dims: true), starting: false)
                let words = try #require(try ChatPaneTests.ink(in: files, band))
                #expect(words.lowerBound < FilesLineView.margin + FilesLineView.inset + 2, "\(mark): the words start at \(words.lowerBound)")
            }
        }
    }

    /// The Mac's Increase Contrast gives the contrasted look, in either appearance; off, the look itself.
    @MainActor @Test func increaseContrastGivesTheContrastedLook() throws {
        let light = try #require(NSAppearance(named: .aqua)), dark = try #require(NSAppearance(named: .darkAqua))
        #expect(Look.of(light, contrast: true) == Look.light.contrasted() && Look.of(dark, contrast: true) == Look.dark.contrasted())
        #expect(Look.of(light, contrast: false) == .light && Look.of(dark, contrast: false) == .dark)
    }

    @Test func noSourceOfTheAppNamesTheSystemAccent() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources")
        var read = 0
        for target in ["SailLook", "SailShell", "../../SailKit/Sources/SailAccount", "Sail", "SailTerminalView", "../../SailKit/Sources/SailRenderer", "SailControls"] {
            let directory = sources.appending(path: target)
            for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) where name.hasSuffix(".swift") {
                let text = try String(contentsOf: directory.appending(path: name), encoding: .utf8)
                read += 1
                for word in ["controlAccentColor", "accentColor", "AppleAccentColor", "selectedContentBackgroundColor", "keyboardFocusIndicatorColor"] {
                    #expect(!text.contains(word), "\(target)/\(name) names \(word)")
                }
            }
        }
        #expect(read >= 19)
    }

    /// The accent the bundle declares to macOS, the colour set its Info.plist names, is the look's
    /// accent in each look, so what macOS draws in it (a menu's highlight) cannot drift from ours.
    @Test func theAccentDeclaredToMacOSIsTheLooks() throws {
        let ci = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "ci")
        let name = try #require(NSDictionary(contentsOf: ci.appending(path: "Info.plist"))?["NSAccentColorName"] as? String)
        let set = try JSONSerialization.jsonObject(with: Data(contentsOf: ci.appending(path: "Assets.xcassets/\(name).colorset/Contents.json"))) as? [String: Any]
        let colours = try #require(set?["colors"] as? [[String: Any]])
        func declared(dark: Bool) -> RGB? {
            let entry = colours.first { (($0["appearances"] as? [[String: String]])?.contains { $0["value"] == "dark" } ?? false) == dark }
            guard let colour = entry?["color"] as? [String: Any], colour["color-space"] as? String == "srgb", let parts = colour["components"] as? [String: String],
                  parts["alpha"].flatMap(Double.init) == 1
            else { return nil }
            let channels = ["red", "green", "blue"].compactMap { parts[$0].flatMap { $0.hasPrefix("0x") ? UInt8($0.dropFirst(2), radix: 16) : nil } }
            return channels.count == 3 ? RGB(red: channels[0], green: channels[1], blue: channels[2]) : nil
        }
        #expect(colours.count == 2 && declared(dark: false) == Look.light.accent && declared(dark: true) == Look.dark.accent,
                "\(name) declares \(String(describing: declared(dark: false))) light and \(String(describing: declared(dark: true))) dark")
    }

    /// One state mark (clients/DESIGN.md): its shape is drawn in `StateMark` and nowhere else. No
    /// other source names its corner or its hairline, and a round shape is drawn only by the files
    /// named here, none of which says a state with it but the state glyphs' one view: a spinner's
    /// ring, an avatar's disc, a build step still to come, a radio. The state glyphs draw theirs from
    /// the kit's parts through `Draw.status` alone (StatusGlyphView.swift), which `theStateGlyphsAreDrawnInOnePlace` keeps so.
    @Test func noViewOutsideTheKitDrawsAStateMark() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources")
        let round = ["SailControls/Spinner.swift", "SailControls/Marks.swift", "SailShell/UserMenu.swift", "SailShell/BuildCard.swift", "SailControls/ChoiceRow.swift", "SailShell/StateGlyph.swift"]
        var read = 0
        for target in ["SailLook", "SailShell", "Sail", "SailControls", "SailDrive", "SailTerminalView"] {
            let directory = sources.appending(path: target)
            for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) where name.hasSuffix(".swift") {
                let text = try String(contentsOf: directory.appending(path: name), encoding: .utf8), file = "\(target)/\(name)"
                read += 1
                for word in ["Corner.stateMark", "StateMarkPaint.radius", "StateMarkPaint.line"] where file != "SailControls/Marks.swift" {
                    #expect(!text.contains(word), "\(file) draws a state mark by hand (\(word)); use StateMark")
                }
                for word in ["ovalIn:", "ellipseIn:"] where !round.contains(file) {
                    #expect(!text.contains(word), "\(file) draws a disc (\(word)); a state is said by StatusGlyphView or StateMark")
                }
            }
        }
        #expect(read >= 19)
    }

    /// An image is drawn when it is made, through the one way a mark becomes an image: an image
    /// left holding a drawing handler is drawn when and where AppKit pleases, and a main-actor
    /// handler called off the main thread traps.
    @Test func noSourceLeavesAnImageToBeDrawnLater() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources")
        var read = 0
        for target in ["SailLook", "SailShell", "../../SailKit/Sources/SailAccount", "Sail", "SailTerminalView", "../../SailKit/Sources/SailRenderer", "SailControls"] {
            let directory = sources.appending(path: target)
            for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) where name.hasSuffix(".swift") && name != "MarkImage.swift" {
                let text = try String(contentsOf: directory.appending(path: name), encoding: .utf8)
                read += 1
                for word in ["flipped: true) {", "flipped: false) {", "drawingHandler:"] {
                    #expect(!text.contains(word), "\(target)/\(name) leaves an image to be drawn later (\(word)); draw it with MarkImage")
                }
            }
        }
        #expect(read >= 19)
    }

    /// The file pane reads its view's whole text only through `wholeText`, which counts it: no
    /// other `editor.string` or `textStorage?.string` in its source, so no key path walks the text
    /// unseen by `aKeyNeverReadsTheWholeText`.
    @Test func theWholeTextIsReadOnlyThroughItsOneAccessor() throws {
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/SailShell/FilePane.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let accessor = try #require(text.range(of: "private var wholeText: String {"), "FilePane has no wholeText")
        let body = try #require(text.range(of: "\n    }\n", range: accessor.upperBound ..< text.endIndex))
        let outside = String(text[..<accessor.lowerBound]) + String(text[body.upperBound...])
        for read in ["editor.string", "textStorage?.string", "textStorage!.string", ".textStorage.string"] {
            #expect(!outside.contains(read), "FilePane reads \(read) outside wholeText")
        }
        #expect(text[accessor.upperBound ..< body.lowerBound].contains("editor.string"))
    }

    @Test func theTitleFontIsThePinnedNewsreaderMedium() throws {
        let fonts = Self.fonts
        let pins = [
            "Newsreader16pt-Medium.ttf": "ee2f66ee4c6c313acf211c952211f8c6c0c0d9fa6a17cd0ec0ceba13418b1aed",
            "Newsreader-OFL.txt": "fdfad38143ec470553cae82a1e45320bdd1b9ec70415d37bd0171051d8a4ded8",
        ]
        for (file, pin) in pins {
            let digest = SHA256.hash(data: try Data(contentsOf: fonts.appending(path: file)))
            #expect(digest.map { String(format: "%02x", $0) }.joined() == pin, "\(file) is not the pinned Newsreader file")
        }
        let title = try TitleFont(directory: fonts).font(.title)
        #expect(CTFontGetSize(title) == 22)
    }

    /// Each face sets its own styles at their own size and weight, and no other face's: the system's
    /// face for the interface, with digits of one width where a number changes in place; JetBrains
    /// Mono in the weight's own file; Newsreader, which has the one weight and, for a tooltip's words
    /// alone, the label's size. A maker's argument is its face's style by type, so the sizes a face
    /// can be set at are the ones listed here and a thirteenth does not compile. A spacer's font is
    /// 1 pt.
    @Test func eachFaceSetsItsOwnStylesAtTheirSizeAndWeight() throws {
        let mono = try LabelFont(directory: Self.fonts), title = try TitleFont(directory: Self.fonts)
        let interface: (TextStyle<TextFace.Sans>) -> NSFont = NSFont.interface, digits: (TextStyle<TextFace.Sans>) -> NSFont = NSFont.digits
        let code: (TextStyle<TextFace.Mono>) -> CTFont = mono.font, serif: (TextStyle<TextFace.Serif>) -> CTFont = title.font
        #expect(TextStyle<TextFace.Sans>.named.map { Double(interface($0.style).pointSize) } == [14, 13, 13, 12, 11] && TextStyle<TextFace.Sans>.named.map { Double(digits($0.style).pointSize) } == [14, 13, 13, 12, 11])
        #expect(TextStyle<TextFace.Serif>.named.map { Double((serif($0.style) as NSFont).pointSize) } == [30, 26, 22, 18] && TextStyle<TextFace.Mono>.named.map { Double((code($0.style) as NSFont).pointSize) } == [10, 12, 11])
        #expect(TextStyle<TextFace.Serif>.named.allSatisfy { (serif($0.style) as NSFont).familyName == TitleFont.family })
        #expect(NSFont.interface(.label) == NSFont.systemFont(ofSize: 13, weight: .regular) && NSFont.interface(.labelStrong) == NSFont.systemFont(ofSize: 13, weight: .semibold))
        #expect(NSFont.interface(.small.weighted(.medium)) == NSFont.systemFont(ofSize: 12, weight: .medium) && NSFont.interface(.body) == NSFont.systemFont(ofSize: 14, weight: .regular))
        #expect(NSFont.digits(.micro) == NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular) && NSFont.digits(.labelStrong) == NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold))
        #expect(NSFont.spacer.pointSize == 1)
        let faces: [(TextStyle<TextFace.Mono>, String, Double)] = [
            (.code, "JetBrainsMono-Regular", 12), (.key, "JetBrainsMono-Regular", 11), (.eyebrow, "JetBrainsMono-Medium", 10), (TilePaint.letter, "JetBrainsMono-SemiBold", 12),
        ]
        for (style, face, points) in faces {
            let font = mono.font(style) as NSFont
            #expect(font.fontName == face && Double(font.pointSize) == points && LabelFont.face(style.weight) == face, "\(style) is \(font.fontName) at \(font.pointSize) pt")
        }
        let tooltip = title.tooltip as NSFont
        #expect(tooltip.familyName == TitleFont.family && Double(tooltip.pointSize) == TooltipStyle.words.size, "a tooltip's words are \(tooltip.fontName) at \(tooltip.pointSize) pt")
    }

    /// A line is as tall as its style says wherever text is set, and letters are spaced only where
    /// the style spaces them: by the one setting, and so by the conversation's makers.
    @MainActor @Test func aLineIsAsTallAsItsStyleSaysAndLettersAreSpacedOnlyByTheStyle() throws {
        let mono = try LabelFont(directory: Self.fonts), titles = try TitleFont(directory: Self.fonts), ink = ChatInk(look: .light, mono: mono)
        func line(_ said: NSAttributedString?) -> Double? {
            guard let said, said.length > 0, let lines = said.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle, lines.minimumLineHeight == lines.maximumLineHeight else { return nil }
            return Double(lines.minimumLineHeight)
        }
        func kern(_ said: NSAttributedString) -> Double? {
            said.attribute(.kern, at: 0, effectiveRange: nil) as? Double
        }
        for (name, style) in TextStyle<TextFace.Sans>.named {
            let said = TextSetting.interface(style).said("a", Look.light.text)
            #expect(line(said) == style.lineHeight && kern(said) == nil && said.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == .interface(style), "\(name)")
        }
        for (name, style) in TextStyle<TextFace.Serif>.named {
            let said = TextSetting.title(style, titles).said("a", Look.light.text, alignment: .center)
            #expect(line(said) == style.lineHeight && kern(said) == nil && (said.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.alignment == .center, "\(name)")
        }
        for (name, style) in TextStyle<TextFace.Mono>.named {
            let said = TextSetting.mono(style, mono).said("a", Look.light.text)
            #expect(line(said) == style.lineHeight && kern(said) == (style.tracking == 0 ? nil : style.kern), "\(name)")
        }
        #expect(kern(TextSetting.mono(.eyebrow, mono).said("a", Look.light.text)) == 2, "the eyebrow's letters are 0.2 em apart")
        #expect(line(ink.inline("said `code` so", .interface(.body), ink: Look.light.text)) == 22 && line(ink.inline("`code` first", .interface(.small), ink: Look.light.text)) == 16)
        #expect(line(Paragraph(.heading(level: 2, text: "Berths"), ink: ink).text.textStorage) == 22 && line(Paragraph(.paragraph("Berths"), ink: ink).text.textStorage) == 22)
        #expect(line(ink.code.said("let a = 1", Look.light.text)) == 18)
    }

    /// Text that was once a size or a weight of its own is a style of the scale: a heading in what
    /// an agent says, at every level, and a word it stressed are the body's size in semibold, the
    /// weight of a title in a line; the conflict sheet is headed as every sheet is, in the serif's
    /// `heading`; and a code block's head is the one eyebrow, in capitals at its letter spacing.
    @MainActor @Test func aHeadingASheetsTitleAndACodeBlocksHeadAreStylesOfTheScale() throws {
        let mono = try LabelFont(directory: Self.fonts), titles = try TitleFont(directory: Self.fonts), ink = ChatInk(look: .light, mono: mono)
        let strong = NSFont.interface(.body.weighted(.semibold))
        for level in 1 ... 3 {
            let heading = Paragraph(.heading(level: level, text: "Berths"), ink: ink)
            #expect(heading.text.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == strong, "a level \(level) heading is not the body in semibold")
        }
        let stressed = ink.inline("a **b** *c*", .interface(.body), ink: Look.light.text)
        #expect(stressed.string == "a b c" && stressed.attribute(.font, at: 2, effectiveRange: nil) as? NSFont == strong, "a stressed word is not semibold")
        let slanted = try #require(stressed.attribute(.font, at: 4, effectiveRange: nil) as? NSFont)
        #expect(slanted.fontDescriptor.symbolicTraits.contains(.italic) && slanted.pointSize == strong.pointSize)
        let sheet = ConflictSheet(name: "tide.ts", theirs: "theirs\n", theirsRead: Date(), yours: "mine\n", deleted: false, look: .light, mono: mono, titleFont: titles)
        #expect(sheet.heading.font?.familyName == TitleFont.family && sheet.heading.font.map { Double($0.pointSize) } == TextStyle.heading.size, "the conflict sheet is headed in \(String(describing: sheet.heading.font))")
        let head = try #require(CodeBlock(language: "kotlin", text: "val a = 1", ink: ink).subviews.compactMap { $0 as? NSTextField }.first { !$0.stringValue.isEmpty })
        let said = head.attributedStringValue
        #expect(head.stringValue == "KOTLIN" && said.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == mono.font(.eyebrow) as NSFont)
        #expect(said.attribute(.kern, at: 0, effectiveRange: nil) as? Double == TextStyle.eyebrow.kern, "a code block's head is not at the eyebrow's letter spacing")
    }

    /// AppKit draws a push button answering Return as the window's default, in the system accent:
    /// no button of the window answers Return unless it draws itself in the Sail accent.
    @MainActor @Test(arguments: [("dark", Look.dark), ("light", Look.light)])
    func noButtonIsTheSystemDrawnDefault(_ name: String, _ look: Look) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-default-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let passkey = SoftwarePasskey(file: folder.appending(path: "passkey.json"))
        let shell = try ShellApp(fonts: Self.fonts, helper: nil, look: look, passkeys: { _ in passkey }, defaults: ReattachTests.defaults())
        func buttons(_ view: NSView) -> [NSButton] {
            ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons)
        }
        var walked = 0
        for pane in [shell.account, shell.thisMac, shell.thisMac.strip] as [NSView] {
            for button in buttons(pane) {
                walked += 1
                #expect(button.keyEquivalent != "\r" || button is SailButton, "\(name): \(button.title) is the system-drawn default")
            }
        }
        #expect(walked >= 4)
    }

    /// The rail's Sessions icon as drawn in `ink`: the design's chat over a terminal, at the rail's size.
    @MainActor static func chatOverTerminal(_ ink: Tint) -> Data? {
        MarkImage.image(.chatOverTerminal, side: Rail.drawn, ink: ink, scale: 2).tiffRepresentation
    }

    /// How wide `image` draws: the columns holding ink, read at 2 px a point.
    static func inkWidth(_ image: NSImage) -> Double {
        let size = image.size, scale = 2.0
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(Double(size.width) * scale), pixelsHigh: Int(Double(size.height) * scale), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return 0 }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        let inked = (0 ..< bitmap.pixelsWide).filter { x in (0 ..< bitmap.pixelsHigh).contains { (bitmap.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.5 } }
        guard let first = inked.first, let last = inked.last else { return 0 }
        return Double(last - first + 1) / scale
    }

    /// The rail's chosen item, each in turn, with Channels and the Inbox and without, both looks,
    /// both directions, at 1x and 2x: one item, on the chosen tile `air` in from both sides, its icon
    /// in full ink and the others' quiet; one
    /// under the pointer on the lighter hover fill, the third bare; the rail holds its tiles and
    /// buttons and nothing else, and no tile has an accent pixel. Each tile's own layer is drawn on
    /// the chrome, as a rail outside a shown window composites no subview's layer.
    @MainActor @Test(arguments: [("dark", Look.dark), ("light", Look.light)])
    func theRailsChosenItemIsAQuietTile(_ name: String, _ look: Look) throws {
        func over(_ tint: Tint) -> RGB {
            tint.rgb.blended(toward: look.chrome, by: 1 - tint.alpha)
        }
        func apart(_ one: RGB, _ other: RGB) -> Int {
            [abs(Int(one.red) - Int(other.red)), abs(Int(one.green) - Int(other.green)), abs(Int(one.blue) - Int(other.blue))].max() ?? 0
        }
        let (tile, hover) = (over(look.fillChosen), over(look.fillHover))
        #expect(apart(hover, look.chrome) >= 6 && apart(tile, hover) >= 6 && apart(tile, look.chrome) > apart(hover, look.chrome), "\(name): the tile \(tile), hover \(hover) and the chrome \(look.chrome) are not a step apart each")
        for (direction, channels) in [(NSUserInterfaceLayoutDirection.leftToRight, false), (.rightToLeft, false), (.leftToRight, true)] {
            let rail = Rail(look: look, items: Rail.Item.shown(channels: channels))
            rail.userInterfaceLayoutDirection = direction
            rail.frame = NSRect(x: 0, y: 0, width: Rail.width, height: 400)
            let washes = try rail.items.map { try #require(rail.wash($0)) }
            #expect(rail.subviews.allSatisfy { view in view is RailButton || washes.contains { $0 === view } }, "\(name): the rail holds \(rail.subviews.map { type(of: $0) })")
            for item in rail.items {
                rail.show(item)
                let other = try #require(rail.items.first { $0 != item }), pointed = try #require(rail.button(other) as? RailButton)
                Hover.put(over: pointed, true)
                defer { Hover.put(over: pointed, false) }
                rail.layoutSubtreeIfNeeded()
                let filled = rail.items.filter { rail.wash($0)?.layer?.backgroundColor == NSColor(look.fillChosen).cgColor }
                #expect(rail.selected == item && filled == [item], "\(name) \(item): the chosen tile is under \(filled)")
                for each in rail.items {
                    let ink = each == item || each == other ? look.text : look.textSecondary
                    let image = rail.button(each)?.image
                    let inked = each.symbol.map { image === SymbolInk.image($0, points: Rail.points, weight: .regular, colour: ink, accessibility: each.title) }
                    let drawn = each.drawn.map { image?.tiffRepresentation == MarkImage.image($0, side: Rail.drawn, ink: ink, scale: 2).tiffRepresentation }
                    #expect(inked ?? drawn ?? false, "\(name) \(item): \(each)'s icon is not in its ink")
                }
                let chosen = try #require(rail.wash(item)).frame
                #expect(near(chosen.minX, Rail.air) && near(Rail.width - Double(chosen.maxX), Rail.air), "\(name) \(item) \(direction): the tile \(chosen) keeps no \(Rail.air) pt of chrome from the rail's sides")
                for each in rail.items {
                    let wanted = each == item ? tile : each == other ? hover : look.chrome
                    let wash = try #require(rail.wash(each)), side = Double(wash.bounds.width)
                    for scale in [1.0, 2.0] {
                        let drawn = try JoinedTabTests.Drawn(try #require(wash.layer), size: wash.bounds.size, shift: 0, scale: scale, ground: look.chrome, row: look.chrome)
                        let middle = drawn.at(side / 2, side / 2), corner = drawn.at(0, 0)
                        #expect(apart(middle, wanted) <= 2, "\(name) \(item) \(direction) at \(scale)x: \(each)'s tile is \(middle), not \(wanted)")
                        #expect(each != item || apart(corner, look.chrome) < apart(tile, look.chrome), "\(name) \(item) at \(scale)x: the tile's corner \(corner) is not rounded")
                        var accented = 0
                        for x in stride(from: 0.0, to: side, by: 1 / scale) {
                            for y in stride(from: Look.hairline, to: side, by: 1 / scale) {
                                let pixel = drawn.at(x, y)
                                if Int(pixel.red) - Int(pixel.green) >= 12 && Int(pixel.red) - Int(pixel.blue) >= 18 { accented += 1 }
                            }
                        }
                        #expect(accented == 0, "\(name) \(item) at \(scale)x: \(accented) accent pixels in \(each)'s tile")
                    }
                }
            }
        }
    }

    /// A: the title bar is transparent over a full-size content view, the platform's buttons in
    /// place; under it the rail is clear over the chrome, one flat fill, and the row beside it in the
    /// account's surface, or for "This Mac" in the tabs' `chrome` (the layers' own colours; the drive
    /// checks the pixels of the running window).
    @MainActor @Test(arguments: [("dark", Look.dark), ("light", Look.light)])
    func theTitleBarShowsTheRailAndThePanesSurface(_ name: String, _ look: Look) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-look-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let passkey = SoftwarePasskey(file: folder.appending(path: "passkey.json"))
        let shell = try ShellApp(fonts: Self.fonts, helper: nil, look: look, passkeys: { _ in passkey }, defaults: ReattachTests.defaults())
        let window = shell.window
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.titlebarAppearsTransparent)
        #expect(window.titleVisibility == .hidden)
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            #expect(window.standardWindowButton(button).map { !$0.isHidden } == true, "\(name): the window lacks its \(button) button")
        }
        let content = try #require(window.contentView)
        #expect(window.contentLayoutRect.height < content.bounds.height, "\(name): the content view does not reach under the title bar")
        #expect(shell.rail.layer?.backgroundColor == NSColor.clear.cgColor, "\(name): the rail hides the chrome")
        shell.select(.sessions)
        shell.window.contentView?.layoutSubtreeIfNeeded()
        let wash = try #require(shell.rail.chosenWash)
        #expect(near(wash.size.width, Rail.wash) && near(wash.size.height, Rail.wash) && wash.colour == NSColor(look.fillChosen).cgColor, "\(name): the rail's chosen tile is \(wash)")
        let washed = try #require(shell.rail.wash(.sessions)).frame
        #expect(near(washed.minX, Rail.air) && near(Rail.width - washed.maxX, Rail.air), "\(name): the chosen tile \(washed) keeps no \(Rail.air) pt of chrome from the rail's sides")
        for item in shell.rail.items {
            let button = try #require(shell.rail.button(item)), wash = try #require(shell.rail.wash(item))
            #expect(near(button.frame.midX, Rail.width / 2) && near(wash.frame.midX, Rail.width / 2), "\(name): \(item) is not centred in the rail: \(button.frame), its wash \(wash.frame)")
        }
        let row = Double(content.bounds.height - window.contentLayoutRect.maxY)
        for full in [true, false] {
            shell.placeTheBand(fullScreen: full)
            content.layoutSubtreeIfNeeded()
            #expect(near(shell.rail.frame.width, Rail.width), "\(name) full \(full): the rail is \(shell.rail.frame.width) pt wide, not \(Rail.width), under a \(row) pt title row")
        }
        let sessions = try #require(shell.rail.button(.sessions))
        #expect(sessions.tip == "Sessions", "\(name): the rail's second item is \(sessions.tip ?? "")")
        #expect(sessions.image?.tiffRepresentation == Self.chatOverTerminal(look.text), "\(name): Sessions is not the chat over a terminal")
        let widths = shell.rail.items.compactMap { shell.rail.button($0)?.image.map(Self.inkWidth) }
        let neighbours = [widths.first, widths.last].compactMap(\.self), drawn = widths.count == 3 ? widths[1] : 0
        #expect(drawn <= (neighbours.max() ?? 0) + 0.5 && drawn >= (neighbours.min() ?? 0) - 0.5, "\(name): the rail's icons draw \(widths) pt wide")
        #expect(near(wash.button.width, Rail.width) && near(wash.button.height, Rail.item) && near(wash.button.maxY, washed.maxY),
                "\(name): the button's frame \(wash.button) is not the rail's width, its tile over its word")
        for item in [Rail.Item.account, .sessions] {
            shell.select(item)
            #expect(content.layer?.backgroundColor == NSColor(look.chrome).cgColor, "\(name) \(item): the band under the title bar is not the chrome")
        }
    }

    static let fonts = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fonts")

    /// Focus and selection are the look's, never the system's: the welcome's field being edited has
    /// the system's ring off, text selected in it is on the selection fill, and its caret is the
    /// accent; Return in the address field sends Continue and in
    /// the ticket field Create Passkey, through the field's own action, with no button answering
    /// Return.
    @MainActor @Test(arguments: [("dark", Look.dark), ("light", Look.light)])
    func focusSelectionAndReturnAreTheLooks(_ name: String, _ look: Look) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-focus-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let passkey = SoftwarePasskey(file: folder.appending(path: "passkey.json"))
        let shell = try ShellApp(fonts: Self.fonts, helper: nil, look: look, passkeys: { _ in passkey }, defaults: ReattachTests.defaults())
        shell.select(.workspaces)
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let welcome = shell.welcome
        let address = welcome.addressField, ticket = welcome.ticketField
        let plane = try ControlPlane(address: "https://sail.example.com")
        for (field, action, screen) in [(address, #selector(WelcomeView.reach(_:)), Welcome(plane: nil, person: nil, on: .mac)), (ticket, #selector(WelcomeView.createPasskey(_:)), Welcome(plane: plane, person: nil, on: .mac))] {
            welcome.show(screen)
            #expect(shell.window.makeFirstResponder(field.field), "\(name): the field took no focus")
            let editor = try #require(field.field.currentEditor() as? NSTextView)
            #expect(field.field.focusRingType == .none)
            #expect(editor.selectedTextAttributes[.backgroundColor] as? NSColor == NSColor(look.textSelection))
            #expect(editor.insertionPointColor == NSColor(Tint(look.accent)))
            #expect(field.field.action == action && field.field.target === welcome, "\(name): Return in the field does not send \(action)")
            #expect(welcome.primary.keyEquivalent.isEmpty, "\(name): \(welcome.primary.title) answers Return")
        }
    }

    static func hex(_ rgb: RGB) -> UInt32 {
        UInt32(rgb.red) << 16 | UInt32(rgb.green) << 8 | UInt32(rgb.blue)
    }
}

extension Tint {
    /// This tint drawn over the opaque `base`.
    func over(_ base: RGB) -> RGB {
        func mix(_ top: UInt8, _ bottom: UInt8) -> UInt8 {
            UInt8((Double(top) * alpha + Double(bottom) * (1 - alpha)).rounded())
        }
        return RGB(red: mix(rgb.red, base.red), green: mix(rgb.green, base.green), blue: mix(rgb.blue, base.blue))
    }
}
