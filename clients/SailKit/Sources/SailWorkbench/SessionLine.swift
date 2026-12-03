import Foundation
import SailAPI

/// One of a person's live sessions in a workspace as a list names it, where no tab of it is open:
/// a chat by its title, else "New chat", over its agent; a terminal by its agent, else "Shell".
public struct SessionLine: Equatable, Sendable, Identifiable {
    public static let chat = "Chat", terminal = "Terminal"
    public static let none = "No sessions"
    /// Said once where terminals are listed and none opens: on a phone, until its terminal ships.
    public static let terminalsOnTheMac = "Terminals open on the Mac for now."

    /// The session's own name: a chat's id, a terminal's session.
    public let id: String
    public let place: Place
    public let name: String
    public let detail: String
    /// The chat it is as its listing has it, nil for a terminal.
    public let chat: ChatRow?

    public init(id: String, place: Place, name: String, detail: String, chat: ChatRow? = nil) {
        self.id = id
        self.place = place
        self.name = name
        self.detail = detail
        self.chat = chat
    }

    /// Where it runs, as a list of every workspace's sessions says it: "dock · harbor".
    public var spot: String {
        "\(place.names.name) · \(place.names.project)"
    }

    /// What tells it from its workspace's other sessions, where the workspace is already said: its
    /// agent and form, and for a chat when it began.
    public var told: String {
        guard let chat else { return detail }
        return "\(detail) · started \(chat.createdAt.formatted(Date.FormatStyle().day().month(.abbreviated).hour().minute()))"
    }

    /// The live sessions `handle` opened in `listing`, the listing of `place`: chats before
    /// terminals, each in the listing's order.
    public static func lines(_ listing: RunnerSessions, in place: Place, for handle: String) -> [SessionLine] {
        listing.liveChats(for: handle).map { SessionLine(id: $0.name, place: place, name: $0.title ?? Workbench.newChat, detail: "\($0.agent.display) · \(chat)", chat: $0) }
            + listing.live(for: handle).map { SessionLine(id: $0.name, place: place, name: $0.agent?.display ?? NewSessionWords.shell, detail: terminal) }
    }
}
