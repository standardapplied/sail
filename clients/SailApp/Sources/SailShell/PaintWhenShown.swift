/// A pane's paint for a change (of look, of what it lists), put off while the pane is hidden: no one
/// sees it, and painting it says its lines again and lays it out, at the change, for nothing. A shown
/// pane is painted at once; a hidden one once, when it is next shown.
@MainActor
final class PaintWhenShown {
    private var owed = false
    private let paint: @MainActor () -> Void

    init(_ paint: @escaping @MainActor () -> Void) {
        self.paint = paint
    }

    /// What it paints changed, the pane `hidden` or not.
    func changed(hidden: Bool) {
        if hidden {
            owed = true
        } else {
            done()
        }
    }

    /// The pane is shown again: what was put off is painted, once, unless it was `drawn` just now by
    /// a fuller paint; whether this one painted.
    @discardableResult
    func shown(drawn: Bool = false) -> Bool {
        guard owed else { return false }
        owed = false
        guard !drawn else { return false }
        done()
        return true
    }

    private func done() {
        paint()
    }
}
