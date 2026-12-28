import Foundation

/// What the shell asks of an editing page (``UnsavedWork``): its page, whether it holds what was not saved, and the ask. Every form page
/// on the phone is guarded by it alike (the knowledge editor, a skill's, a connector's, an OAuth app's, an enrolment's, an agent's).
///
/// It keeps the leave the person's Discard goes on with itself, so nothing a page gives it needs the watcher back: a page's closures
/// hold its own state and never the watcher, and the watcher holds nothing of the page alive once the page goes.
@MainActor
public final class EditWatcher: UnsavedWork {
    public var page = PhoneDestination.home
    /// Whether the page holds what was not saved now.
    public var holds: @MainActor () -> Bool = { false }
    /// Asks the person (or lets the leave wait for the page to settle), and says whether the leave is kept for that; a page that may
    /// not be left just now says false, and the leave is dropped.
    public var ask: @MainActor () -> Bool = { false }
    /// The leave waiting for the person's answer.
    public private(set) var leave: (@MainActor () -> Void)?

    public init() {}

    public var holdsUnsaved: Bool {
        holds()
    }

    public func askToLeave(_ leave: @escaping @MainActor () -> Void) {
        self.leave = leave
        if !ask() { self.leave = nil }
    }

    /// The person kept editing: the leave that waited is dropped.
    public func stay() {
        leave = nil
    }

    /// The leave that waited goes on, once; false where none waited.
    @discardableResult
    public func goOn() -> Bool {
        guard let leave else { return false }
        self.leave = nil
        leave()
        return true
    }
}
