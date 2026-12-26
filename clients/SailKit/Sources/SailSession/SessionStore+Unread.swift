import SailAPI

/// The person's unread threads across every channel (`GET /v1/threads?filter=unread`, WIRE.md 4zl, Q1), in the server's order (the
/// newest activity first), as the pages read hold them.
public struct UnreadThreads: Equatable, Sendable {
    public internal(set) var threads: [ChannelThread] = []
    /// The token of the page after those held; nil after the last.
    public internal(set) var next: String?
    /// Whether a first page was read: before it, nothing held says there is nothing unread.
    public internal(set) var isRead = false

    public var more: Bool {
        next != nil
    }
}

extension SessionStore {
    /// A screen lists the person's unread threads across every channel: their first page is read each time one does, what is held
    /// shown meanwhile, so a screen shown again paints at once and then says what the server says now. Each call is matched by
    /// ``unlistUnread()``; the pages stay held after, for the next showing, and go after a break where no screen lists them.
    public func listUnread() {
        unreadLists += 1
        if unreadThreads == nil { unreadThreads = UnreadThreads() }
        readUnreadFirstPage()
    }

    /// A screen that listed the unread threads went away.
    public func unlistUnread() {
        unreadLists = max(0, unreadLists - 1)
    }

    /// The unread threads a screen shows: those held, but those the person has read since (this app's mark through their newest
    /// message) and those the store learned are gone.
    public func unread() -> [ChannelThread] {
        (unreadThreads?.threads ?? []).filter { thread in
            (marked[thread.id] ?? 0) < thread.last.seq && !forgot(thread: thread.id)
        }
    }

    func readUnreadFirstPage() {
        fetch(
            .unread, { [client] () async throws(SailError) in try await client.read(.allThreads(filter: "unread", limit: Self.page)) },
            still: { [self] in unreadThreads != nil }
        ) { [self] page, _ in
            (failed[.unread], failed[.unreadPage]) = (nil, nil)
            unreadThreads = UnreadThreads(threads: page.threads, next: page.next, isRead: true)
        }
    }

    /// The next page of the unread threads joins those held, when there is one; a page after one no longer held (the first read
    /// again meanwhile) is let go.
    public func moreUnread() {
        guard let held = unreadThreads, held.isRead, let token = held.next else { return }
        fetch(
            .unreadPage, page: token,
            { [client] () async throws(SailError) in try await client.read(.allThreads(filter: "unread", before: token, limit: Self.page)) },
            still: { [self] in unreadThreads?.next == token }
        ) { [self] page, _ in
            guard var unread = unreadThreads else { return }
            let ids = Set(unread.threads.map(\.id))
            unread.threads += page.threads.filter { !ids.contains($0.id) }
            unread.next = page.next
            unreadThreads = unread
        }
    }

    /// After a break: read again while a screen lists them, let go where none does.
    func readUnreadAgain() {
        guard unreadThreads != nil else { return }
        if unreadLists > 0 { readUnreadFirstPage() } else { unreadThreads = nil }
    }
}
