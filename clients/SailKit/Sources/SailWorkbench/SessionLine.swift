import SailAPI

/// One of a person's live sessions in a workspace as a list names it, where no tab of it is open:
/// a chat by its title, else "New chat", over its agent; a terminal by its agent, else "Shell".
public struct SessionLine: Equatable, Sendable {
    public static let chat = "Chat", terminal = "Terminal"
    public static let none = "No sessions"

    public let name: String
    public let detail: String

    public init(name: String, detail: String) {
        self.name = name
        self.detail = detail
    }

    /// The live sessions `handle` opened in `listing`, chats before terminals, each in the listing's
    /// order.
    public static func lines(_ listing: RunnerSessions, for handle: String) -> [SessionLine] {
        listing.liveChats(for: handle).map { SessionLine(name: $0.title ?? Workbench.newChat, detail: "\($0.agent.display) · \(chat)") }
            + listing.live(for: handle).map { SessionLine(name: $0.agent?.display ?? NewSessionWords.shell, detail: terminal) }
    }
}
