import AppKit
import Foundation
@testable import SailControls
import SailTerminalWire
import SailLook
@testable import SailShell
import SailTestPasskey
import Testing

/// Selected text is the accent's tint wherever a person selects it, at 1x and 2x, in both looks:
/// `textSelection` while the view holds the keys, `textSelectionQuiet` in a view without them and
/// in a window in the back, and never the system's blue or grey.
@MainActor @Suite(.serialized) struct SelectionTests {
    static let words = "a          b"
    static let spaces = NSRange(location: 1, length: 10)

    /// A window that says it is key, or not, as the person's front window is: a test process's own
    /// windows cannot be made key.
    final class Front: NSWindow {
        var key = true {
            didSet { contentView?.needsDisplay = true }
        }

        override var isKeyWindow: Bool {
            key
        }
    }

    /// The look's surface under `view`, flipped, with a view beside it to take the keys.
    final class Ground: NSView {
        let look: Look
        let other = Other(frame: NSRect(x: 0, y: 0, width: 4, height: 4))

        init(_ look: Look, holding view: NSView) {
            self.look = look
            super.init(frame: NSRect(x: 0, y: 0, width: 420, height: 160))
            view.frame = NSRect(x: 20, y: 20, width: 360, height: max(view.frame.height, 60))
            addSubview(view)
            addSubview(other)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        override var isFlipped: Bool {
            true
        }

        override func draw(_: NSRect) {
            NSColor(Tint(look.surface)).setFill()
            NSBezierPath(rect: bounds).fill()
        }

        func drawn(scale: Double) -> NSBitmapImageRep {
            let image = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            )!
            image.size = bounds.size
            cacheDisplay(in: bounds, to: image)
            return image
        }
    }

    final class Other: NSView {
        override var acceptsFirstResponder: Bool {
            true
        }
    }

    static func channels(_ colour: NSColor?) -> [Double] {
        guard let colour = colour?.usingColorSpace(.sRGB) else { return [] }
        return [colour.redComponent, colour.greenComponent, colour.blueComponent].map { ($0 * 255).rounded() }
    }

    /// `tint` laid over `base`, sRGB channels, as AppKit composes it.
    static func over(_ tint: Tint, _ base: [Double]) -> [Double] {
        let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        NSColor(srgbRed: base[0] / 255, green: base[1] / 255, blue: base[2] / 255, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 2, height: 2).fill()
        NSColor(tint).setFill()
        NSRect(x: 0, y: 0, width: 2, height: 2).fill(using: .sourceOver)
        NSGraphicsContext.restoreGraphicsState()
        return channels(image.colorAt(x: 0, y: 0))
    }

    /// Every pixel drawn inside the selected spaces of `text`, at `scale`, in points of `ground`
    /// kept a point clear of the glyphs either side.
    static func selected(_ text: NSTextView, in ground: Ground, scale: Double) throws -> [[Double]] {
        let window = try #require(ground.window)
        let start = text.firstRect(forCharacterRange: NSRange(location: spaces.location + 1, length: 1), actualRange: nil)
        let end = text.firstRect(forCharacterRange: NSRange(location: NSMaxRange(spaces) - 2, length: 1), actualRange: nil)
        let box = ground.convert(window.convertFromScreen(start.union(end)), from: nil).insetBy(dx: 1, dy: 3)
        #expect(box.width > 20 && box.height > 4, "the selected spaces are \(box)")
        let image = ground.drawn(scale: scale)
        return stride(from: Int((box.minY * scale).rounded(.up)), to: Int((box.maxY * scale).rounded(.down)), by: 1).flatMap { y in
            stride(from: Int((box.minX * scale).rounded(.up)), to: Int((box.maxX * scale).rounded(.down)), by: 1).map { x in channels(image.colorAt(x: x, y: y)) }
        }
    }

