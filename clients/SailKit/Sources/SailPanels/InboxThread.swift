/// The thread an item of the Inbox opened: the item, by its id, and its thread and the thread's channel, by theirs. It stays the
/// place while its thread shows, after the item left the inbox.
public struct InboxThread: Hashable, Sendable {
    public let item: String
    public let channel: String
    public let thread: String

    public init(item: String, channel: String, thread: String) {
        self.item = item
        self.channel = channel
        self.thread = thread
    }
}
