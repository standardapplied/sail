import Foundation

/// What the shell asks of an editing page (``UnsavedWork``): its page, whether it holds words not saved, and the ask, with the leave
/// the person's Discard goes on with. The knowledge editor and a skill's form are guarded by it alike.
@MainActor
public final class EditWatcher: UnsavedWork {
    public var page = PhoneDestination.home
    public var holds: @MainActor () -> Bool = { false }
    public var ask: @MainActor (_ leave: @escaping @MainActor () -> Void) -> Void = { _ in }
    public var leave: (@MainActor () -> Void)?

    public init() {}

    public var holdsUnsaved: Bool {
        holds()
    }

    public func askToLeave(_ leave: @escaping @MainActor () -> Void) {
        ask(leave)
    }
}
