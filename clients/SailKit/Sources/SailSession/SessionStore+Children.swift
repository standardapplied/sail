import SailAPI

/// A thread's sub-threads: the threads an agent started from it to hand off a piece of its work (WIRE.md sections 4r and 4s), which
/// no channel's list holds. They are asked for a thread only where a screen shows them: under its row, shown open in Home's side
/// panel (``list(childrenOf:)``), and in the open thread's conversation where a note says one was started (``readSpawned()``);
/// never a row at a time, as each thread says how many it has (`children_count`, `children_running`), kept true by its own
/// `thread.changed`. Once read they are held as a channel's list is, at a cursor: a page of ``page``, more when asked; followed by
/// the stream (a sub-thread added, changed, read or removed, and its messages); kept through whatever their thread's row does, so
/// showing them again asks nothing; and after a break read again where a screen lists them, let go where none does.
extension SessionStore {
    /// A screen lists the sub-threads of `ids` under their rows: each read unless it is held at a cursor, and read again after a
    /// break while it is listed; one whose read failed is asked again only by ``retry(_:)``. One no longer listed stays held until
    /// a break.
    public func list(childrenOf ids: Set<String>) {
        listedChildren = ids
        for id in ids.sorted() where asks && failed[.children(id)] == nil {
            readChildren(of: id)
        }
    }

    /// The first page of thread `id`'s sub-threads read, unless they are held at a cursor. An answer, or a failure, that comes
    /// once no screen wants them (the thread no longer listed nor open: taken away, or its channel gone) is let go. One the
    /// server refuses (the thread gone, or no longer the person's to read) lets go of what was held of them; any other failure
    /// is kept for the screen to say.
    func readChildren(of id: String) {
        guard childrenAt[id] == nil else { return }
        let failed: @MainActor (SailError) -> Void = { [self] error in
            if case .refused = error { letGo(childrenOf: id) } else { self.failed[.children(id)] = error }
            onChange(.children)
        }
        fetch(
            .children(id), failure: failed, { [client] () async throws(SailError) in try await client.read(.children(thread: id, limit: Self.page)) },
            still: { [self] in childrenAt[id] == nil && (listedChildren.contains(id) || openThread == id) }
        ) { [self] page, at in
            hold(page, childrenOf: id, at: at)
        }
    }

    /// The next page of thread `id`'s sub-threads joins those held, when there is one: as a channel's next page does
    /// (``more(channel:)``), they are then held at the older of their cursor and the page's, the events after that applied again.
    public func moreChildren(of id: String) {
        guard let token = childrenNext[id], childrenAt[id] != nil else { return }
        fetch(
            .children(id), page: token, { [client] () async throws(SailError) in try await client.read(.children(thread: id, before: token, limit: Self.page)) },
            still: { [self] in childrenAt[id] != nil && childrenNext[id] == token }
        ) { [self] page, at in
            let held = children[id] ?? []
            let read = page.threads.filter { row in !held.contains { $0.id == row.id } }.map { $0.read(upTo: readTo[$0.channelID]) }
            children[id] = (held + read).sorted(by: Self.newestMade)
            learn(page.threads, of: id)
            childrenNext[id] = page.next
            childrenAt[id] = min(childrenAt[id] ?? at, at)
            readSpawned()
        }
    }

    /// Whether more of thread `id`'s sub-threads are left to read.
    public func moreChildren(leftOf id: String) -> Bool {
        childrenNext[id] != nil
    }

    /// The open thread's conversation shows where its agent started sub-threads (a note of each, ``ChannelMessage/spawned``): they
    /// are read, once, and while a note held names one not among those read, their next page, a page at a time. One its notes
    /// name that no page holds is not the person's to see.
    func readSpawned() {
        guard let id = openThread, threadAt != nil else { return }
        let named = messages.compactMap(\.spawned?.thread)
        guard !named.isEmpty, failed[.children(id)] == nil else { return }
        guard childrenAt[id] != nil else { return readChildren(of: id) }
        let held = Set((children[id] ?? []).map(\.id))
        if named.contains(where: { !held.contains($0) }) { moreChildren(of: id) }
    }

