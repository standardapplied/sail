import AppKit
import SailLook

/// A segmented control (`.seg`, `.fsw`): a 2 pt inset track on the canvas in a 1 pt edge, equal
/// segments in medium type, the chosen one, if any, on a surface thumb in its own edge. A click
/// chooses while it is enabled; disabled, its words are in the tertiary ink.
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
        for (choice, rect) in zip(choices, rects) {
            let on = choice == chosen
            if on { Draw.box(rect, radius: Look.innerRadius, fill: Tint(look.surface), edge: look.separatorStrong) }
            let words = NSAttributedString(string: said(choice), attributes: [.font: font, .foregroundColor: NSColor(!isEnabled ? look.textTertiary : on ? look.text : look.textSecondary)])
            let measure = words.size()
            words.draw(at: NSPoint(x: Double(rect.midX) - Double(measure.width) / 2, y: Double(rect.midY) - Double(measure.height) / 2))
        }
    }

    package override func mouseDown(with _: NSEvent) {}

    package override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    package override func mouseUp(with event: NSEvent) {
        let at = convert(event.locationInWindow, from: nil)
        guard isEnabled, let index = rects.firstIndex(where: { $0.contains(at) }) else { return }
        let choice = choices[index]
        guard choice != chosen else { return }
        chosen = choice
        onChoose(choice)
    }
}
