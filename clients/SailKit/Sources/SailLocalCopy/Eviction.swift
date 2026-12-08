import Foundation

/// What the copy lets go of, and in what order, when it is over its ceiling. The store carries the
/// steps out one at a time and stops when it is under.
enum Eviction {
    enum Step: Equatable, Sendable {
        /// Keep a thread's newest `keeping` messages and let the older ones go.
        case trim(thread: String, keeping: Int)
        case dropMessages(thread: String)
        /// A channel's threads and their messages, and that its list is held.
        case dropThreads(channel: String)
    }

    /// A thread holding `count` messages, last opened at `openedAt`.
    struct Held: Equatable, Sendable {
        let thread: String
        let openedAt: Date
        let count: Int

        init(thread: String, openedAt: Date, count: Int) {
            self.thread = thread
            self.openedAt = openedAt
            self.count = count
        }
    }

    struct Opened: Equatable, Sendable {
        let channel: String
        let openedAt: Date

        init(channel: String, openedAt: Date) {
            self.channel = channel
            self.openedAt = openedAt
        }
    }

    /// The steps, in order: the older messages of the least recently opened threads, then every
    /// message of them, then the thread lists of the least recently opened channels. What is
    /// pinned is in no step. Channels, members and what is unsent are never in one.
    static func plan(threads: [Held], channels: [Opened], pinned: Pinned, keeping: Int) -> [Step] {
        let loose = threads.filter { !pinned.threads.contains($0.thread) }.sorted { $0.openedAt < $1.openedAt }
        let trims = loose.filter { $0.count > keeping }.map { Step.trim(thread: $0.thread, keeping: keeping) }
        let drops = loose.map { Step.dropMessages(thread: $0.thread) }
        let lists = channels.filter { !pinned.channels.contains($0.channel) }.sorted { $0.openedAt < $1.openedAt }
        return trims + drops + lists.map { Step.dropThreads(channel: $0.channel) }
    }
}

/// What is on screen, named by the caller: no step of eviction touches it.
public struct Pinned: Equatable, Sendable {
    public var threads: Set<String>
    public var channels: Set<String>

    public init(threads: Set<String> = [], channels: Set<String> = []) {
        self.threads = threads
        self.channels = channels
    }
}