    /// A read's answer in place of the sub-threads held of `parent`, but for one a command answered above it placed (the class's
    /// rule), each read as far as its channel's read reaches.
    func hold(_ page: ThreadPage, childrenOf parent: String, at: Cursor) {
        failed[.children(parent)] = nil
        let placed = childrenAt[parent] == nil ? [] : (children[parent] ?? []).filter { answered(.child($0.id), after: at) }
        let read = page.threads.filter { row in !placed.contains { $0.id == row.id } }.map { $0.read(upTo: readTo[$0.channelID]) }
        children[parent] = (placed + read).sorted(by: Self.newestMade)
        learn(page.threads, of: parent)
        childrenNext[parent] = page.next
        childrenAt[parent] = at
        readSpawned()
    }

    /// A sub-thread as the server tells it now, among its parent's where they are held: one held is replaced, and one added
    /// joins them. One changed that they do not hold is on a page not read yet, or was not the person's to see when they were
    /// read: it is left to the page that lists it.
    func place(child thread: ChannelThread, of parent: String, at cursor: Cursor, adds: Bool, answer: Bool) {
        parents[thread.id] = parent
        refusals[thread.id] = nil
        guard let list = children[parent] else { return }
        let held = list.first { $0.id == thread.id }
        guard held != nil || adds, fresh(&childrenAt[parent], cursor, .child(thread.id), answer: answer) else { return }
        children[parent] = (list.filter { $0.id != thread.id } + [thread.keeping(held, met: me?.person.id).naming(artifactOf: held)]).sorted(by: Self.newestMade)
    }

    /// A message heard in sub-thread `message.threadID` of `parent` moves its row among its parent's, where it is held.
    func move(childBy message: ChannelMessage, of parent: String, in channel: String, at cursor: Cursor, answer: Bool) {
        guard let list = children[parent], list.contains(where: { $0.id == message.threadID }), fresh(&childrenAt[parent], cursor, answer: answer) else { return }
        children[parent] = list.map { $0.id == message.threadID ? $0.moved(by: message, reader: me?.person.id, readTo: readTo[channel]) : $0 }
    }

    /// A thread taken away takes its own sub-threads with it, and leaves its parent's where they are held.
    func remove(child thread: ChannelThread, at cursor: Cursor) {
        letGo(childrenOf: thread.id)
        guard let parent = thread.parentThreadID ?? parents[thread.id], children[parent] != nil, fresh(&childrenAt[parent], cursor) else { return }
        children[parent]?.removeAll { $0.id == thread.id }
        readSpawned()
    }

    /// A change of sub-thread `id` told alone, with no `thread.changed` (its task, its computer), made to its row among its
    /// parent's where it is held and not newer; whether it was.
    func alter(child id: String, at cursor: Cursor, _ changed: (ChannelThread) -> ChannelThread) -> Bool {
        guard let parent = parents[id], let list = children[parent], list.contains(where: { $0.id == id }), fresh(&childrenAt[parent], cursor, .child(id)) else { return false }
        children[parent] = list.map { $0.id == id ? changed($0) : $0 }
        return true
    }

    /// Every sub-thread held of channel `channel` read up to `cursor`, as its threads are (``read(threadsOf:at:)``).
    func read(childrenIn channel: String, upTo cursor: Int) {
        children = children.mapValues { list in list.map { $0.channelID == channel ? $0.read(upTo: cursor) : $0 } }
    }

    /// After a break: the sub-threads no screen lists are let go, but the open thread's, which its own read asks again where its
    /// conversation shows them; the rest stay as they were, at no cursor, until their own read answers, asked here.
    func readChildrenAgain() {
        for id in children.keys where !listedChildren.contains(id) && id != openThread { letGo(childrenOf: id) }
        (childrenAt, childrenNext) = ([:], [:])
        list(childrenOf: listedChildren)
    }

    /// The sub-threads of channel `channel`'s threads `held` and of its sub-threads held, and every sub-thread in that channel,
    /// are let go with it.
    func forgetChildren(in channel: String, of held: Set<String>) {
        let inChannel = held.union(children.values.joined().filter { $0.channelID == channel }.map(\.id))
        for id in inChannel { letGo(childrenOf: id) }
        listedChildren.subtract(inChannel)
        children = children.mapValues { list in list.filter { $0.channelID != channel } }
    }

    private func letGo(childrenOf id: String) {
        (children[id], childrenAt[id], childrenNext[id], failed[.children(id)]) = (nil, nil, nil, nil)
    }

    private func learn(_ threads: [ChannelThread], of parent: String) {
        for thread in threads { parents[thread.id] = parent }
    }

    /// Sub-threads in the server's order: the newest made first, and of two made together the greater id.
    static func newestMade(_ first: ChannelThread, _ second: ChannelThread) -> Bool {
        (first.createdAt, first.id) > (second.createdAt, second.id)
    }
}
