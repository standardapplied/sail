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

/// What a channel's screen draws: its threads, newest activity first, nil until the first are read; the failure of the last read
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
    public let id: String
    public let row: TwoLineRow
}

extension SessionStore {
    /// Someone the members held do not name: a thread's newest line is never shown without an author.
    public static let someone = "Someone"

    public func sidebar() -> [SidebarEntry] {
        (me?.channels ?? []).map { .channel(SidebarChannel(id: $0.id, name: $0.name, unread: $0.unread ?? false, agentsPaused: $0.agentsPaused)) } + [.thisMac]
    }

    /// The screen of channel `id`, one of the person's; its rows' times are said as of `now`.
    public func channelScreen(_ id: String, now: Date) -> ChannelScreen? {
        guard let me, let channel = me.channels.first(where: { $0.id == id }) else { return nil }
        let named = { [self] (member: String) in name(of: member, in: id) ?? Self.someone }
        let rows = threads[id]?.map { thread in
            ThreadRowFacts(id: thread.id, row: .thread(thread, author: named(thread.last.author), state: state(of: thread, named: named), now: now))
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
