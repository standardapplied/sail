import AppKit
import SailLook

/// A segmented control (`.seg`, `.fsw`): a 2 pt inset track on the canvas in a 1 pt edge, equal
/// segments in medium type, the chosen one, if any, on a surface thumb in its own edge. Another
/// segment under the pointer, or pressed, takes a quiet button's fill and its words the ink. A
/// click chooses while it is enabled; disabled, its words are in the tertiary ink and it answers
/// the pointer not at all.
@MainActor
package final class Segments<Choice: Equatable>: NSView {
    package static var pad: Double {
        2
    }

    package var look: Look {
        didSet { needsDisplay = true }
    }

    package let choices: [Choice]
    package var chosen: Choice? {
        didSet { if chosen != oldValue { needsDisplay = true } }
    }

    package var onChoose: @MainActor (Choice) -> Void = { _ in }
    package var isEnabled = true {
        didSet { if isEnabled != oldValue { needsDisplay = true } }
    }
    private let said: (Choice) -> String
    private let step: Look.Step
    private let height: Double
    /// The segment under the pointer, and the one a press began on while it is held.
    package private(set) var pointed: Int? {
        didSet { if pointed != oldValue { needsDisplay = true } }
    }

    package private(set) var pressing: Int? {
        didSet { if pressing != oldValue { needsDisplay = true } }
    }

    /// `choices`, `chosen` among them or none, said in `step`'s size, `height` tall.
    package init(_ choices: [Choice], chosen: Choice?, step: Look.Step, height: Double, look: Look, said: @escaping (Choice) -> String) {
        self.choices = choices
        self.chosen = chosen
        self.step = step
        self.height = height
        self.look = look
        self.said = said
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        nil
    }

    package override var isFlipped: Bool {
        true
    }

    private var font: NSFont {
        .systemFont(ofSize: step.points, weight: .medium)
    }

    /// As wide as its longest word, 8 pt each side of it, in every segment; as tall as it was made.
    package override var fittingSize: NSSize {
        let widest = choices.map { Double(NSAttributedString(string: said($0), attributes: [.font: font]).size().width) }.max() ?? 0
        return NSSize(width: Double(choices.count) * (ceil(widest) + 16) + 2 * Self.pad, height: height)
    }

    /// Each choice's segment, the first at the leading end.
    package var rects: [NSRect] {
        let width = (Double(bounds.width) - 2 * Self.pad) / Double(max(choices.count, 1))
        let laid = choices.indices.map { NSRect(x: Self.pad + Double($0) * width, y: Self.pad, width: width, height: Double(bounds.height) - 2 * Self.pad) }
        guard userInterfaceLayoutDirection == .rightToLeft else { return laid }
        return laid.map { NSRect(x: Double(bounds.width) - Double($0.maxX), y: Double($0.minY), width: Double($0.width), height: Double($0.height)) }
    }

    package override func draw(_: NSRect) {
        Draw.box(bounds, radius: Look.contentRadius, fill: Tint(look.canvas), edge: look.separatorStrong)
        for (index, (choice, rect)) in zip(choices, rects).enumerated() {
            let on = choice == chosen, paint = self.paint(index)
            if on { Draw.box(rect, radius: Look.innerRadius, fill: Tint(look.surface), edge: look.separatorStrong) } else if let fill = paint.fill { Draw.box(rect, radius: Look.innerRadius, fill: fill, edge: nil) }
            let words = NSAttributedString(string: said(choice), attributes: [.font: font, .foregroundColor: NSColor(!isEnabled ? look.textTertiary : on ? look.text : paint.label)])
            let measure = words.size()
            words.draw(at: NSPoint(x: Double(rect.midX) - Double(measure.width) / 2, y: Double(rect.midY) - Double(measure.height) / 2))
        }
    }

    /// Segment `index` as a quiet button draws it now: its fill and its words' ink.
    package func paint(_ index: Int) -> ButtonPaint {
        ButtonPaint(.quiet, ButtonState(enabled: isEnabled, hovered: pointed == index, pressed: pressing == index), look: look)
    }

    private func segment(at event: NSEvent) -> Int? {
        let at = convert(event.locationInWindow, from: nil)
        return rects.firstIndex { $0.contains(at) }
    }

    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    package override func mouseEntered(with event: NSEvent) {
        pointed = segment(at: event)
    }

    package override func mouseMoved(with event: NSEvent) {
        pointed = segment(at: event)
    }

    package override func mouseExited(with _: NSEvent) {
        pointed = nil
    }

    package override func mouseDown(with event: NSEvent) {
        pressing = segment(at: event)
    }

    package override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    package override func mouseUp(with event: NSEvent) {
        pressing = nil
        guard isEnabled, let index = segment(at: event) else { return }
        let choice = choices[index]
        guard choice != chosen else { return }
        chosen = choice
        onChoose(choice)
    }
}
