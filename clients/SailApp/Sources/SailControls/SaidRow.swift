import AppKit
import SailChat
import SailLook

/// One row of the conversation as it is drawn: made for its kind, shown again in place as the row
/// changes.
@MainActor
open class RowView: Fitted {
    /// Shows `row` now, false when it is no longer a row this view draws.
    open func show(_ row: ChatModel.Row) -> Bool {
        false
    }

    /// Made over whole to show `row`, another row of its kind, as a view let go is: false, nothing
    /// changed, when it cannot.
    open func madeOver(as _: ChatModel.Row) -> Bool {
        false
    }

    /// Shows what it depends on beyond its row as the chat stands now: true when its height changed.
    open func refresh() -> Bool {
        false
    }
}

/// The person's message: its words as typed, in a quiet 6 pt card on the right, at most 80% of the
/// column, and under them a chip for each file it carried, by the name it is stored under. Its
/// words stand in the middle of the card, as much room over them as under.
@MainActor
package final class SaidRow: RowView {
    private static let setting = TextSetting.interface(.body)
    package let text: MessageText
    /// The card behind the words.
    package let box = FlippedView()
    package private(set) var carried: [FileChip] = []
    private var paths: [String] = []
    private let ink: ChatInk
    /// Sent from this Mac and not yet in the chat's log.
    package var pending = false {
        didSet { box.alphaValue = pending ? Look.dim : 1 }
    }

    package init(ink: ChatInk) {
        self.ink = ink
        text = MessageText(NSAttributedString(), look: ink.look)
        super.init(frame: .zero)
        box.wantsLayer = true
        box.layer?.borderWidth = Look.hairline
        box.layer?.backgroundColor = NSColor(ink.look.fillHover).cgColor
        box.layer?.borderColor = NSColor(ink.look.separator).cgColor
        addSubview(box)
        box.addSubview(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package func show(_ row: ChatModel.Row) -> Bool {
        guard case let .said(words, attachments) = row.kind else { return false }
        say(words, carrying: attachments)
        return true
    }

    override package func madeOver(as row: ChatModel.Row) -> Bool {
        guard show(row) else { return false }
        text.setSelectedRange(NSRange(location: 0, length: 0))
        return true
    }

    package func say(_ words: String, carrying attachments: [String] = []) {
        if attachments != paths {
            paths = attachments
            carried.forEach { $0.removeFromSuperview() }
            carried = attachments.map { FileChip(FileChip.Content(carried: $0), look: ink.look) }
            carried.forEach(box.addSubview)
        }
        text.isHidden = words.isEmpty
        text.show(Self.setting.said(words, ink.look.text))
    }

    /// The card on the trailing side, as wide as its words or its chips in one row, up to its share
    /// of the column, in the chat box's corners; at the left right to left.
    override package func fit(_ width: Double) -> Double {
        let most = (width * ConversationMeasure.saidShare).rounded(.down) - 2 * ConversationMeasure.saidPadding.x
        let chips = carried.reduce(-FileChipMeasure.gap) { $0 + $1.width(in: most) + FileChipMeasure.gap }
        let inner = max(1, min(most, max(text.isHidden ? 0 : text.lineWidth + 1, chips)))
        let words = text.isHidden ? 0 : text.fit(inner)
        text.frame.origin = NSPoint(x: ConversationMeasure.saidPadding.x, y: ConversationMeasure.saidPadding.y - Self.setting.drop)
        let under = words > 0 && !carried.isEmpty ? words + Look.Space.s : words
        let height = under + FileChip.flow(carried, width: inner, rightToLeft: userInterfaceLayoutDirection == .rightToLeft)
        for chip in carried {
            chip.frame = chip.frame.offsetBy(dx: ConversationMeasure.saidPadding.x, dy: ConversationMeasure.saidPadding.y + under)
        }
        let wide = inner + 2 * ConversationMeasure.saidPadding.x
        box.frame = NSRect(x: userInterfaceLayoutDirection == .rightToLeft ? 0 : width - wide, y: 0, width: wide, height: height + 2 * ConversationMeasure.saidPadding.y)
        box.layer?.cornerRadius = Look.Corner.surface
        return Double(box.frame.height)
    }
}

extension FileChip.Content {
    /// A file a message carried, stored at `path` in its workspace: its name.
    package init(carried path: String) {
        self.init(name: ChatWords.attached(path))
    }
}

/// A view whose origin is its top-left, as the conversation's document lays its rows from the top.
@MainActor
package final class FlippedView: NSView {
    override package var isFlipped: Bool {
        true
    }
}
