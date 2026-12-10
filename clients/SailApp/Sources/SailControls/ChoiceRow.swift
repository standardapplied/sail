import AppKit
import SailChat
import SailLook

/// One choice of a question (4d): its mark at the leading edge, a ring for one choice and a box for
/// several, its label and what it means under it, the whole row choosing, as a button does, on a
/// release over it; chosen, on the chosen tile with its mark checked in the accent, never boxed; on
/// a row's hover fill under the pointer and the pressed fill while a press is held on it. Other's
/// second line is the person's own words, typed in place, which choose it; where the question
/// offers no choices, Other is those words `alone`, with no mark, no name and no chosen tile. While
/// its card cannot be answered (its answer sending, or refused) it answers neither the pointer nor a
/// click, so it never shows a choice that was not sent. Mirrored right to left, its words aligned to
/// the reading direction's start.
@MainActor
package final class ChoiceRow: Fitted {
    package static let pad = Look.Space.s, mark = 14.0
    package let label: String?
    package let multiple: Bool
    package let name: MessageText
    package let about: MessageText?
    package let field: NSTextField?
    package let alone: Bool
    /// What it means, under its name.
    private let meaning: String?
    package private(set) var chosen = false
    /// Its card can be answered.
    package var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            field?.isEnabled = isEnabled
            if !isEnabled { pressed = false }
            paint()
        }
    }

    /// A press is held on it, the pointer still over it.
    package private(set) var pressed = false {
        didSet { if pressed != oldValue { paint() } }
    }

    private let ink: ChatInk
    private var hover: Hover?
    package var onChoose: @MainActor () -> Void = {}
    package var onWords: @MainActor (String) -> Void = { _ in }

    /// Its fill: the pressed fill while a press is held on it, else a list row's: the chosen tile
    /// chosen, the hover fill under the pointer while its card can be answered. Only its mark, a
    /// checked control, is in the accent.
    package var fill: Tint? {
        pressed ? ink.look.fillPressed : RowPaint(RowState(chosen: chosen && !alone, hovered: isEnabled && hover?.inside == true)).fill(ink.look)
    }

    package init(label: String?, about: String?, multiple: Bool, ink: ChatInk, alone: Bool = false) {
        self.label = label
        self.multiple = multiple
        self.ink = ink
        self.alone = alone && label == nil
        meaning = about
        name = MessageText(NSAttributedString(), look: ink.look)
        self.about = about.map { _ in MessageText(NSAttributedString(), look: ink.look) }
        field = label == nil ? Self.ownWords(ink) : nil
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.Corner.control
        name.isHidden = self.alone
        for text in [name, self.about].compactMap(\.self) {
            text.isSelectable = false
            addSubview(text)
        }
        say()
        if let field {
            field.delegate = self
            addSubview(field)
        }
        hover = Hover(over: self) { [weak self] in self?.paint() }
        show(chosen: false, words: "")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { if userInterfaceLayoutDirection != oldValue { say() } }
    }

    /// Its name and what it means, aligned to the reading direction's start, and its field too.
    private func say() {
        let alignment: NSTextAlignment = rightToLeft ? .right : .left
        name.show(TextSetting.interface(.labelStrong).said(label ?? ChatWords.other, ink.look.text, alignment: alignment))
        if let meaning { about?.show(TextSetting.interface(.small).said(meaning, ink.look.textSecondary, alignment: alignment)) }
        field?.alignment = alignment
        let aligned = NSMutableParagraphStyle()
        aligned.alignment = alignment
        field?.placeholderAttributedString = NSAttributedString(
            string: ChatWords.ownAnswer, attributes: [.font: NSFont.interface(.small), .foregroundColor: NSColor(ink.look.textSecondary), .paragraphStyle: aligned]
        )
    }

    /// Other's second line: a field with no box, its placeholder in the secondary ink.
    private static func ownWords(_ ink: ChatInk) -> NSTextField {
        let field = NSTextField(string: ""), font = NSFont.interface(.small)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.textColor = NSColor(ink.look.text)
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        return field
    }

    package func show(chosen: Bool, words: String) {
        self.chosen = chosen
        if let field, field.stringValue != words { field.stringValue = words }
        paint()
    }

    private func paint() {
        layer?.backgroundColor = fill.map { NSColor($0).cgColor }
        needsDisplay = true
    }

    override package func mouseDown(with event: NSEvent) {
        pressed = isEnabled && holds(event)
    }

    override package func mouseDragged(with event: NSEvent) {
        pressed = isEnabled && holds(event)
    }

    override package func mouseUp(with event: NSEvent) {
        pressed = false
        guard isEnabled, holds(event) else { return }
        onChoose()
        if let field { window?.makeFirstResponder(field) }
    }

    private func holds(_ event: NSEvent) -> Bool {
        bounds.contains(convert(event.locationInWindow, from: nil))
    }

    /// A click anywhere but in Other's field chooses.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if let field, hit.isDescendant(of: field) { return hit }
        return self
    }

    override package func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    /// Where its words start from its leading edge: after its mark, or at its padding alone.
    private var start: Double {
        alone ? Self.pad : Self.pad + Self.mark + Look.Space.s
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect, in width: Double) -> NSRect {
        guard rightToLeft else { return rect }
        return NSRect(x: width - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override package func fit(_ width: Double) -> Double {
        let start = start, inner = max(1, width - start - Self.pad)
        var y = Self.pad
        if !alone {
            let tall = name.fit(inner)
            name.frame = reading(NSRect(x: start, y: y, width: inner, height: tall), in: width)
            y += tall
        }
        if let about {
            let tall = about.fit(inner)
            about.frame = reading(NSRect(x: start, y: y + ConversationMeasure.choice.lead, width: inner, height: tall), in: width)
            y += ConversationMeasure.choice.lead + tall
        }
        if let field {
            let height = Double(field.fittingSize.height), lead = alone ? 0 : ConversationMeasure.choice.lead
            field.frame = reading(NSRect(x: start - NSTextField.labelPadding, y: y + lead, width: inner + NSTextField.labelPadding, height: height), in: width)
            y += lead + height
        }
        return y + Self.pad
    }

    /// Its mark: a ring, filled in the accent with a dot when chosen; a box, filled with a check;
    /// none for the person's own words alone.
    override package func draw(_: NSRect) {
        guard !alone else { return }
        let box = reading(NSRect(x: Self.pad, y: Self.pad + ConversationMeasure.choice.drop, width: Self.mark, height: Self.mark), in: Double(bounds.width))
        guard !multiple else { return Draw.checkBox(box, checked: chosen, radius: Look.Corner.mark, look: ink.look) }
        Draw.box(box, radius: Look.Corner.full(Self.mark), fill: chosen ? Tint(ink.look.accent) : nil, edge: chosen ? nil : ink.look.separatorStrong)
        guard chosen else { return }
        NSColor(Tint(ink.look.onAccent)).setFill()
        NSBezierPath(ovalIn: box.insetBy(dx: ConversationMeasure.choice.dot, dy: ConversationMeasure.choice.dot)).fill()
    }
}

extension ChoiceRow: NSTextFieldDelegate {
    package func controlTextDidChange(_ note: Notification) {
        guard let field = note.object as? NSTextField else { return }
        onWords(field.stringValue)
    }
}
