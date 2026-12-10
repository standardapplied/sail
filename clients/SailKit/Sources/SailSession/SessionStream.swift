import Foundation
import SailAPI
import SailEvents

extension SessionStore {
    nonisolated static let route = "GET /v1/stream"

    /// Reads everything held again and listens; after any end of the stream, waits and does it again.
    func run() async {
        while !Task.isCancelled {
            var asked: Duration?
            do {
                try await readAgain()
                asked = try await listen()
            } catch {
                if ends(error) { return }
            }
            guard !Task.isCancelled else { return }
            set(.reconnecting)
            let wait = asked ?? ReconnectWaits.standard.wait(after: failures)
            failures += 1
            let waiting = Task { [sleep = self.sleep] in try await sleep(wait) }
            self.waiting = waiting
            await withTaskCancellationHandler { _ = try? await waiting.value } onCancel: { waiting.cancel() }
            self.waiting = nil
        }
    }

    /// The wait before the next connection ends now: the network is back, or the person asked.
    public func reconnectNow() {
        waiting?.cancel()
    }

    /// The person, the open channel's threads and the open thread, read again, each held in place of what was when its answer comes.
    /// One the server refuses now (gone, or no longer the person's) is let go, not asked for again and again; one whose read fails
    /// stays as it was, at no cursor, its failure said. The lists no screen has open are let go once the person is read.
    private func readAgain() async throws(SailError) {
        moveOn()
        let asked = generation
        switch await again(asked, { [client] () async throws(SailError) in try await client.read(.me) }) {
        case let .success((me, at))?: (self.me, meAt, cursor) = (me, at, at)
        case let .failure(error)?:
            failed[.me] = error
            onChange(.me)
            throw error
        case nil: return
        }
        for id in threads.keys where id != openChannel { letGo(channel: id) }
        recent = [:]
        if let channel = openChannel {
            switch await again(asked, { [self] () async throws(SailError) in try await readChannel(channel) }) {
            case let .success((read, at))?: hold(read.0, read.1, of: channel, at: at)
            case .failure(.refused)?:
                letGo(channel: channel)
                if openChannel == channel { openChannel = nil }
            case let .failure(error)?: (failed[.channel(channel)], listsAt[channel]) = (error, nil)
            case nil: return
            }
        }
        if let id = openThread {
            switch await again(asked, { [self] () async throws(SailError) in try await readThread(id) }) {
            case let .success((read, at))? where openThread == id: hold(read.0, read.1, at: at)
            case .failure(.refused)? where openThread == id: show(thread: nil)
            case let .failure(error)? where openThread == id: (failed[.thread(id)], threadAt) = (error, nil)
            case nil: return
            default: break
            }
        }
        onChange(.held)
    }

    /// The answer or the failure of a read of `readAgain`; nil when the store moved on while it was asked, or the failure ended it.
    private func again<Answer>(_ asked: Int, _ read: () async throws(SailError) -> (Answer, Cursor)) async -> Result<(Answer, Cursor), SailError>? {
        do throws(SailError) {
            let answer = try await read()
            return asked == generation ? .success(answer) : nil
        } catch {
            return asked == generation && !ends(error) ? .failure(error) : nil
        }
    }

    /// Reads the stream after the cursor the person was read at, until it ends; the wait the server asked for, if it asked one.
    private func listen() async throws(SailError) -> Duration? {
        guard !Task.isCancelled else { return nil }
        let opened = try await client.open(client.streamRequest(after: meAt))
        guard case let .streaming(stream) = opened else {
            guard case let .answered(answer) = opened, answer.status == 429 else { return nil }
            return RetryAfter.duration(answer.headers["retry-after"])
        }
        heard = uptime()
        let reading = Task { [self] in await read(stream) }
        let watching = Task { [self] in await watch(reading) }
        let failure = await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
        watching.cancel()
        if let failure { throw failure }
        return nil
    }

    /// Silence for ``silence``, not even a heartbeat, ends the reading.
    private func watch(_ reading: Task<SailError?, Never>) async {
        while true {
            let left = heard + Self.silence - uptime()
            guard left > .zero else { return reading.cancel() }
            guard (try? await sleep(left)) != nil else { return }
        }
    }

    private func read(_ stream: HTTPStream) async -> SailError? {
        var parser = EventStreamParser()
        do {
            for try await bytes in stream.body {
                heard = uptime()
                for sent in parser.feed(bytes) {
                    guard !Task.isCancelled else { return nil }
                    guard try take(sent) else { return nil }
                }
                if parser.hasOverflowed { return nil }
            }
        } catch let error as SailError {
            return error
        } catch {}
        return nil
    }

