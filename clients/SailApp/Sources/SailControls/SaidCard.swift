import AppKit
import SailChat
import SailLook

/// The person's message: its Markdown as everyone's is read (``BlockStack``), across the column from its leading edge as every
/// message's is, no bubble and no well. It knows no chat's model: a thread's row (``MessageRow``) gives it words.
@MainActor
package final class SaidCard: Fitted {
    /// Its words' blocks, made again for other words or another edge.
    package private(set) var words: BlockStack
    /// What holds the words, dimmed while pending.
    package let box = FlippedView()
    private let ink: ChatInk
    private var shown: (markdown: String, alignment: NSTextAlignment)?
    /// Sent from this Mac and not yet the server's.
    package var pending = false {
        didSet { box.alphaValue = pending ? Look.dim : 1 }
    }

    package init(ink: ChatInk) {
        self.ink = ink
        words = BlockStack(ink: ink)
        super.init(frame: .zero)
        addSubview(box)
        box.addSubview(words)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// `markdown`, its paragraphs set from `alignment`'s edge: the reading direction's start, as everyone's words are set.
    package func say(_ markdown: String, alignment: NSTextAlignment) {
        guard shown?.markdown != markdown || shown?.alignment != alignment else { return }
        shown = (markdown, alignment)
        words.removeFromSuperview()
        words = BlockStack(MessageBlocks(markdown).blocks, ink: ink.aligned(alignment))
        box.addSubview(words)
    }

    /// Its words across the column `width` wide.
    override package func fit(_ width: Double) -> Double {
        let inner = max(1, width), height = words.fit(inner)
        words.frame = NSRect(x: 0, y: 0, width: inner, height: height)
        box.frame = NSRect(x: 0, y: 0, width: inner, height: height)
        return height
    }
}

/// A view whose origin is its top-left, as the conversation's document lays its rows from the top.
@MainActor
package final class FlippedView: NSView {
    override package var isFlipped: Bool {
        true
    }
}
