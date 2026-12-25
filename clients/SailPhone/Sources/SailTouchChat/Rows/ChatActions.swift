import SailAPI
import SailDesign
import SailSession

/// What a person does in a thread's conversation, said by closure: the views here hold no store and decide nothing, so whatever
/// composes them (the live session, a gallery) says what each press does. Each defaults to nothing.
public struct ChatActions {
    /// An ask's answer, to the ask on the line `key`.
    public var answer: @MainActor (ThreadLine.Key, ChatAnswer) -> Void = { _, _ in }
    /// Edit first, pressed on the ask on a line: its sheet is the screen's, so a card scrolled out of the lazy list keeps it up.
    public var editFirst: @MainActor (EditFirst) -> Void = { _ in }
    /// Ask again for the person's own post on the line `key` that was refused or not confirmed.
    public var tryAgain: @MainActor (ThreadLine.Key) -> Void = { _ in }
    /// Open or fold the steps under the agent's folded work on the line `key`.
    public var toggleSteps: @MainActor (ThreadLine.Key) -> Void = { _ in }
    /// Open the sub-thread whose id it is, and take it over.
    public var inspect: @MainActor (String) -> Void = { _ in }
    public var takeOver: @MainActor (String) -> Void = { _ in }
    /// Open what is happening in the thread (the activity line pressed), and go to the thread a sub-thread was started from.
    public var activity: @MainActor () -> Void = {}
    public var parent: @MainActor () -> Void = {}
    /// Open what a message refers to: an artifact's preview, or a thread (``ThreadRef/opens``).
    public var openRef: @MainActor (ThreadRef.Opens) -> Void = { _ in }
    /// The thread the conversation is of: a note's Sign in asks for its sign-in terminal in this thread's computer (``SignInButton``).
    public var thread: String?
    /// Whether the conversation still shows, which a sign-in's late answer asks before it takes the person to its terminal.
    public var shown = StillShown()

    public init() {}
}
