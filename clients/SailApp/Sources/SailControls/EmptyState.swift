import AppKit
import Observation
import SailLook
import SwiftUI

/// What an empty place of the AppKit surfaces says, the kit's empty state (``Kit/EmptyState``) hosted in one view, so every such
/// place says it the same way: its tile (dashed where something is missing), a title, one sentence and at most one button, centred.
/// What it says is its facts (``title``, ``body``, ``action``), which tests and the drive read and press; the view is the kit's.
@MainActor
public final class EmptyState: NSView {
    /// The widest it stands.
    public static let column = EmptyStateMeasure.widest

    /// The look it is drawn in: a change repaints the kit's view in place, laying nothing out.
    public var look: Look {
        get { painted.look }
        set { if newValue != painted.look { painted.look = newValue } }
    }

    public let title: String
    public let body: String
    public let action: Kit.EmptyAction?
    public let missing: Bool
    private let painted: Painted
    private let hosting: NSHostingController<Drawn>

    /// The look its view reads, observed.
    @Observable
    @MainActor
    final class Painted {
        var look: Look

        init(_ look: Look) {
            self.look = look
        }
    }

    /// The kit's empty state in the look `painted` holds.
    struct Drawn: View {
        let state: Kit.EmptyState
        let painted: Painted
        let serif: SerifFaces

        var body: some View {
            state.fixedSize(horizontal: false, vertical: true).environment(\.look, painted.look).environment(\.serif, serif)
        }
    }

    public init(title: String, body: String, action: Kit.EmptyAction? = nil, missing: Bool = false, look: Look, titleFont: TitleFont) {
        self.title = title
        self.body = body
        self.action = action
        self.missing = missing
        painted = Painted(look)
        hosting = NSHostingController(rootView: Drawn(
            state: Kit.EmptyState(tile: missing ? .missing : .empty, title: title, sentence: body, button: action), painted: painted, serif: SerifFaces(titleFont)
        ))
        super.init(frame: .zero)
        let view = hosting.view
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// Its height at its width (at the widest before it has one).
    override public var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height(at: bounds.width > 0 ? Double(bounds.width) : Self.column))
    }

    override public func setFrameSize(_ newSize: NSSize) {
        let widened = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widened { invalidateIntrinsicContentSize() }
    }

    private func height(at width: Double) -> Double {
        Double(hosting.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height).rounded(.up)
    }

    /// Presses its button, as a click does.
    package func press() {
        action?.press()
    }

    /// Centred in `place`, no wider than `widest` nor than the place less its sides, at its own height for that width; from the
    /// place's top where it is taller.
    public func centre(in place: NSRect, widest: Double) {
        let width = max(min(widest, Double(place.width) - 2 * Look.Space.l), 0)
        let height = height(at: width)
        frame = NSRect(x: Double(place.midX) - width / 2, y: max(Double(place.midY) - height / 2, Double(place.minY)), width: width, height: height)
    }
}