    /// The view on the look's surface in a front window, `text` holding the keys and its spaces
    /// selected; then the window in the back, and the keys in another view: every pixel of the
    /// selection the tint, then its quiet form, at 1x and 2x.
    static func check(_ name: String, _ look: Look, _ view: NSView, text: NSTextView, take: (NSWindow) -> Void) throws {
        let ground = Ground(look, holding: view)
        let window = Front(contentRect: ground.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: look.palette.isDark ? .darkAqua : .aqua)
        window.contentView = ground
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        ground.layoutSubtreeIfNeeded()
        let bare = try [1.0, 2.0].map { Set(try selected(text, in: ground, scale: $0)) }
        try #require(bare.allSatisfy { $0.count == 1 }, "\(name): the ground under the words is not one colour: \(bare.map { Array($0.prefix(3)) })")
        take(window)
        #expect(KeyHolder.holds(text), "\(name): the text does not hold the keys")
        text.setSelectedRange(spaces)
        let states: [(String, Tint, () -> Void)] = [
            ("with the keys", look.textSelection, {}),
            ("in a window in the back", look.textSelectionQuiet, { window.key = false }),
            ("without the keys", look.textSelectionQuiet, { window.key = true; _ = window.makeFirstResponder(ground.other) }),
        ]
        for (state, tint, put) in states {
            put()
            text.needsDisplay = true
            for (index, scale) in [1.0, 2.0].enumerated() {
                let wanted = over(tint, try #require(bare[index].first))
                let pixels = try selected(text, in: ground, scale: scale)
                let off = pixels.filter { !$0.near(wanted) }
                #expect(!pixels.isEmpty && off.isEmpty, "\(name) \(look.palette.isDark ? "dark" : "light") \(state) at \(scale)x: \(off.count) of \(pixels.count) pixels are not \(wanted): \(Array(Set(off).prefix(3)))")
            }
        }
    }

    @Test(arguments: [Look.light, Look.dark])
    func aChatMessagesSelectionIsTheAccentsTint(_ look: Look) throws {
        let text = MessageText(NSAttributedString(string: Self.words, attributes: [.font: NSFont.interface(.body), .foregroundColor: NSColor(look.text)]), look: look)
        text.frame.size = NSSize(width: 360, height: text.fit(360))
        try Self.check("a chat message", look, text, text: text) { $0.makeFirstResponder(text) }
    }

    @Test(arguments: [Look.light, Look.dark])
    func theComposersSelectionIsTheAccentsTint(_ look: Look) throws {
        let composer = ComposerView(ink: ChatInk(look: look, mono: try LabelFont(directory: LookTests.fonts)))
        composer.frame.size = NSSize(width: 360, height: 120)
        composer.field.string = Self.words
        try Self.check("the composer", look, composer, text: composer.field) { $0.makeFirstResponder(composer.field) }
    }

    static func isTheLooks(_ text: NSTextView, _ look: Look) -> Bool {
        text.selectedTextAttributes[.backgroundColor] as? NSColor == NSColor(look.textSelection) && text.selectedTextAttributes[.foregroundColor] as? NSColor == NSColor(look.text)
    }

    /// The file viewer's text and a conflict's two versions are TextKit 2, whose selection AppKit
    /// draws in a view of its own, and only in its grey while the app is not in front, as a test's
    /// is not: the tint is their `selectedTextAttributes`, in each look and after a change of look.
    @Test func theFileViewerAndAConflictSelectInTheLookAndFollowItsChange() throws {
        let entry = FileEntry(name: "tide.ts", kind: .known(.file), target: .known(.none), size: 4, mtimeNanos: 0, mode: 0o100644)
        let pane = FilePane(path: FileName(FilePaneTests.path), entry: entry, workspace: "dock", look: .light, mono: try LabelFont(directory: LookTests.fonts), titles: try TitleFont(directory: LookTests.fonts))
        #expect(Self.isTheLooks(pane.editor, .light), "the file viewer's selection is \(pane.editor.selectedTextAttributes)")
        pane.look = .dark
        #expect(Self.isTheLooks(pane.editor, .dark), "after the look changed, the file viewer's selection is \(pane.editor.selectedTextAttributes)")
        let sheet = ConflictSheet(name: "tide.ts", theirs: "theirs\n", theirsRead: Date(), yours: "mine\n", deleted: false, look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts))
        #expect([sheet.theirsView, sheet.yoursView].allSatisfy { Self.isTheLooks($0, .light) }, "a conflict's two versions select in \(sheet.theirsView.selectedTextAttributes)")
        sheet.look = .dark
        #expect([sheet.theirsView, sheet.yoursView].allSatisfy { Self.isTheLooks($0, .dark) }, "after the look changed, a conflict's versions select in \(sheet.theirsView.selectedTextAttributes)")
    }

    /// A field with no frame of its own (a choice's own answer) and a label's selectable words go
    /// through the window's field editor: it is the look's from the start and after a change of
    /// look.
    @Test func theWindowsFieldEditorIsTheLooks() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-selection-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let passkey = SoftwarePasskey(file: folder.appending(path: "passkey.json"))
        let shell = try ShellApp(fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { _ in passkey }, defaults: ReattachTests.defaults())
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let field = NSTextField(string: Self.words)
        field.frame = NSRect(x: 0, y: 0, width: 200, height: 20)
        shell.window.contentView?.addSubview(field)
        #expect(shell.window.makeFirstResponder(field), "the field took no keys")
        let editor = try #require(field.currentEditor() as? NSTextView)
        #expect(Self.isTheLooks(editor, .light), "a field's selection is \(editor.selectedTextAttributes)")
        shell.apply(.dark)
        #expect(Self.isTheLooks(editor, .dark), "after the look changed, a field's selection is \(editor.selectedTextAttributes)")
    }

    @Test(arguments: [Look.light, Look.dark])
    func aBannersSelectionIsTheAccentsTint(_ look: Look) throws {
        let banner = Banner(.info, title: Self.words, look: look)
        banner.frame.size = NSSize(width: 360, height: 60)
        banner.layoutSubtreeIfNeeded()
        let text = banner.said.text
        try Self.check("a banner", look, banner, text: text) { _ in text.takeKeys() }
    }
}

private extension [Double] {
    /// Within 3 of `other` in every channel: a colour drawn and read back.
    func near(_ other: [Double]) -> Bool {
        count == other.count && zip(self, other).allSatisfy { abs($0 - $1) <= 3 }
    }
}
