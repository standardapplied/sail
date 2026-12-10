import Foundation
import SailAPI
import SailDesign

/// A line of the sidebar: one of the person's channels, in the order the server lists them, then This Mac, the person's own space.
public enum SidebarEntry: Equatable, Sendable {
    case channel(SidebarChannel)
    case thisMac
}

/// A channel as the sidebar says it: its name, whether anything in it is unread, and whether its
/// agents are paused.
public struct SidebarChannel: Equatable, Sendable {
    public let id: String
    public let name: String
    public let unread: Bool
    public let agentsPaused: Bool
}

/// What a channel's screen draws: its threads, newest activity first, after those the person started that the server has not
/// answered, nil until the first are read; the failure of the last read
/// of them; how many people are in it; whether older threads are left to read; and the connection.
public struct ChannelScreen: Equatable, Sendable {
    public let name: String
    public let rows: [ThreadRowFacts]?
    public let failed: SailError?
    public let people: Int
    public let more: Bool
    public let connection: SessionStore.Connection
}

/// A thread's row in its channel's list.
public struct ThreadRowFacts: Equatable, Sendable {
    /// What a row is of: a thread, by its id; or one the person started that the server has not answered, by its client id, which
    /// opens nothing.
    public enum Key: Hashable, Sendable {
        case thread(String)
        case starting(ClientID)

        /// The id its list knows it by.
        public var id: String {
            switch self {
            case let .thread(id): id
            case let .starting(clientID): clientID.rawValue
            }
        }
    }

    public let key: Key
    public let row: TwoLineRow

    public var id: String {
        key.id
    }
}

extension SessionStore {
    /// Someone the members held do not name: a thread's newest line is never shown without an author.
    public static let someone = "Someone"

    /// What `id`, a person or an agent of `channel`, is called there; one who left is still named. Nil while the channel's members
    /// are not held, or when they do not list `id`.
    public func name(of id: String, in channel: String) -> String? {
        members[channel]?.first { $0.id == id }?.name
    }

    /// The threads started in `channel` not answered yet, or not taken: the top of its list.
    public func starting(in channel: String) -> [Outgoing] {
        pending.filter { if case .channel(channel, _) = $0.into { true } else { false } }
    }

    public func sidebar() -> [SidebarEntry] {
        (me?.channels ?? []).map { .channel(SidebarChannel(id: $0.id, name: $0.name, unread: $0.unread ?? false, agentsPaused: $0.agentsPaused)) } + [.thisMac]
    }

    /// The screen of channel `id`, one of the person's; its rows' times are said as of `now`.
    public func channelScreen(_ id: String, now: Date) -> ChannelScreen? {
        guard let me, let channel = me.channels.first(where: { $0.id == id }) else { return nil }
        let named = { [self] (member: String) in name(of: member, in: id) ?? Self.someone }
        let starting = starting(in: id).map { post in
            let title = if case let .channel(_, title?) = post.into { title } else { post.text }
            let detail = post.failed == nil ? ThreadWords.starting : ThreadWords.notStarted
            return ThreadRowFacts(key: .starting(post.clientID), row: TwoLineRow(title: title, time: "", detail: detail))
        }
        let rows = threads[id].map { threads in
            starting + threads.map { thread in
                let row = TwoLineRow.thread(thread, author: named(thread.last.author), state: state(of: thread, named: named), now: now)
                return ThreadRowFacts(key: .thread(thread.id), row: row)
            }
        }
        let people = members[id]?.filter { $0.kind == .known(.person) && !$0.left }.count ?? 0
        return ChannelScreen(name: channel.name, rows: rows, failed: failed[.channel(id)], people: people, more: next[id] != nil, connection: connection)
    }
}

extension SessionStore {
    /// The state `thread` says to the person, in its row and its pane, with whom it waits on named by `named`.
    func state(of thread: ChannelThread, named: (String) -> String) -> ThreadState {
        let paused = me?.channels.first { $0.id == thread.channelID }?.agentsPaused ?? false
        let facts = ThreadState.Facts(
            turn: thread.turn != nil, askTo: thread.ask?.to, needs: thread.task?.waitsOn, stage: thread.task?.known, agent: thread.agent != nil,
            agentsPaused: paused
        )
        return ThreadState(facts, me: me?.person.id ?? "", name: named)
    }
}

extension ChannelThread.BoardTask {
    /// Its stage when this client knows the word.
    var known: TaskStage? {
        if case let .known(stage) = stage { stage } else { nil }
    }
}
