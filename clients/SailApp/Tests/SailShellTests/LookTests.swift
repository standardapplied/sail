import CryptoKit
import Foundation
import AppKit
import SailControls
import CoreText
import SailFiles
import SailControls
import SailAPI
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
            #expect(paint.bold, "the accent label is not large text")
            #expect(paint.fill == Tint(look.accent) && paint.label == Tint(look.onAccent))
        }
    }

    /// The control plane's line in the user menu is words alone, in both looks and directions: the
    /// address from the line's start and no square; nothing more while connected, "Reconnecting" in
    /// the tertiary ink, "Can’t reach" in crimson, and nothing drawn but the word.
    @MainActor @Test func theControlPlanesLineIsWordsAlone() throws {
        let mono = try LabelFont(directory: Self.fonts)
        for look in [Look.dark, Look.light] {
            for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
                let plane = ControlPlaneRow(look: look, mono: mono)
                plane.userInterfaceLayoutDirection = direction
                plane.frame = NSRect(x: 0, y: 0, width: 240, height: plane.height)
                let said: [(UserMenuContent.Plane, String?, Tint?)] = [(.connected, nil, nil), (.reconnecting, "Reconnecting", look.textTertiary), (.unreachable, "Can’t reach", Tint(look.error))]
                for (state, words, ink) in said {
                    plane.show(address: "", plane: state)
                    plane.layoutSubtreeIfNeeded()
                    let drawn = try ChatPaneTests.ink(in: plane, plane.bounds), word = plane.state
                    guard let words, let tint = ink else {
                        #expect(drawn == nil && word.isHidden, "\(state), \(direction): the line draws \(String(describing: drawn))")
                        continue
                    }
                    #expect(!word.isHidden && word.stringValue == words && word.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor(tint))
                    let span = try #require(drawn)
                    #expect(span.lowerBound >= Double(word.frame.minX) && span.upperBound <= Double(word.frame.maxX), "\(state), \(direction): ink at \(String(describing: drawn)) outside the word's \(word.frame)")
                }
                plane.show(address: "main.acme.dev", plane: .connected)
                plane.layoutSubtreeIfNeeded()
                let address = plane.address.frame
                #expect(direction == .leftToRight ? address.minX == 0 : address.maxX == plane.bounds.maxX, "\(direction): the address stands at \(address)")
            }
        }
    }

    /// The Files panel's line is its words alone, in both looks: no square before them, quiet or
    /// bad, the words starting where the line's content does.
    @MainActor @Test func theFilesLineIsItsWordsAlone() throws {
        for look in [Look.dark, Look.light] {
            let files = FilesLineView(look: look)
            files.frame = NSRect(x: 0, y: 0, width: 320, height: 40)
            let band = NSRect(x: 0, y: 0, width: 320, height: FilesLineView.above + Look.Step.footnote.points * 1.25)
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
        for target in ["SailLook", "SailShell", "SailAccount", "Sail", "SailTerminalView", "SailRenderer", "SailControls"] {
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

    /// An image is drawn when it is made, through the one way a mark becomes an image: an image
    /// left holding a drawing handler is drawn when and where AppKit pleases, and a main-actor
    /// handler called off the main thread traps.
    @Test func noSourceLeavesAnImageToBeDrawnLater() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources")
        var read = 0
        for target in ["SailLook", "SailShell", "SailAccount", "Sail", "SailTerminalView", "SailRenderer", "SailControls"] {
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
        let title = try TitleFont(directory: fonts).font(.title2)
        #expect(CTFontGetSize(title) == 22)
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

    /// The rail's chosen item, each in turn, both looks, both directions, at 1x and 2x: one item,
    /// on the chosen tile `air` in from both sides, its icon in full ink and the others' quiet; one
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
        #expect(apart(tile, look.chrome) >= 2 * apart(hover, look.chrome) - 1 && apart(tile, hover) >= 6, "\(name): the tile \(tile), hover \(hover) and the chrome \(look.chrome) are not a step apart each")
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let rail = Rail(look: look)
            rail.userInterfaceLayoutDirection = direction
            rail.frame = NSRect(x: 0, y: 0, width: rail.width, height: 400)
            let washes = try Rail.Item.allCases.map { try #require(rail.wash($0)) }
            #expect(rail.subviews.allSatisfy { view in view is RailButton || washes.contains { $0 === view } }, "\(name): the rail holds \(rail.subviews.map { type(of: $0) })")
            for item in Rail.Item.allCases {
                rail.show(item)
                let other = try #require(Rail.Item.allCases.first { $0 != item }), pointed = try #require(rail.button(other) as? RailButton)
                Hover.put(over: pointed, true)
                defer { Hover.put(over: pointed, false) }
                rail.layoutSubtreeIfNeeded()
                let filled = Rail.Item.allCases.filter { rail.wash($0)?.layer?.backgroundColor == NSColor(look.fillChosen).cgColor }
                #expect(rail.selected == item && filled == [item], "\(name) \(item): the chosen tile is under \(filled)")
                for each in Rail.Item.allCases {
                    let ink = each == item || each == other ? look.text : look.textSecondary
                    #expect(rail.button(each)?.image === SymbolInk.image(each.symbol, points: each.points, weight: .regular, colour: ink, accessibility: each.title), "\(name) \(item): \(each)'s icon is not in its ink")
                }
                let chosen = try #require(rail.wash(item)).frame
                #expect(near(chosen.minX, Rail.air) && near(rail.width - Double(chosen.maxX), Rail.air), "\(name) \(item) \(direction): the tile \(chosen) keeps no \(Rail.air) pt of chrome from the rail's sides")
                for each in Rail.Item.allCases {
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
        let row = Double(content.bounds.height - window.contentLayoutRect.maxY)
        #expect(near(shell.rail.frame.width, row) && near(shell.rail.width, row), "\(name): the rail is \(shell.rail.frame.width) pt wide, the title row \(row) pt tall")
        #expect(near(wash.size.width, row - 8) && near(wash.size.height, row - 8) && wash.colour == NSColor(look.fillChosen).cgColor, "\(name): the rail's chosen tile is \(wash)")
        let washed = try #require(shell.rail.wash(.sessions)).frame
        #expect(near(washed.minX, 4) && near(row - washed.maxX, 4), "\(name): the chosen wash \(washed) keeps no 4 pt of chrome from the rail's sides")
        for item in Rail.Item.allCases {
            let button = try #require(shell.rail.button(item)), wash = try #require(shell.rail.wash(item))
            #expect(near(button.frame.midX, row / 2) && near(wash.frame.midX, row / 2), "\(name): \(item) is not centred in the rail: \(button.frame), its wash \(wash.frame)")
        }
        let kept = row + 10
        shell.rail.width = kept
        shell.placeTheStrip(fullScreen: true)
        content.layoutSubtreeIfNeeded()
        #expect(near(shell.rail.frame.width, kept), "\(name): full screen took the rail's width \(shell.rail.frame.width) from its row: the page moved")
        shell.placeTheStrip(fullScreen: false)
        content.layoutSubtreeIfNeeded()
        #expect(near(shell.rail.frame.width, row), "\(name): back in the window the rail is \(shell.rail.frame.width) pt, the row \(row)")
        window.styleMask.remove(.fullSizeContentView)
        shell.placeTheStrip(fullScreen: false)
        content.layoutSubtreeIfNeeded()
        let short = Double(content.bounds.height - window.contentLayoutRect.maxY)
        #expect(short <= 2 * Rail.air && near(shell.rail.frame.width, row), "\(name): under a \(short) pt title row the rail is \(shell.rail.frame.width) pt, not its last \(row)")
        window.styleMask.insert(.fullSizeContentView)
        shell.placeTheStrip(fullScreen: false)
        let sessions = try #require(shell.rail.button(.sessions))
        #expect(sessions.tip == "Sessions" && NSImage(systemSymbolName: "apple.terminal.on.rectangle", accessibilityDescription: nil) != nil, "\(name): the rail's second item is \(sessions.tip ?? "")")
        #expect(sessions.image === SymbolInk.image("apple.terminal.on.rectangle", points: 17, weight: .regular, colour: look.text, accessibility: "Sessions"), "\(name): Sessions is not the stacked terminals")
        let widths = Rail.Item.allCases.compactMap { shell.rail.button($0)?.image.map(Self.inkWidth) }
        let neighbours = [widths.first, widths.last].compactMap(\.self), drawn = widths.count == 3 ? widths[1] : 0
        #expect(drawn <= (neighbours.max() ?? 0) + 0.5 && drawn >= (neighbours.min() ?? 0) - 0.5, "\(name): the rail's icons draw \(widths) pt wide")
        #expect(near(wash.button.height - (wash.insets.top + wash.insets.bottom), Rail.item), "\(name): the button's frame \(wash.button) is not its 42 pt alignment rect and insets \(wash.insets)")
        for item in [Rail.Item.account, .sessions] {
            shell.select(item)
            #expect(content.layer?.backgroundColor == NSColor(look.chrome).cgColor, "\(name) \(item): the band under the title bar is not the chrome")
        }
    }

    static let fonts = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fonts")

    /// Focus and selection are the look's accent, never the system's: the welcome's field being
    /// edited has the system's ring off, text selected in it is on the selection fill, and its caret
    /// is the accent; Return in the address field sends Continue and in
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
