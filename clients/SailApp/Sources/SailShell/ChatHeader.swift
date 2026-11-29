import AppKit
import SailControls
import SailFiles
import SailLook
import SailWorkbench

/// The bar over every tab, the chat header's shape, 46 pt: one quiet line saying what the focused
/// pane is and where (its state's glyph and word after a chat's), then Files and ⋯ (the tab's menu)
/// at the trailing end. While the files panel shows, the bar's trailing `panel` points, over the
/// panel, are the panel's header: its separator runs up through the bar, its folder's name at its
/// leading edge, Files and ⋯ at its end; the line is cut before it.
@MainActor
final class ChatHeader: NSView {
    static let height = 46.0

    let place = NSTextField(labelWithString: "")
    let glyph: StateGlyph
    let state = NSTextField(labelWithString: "")
    /// The files panel's folder, named in its header.
    let root = NSTextField(labelWithString: FileTree.rootName)
    let files: SailButton
    let more: SailButton
    private let ink: ChatInk

    var look: Look {
        ink.look
    }

    /// The files panel's width while it shows under the bar's trailing end; nil while it does not.
    var panel: Double? {
        didSet {
            guard panel != oldValue else { return }
            root.isHidden = panel == nil
            needsLayout = true
            needsDisplay = true
        }
    }

