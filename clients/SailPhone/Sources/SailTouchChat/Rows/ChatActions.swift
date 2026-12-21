import SailAPI
import SailDesign
import SailSession

/// What a person does in a thread's conversation, said by closure: the views here hold no store and decide nothing, so whatever
/// composes them (the live session, a gallery) says what each press does. Each defaults to nothing.
public struct ChatActions {
    /// An ask's answer, to the ask on the line `key`.
    public var answer: @MainActor (ThreadLine.Key, ChatAnswer) -> Void = { _, _ in }
    /// Ask again for the person's own post on the line `key` that was refused or not confirmed.
    public var tryAgain: @MainActor (ThreadLine.Key) -> Void = { _ in }
    /// Open or fold the steps under the agent's folded work on the line `key`.
    public var toggleSteps: @MainActor (ThreadLine.Key) -> Void = { _ in }
    /// Open the sub-thread whose id it is, and take it over.
    public var inspect: @MainActor (String) -> Void = { _ in }
    public var takeOver: @MainActor (String) -> Void = { _ in }
    /// What a queued agent's row offers: run it now, or remove it.
    public var queue: @MainActor (ThreadQueueRow, QueueOffer) -> Void = { _, _ in }

    public init() {}
}
