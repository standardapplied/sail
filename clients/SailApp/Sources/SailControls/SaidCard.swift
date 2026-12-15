import AppKit
import SailChat
import SailLook

/// The person's message: its words as typed, plain body text across the column from its leading
/// edge as every message's are, no bubble. It knows no chat's model: a thread's row
/// (``MessageRow``) gives it words.
@MainActor
package final class SaidCard: Fitted {
    private static let setting = TextSetting.interface(.body)
    package let text: MessageText
    /// What holds the words, dimmed while pending.
    package let box = FlippedView()
    private let ink: ChatInk
    /// Sent from this Mac and not yet the server's.
    package var pending = false {
        didSet { box.alphaValue = pending ? Look.dim : 1 }
    }

    package init(ink: ChatInk) {
        self.ink = ink
        text = MessageText(NSAttributedString(), look: ink.look)
        super.init(frame: .zero)
        addSubview(box)
        box.addSubview(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// `words`, set from `alignment`'s edge: the reading direction's start, as everyone's words are set.
    package func say(_ words: String, alignment: NSTextAlignment) {
        text.isHidden = words.isEmpty
        text.show(Self.setting.said(words, ink.look.text, alignment: alignment))
    }

    /// Its words across the column `width` wide.
    override package func fit(_ width: Double) -> Double {
        let inner = max(1, width)
        let height = text.isHidden ? 0 : text.fit(inner)
        text.frame.origin = .zero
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