    init(ink: ChatInk) {
        self.ink = ink
        glyph = StateGlyph(side: 10, look: ink.look)
        files = SailButton(icon: .panel, label: "Show Files", kind: .quiet, size: .small, look: ink.look, target: nil, action: nil)
        more = SailButton(icon: .more, label: "More", kind: .quiet, size: .small, look: ink.look, target: nil, action: nil)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(ink.look.canvas).cgColor
        place.font = .systemFont(ofSize: Look.Step.callout.points)
        place.textColor = NSColor(ink.look.textTertiary)
        place.lineBreakMode = .byTruncatingTail
        state.font = .systemFont(ofSize: Look.Step.footnote.points)
        state.textColor = NSColor(ink.look.textSecondary)
        root.font = ink.mono.font(Look.Step.micro.points, .medium)
        root.textColor = NSColor(ink.look.textSecondary)
        root.lineBreakMode = .byTruncatingTail
        root.isHidden = true
        for view in [place, glyph, state, root, files, more] as [NSView] {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    func show(place where: String, state word: String?, mark: TabMark) {
        place.stringValue = `where`
        place.toolTip = `where`.isEmpty ? nil : `where`
        state.stringValue = word ?? ""
        state.isHidden = word == nil
        glyph.mark = mark
        glyph.isHidden = mark == .none
        needsLayout = true
    }

    /// Files says what View ▸ ⌃⌘S says: the item's title, or, off, its reason; held pressed while
    /// the files show.
    func showFiles(_ command: (title: String, enabled: Bool, reason: String?), shown: Bool) {
        if files.title != command.title { files.title = command.title }
        files.isEnabled = command.enabled
        files.why = command.reason
        files.held = shown
    }

    /// The trailing edge's controls first, ⋯ 12 pt in and Files 4 pt before it; then the panel's
    /// header, its folder's name 14 pt past its separator; then the line from the leading edge as
    /// one phrase (1a): where it runs, then the state's glyph 10 pt after its words and the
    /// state's word 6 pt after the glyph, counted from the ink, not the labels' padding. The line
    /// gives way first, cut at its end, and the state stays whole. Right to left, mirrored.
    override func layout() {
        super.layout()
        let width = Double(bounds.width), middle = Self.height / 2
        func put(_ view: NSView, _ rect: NSRect) {
            let frame = mirrored(rect)
            if view.frame != frame { view.frame = frame }
        }
        func label(_ view: NSView, x: Double, width: Double) {
            let size = view.fittingSize
            put(view, NSRect(x: x, y: middle - Double(size.height) / 2, width: max(0, width), height: Double(size.height)))
        }
        func button(_ button: SailButton, endingAt end: Double) -> Double {
            let size = button.intrinsicContentSize
            put(button, button.frame(forAlignmentRect: NSRect(x: end - Double(size.width), y: middle - Double(size.height) / 2, width: Double(size.width), height: Double(size.height))))
            return end - Double(size.width)
        }
        let filesStart = button(files, endingAt: button(more, endingAt: width - 12) - 4)
        let segment = panel.map { width - $0 }
        if let segment { label(root, x: segment + 14, width: min(Double(root.fittingSize.width), filesStart - 8 - segment - 14)) }
        let glyphWidth = glyph.isHidden ? 0 : glyph.side, stateWidth = state.isHidden ? 0 : Double(state.fittingSize.width)
        let stateRoom = glyphWidth + stateWidth + (glyphWidth > 0 && stateWidth > 0 ? 6 : 0)
        let end = (segment.map { $0 - 12 } ?? filesStart - 10) - (stateRoom > 0 ? stateRoom + 10 : 0)
        let placeWidth = min(Double(place.fittingSize.width), end - 16)
        place.isHidden = placeWidth < 40
        label(place, x: 16, width: placeWidth)
        var x = (place.isHidden ? 16 : Self.wordsEnd(place, width: placeWidth)) + 10
        if !glyph.isHidden {
            put(glyph, NSRect(x: x, y: middle - glyph.side / 2, width: glyph.side, height: glyph.side))
            x += glyph.side + 6
        }
        if !state.isHidden { label(state, x: x - ChatInk.labelPadding, width: stateWidth) }
    }

    private func mirrored(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    /// Where `label`'s words end, laid out `width` wide from the leading edge: past its padding, at
    /// the width of its words, or of as many as fit before the ellipsis it cuts them with.
    private static func wordsEnd(_ label: NSTextField, width: Double) -> Double {
        let room = width - 2 * ChatInk.labelPadding, words = label.attributedStringValue
        let ellipsis = NSAttributedString(string: "…", attributes: words.length > 0 ? words.attributes(at: 0, effectiveRange: nil) : [:])
        let line = CTLineCreateWithAttributedString(words)
        let shown = CTLineCreateTruncatedLine(line, room, .end, CTLineCreateWithAttributedString(ellipsis)) ?? line
        return 16 + ChatInk.labelPadding + min(room, CTLineGetTypographicBounds(shown, nil, nil, nil))
    }

    /// Its hairline along the foot; the panel's header on the panel's surface, its separator up
    /// the bar's full height.
    override func draw(_: NSRect) {
        if let panel {
            let segment = mirrored(NSRect(x: Double(bounds.width) - panel, y: 0, width: panel, height: Self.height))
            NSColor(Tint(ink.look.surface)).setFill()
            segment.fill()
            NSColor(ink.look.separator).setFill()
            let edge = userInterfaceLayoutDirection == .rightToLeft ? Double(segment.maxX) - Look.hairline : Double(segment.minX)
            NSRect(x: edge, y: 0, width: Look.hairline, height: Self.height).fill()
        }
        NSColor(ink.look.separator).setFill()
        NSRect(x: 0, y: Self.height - Look.hairline, width: bounds.width, height: Look.hairline).fill()
    }
}

/// A harness's chip: its monogram in mono on its accent's wash, ringed in it (`hchip`), 16 pt, or 22
/// pt large over an empty chat.
@MainActor
final class HarnessChip: NSView {
    static let height = 16.0, large = 22.0

    private let letters: String
    private let ink: ChatInk
    private let big: Bool

    init(_ letters: String, ink: ChatInk, large: Bool = false) {
        self.letters = letters
        self.ink = ink
        big = large
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    private var label: NSAttributedString {
        Draw.text(letters, ink.mono.font(big ? 11 : 9, .semibold) as NSFont, Tint(ink.look.accentText), tracking: 0.04)
    }

    var width: Double {
        max(big ? 28 : 20, Double(label.size().width).rounded(.up) + 6)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: width, height: big ? Self.large : Self.height)
    }

    override func draw(_: NSRect) {
        let hue = ink.look.accentText
        Draw.box(bounds.insetBy(dx: 0.5, dy: 0.5), radius: big ? 5 : 4, fill: Tint(hue, alpha: 0.13), edge: Tint(hue, alpha: 0.26))
        let size = label.size()
        label.draw(at: NSPoint(x: (Double(bounds.width) - Double(size.width)) / 2, y: (Double(bounds.height) - Double(size.height)) / 2))
    }
}
