import SailDesign
import SailTouchLook
import SwiftUI
import UIKit

/// The editor's page body: its text view filling the page, and the formatting bar floating over the keyboard as the text view's
/// input accessory, so the system carries it with the keyboard's every motion (an interactive dismissal's drag with it) and shows it
/// at the screen's foot over a hardware keyboard, whenever the text view has the keys. The text keeps room under its last line for
/// the keyboard and the bar at every type size. (The page's own keyboard layout guide stood 62 pt under the keyboard's top in a page
/// SwiftUI hosts under its bar, and the window's did not follow the keyboard there: the accessory is the system's own way.)
public struct MarkdownEditorView: UIViewRepresentable {
    let editing: MarkdownEditing

    public init(editing: MarkdownEditing) {
        self.editing = editing
    }
    @Environment(\.look) private var look

    public func makeUIView(context _: Context) -> MarkdownEditorHost {
        MarkdownEditorHost(editing: editing, bar: UIHostingController(rootView: AnyView(bar)))
    }

    /// The page's whole room, whatever the text and the bar would ask.
    public func sizeThatFits(_ proposal: ProposedViewSize, uiView _: MarkdownEditorHost, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    /// The page went: the bar let go of the editor and the text view of the bar, so nothing holds the editor round in a ring.
    public static func dismantleUIView(_ host: MarkdownEditorHost, coordinator _: ()) {
        host.teardown()
    }

    public func updateUIView(_ host: MarkdownEditorHost, context _: Context) {
        host.bar.rootView = AnyView(bar)
        host.tint(look)
        host.stack(height: MarkdownBarStack.height(editing, traits: host.traitCollection))
    }

    private var bar: some View {
        MarkdownBarStack(editing: editing).environment(\.look, look)
    }
}

/// The UIKit side of ``MarkdownEditorView``.
@MainActor
public final class MarkdownEditorHost: UIView {
    let editing: MarkdownEditing
    let bar: UIHostingController<AnyView>
    private let accessory: MarkdownBarAccessory
    private var covered = 0.0

    init(editing: MarkdownEditing, bar: UIHostingController<AnyView>) {
        self.editing = editing
        self.bar = bar
        bar.safeAreaRegions = []
        accessory = MarkdownBarAccessory(bar.view ?? UIView())
        super.init(frame: .zero)
        let text = editing.view
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: topAnchor),
            text.leadingAnchor.constraint(equalTo: leadingAnchor),
            text.trailingAnchor.constraint(equalTo: trailingAnchor),
            text.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        text.inputAccessoryView = accessory
        text.keyboardDismissMode = .interactiveWithAccessory
        text.textContainerInset = UIEdgeInsets(top: Look.Space.s, left: Look.Space.l, bottom: Look.Space.l, right: Look.Space.l)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoves(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoves(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    /// The editor's page went: the bar's view of the editor dropped, the accessory taken off the text view.
    func teardown() {
        bar.rootView = AnyView(EmptyView())
        editing.view.inputAccessoryView = nil
        editing.view.removeFromSuperview()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// The bar's stack as tall as it stands now (the bar, and its menu over it).
    func stack(height: Double) {
        accessory.stack(height: height)
    }

    func tint(_ look: Look) {
        editing.view.tintColor = UIColor(look.text)
        editing.view.layout.look = look
    }

    /// Where the keyboard (the bar with it) ends up: the text's foot kept clear of it.
    @objc private func keyboardMoves(_ note: Notification) {
        guard let window else { return }
        var top = bounds.maxY
        if note.name == UIResponder.keyboardWillHideNotification { editing.stylesShown = false }
        if note.name != UIResponder.keyboardWillHideNotification, let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue {
            top = convert(end, from: window.screen.coordinateSpace).minY
        }
        covered = max(0, bounds.maxY - top)
        let room = covered + MarkdownBarMeasure.above
        editing.view.contentInset.bottom = room
        editing.view.verticalScrollIndicatorInsets.bottom = room
    }
}

/// The input accessory that holds the bar: as tall as its stack (the bar, and its text styles' menu over it while open) and the room
/// under it, clear around the bar so the text shows through beside it.
@MainActor
final class MarkdownBarAccessory: UIView {
    private let shown: UIView
    private var height = MarkdownBarMeasure.height

    init(_ shown: UIView) {
        self.shown = shown
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: MarkdownBarMeasure.height + MarkdownBarMeasure.above))
        autoresizingMask = .flexibleHeight
        backgroundColor = .clear
        shown.backgroundColor = .clear
        shown.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shown)
        NSLayoutConstraint.activate([
            shown.leadingAnchor.constraint(equalTo: leadingAnchor, constant: MarkdownBarMeasure.side),
            shown.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -MarkdownBarMeasure.side),
            shown.topAnchor.constraint(equalTo: topAnchor),
            shown.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -MarkdownBarMeasure.above),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: height + MarkdownBarMeasure.above)
    }

    /// Only the bar and its menu take touches; the clear room beside them passes them to the text.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    func stack(height new: Double) {
        guard new != height else { return }
        height = new
        invalidateIntrinsicContentSize()
    }
}
