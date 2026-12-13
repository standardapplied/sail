import AppKit
import SailAPI
import SailLook

/// What an inbox item's row (``InboxRowCell``) lets the person do.
@MainActor
public enum InboxRow {
    /// On the row, its ask's first answer, the one primary while the row is chosen, or Mark Done
    /// where it offers none: one, so what its actions cover of the row's end while they show is
    /// little. In its menu, the other answers, each way to snooze it of `snoozes` (every way by
    /// default), and Mark Done where the row holds an answer. With no `done`, as for an agent's
    /// question or approval, which is answered in its thread or snoozed, there is no Mark Done, and
    /// a row with no answer offers its snoozes in its menu alone.
    public static func actions(
        answers: [CardButton], snoozes: [Snooze] = Snooze.allCases, answer: @escaping @MainActor (ChatDecision) -> Void, snooze: @escaping @MainActor (Snooze) -> Void,
        done: (@MainActor () -> Void)?
    ) -> [SailList.Action] {
        let answered = answers.enumerated().map { at, button in
            SailList.Action(button.title, onRow: at == 0) { answer(button.decision) }
        }
        let snoozed = snoozes.enumerated().map { at, way in
            SailList.Action(way.title, onRow: false, startsGroup: at == 0 && !answers.isEmpty) { snooze(way) }
        }
        guard let done else { return answered + snoozed }
        let markDone = SailList.Action(markDoneTitle, onRow: answers.isEmpty, startsGroup: !answers.isEmpty) { done() }
        return answers.isEmpty ? [markDone] + snoozed : answered + snoozed + [markDone]
    }

    public static let markDoneTitle = "Mark Done"
}

/// The words of the person's inbox, each once: its row in the sidebar, its screen's heads and what it says in place of rows, and
/// what became of a write of an item.
public enum InboxWords {
    /// The inbox's name, its row's in the sidebar and its first head's, and its row's icon.
    public static let inbox = "Inbox", icon = LineIcon.inbox
    /// The head over the items snoozed.
    public static let snoozed = "Snoozed"
    /// An item's channel as its row names it while the person's channels do not hold it yet.
    public static let someChannel = "a channel"
    /// The inbox with no item in it, and what comes to it.
    public static let empty = "Nothing needs you", emptyBody = "An agent’s question, a review, a task that waits on you or a mention of you shows here."
    /// The inbox's first read failed; a later read failed while its items are held.
    public static let failed = "Sail can’t read the inbox", readFailed = "The inbox could not be read."
    /// The row at the items' end that reads the next page, as a board's column says it.
    public static let showMore = BoardWords.showMore
    /// A write to an item whose answer never came, as a card's says it.
    public static let notConfirmed = BoardWords.notConfirmed, notKnown = "Not known whether the item changed."

    /// How many items are open, as VoiceOver hears the inbox's row.
    public static func open(_ count: Int) -> String {
        "\(count) open"
    }
}

/// An inbox item's row on one line (``InboxLine``, `InboxLineMeasure`, `RowStyle.line`): leading it, its kind's glyph in its slot
/// (``StatusGlyphView``, the slot kept where the kind is one this client does not know), the kind's word said on hover and with the
/// row's words to VoiceOver, the glyph no element of its own; its words, medium, semibold while the row is chosen or under the pointer; its place after them in the
/// small style and the tertiary ink (its channel, and while snoozed until when); its time at the line's end. Snoozed, its words are
/// in the tertiary ink too. Where the line is short its words give way first, cut at their end, down to half the line, and then its
/// place, cut at its end; the time stays whole; while its row's actions show over its end, its words and place end before them
/// (``CoveredRow``). Its words said whole on hover while they are cut. Placed by arithmetic and drawn, mirrored right to left.
@MainActor
public final class InboxRowCell: NSView {
    public var look: Look {
        didSet {
            glyph.look = look
            needsDisplay = true
        }
    }

    package let line: InboxLine
    package let glyph: StatusGlyphView
    private var strong = false

