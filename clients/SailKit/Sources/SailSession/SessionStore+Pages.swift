import SailAPI

extension SessionStore {
    /// The next page of the channel's threads joins those held, when there is one. The list is then held at the older of its cursor
    /// and the page's, and the events after that are applied to every row: a row of the page misses none, and a row that had one
    /// already is not changed by it again, as every event replaces what it names.
    public func more(channel id: String) {
        guard let token = next[id], listsAt[id] != nil else { return }
        fetch(.channel(id), { [client] () async throws(SailError) in try await client.read(.threads(channel: id, before: token, limit: Self.page)) }, still: { [self] in listsAt[id] != nil }) { [self] page, at in
            let held = threads[id] ?? []
            threads[id] = (held + page.threads.filter { row in !held.contains { $0.id == row.id } }).sorted(by: Self.newest)
            next[id] = page.next
            listsAt[id] = min(listsAt[id] ?? at, at)
        }
    }

    /// The page of the open thread's messages before the oldest held joins them, unless message 1 is held. As with a channel's next
    /// page, the thread is then held at the older of its cursor and the page's, and the events after that are applied again.
    public func older() {
        guard let id = openThread, threadAt != nil, let oldest = messages.first?.seq, oldest > 1 else { return }
        let page = Endpoint<MessagePage>.messages(thread: id, beforeSeq: oldest, limit: Self.page)
        fetch(.thread(id), { [client] () async throws(SailError) in try await client.read(page) }, still: { [self] in openThread == id && threadAt != nil }) {
            [self] page, at in
            messages = (page.messages.filter { row in !messages.contains { $0.id == row.id } } + messages).sorted { $0.seq < $1.seq }
            threadAt = min(threadAt ?? at, at)
        }
    }
}
