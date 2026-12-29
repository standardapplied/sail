import AppKit
import SailLook

/// A segmented control, the app's one. In a pane (`.seg`, `.fsw`): a 2 pt inset track on the
/// canvas in a 1 pt edge, equal segments in medium type, the chosen one, if any, on a surface thumb
/// in its own edge. In a menu (the user menu's Appearance): the track only outlined, its edge in
/// the secondary ink while the keys are on it, the chosen one turned over to ink. Its segments
/// share the width it is given, in either. Another segment under the pointer (``Hover``), or pressed
/// while the pointer stays on it, has its word one step brighter, as Mast's `.toggle-option:hover`,
/// and nothing else. A click chooses while it is enabled; disabled, its words are in the tertiary
/// ink and it answers the pointer not at all. VoiceOver hears a radio group of its choices, each pressed as a click chooses it.
/// The thumb is a layer of its own under the words: chosen anew where it is seen, it slides to its segment over
/// ``Look/Timing/slide`` on the mechanical curve (DESIGN-SYSTEM.md section 3.6, "Small interactions"), its words' ink changing
/// at once; at once where motion is reduced, where there was no thumb before, and out of sight.
@MainActor
package final class Segments<Choice: Equatable>: NSView {
    package enum Style: Sendable {
        case pane, menu
    }

    package static var pad: Double {
        2
    }

    package var look: Look {
        didSet { redraw() }
    }

    package let choices: [Choice]
    package var chosen: Choice? {
        didSet {
            guard chosen != oldValue else { return }
            let from = oldValue.flatMap(choices.firstIndex(of:)).flatMap { rects.indices.contains($0) ? rects[$0] : nil }
            placeThumb()
            if let from, chosen != nil, let layer = thumbView.layer { Motion.play(Self.slide(from: from, to: thumbView.frame, seen: motion.sees(window), reduced: motion.reduced), on: layer, motion: motion) }
            redraw()
            retell()
        }
    }

    /// The thumb's slide from segment `from` to segment `to`: the distance between them, travelled to rest over
    /// ``Look/Timing/slide``; none where it does not move, is not `seen`, or motion is `reduced`.
    package static func slide(from: NSRect, to: NSRect, seen: Bool, reduced: Bool) -> Leg? {
        let distance = Double(from.minX) - Double(to.minX)
        guard seen, !reduced, distance != 0 else { return nil }
        return Leg(duration: Look.Timing.slide, travel: Leg.Travel(from: distance, to: 0))
    }

    package var onChoose: @MainActor (Choice) -> Void = { _ in }
    package var isEnabled = true {
        didSet { if isEnabled != oldValue { redraw() } }
    }

    /// The keys are on it, in a menu.
    package var highlighted = false {
        didSet { if highlighted != oldValue { redraw() } }
    }

    /// Each choice as VoiceOver hears it, a radio button.
    package private(set) var buttons: [NSView] = []
    private let said: (Choice) -> String
    private let height: Double
    private let style: Style
    private var hover: Hover?
    /// The segment a press began on, while the press lasts.
    private var began: Int?
    package private(set) var pressing: Int? {
        didSet { if pressing != oldValue { redraw() } }
    }

    /// The thumb under the chosen segment, and the words over it: each a view of its own, so the thumb moves as a layer.
    private let thumbView = Drawn(), wordsView = Drawn()
    private let motion: Motion

    /// `choices`, `chosen` among them or none, `height` tall, `voice` its
    /// name to VoiceOver.
    package init(
        _ choices: [Choice], chosen: Choice?, height: Double, style: Style = .pane, voice: String? = nil, look: Look, motion: Motion = .shared,
        said: @escaping (Choice) -> String
    ) {
        self.motion = motion
        self.choices = choices
        self.chosen = chosen
        self.height = height
        self.style = style
        self.look = look
        self.said = said
        super.init(frame: .zero)
        thumbView.draws = { [weak self] in self?.drawThumb() }
        wordsView.draws = { [weak self] in self?.drawWords() }
        addSubview(thumbView)
        addSubview(wordsView)
        buttons = choices.map { choice in
            let segment = Segment()
            segment.setAccessibilityElement(true)
            segment.setAccessibilityRole(.radioButton)
            segment.setAccessibilityLabel(said(choice))
            segment.press = { [weak self] in
                guard let self, isEnabled else { return false }
                choose(choice)
                return true
            }
            addSubview(segment)
            return segment
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        if let voice { setAccessibilityLabel(voice) }
        hover = Hover(over: self, moves: true) { [weak self] in self?.redraw() }
        retell()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        nil
    }

    package override var isFlipped: Bool {
        true
    }

    private var font: NSFont {
        .interface(.small.weighted(.medium))
    }

    private func width(_ choice: Choice) -> Double {
        ceil(Double(NSAttributedString(string: said(choice), attributes: [.font: font]).size().width))
    }

    /// Each segment's width: in a pane all as wide as the longest word, 8 pt each side of it; in a
    /// menu each its own word's, 9 pt each side.
    private var widths: [Double] {
        switch style {
        case .pane:
            let widest = choices.map(width).max() ?? 0
            return choices.map { _ in widest + 2 * SegmentsSize.pane }
        case .menu: return choices.map { width($0) + 2 * SegmentsSize.menu }
        }
    }

    package override var fittingSize: NSSize {
        NSSize(width: widths.reduce(0, +) + 2 * Self.pad, height: height)
    }

    /// Each choice's segment, the first at the leading end, sharing the width it is given.
    package var rects: [NSRect] {
        let share = (Double(bounds.width) - 2 * Self.pad) / Double(max(choices.count, 1))
        var x = Self.pad
        let laid = choices.map { _ in share }.map { width in
            defer { x += width }
            return NSRect(x: x, y: Self.pad, width: width, height: Double(bounds.height) - 2 * Self.pad)
        }
        guard userInterfaceLayoutDirection == .rightToLeft else { return laid }
        return laid.map { NSRect(x: Double(bounds.width) - Double($0.maxX), y: Double($0.minY), width: Double($0.width), height: Double($0.height)) }
    }

    /// The segment under the pointer, nil when it is over none.
    package var pointed: Int? {
        hover?.point.flatMap { point in rects.firstIndex { $0.contains(point) } }
    }

    /// The track's fill: the well in a pane, none in a menu.
    package var trackFill: Tint? {
        style == .pane ? look.fillWell : nil
    }

    private var thumb: (fill: Tint?, edge: Tint?) {
        style == .pane ? (Tint(look.surfacePop), look.separatorStrong) : (look.menuHighlight.fill, nil)
    }

    /// Segment `index`'s word's ink now.
    package func ink(_ index: Int) -> Tint {
        let on = choices[index] == chosen, lit = isEnabled && (pointed == index || pressing == index)
        switch style {
        case .pane: return !isEnabled ? look.textTertiary : on || lit ? look.text : look.textSecondary
        case .menu: return on ? look.menuHighlight.ink : lit ? look.textSecondary : look.textTertiary
        }
    }

    package override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        for (segment, rect) in zip(buttons, rects) {
            segment.frame = rect
        }
        if wordsView.frame != bounds { wordsView.frame = bounds }
        placeThumb()
    }

    /// The thumb at the chosen segment, hidden while none is chosen.
    private func placeThumb() {
        let rect = chosen.flatMap(choices.firstIndex(of:)).flatMap { rects.indices.contains($0) ? rects[$0] : nil }
        if thumbView.isHidden != (rect == nil) { thumbView.isHidden = rect == nil }
        if let rect, thumbView.frame != rect { thumbView.frame = rect }
    }

    /// The track, the thumb and the words drawn again.
    private func redraw() {
        for view in [self, thumbView, wordsView] {
            view.needsDisplay = true
        }
    }

    package override func draw(_: NSRect) {
        Draw.box(bounds, radius: Look.Corner.control, fill: trackFill, edge: highlighted ? look.textSecondary : look.separatorStrong)
    }

    private func drawThumb() {
        Draw.box(thumbView.bounds, radius: Look.Corner.control, fill: thumb.fill, edge: thumb.edge)
    }

    private func drawWords() {
        for (index, (choice, rect)) in zip(choices, rects).enumerated() {
            let words = NSAttributedString(string: said(choice), attributes: [.font: font, .foregroundColor: NSColor(ink(index))])
            let measure = words.size()
            words.draw(at: NSPoint(x: Double(rect.midX) - Double(measure.width) / 2, y: Double(rect.midY) - Double(measure.height) / 2))
        }
    }

    private func retell() {
        for (segment, choice) in zip(buttons, choices) {
            segment.setAccessibilityValue(choice == chosen ? 1 : 0)
        }
    }

    private func segment(at event: NSEvent) -> Int? {
        let at = convert(event.locationInWindow, from: nil)
        return rects.firstIndex { $0.contains(at) }
    }

    package override func mouseDown(with event: NSEvent) {
        began = segment(at: event)
        pressing = began
    }

    package override func mouseDragged(with event: NSEvent) {
        pressing = segment(at: event) == began ? began : nil
    }

    package override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    /// A press chooses only the segment it began on, released there, as a button's click: one let
    /// go over another segment chooses nothing.
    package override func mouseUp(with event: NSEvent) {
        let from = began
        began = nil
        pressing = nil
        guard isEnabled, let index = segment(at: event), index == from else { return }
        let choice = choices[index]
        choose(choice)
    }

    private func choose(_ choice: Choice) {
        guard choice != chosen else { return }
        chosen = choice
        onChoose(choice)
    }

    /// The choice `by` after the chosen one chosen, as a click chooses it; none past either end.
    package func step(_ by: Int) {
        guard isEnabled, !choices.isEmpty else { return }
        let at = chosen.flatMap(choices.firstIndex(of:)) ?? 0
        choose(choices[min(max(at + by, 0), choices.count - 1)])
    }
}

extension Segments: Marked {
    package var drawnMarks: [Mark] {
        let track = look.marks(fill: trackFill, area: Double(bounds.width * bounds.height))
        guard let index = choices.firstIndex(where: { $0 == chosen }), rects.indices.contains(index) else { return track }
        return track + look.marks(fill: thumb.fill, area: Double(rects[index].width * rects[index].height))
    }
}

/// A part of a ``Segments`` drawn in a layer of its own (its thumb, its words), as its control says: flipped as the control is,
/// never hit, and nothing to VoiceOver.
private final class Drawn: NSView {
    var draws: @MainActor () -> Void = {}

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override func draw(_: NSRect) {
        draws()
    }
}

/// One choice of a ``Segments`` as VoiceOver and the drive reach it: a radio button that, pressed, chooses it as a click does.
private final class Segment: NSView {
    var press: @MainActor () -> Bool = { false }

    override func accessibilityPerformPress() -> Bool {
        press()
    }
}