    /// One frame applied; false when the connection ends by it. A newer wire throws; any other `hello`, `live` or `reset` this app
    /// cannot read ends the connection, and a `change` or `words` it cannot read is skipped.
    private func take(_ sent: ServerSentEvent) throws(SailError) -> Bool {
        do {
            switch sent.type {
            case "hello": return try SailJSON.decode(Hello.self, from: Data(sent.data.utf8), route: Self.route).serverID == me?.server.id
            case "live":
                _ = try SailJSON.decode(Live.self, from: Data(sent.data.utf8), route: Self.route)
                failures = 0
                set(.live)
                resendUnattended()
            case "reset": return false
            case "words": onChange(hear(try SailJSON.decode(Words.self, from: Data(sent.data.utf8), route: Self.route)))
            case "change":
                let change = try Change(sent)
                cursor = change.id
                if reading > 0 { kept.append(change) }
                onChange(try apply(change))
            default: break
            }
            return true
        } catch {
            if case .newerThanThisApp = error { throw error }
            guard ["hello", "live", "reset"].contains(sent.type) else {
                onUnreadable(error)
                return true
            }
            return false
        }
    }

    /// A frame of the open thread's turn joins what it said: the next in order is added, an earlier one is already in it, and a
    /// later one says frames were missed, so the thread alone is read again for them, its failure unsaid, as the next frame asks again, and held as a
    /// command's answer is: it holds none of the thread's messages, so it moves no cursor. A thread at no cursor takes none.
    private func hear(_ words: Words) -> Changed {
        guard words.threadID == openThread, threadAt != nil, var spoken, spoken.turnID == words.turnID, words.index >= spoken.next else { return [] }
        guard words.index == spoken.next else {
            let id = words.threadID
            fetch(
                .thread(id), failure: { _ in }, { [client] () async throws(SailError) in try await client.read(.thread(id)) },
                still: { [self] in openThread == id && threadAt != nil }
            ) { [self] thread, at in
                self.spoken = Spoken(thread.turn)
                place(thread, at: at, answer: true)
            }
            return []
        }
        spoken.text += words.text
        spoken.next += 1
        self.spoken = spoken
        return .spoken
    }

    /// Applies `change` to what it names; what it may have touched.
    func apply(_ change: Change) throws(SailError) -> Changed {
        switch change.type {
        case "channel.added", "channel.changed":
            let channel = try change.object(Channel.self)
            if fresh(&meAt, change.id) { place(answeredAt[channel.id].map { change.id <= $0 } == true ? channel.marked(nil) : channel) }
            return .me
        case "channel.removed":
            guard let id = change.channelID, fresh(&meAt, change.id) else { return [] }
            me = me?.replacing(me?.channels.filter { $0.id != id } ?? [])
            letGo(channel: id)
            recent = recent.filter { $0.value.thread.channelID != id }
            if openChannel == id { openChannel = nil }
            if thread?.channelID == id { show(thread: nil) }
        case "thread.added", "thread.changed", "thread.read":
            place(try change.object(ChannelThread.self), at: change.id, adds: change.type == "thread.added")
        case "thread.removed": remove(try change.object(ChannelThread.self), at: change.id)
        case "message.added", "message.changed":
            place(try change.object(ChannelMessage.self), in: change.channelID, at: change.id, added: change.type == "message.added")
        case "member.added", "member.changed":
            place(try change.object(Member.self), at: change.id)
            return .threads
        default: return []
        }
        return .held
    }

    /// Whether a change at `cursor` is news to the piece held at `held` and to its `object`, a thread or a channel, when one is named.
    /// An event newer than the piece moves it, and changes the object unless a command's answer at or above it set it; a command's
    /// `answer` newer than the piece moves nothing and is kept as the object's (the class's rule).
    func fresh(_ held: inout Cursor?, _ cursor: Cursor, _ object: String? = nil, answer: Bool = false) -> Bool {
        guard let at = held, cursor > at else { return false }
        if !answer { held = cursor }
        if let floor = object.flatMap({ answeredAt[$0] }), answer ? cursor < floor : cursor <= floor { return false }
        if answer, let object { answeredAt[object] = cursor }
        return true
    }

