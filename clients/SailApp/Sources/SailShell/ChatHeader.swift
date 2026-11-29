import AppKit
import SailControls
import SailLook
import SailWorkbench

/// A chat's header (1a, 1d), 46 pt: its harness's chip, its title, where it runs and since when,
/// its state's glyph and word, and ⋯ holding the tab's own commands.
@MainActor
final class ChatHeader: NSView {
    static let height = 46.0

    let chip: HarnessChip
    let title = NSTextField(labelWithString: "")
    let place = NSTextField(labelWithString: "")
    let glyph: StateGlyph
    let state = NSTextField(labelWithString: "")
    let more: SailButton
    private let ink: ChatInk

    init(harness: String, ink: ChatInk) {
        self.ink = ink
        chip = HarnessChip(NewSessionWords.monogram(harness), ink: ink)
        glyph = StateGlyph(side: 10, look: ink.look)
        more = SailButton(icon: .more, label: "More", kind: .quiet, size: .small, look: ink.look, target: nil, action: nil)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(ink.look.canvas).cgColor
        title.font = .systemFont(ofSize: Look.Step.body.points, weight: .semibold)
        title.textColor = NSColor(ink.look.text)
        title.lineBreakMode = .byTruncatingTail
        place.font = .systemFont(ofSize: Look.Step.callout.points)
        place.textColor = NSColor(ink.look.textTertiary)
        place.lineBreakMode = .byTruncatingTail
        state.font = .systemFont(ofSize: Look.Step.footnote.points)
        state.textColor = NSColor(ink.look.textSecondary)
        for view in [chip, title, place, glyph, state, more] as [NSView] {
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

    func show(title words: String, place where: String, state word: String?, mark: TabMark) {
        title.stringValue = words
        title.toolTip = words
        place.stringValue = `where`
        state.stringValue = word ?? ""
        state.isHidden = word == nil
        glyph.mark = mark
        glyph.isHidden = mark == .none
        needsLayout = true
    }

    /// Laid out from the leading edge: the title at most 420 pt, then where it runs, which gives way
    /// first, cut at its end; the state and ⋯ at the trailing edge, whole.
    override func layout() {
        super.layout()
        let width = Double(bounds.width), middle = Self.height / 2
        func place(_ view: NSView, x: Double, width: Double) {
            let size = view.fittingSize
            view.frame = NSRect(x: x, y: middle - Double(size.height) / 2, width: max(0, width), height: Double(size.height))
        }
        let moreSize = more.intrinsicContentSize
        let moreX = width - 12 - Double(moreSize.width)
        more.frame = more.frame(forAlignmentRect: NSRect(x: moreX, y: middle - Double(moreSize.height) / 2, width: Double(moreSize.width), height: Double(moreSize.height)))
        var trailing = moreX - 10
        if !state.isHidden {
            let stateWidth = Double(state.fittingSize.width)
            trailing -= stateWidth
            place(state, x: trailing, width: stateWidth)
            trailing -= 6
        }
        if !glyph.isHidden {
            trailing -= glyph.side
            glyph.frame = NSRect(x: trailing, y: middle - glyph.side / 2, width: glyph.side, height: glyph.side)
            trailing -= 10
        }
        chip.frame = NSRect(x: 16, y: middle - HarnessChip.height / 2, width: chip.width, height: HarnessChip.height)
        let start = 16 + chip.width + 10
        let titleWidth = min(Double(title.fittingSize.width), 420, max(0, trailing - start))
        place(title, x: start, width: titleWidth)
        let placeStart = start + titleWidth + 10
        place(self.place, x: placeStart, width: trailing - placeStart)
        self.place.isHidden = trailing - placeStart < 40
    }

    override func draw(_: NSRect) {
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
