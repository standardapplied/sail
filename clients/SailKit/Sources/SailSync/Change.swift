#if HAS_SQLITE
import Foundation
import SailAPI

/// The types of a `change` frame (WIRE.md section 4).
enum ChangeType: String, CaseIterable, Sendable {
    case messageAdded = "message.added"
    case messageChanged = "message.changed"
    case threadAdded = "thread.added"
    case threadChanged = "thread.changed"
    case threadRemoved = "thread.removed"
    case threadRead = "thread.read"
    case taskChanged = "task.changed"
    case computerChanged = "computer.changed"
    case channelAdded = "channel.added"
    case channelChanged = "channel.changed"
    case channelRemoved = "channel.removed"
    case memberAdded = "member.added"
    case memberChanged = "member.changed"
    case environmentChanged = "environment.changed"
    case inboxAdded = "inbox.added"
    case inboxChanged = "inbox.changed"
    case inboxRemoved = "inbox.removed"
}

/// What a change carries, by its type.
enum Heard: Equatable, Sendable {
    case channelAdded(Channel)
    case channelChanged(Channel)
    /// A channel read of the person's own, on any device: `unread` and the cursor their mark stands at.
    case channelRead(Channel, upTo: Int)
    case channelRemoved(String)
    case member(Member)
    case threadAdded(ChannelThread)
    case threadChanged(ChannelThread)
    case threadRead(ChannelThread)
    /// A personal removal says what the channel's `unread` is without the thread.
    case threadRemoved(String, in: String, channel: ChannelThread.ChannelUnread?)
    case messageAdded(ChannelMessage, channel: String)
    case messageChanged(ChannelMessage, channel: String)
    /// A type with no recorded example yet, or none a screen of this app shows: `task.changed`,
    /// `computer.changed`, `environment.changed` and `inbox.*`. Nothing is stored; the cursor moves.
    case untold(ChangeType)
    /// A type this app does not know.
    case unknown(String)
}

/// One `change` frame: the cursor it is `id`, and what it says.
struct Change: Equatable, Sendable {
    let id: Cursor
    let heard: Heard

    static func read(_ data: Data, id: String, route: String) throws(SailError) -> Change {
        guard let cursor = Cursor(header: id) else {
            throw .undecodable(Undecodable(route: route, field: "id", reason: "the event has no cursor"))
        }
        return Change(id: cursor, heard: try SailJSON.decode(Envelope.self, from: data, route: route).heard)
    }

    private struct Envelope: Decodable {
        let heard: Heard

        private enum CodingKeys: String, CodingKey {
            case type, object
            case channelID = "channel_id"
            case threadID = "thread_id"
        }

        /// A thread of an event told to the person alone says what its channel's `unread` is.
        private static func carrying(_ thread: ChannelThread, in fields: KeyedDecodingContainer<CodingKeys>) throws -> ChannelThread {
            guard thread.channel != nil else {
                throw DecodingError.keyNotFound(CodingKeys.object, .init(codingPath: fields.codingPath + [CodingKeys.object], debugDescription: "channel"))
            }
            return thread
        }

        /// A channel told to the person alone says where their mark stands.
        private static func channel(_ channel: Channel, in fields: KeyedDecodingContainer<CodingKeys>) throws -> Heard {
            guard channel.unread != nil else { return .channelChanged(channel) }
            guard let mark = channel.readUpTo else {
                throw DecodingError.keyNotFound(CodingKeys.object, .init(codingPath: fields.codingPath + [CodingKeys.object], debugDescription: "read_up_to"))
            }
            return .channelRead(channel, upTo: mark)
        }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            let name = try fields.decode(String.self, forKey: .type)
            guard let type = ChangeType(rawValue: name) else { heard = .unknown(name); return }
            switch type {
            case .channelAdded: heard = .channelAdded(try fields.decode(Channel.self, forKey: .object))
            case .channelChanged: heard = try Self.channel(try fields.decode(Channel.self, forKey: .object), in: fields)
            case .channelRemoved: heard = .channelRemoved(try fields.decode(String.self, forKey: .channelID))
            case .memberAdded, .memberChanged: heard = .member(try fields.decode(Member.self, forKey: .object))
            case .threadAdded: heard = .threadAdded(try fields.decode(ChannelThread.self, forKey: .object))
            case .threadChanged: heard = .threadChanged(try fields.decode(ChannelThread.self, forKey: .object))
            case .threadRead: heard = .threadRead(try Self.carrying(try fields.decode(ChannelThread.self, forKey: .object), in: fields))
            case .threadRemoved:
                let thread = try fields.decode(ChannelThread.self, forKey: .object)
                let personal = thread.lastReadSeq == nil ? thread : try Self.carrying(thread, in: fields)
                heard = .threadRemoved(try fields.decode(String.self, forKey: .threadID), in: thread.channelID, channel: personal.channel)
            case .messageAdded:
                heard = .messageAdded(try fields.decode(ChannelMessage.self, forKey: .object), channel: try fields.decode(String.self, forKey: .channelID))
            case .messageChanged:
                heard = .messageChanged(try fields.decode(ChannelMessage.self, forKey: .object), channel: try fields.decode(String.self, forKey: .channelID))
            case .taskChanged, .computerChanged, .environmentChanged, .inboxAdded, .inboxChanged, .inboxRemoved: heard = .untold(type)
            }
        }
    }
}
#endif