    public init(_ line: InboxLine, look: Look, motion: Motion = .shared) {
        self.line = line
        self.look = look
        glyph = StatusGlyphView(line.status, named: nil, look: look, motion: motion)
        super.init(frame: .zero)
        addSubview(glyph)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    private var textWords: NSAttributedString {
        let style = strong ? InboxLineMeasure.text.weighted(.semibold) : InboxLineMeasure.text.weighted(.medium)
        return Draw.text(line.text, .interface(style), line.snoozed == nil ? look.text : look.textTertiary)
    }

    private var placeWords: NSAttributedString {
        Draw.text(line.place, .interface(InboxLineMeasure.place), look.textTertiary)
    }

    private var timeWords: NSAttributedString {
        Draw.text(line.time, .interface(InboxLineMeasure.time), look.textTertiary)
    }

    /// How far in from its trailing edge its row's actions cover it while they show (``CoveredRow``): its words and place end
    /// there, cut, the time under them; 0 at rest.
    package var covered = 0.0 {
        didSet {
            guard covered != oldValue else { return }
            needsDisplay = true
            sayWhenCut()
        }
    }

    /// Where its words and place end, from the leading edge: before its time, or before what its row's actions cover while they
    /// show.
    package var wordsEnd: Double {
        Double(bounds.width) - max(Double(timeWords.size().width) + InboxLineMeasure.gap, covered)
    }

    /// Its words and its place as drawn, and where its place starts from the leading edge: whole where they fit; else its words cut
    /// first, down to half the room, then its place.
    package var fitted: (text: NSAttributedString, place: NSAttributedString, placeStart: Double) {
        let start = InboxLineMeasure.glyphSlot, room = max(wordsEnd - start, 0), gap = InboxLineMeasure.gap
        let text = textWords, place = placeWords, textWidth = Double(text.size().width), placeWidth = Double(place.size().width)
        let placeRoom = min(placeWidth, max(room - textWidth - gap, room / 2))
        let cutText = text.cut(to: max(room - placeRoom - gap, 0), .byTruncatingTail)
        let placeStart = start + Double(cutText.size().width) + gap
        return (cutText, place.cut(to: max(wordsEnd - placeStart, 0), .byTruncatingTail), placeStart)
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        sayWhenCut()
    }

    /// Its words said whole on hover while they are cut, by its width or by its row's actions.
    private func sayWhenCut() {
        tip = fitted.text.length < textWords.length ? line.text : nil
    }

    /// The baseline every part of its line stands on: its words' line centred in its height.
    private var baseline: Double {
        let style = InboxLineMeasure.text
        return TwoLineRowCell.baseline(top: ((Double(bounds.height) - style.lineHeight) / 2).rounded(.down), style)
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let side = StatusGlyph.side
        glyph.frame = reading(NSRect(x: 0, y: ((Double(bounds.height) - side) / 2).rounded(.down), width: side, height: side))
    }

    override public func draw(_: NSRect) {
        let fitted = fitted, baseline = baseline, time = timeWords
        put(fitted.text, from: InboxLineMeasure.glyphSlot, baseline: baseline)
        put(fitted.place, from: fitted.placeStart, baseline: baseline)
        put(time, from: Double(bounds.width) - Double(time.size().width), baseline: baseline)
    }

    /// `words` drawn from `start` (from the leading edge) on `baseline`.
    private func put(_ words: NSAttributedString, from start: Double, baseline: Double) {
        Draw.line(words, x: Double(reading(NSRect(x: start, y: 0, width: Double(words.size().width), height: 0)).minX), baseline: baseline)
    }
}

extension InboxRowCell: MarkedRow {
    package func mark(chosen _: Bool, strong: Bool, offers _: Bool) {
        guard strong != self.strong else { return }
        self.strong = strong
        needsDisplay = true
        sayWhenCut()
    }
}

extension InboxRowCell: LookedRow {}

extension InboxRowCell: CoveredRow {
    /// The time's width with the gap before it: what its row's actions cover whole where they lie over the row's end.
    package var trailingColumn: Double {
        Double(timeWords.size().width) + InboxLineMeasure.gap
    }
}
