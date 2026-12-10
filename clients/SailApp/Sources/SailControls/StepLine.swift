import AppKit
import SailChat
import SailLook

/// One step's line (A4 trow), a tool row's, a run's or a turn's work's: its kind's icon, its words, what it acted on
/// in mono, and how it went, in at most half the line; where it opens, a chevron at its end,
/// turning down while open, the words and the target leaving its room. Words or a target of many
/// lines show their first. Mirrored right to left.
@MainActor
package final class StepLine: Fitted {
    package let words = NSTextField(labelWithString: "")
    package let target = NSTextField(labelWithString: "")
    package let meta = NSTextField(labelWithString: "")
    private let mark = NSImageView()
    package let ink: ChatInk
    /// Its chevron, open or shut; nil where the line does not open.
    package var chevron: Bool? {
        didSet { if chevron != oldValue { needsDisplay = true } }
    }

    /// How a line that opens answers the pointer, as a line that opens in place does (``FoldLine``):
    /// its chevron one step brighter under the pointer and one more while a press is held on it.
    package enum Lit: Equatable, Sendable {
        case rest, hovered, pressed
    }

    /// Where the pointer and a press stand on it, told by the row that takes its clicks.
    package var lit = Lit.rest {
        didSet { if lit != oldValue { needsDisplay = true } }
    }

    package init(ink: ChatInk) {
        self.ink = ink
        super.init(frame: .zero)
        words.font = .interface(.small.weighted(.medium))
        words.textColor = NSColor(ink.look.text)
        target.font = ink.codeFont
        target.textColor = NSColor(ink.look.textSecondary)
        meta.font = ink.codeFont
        for label in [words, target, meta] {
            label.lineBreakMode = .byTruncatingTail
        }
        align()
        for view in [mark, words, target, meta] as [NSView] {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Says a step in `words` after `icon`, none drawn for none, acting on `target`, and `meta`
    /// after, in the error's ink where it `failed`.
    package func show(icon: NSImage?, words: String, target: String, meta: String, failed: Bool) {
        self.words.stringValue = ChatWords.oneLine(words)
        self.target.stringValue = ChatWords.oneLine(target)
        self.meta.stringValue = meta
        self.meta.textColor = NSColor(failed ? Tint(ink.look.error) : ink.look.textTertiary)
        mark.image = icon
    }

    /// Whether the line, `width` wide, cuts `whole`, which its target says where it has one and its
    /// words where not: to their first line, or past their room.
    package func cuts(_ whole: String, width: Double) -> Bool {
        guard !whole.isEmpty else { return false }
        let room = spans(width, keeping: 0)
        guard !target.stringValue.isEmpty else { return words.stringValue != whole || Self.wide(words) > room.words }
        return target.stringValue != whole || Self.wide(target) > room.end - room.start
    }

    /// How wide `label`'s words are, without the room AppKit keeps either side of them.
    private static func wide(_ label: NSTextField) -> Double {
        max(0, Double(label.fittingSize.width) - 2 * NSTextField.labelPadding)
    }

    private func metaWidth(_ width: Double) -> Double {
        meta.stringValue.isEmpty ? 0 : min(Self.wide(meta), width / 2)
    }

    /// The words' width, and where the target starts and ends, `width` wide with `room` kept at
    /// the end.
    private func spans(_ width: Double, keeping room: Double) -> (words: Double, start: Double, end: Double) {
        let metaRoom = metaWidth(width)
        let wordsRoom = min(Self.wide(words), width - room - lead - metaRoom)
        return (wordsRoom, min(width - room, lead + Look.Space.s + wordsRoom), width - room - (metaRoom > 0 ? metaRoom + Look.Space.s : 0))
    }

    /// Where the words start: after the icon and its gap, or at the line's start with no icon.
    private var lead: Double {
        mark.image == nil ? 0 : ConversationMeasure.stepIcon + Look.Space.s
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// Its words aligned to the reading direction's start, set as the direction is: never in a
    /// layout pass.
    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { if userInterfaceLayoutDirection != oldValue { align() } }
    }

    private func align() {
        for label in [words, target, meta] {
            label.alignment = rightToLeft ? .right : .left
        }
    }

    override package func fit(_ width: Double) -> Double {
        let middle = ConversationMeasure.listedRow / 2, room = chevron == nil ? 0 : ConversationMeasure.fold.chevron + Look.Space.s
        func place(_ view: NSView, x: Double, wide: Double) {
            let height = Double(view.fittingSize.height), wide = max(0, wide)
            let padding = view is NSTextField ? NSTextField.labelPadding : 0, framed = wide + 2 * padding
            view.frame = NSRect(x: (rightToLeft ? width - x - wide : x) - padding, y: middle - height / 2, width: framed, height: height)
        }
        let span = spans(width, keeping: room), metaRoom = metaWidth(width)
        place(mark, x: 0, wide: ConversationMeasure.stepIcon)
        place(words, x: lead, wide: span.words)
        place(target, x: span.start, wide: span.end - span.start)
        place(meta, x: width - room - metaRoom, wide: metaRoom)
        return ConversationMeasure.listedRow
    }

    override package func draw(_: NSRect) {
        guard let chevron else { return }
        let side = ConversationMeasure.fold.chevron
        let x = rightToLeft ? 0 : Double(bounds.width) - side
        Draw.disclosure(open: chevron, in: NSRect(x: x, y: (ConversationMeasure.listedRow - side) / 2, width: side, height: side), ink: lit == .pressed ? ink.look.text : lit == .hovered ? ink.look.textSecondary : ink.look.textTertiary, rightToLeft: rightToLeft)
    }
}
