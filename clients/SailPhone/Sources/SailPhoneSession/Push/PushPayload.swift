import Foundation

/// What a push of the server carries (WIRE.md section 4zd), read from the notification's `userInfo`: the routing ids and the badge,
/// never more than the server put there. A word it does not know is kept as it came, so a kind a later server adds is shown as the
/// system shows any alert and routed by its ids.
public struct PushPayload: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case approval, ask, mention, waits, agentPaused, terminalAttention, withdraw
        case other(String)

        init(_ word: String) {
            self = switch word {
            case "approval": .approval
            case "ask": .ask
            case "mention": .mention
            case "waits": .waits
            case "agent_paused": .agentPaused
            case "terminal_attention": .terminalAttention
            case "withdraw": .withdraw
            default: .other(word)
            }
        }
    }

    public let kind: Kind
    public let threadID: String?
    public let channelID: String?
    public let inboxID: String?
    /// The ask a fixed-choice push is about, as `thread.seq`.
    public let message: String?
    /// The decisions the ask offers, as the server names them (`allow`, `allow_always`, `deny`).
    public let options: [String]
    public let sessionID: String?
    /// What a silent push says to take back: the collapse id its alert was sent under.
    public let collapseID: String?
    /// The server's count of what needs the person once this push is told (`aps.badge`).
    public let badge: Int?
    public let category: String?

    public init(
        kind: Kind, threadID: String? = nil, channelID: String? = nil, inboxID: String? = nil, message: String? = nil, options: [String] = [],
        sessionID: String? = nil, collapseID: String? = nil, badge: Int? = nil, category: String? = nil
    ) {
        self.kind = kind
        self.threadID = threadID
        self.channelID = channelID
        self.inboxID = inboxID
        self.message = message
        self.options = options
        self.sessionID = sessionID
        self.collapseID = collapseID
        self.badge = badge
        self.category = category
    }

    /// The payload `userInfo` holds; nil for a notification that is not Sail's (no `sail.kind`).
    public init?(userInfo: [AnyHashable: Any]) {
        guard JSONSerialization.isValidJSONObject(userInfo), let data = try? JSONSerialization.data(withJSONObject: userInfo),
              let wire = try? JSONDecoder().decode(Wire.self, from: data), let sail = wire.sail else { return nil }
        self.init(
            kind: Kind(sail.kind), threadID: sail.threadID, channelID: sail.channelID, inboxID: sail.inboxID, message: sail.message,
            options: sail.options ?? [], sessionID: sail.sessionID, collapseID: sail.collapseID, badge: wire.aps?.badge, category: wire.aps?.category
        )
    }

    private struct Wire: Decodable {
        let aps: APS?
        let sail: Sail?

        struct APS: Decodable {
            let badge: Int?
            let category: String?
        }

        struct Sail: Decodable {
            let kind: String
            let threadID: String?
            let channelID: String?
            let inboxID: String?
            let message: String?
            let options: [String]?
            let sessionID: String?
            let collapseID: String?

            private enum CodingKeys: String, CodingKey {
                case kind, message, options
                case threadID = "thread_id"
                case channelID = "channel_id"
                case inboxID = "inbox_id"
                case sessionID = "session_id"
                case collapseID = "collapse_id"
            }
        }
    }
}
