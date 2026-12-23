import SailAPI

/// The detail of a `steps` message of the open thread, opened by the person: being read, its turn's items, or why they could not be
/// read.
public enum StepsDetail: Equatable, Sendable {
    case reading
    case read([ChatItem])
    case failed(SailError)
}

extension SessionStore {
    /// The next page of the channel's threads joins those held, when there is one. The list is then held at the older of its cursor
    /// and the page's, and the events after that are applied to every row: a row of the page misses none, and a row that had one
    /// already is not changed by it again, as every event replaces what it names. A page after one no longer held (the list read
    /// again meanwhile) is let go, and so is its failure.
    public func more(channel id: String) {
        guard let token = next[id], listsAt[id] != nil else { return }
        fetch(
            .channel(id), page: token, { [client] () async throws(SailError) in try await client.read(.threads(channel: id, before: token, limit: Self.page)) },
            still: { [self] in listsAt[id] != nil && next[id] == token }
        ) { [self] page, at in
            join(page.threads, of: id, at: at)
            next[id] = page.next
        }
    }

    /// The threads of channel `id` active for the person join a list held before a screen asked for them sorted
    /// (``open(channel:active:)``), as a next page joins it; a failure says nothing, and the next read of the list holds them.
    func joinActive(of id: String) {
        guard listsAt[id] != nil else { return }
        fetch(
            .channel(id), page: Self.activePage, failure: { _ in }, { [self] () async throws(SailError) in try await readActive(id) },
            still: { [self] in listsAt[id] != nil }
        ) { [self] threads, at in
            join(threads, of: id, at: at)
        }
    }

    /// `rows` read at `at` join channel `id`'s list, each one it does not hold: the list is then held at the older of its cursor and
    /// theirs, and the events after that are applied to every row (a row it held is not changed by one again, as every event
    /// replaces what it names).
    private func join(_ rows: [ChannelThread], of id: String, at: Cursor) {
        let held = threads[id] ?? []
        let ids = Set(held.map(\.id))
        let read = rows.filter { !ids.contains($0.id) }.map { $0.read(upTo: readTo[id]) }
        threads[id] = (held + read).sorted(by: Self.newest)
        reread(read, of: id, at: at)
        listsAt[id] = min(listsAt[id] ?? at, at)
    }

    /// The page of the open thread's messages before the oldest held joins them, unless message 1 is held, or the last page asked
    /// failed: that one is asked again only by ``retry(_:)``. As with a channel's next page, the thread is then held at the older of
    /// its cursor and the page's, and the events after that are applied again; a page before a message no longer the oldest held
    /// (the thread read again meanwhile) is let go, and so is its failure, and holds back no read of the thread.
    public func older() {
        guard let id = openThread, failed[.thread(id)] == nil else { return }
        older(id)
    }

    func older(_ id: String) {
        guard threadAt != nil, let oldest = messages.first?.seq, oldest > 1 else { return }
        let page = Endpoint<MessagePage>.messages(thread: id, beforeSeq: oldest, limit: Self.page)
        fetch(
            .thread(id), page: String(oldest), { [client] () async throws(SailError) in try await client.read(page) },
            still: { [self] in openThread == id && threadAt != nil && messages.first?.seq == oldest }
        ) { [self] page, at in
            messages = (page.messages.filter { row in !messages.contains { $0.id == row.id } } + messages).sorted { $0.seq < $1.seq }
            threadAt = min(threadAt ?? at, at)
            readSpawned()
        }
    }

    /// Opens the open thread's folded work `id`, reading its first page of detail, or shuts it. Its detail is read again each time it
    /// opens: it is kept only while open.
    public func toggle(steps id: String) {
        guard asks, let thread = openThread else { return }
        guard steps.removeValue(forKey: id) == nil else { return onChange(.messages) }
        steps[id] = .reading
        stepsReads[id, default: 0] += 1
        let asked = stepsReads[id]
        onChange(.messages)
        spawn { [self] in
            let detail: StepsDetail
            do throws(SailError) {
                detail = .read(try await client.read(.steps(of: id, thread: thread)).response.items)
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
                detail = .failed(error)
            }
            guard !Task.isCancelled, openThread == thread, stepsReads[id] == asked, steps[id] == .reading else { return }
            steps[id] = detail
            onChange(.messages)
        }
    }
}
