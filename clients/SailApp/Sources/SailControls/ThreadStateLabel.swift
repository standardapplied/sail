import AppKit
import SailLook

/// A thread's state where the conversation says it, beside an agent speaking (`ThreadState`; its
/// rows, its cards and its header say it as a glyph, ``StatusGlyphView``): the state mark, then a
/// mark's gap, then its word in `style`, cut at its end to the room it is given; nothing while
/// quiet. Its mark is a ``StateMark`` of its own, so it pulses while working. It is one line of
/// `style` tall; mirrored right to left.
@MainActor
package final class ThreadStateLabel: NSView {
    package var look: Look {
        didSet { repaint() }
    }

    package var state: ThreadState {
        didSet { if state != oldValue { repaint() } }
    }

    package let style: NSFont.InterfaceStyle
    package let mark = StateMark()
    /// Between its mark and its word: inside a cluster.
    package static let markGap = Look.Space.xs

    package init(_ state: ThreadState, style: NSFont.InterfaceStyle, look: Look) {
        self.state = state
        self.style = style
        self.look = look
        super.init(frame: .zero)
        addSubview(mark)
        repaint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    private func repaint() {
        mark.paint = state.mark(look)
        mark.pulses = state.pulses
        isHidden = mark.paint == nil
        needsDisplay = true
    }

    /// The room its mark takes: its square and its ring where it has one.
    private var markRoom: Double {
        mark.paint?.room ?? 0
    }

    private var words: NSAttributedString? {
        state.said.map { Draw.text($0, .interface(style), state.ink(look)) }
    }

    /// Its width with its word whole; 0 while quiet.
    package var fittingWidth: Double {
        words.map { markRoom + Self.markGap + Double($0.size().width) } ?? 0
    }

    /// Its word as drawn: whole, or cut at its end to its width.
    package var fittedWords: NSAttributedString? {
        words?.cut(to: Double(bounds.width) - markRoom - Self.markGap, .byTruncatingTail)
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let room = markRoom, x = rightToLeft ? Double(bounds.width) - room : 0
        mark.frame = NSRect(x: x, y: ((style.lineHeight - room) / 2).rounded(.down), width: room, height: room)
    }

    override package func draw(_: NSRect) {
        guard let said = fittedWords else { return }
        let start = markRoom + Self.markGap, width = Double(said.size().width)
        Draw.line(said, x: rightToLeft ? Double(bounds.width) - start - width : start, baseline: TwoLineRowCell.baseline(top: 0, style))
    }
}