    func place(_ channel: Channel) {
        guard let me else { return }
        let held = me.channels.first { $0.id == channel.id }
        self.me = me.replacing(held == nil ? me.channels + [channel] : me.channels.map { $0.id == channel.id ? channel.marked(channel.unread ?? held?.unread) : $0 })
    }

    /// A thread as the server tells it now: a row held is replaced, and a new one is added only when the thread was added, in place of
    /// the person's own row for it while it was being started, which stays while the open list's read is awaited.
    func place(_ thread: ChannelThread, at cursor: Cursor, adds: Bool = false, answer: Bool = false) {
        if adds, openChannel != thread.channelID || listsAt[thread.channelID] != nil { pending.removeAll { $0.clientID == thread.clientID } }
        let list = threads[thread.channelID] ?? []
        let held = list.first { $0.id == thread.id }
        if held != nil || adds, fresh(&listsAt[thread.channelID], cursor, thread.id, answer: answer) {
            threads[thread.channelID] = (list.filter { $0.id != thread.id } + [thread.keeping(held)]).sorted(by: Self.newest)
        }
        if openThread == thread.id, fresh(&threadAt, cursor, thread.id, answer: answer) {
            self.thread = thread.keeping(self.thread)
            refusals[thread.id] = nil
            if let turn = thread.turn {
                if spoken?.turnID != turn.turnID { spoken = Spoken(turnID: turn.turnID, text: "", next: 0) }
            } else {
                spoken = nil
            }
        }
        if let channel = thread.channel, fresh(&meAt, cursor, channel.id, answer: answer), let held = me?.channels.first(where: { $0.id == channel.id }) {
            place(held.marked(channel.unread))
        }
    }

    /// A thread taken away. One told to the person alone says their channel's `unread`; one told to everyone does not, so the person
    /// is read again when the channel shows unread, unless they were read after it already.
    private func remove(_ thread: ChannelThread, at cursor: Cursor) {
        if fresh(&listsAt[thread.channelID], cursor) { threads[thread.channelID]?.removeAll { $0.id == thread.id } }
        recent[thread.id] = nil
        if openThread == thread.id, fresh(&threadAt, cursor) { show(thread: nil) }
        if let channel = thread.channel {
            if fresh(&meAt, cursor, channel.id), let held = me?.channels.first(where: { $0.id == channel.id }) { place(held.marked(channel.unread)) }
        } else if let at = meAt, cursor > at, me?.channels.first(where: { $0.id == thread.channelID })?.unread == true {
            readMe()
        }
    }

    /// A member as the server tells it now, in a channel whose members are held: the one held is replaced, or one new is added.
    func place(_ member: Member, at cursor: Cursor) {
        guard let list = members[member.channelID], fresh(&listsAt[member.channelID], cursor) else { return }
        members[member.channelID] = list.contains { $0.id == member.id } ? list.map { $0.id == member.id ? member : $0 } : list + [member]
    }

    /// The person read again while the stream runs, held when the answer is newer than what is.
    func readMe() {
        fetch(.me, { [client] () async throws(SailError) in try await client.read(.me) }, still: { true }) { [self] me, at in
            if fresh(&meAt, at) { self.me = me }
        }
    }

    /// A message as the server tells it now, in place of the person's own row for it while it was being posted, which stays while the
    /// open thread's read is awaited; a changed one lets go of what was refused of an answer to it.
    func place(_ message: ChannelMessage, in channel: String?, at cursor: Cursor, added: Bool, answer: Bool = false) {
        if openThread != message.threadID || threadAt != nil { pending.removeAll { $0.clientID == message.clientID } }
        if !added { (refusals[message.id], pressed[message.id]) = (nil, nil) }
        if openThread == message.threadID, added || messages.contains(where: { $0.id == message.id }), fresh(&threadAt, cursor, answer: answer) {
            messages = (messages.filter { $0.id != message.id } + [message]).sorted { $0.seq < $1.seq }
            if added {
                thread = thread?.moved(by: message)
                if message.turnID == spoken?.turnID, message.kind == .known(.text) { spoken = nil }
            }
        }
        guard added, let channel else { return }
        if fresh(&listsAt[channel], cursor, answer: answer) {
            threads[channel] = threads[channel]?.map { $0.id == message.threadID ? $0.moved(by: message) : $0 }.sorted(by: Self.newest)
        }
        if message.author != me?.person.id, fresh(&meAt, cursor, channel), let held = me?.channels.first(where: { $0.id == channel }) {
            place(held.marked(true))
        }
    }
}
