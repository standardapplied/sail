#if HAS_SQLITE
import Foundation
import SailAPI
import SailLocalCopy

/// A read the engine owns. Each is asked once at a time: while one is in flight, asking again is asking nothing, except for those
/// that ``Read/reconsiders``, which are run once more when they end.
enum Read: Hashable, Sendable {
    case me
    case thread(String)
    case threads(channel: String, before: String?)
    case members(channel: String)
    case messages(thread: String, before: Int?)
    /// A channel a screen opened: its first page of threads and its members, whichever are not held.
    case openingChannel(String)
    /// A thread a screen opened: its row if it is not held or its mark is not known, and its newest
    /// messages if the held ones do not reach its last.
    case openingThread(String)
}

extension Read {
    /// Whether it reads the list of threads of `channel`, whose answer may be older than a change told meanwhile.
    func readsList(of channel: String) -> Bool {
        listChannel == channel
    }

    /// The channel whose list of threads it reads.
    var listChannel: String? {
        switch self {
        case let .threads(of, _), let .openingChannel(of): of
        default: nil
        }
    }

    /// Whether the person or a screen asks for it again of itself, as the hello does.
    var isAskedOfOpen: Bool {
        switch self {
        case .me, .openingChannel, .openingThread: true
        default: false
        }
    }

    /// Whether asking for it while it is in flight means running it once more when it ends: what it reads may be older than what made
    /// the ask (a thread the stream has announced since, the unread mark a removal left unsaid).
    var reconsiders: Bool {
        switch self {
        case .me, .openingChannel, .openingThread: true
        default: false
        }
    }
}

extension SailSync {
    /// Asks for `key`. One that ``Read/reconsiders`` and is asked again while it is in flight is run once more when it ends.
    func read(_ key: Read) {
        guard !link.stopped else { return }
        guard !reads.has(key) else {
            if key.reconsiders { reads.askAgainWhenDone(key) }
            return
        }
        reads.keep(spawn(.read) { [self] number in
            await perform(key)
            let ended = reads.finish(key, number: number)
            guard ended.kept else { return }
            if ended.askedAgain { read(key) }
            refresh()
        }, for: key)
        refresh()
    }

    func readOpen() {
        for channel in open.channels.sorted() { read(.openingChannel(channel)) }
        for thread in open.threads.sorted() { read(.openingThread(thread)) }
    }

    /// Asks until the answer is stored, waiting longer after each transport failure; an answer the
    /// server refuses or this app cannot read is given up, and one that ends the sign-in ends the
    /// engine.
    func perform(_ key: Read) async {
        var failures = 0
        while !Task.isCancelled {
            var asked: Duration?
            do {
                try await fetch(key)
                return
            } catch let error as SailError {
                guard !ends(with: error), error.isTransientForTheEngine else { return report(error) }
                asked = error.askedToWait
            } catch {}
            guard await backoff(failures, asked: asked) else { return }
            failures += 1
        }
    }

    /// Waits as long as the server asked, or as the backoff says after `failures`; false when cancelled meanwhile.
    func backoff(_ failures: Int, asked: Duration? = nil) async -> Bool {
        return (try? await sleep(asked ?? ReconnectWaits.standard.wait(after: failures))) != nil
    }

    func report(_ error: SailError) {
        if case let .undecodable(undecodable) = error { onUnreadable(undecodable) }
    }

    private func fetch(_ key: Read) async throws {
        switch key {
        case .me: try await fetchMe()
        case let .thread(id): try await fetchThread(id)
        case let .threads(channel, before): try await fetchThreads(channel, before: before)
        case let .members(channel): try await fetchMembers(channel)
        case let .messages(thread, before): try await fetchMessages(thread, before: before)
        case let .openingChannel(id): try await openChannel(id)
        case let .openingThread(id): try await openThread(id)
        }
    }

    private func openChannel(_ id: String) async throws {
        if copy.channel(id) == nil { try await fetchMe() }
        if copy.threads(in: id) == nil { try await fetchThreads(id, before: nil) }
        if copy.members(of: id) == nil { try await fetchMembers(id) }
    }

    private func openThread(_ id: String) async throws {
        if copy.thread(id) == nil || !copy.readIsKnown(thread: id) { try await fetchThread(id) }
        guard !reaches(id) else { return }
        try await fetchMessages(id, before: nil)
    }

    /// Whether the messages held of the thread reach its newest line.
    private func reaches(_ id: String) -> Bool {
        guard let last = copy.thread(id)?.value.last.seq, let held = copy.held(in: id)?.value else { return false }
        return held.hi >= last
    }

    private func fetchMe() async throws {
        let (me, cursor) = try await client.read(.me)
        try Task.checkCancellation()
        if let channel = me.channels.first(where: { $0.unread == nil }) { throw Self.missing("channels[].unread", of: channel.id, route: "GET /v1/me") }
        if let held = copy.me()?.value.server.id, held != me.server.id { return try anotherServer(answers: me, at: cursor) }
        try copy.write { try $0.put(me, at: cursor) }
    }

    /// The person's own answer says the server is another than the copy's (the address now reaches another server, which no `hello` has
    /// said yet): what the copy holds is the other's, so it is dropped as a `hello` of another server would, and the stream is asked again.
    private func anotherServer(answers me: Me, at cursor: Cursor) throws {
        interrupt(.anotherServer)
        try watchingWords { try copy.write { try $0.reset(.all, at: cursor) } }
        try copy.write { try $0.put(me, at: cursor) }
        link.restart()
        resume(.sends)
    }

    private func fetchThread(_ id: String) async throws {
        let (thread, cursor) = try await client.read(.thread(id))
        try Task.checkCancellation()
        try Self.personal(thread, route: Endpoint.thread(id).request.route)
        try copy.write { try $0.put(thread, at: cursor) }
        seedWords(from: thread)
    }

    private func fetchThreads(_ channel: String, before: String?) async throws {
        let (page, cursor) = try await client.read(.threads(channel: channel, before: before, limit: LocalCopy.page))
        try Task.checkCancellation()
        for thread in page.threads { try Self.personal(thread, route: Endpoint.threads(channel: channel).request.route) }
        try watchingWords {
            try copy.write { try $0.put(page, in: channel, after: before, at: cursor) }
            page.threads.forEach { askForWords(ofThread: $0.id) }
        }
        readAgainWhatAListBrought(in: channel, page.threads)
        for thread in page.threads where open.threads.contains(thread.id) { read(.openingThread(thread.id)) }
    }

    private func fetchMembers(_ channel: String) async throws {
        let (members, cursor) = try await client.read(.members(channel: channel))
        try Task.checkCancellation()
        try copy.write { try $0.put(members, in: channel, at: cursor) }
    }

    private func fetchMessages(_ thread: String, before: Int?) async throws {
        let (page, cursor) = try await client.read(.messages(thread: thread, beforeSeq: before, limit: LocalCopy.page))
        try Task.checkCancellation()
        try watchingWords(also: thread) {
            try copy.write { try $0.put(page, in: thread, at: cursor) }
            replaceWords(by: page.messages)
        }
    }

    /// A thread an answer to the person's own request carries holds their `last_read_seq`.
    static func personal(_ thread: ChannelThread, route: String) throws(SailError) {
        if thread.lastReadSeq != nil { return }
        throw missing("last_read_seq", of: thread.id, route: route)
    }

    static func missing(_ field: String, of id: String, route: String) -> SailError {
        .undecodable(Undecodable(route: route, field: field, reason: "it is missing from \(id), which an answer to the person's own request must carry"))
    }
}
#endif
