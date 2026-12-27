import SailDesign
import SailTouchLook
import SwiftUI
import UIKit

/// The editor's page body: its text view filling the page, and the formatting bar floating over the keyboard, moved to the keyboard's
/// top in the keyboard's own animation (its duration and curve, told as it begins to move) so it rides the keyboard with no lag, and
/// shown only while the keyboard is (faded in and out; under Reduce Motion it moves and shows at once). The system's keyboard layout
/// guide is not used: in a page SwiftUI hosts below its bar, the guide stood 62 pt under the keyboard's top. The text keeps room under
/// its last line for the bar.
struct MarkdownEditorView: UIViewRepresentable {
    let editing: MarkdownEditing
    /// The bar is shown though no keyboard is (the demo's frames of the bar, where the simulator draws none).
    var barAlways = false
    @Environment(\.look) private var look

    func makeUIView(context _: Context) -> MarkdownEditorHost {
        let host = MarkdownEditorHost(editing: editing, bar: UIHostingController(rootView: AnyView(bar)), barAlways: barAlways)
        return host
    }

    /// The page's whole room, whatever the text and the bar would ask.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView _: MarkdownEditorHost, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateUIView(_ host: MarkdownEditorHost, context _: Context) {
        host.bar.rootView = AnyView(bar)
        host.tint(look)
        host.stack(height: MarkdownBarStack.height(editing))
    }

    private var bar: some View {
        MarkdownBarStack(editing: editing).environment(\.look, look)
    }
}

/// The UIKit side of ``MarkdownEditorView``.
@MainActor
final class MarkdownEditorHost: UIView {
    let editing: MarkdownEditing
    let bar: UIHostingController<AnyView>
    private let barAlways: Bool
    private var keyboardUp = false
    private var tall: NSLayoutConstraint?
    private let keyboard = UILayoutGuide()
    private var lift: NSLayoutConstraint?

    init(editing: MarkdownEditing, bar: UIHostingController<AnyView>, barAlways: Bool) {
        self.editing = editing
        self.bar = bar
        self.barAlways = barAlways
        super.init(frame: .zero)
        let text = editing.view
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        let shown = bar.view ?? UIView()
        shown.backgroundColor = .clear
        shown.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shown)
        addLayoutGuide(keyboard)
        let lift = keyboard.topAnchor.constraint(equalTo: bottomAnchor)
        self.lift = lift
        NSLayoutConstraint.activate([
            lift,
            keyboard.bottomAnchor.constraint(equalTo: bottomAnchor),
            keyboard.leadingAnchor.constraint(equalTo: leadingAnchor),
            keyboard.trailingAnchor.constraint(equalTo: trailingAnchor),
            text.topAnchor.constraint(equalTo: topAnchor),
            text.leadingAnchor.constraint(equalTo: leadingAnchor),
            text.trailingAnchor.constraint(equalTo: trailingAnchor),
            text.bottomAnchor.constraint(equalTo: keyboard.topAnchor),
            shown.leadingAnchor.constraint(equalTo: leadingAnchor, constant: MarkdownBarMeasure.side),
            shown.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -MarkdownBarMeasure.side),
            shown.bottomAnchor.constraint(equalTo: keyboard.topAnchor, constant: -MarkdownBarMeasure.above),
        ])
        let tall = shown.heightAnchor.constraint(equalToConstant: MarkdownBarMeasure.height)
        tall.isActive = true
        self.tall = tall
        shown.alpha = barAlways ? 1 : 0
        let room = MarkdownBarMeasure.height + MarkdownBarMeasure.above * 2
        text.contentInset.bottom = room
        text.verticalScrollIndicatorInsets.bottom = room
        text.textContainerInset = UIEdgeInsets(top: Look.Space.s, left: Look.Space.l, bottom: Look.Space.l, right: Look.Space.l)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboardShows), name: UIResponder.keyboardWillShowNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardHides), name: UIResponder.keyboardWillHideNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardMoves(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// The bar's stack as tall as it stands now: the bar, and its menu over it.
    func stack(height: Double) {
        guard let tall, tall.constant != height else { return }
        tall.constant = height
    }

    func tint(_ look: Look) {
        editing.view.tintColor = UIColor(look.text)
        editing.view.layout.look = look
    }

    /// The keyboard begins to move: the bar and the text's foot moved to where its top ends up, in its own animation.
    @objc private func keyboardMoves(_ note: Notification) {
        guard let info = note.userInfo, let end = (info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue, let window else { return }
        let top = convert(end, from: window.screen.coordinateSpace).minY
        let covered = max(0, bounds.maxY - top)
        guard let lift, lift.constant != -covered else { return }
        lift.constant = -covered
        let duration = info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0
        let curve = info[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int ?? 0
        guard duration > 0, !UIAccessibility.isReduceMotionEnabled else { return layoutIfNeeded() }
        let options = UIView.AnimationOptions(rawValue: UInt(curve) << 16).union(.beginFromCurrentState)
        UIView.animate(withDuration: duration, delay: 0, options: options) { self.layoutIfNeeded() }
    }

    @objc private func keyboardShows() {
        keyboardUp = true
        fade()
    }

    @objc private func keyboardHides() {
        keyboardUp = false
        editing.stylesShown = false
        fade()
    }

    private func fade() {
        let alpha: CGFloat = keyboardUp || barAlways ? 1 : 0
        guard let shown = bar.view, shown.alpha != alpha else { return }
        if UIAccessibility.isReduceMotionEnabled {
            shown.alpha = alpha
        } else {
            UIView.animate(withDuration: keyboardUp ? Look.Timing.menuIn : Look.Timing.menuOut) { shown.alpha = alpha }
        }
    }
}
