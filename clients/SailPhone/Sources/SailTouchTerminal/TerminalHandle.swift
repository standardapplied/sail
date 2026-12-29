import Observation
import SailRenderer
import SailSurface

/// What a screen holds of its terminal view, so its bar can ask for the keyboard and show whether it is up: the view is UIKit's, the
/// button SwiftUI's. It makes the view once, when the screen first needs it, and keeps it for the screen's life.
@MainActor
@Observable
public final class TerminalHandle {
    /// Whether the keys go to the terminal now: the phone's keyboard, or a keyboard with keys, is its.
    public private(set) var holdsKeys = false
    /// Why there is no terminal view to draw in, in a sentence: the font could not be read, or the device cannot draw.
    public private(set) var failure: String?
    @ObservationIgnored public private(set) var view: TerminalView?
    /// The keyboard was asked for before there was a view to take it: the view made is owed it.
    @ObservationIgnored private var owesKeys = false

    public init() {}

    /// The view, made on the first ask in the font at `points` from `fonts`; nil, with the reason in ``failure``, where it cannot
    /// be made.
    func terminal(fonts: Result<TerminalFonts, any Error>, points: Double) -> TerminalView? {
        if let view { return view }
        do {
            let view = try TerminalView(fonts: fonts.get(), points: points)
            view.row = KeyRow()
            view.onKeys = { [weak self] now in self?.holdsKeys = now }
            view.takesKeysOnceAble = owesKeys
            owesKeys = false
            self.view = view
            return view
        } catch {
            failure = "The terminal could not be drawn: \(error)."
            return nil
        }
    }

    /// Raises the phone's keyboard, or puts it away.
    public func toggleKeyboard() {
        guard let view else { return }
        if view.holdsKeys { _ = view.resignFirstResponder() } else { _ = view.becomeFirstResponder() }
    }

    /// Raises the phone's keyboard as soon as the terminal can take the keys: at once where it stands in a window with a session to
    /// type into, else as it comes to (its view made, put in a window, its session live). Nothing waits on a clock.
    public func showKeyboard() {
        guard let view else { return owesKeys = true }
        view.takesKeysOnceAble = true
    }
}
