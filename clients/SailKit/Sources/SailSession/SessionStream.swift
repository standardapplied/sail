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
            focusStream(opened: nil)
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

    /// The person, the open channel's threads, the open thread, the open board, the open Environment and the open inbox, read again, each held in place of what was when its
    /// answer comes. A stop or delete of a sandbox answered below the person's read is done as far as the app can tell: what told
    /// it so may have come in the break, and the reads say the sandbox as it is; one not answered yet is held as told at that
    /// read, so its answer, should it come from below it, ends it too (``ComputerEnd/readAgain(at:)``).
    /// One the server refuses now (gone, or no longer the person's) is let go, not asked for again and again; one whose read fails
    /// stays as it was, at no cursor, its failure said, and a failure of its next page with it is let go: that page is asked again
    /// only of a first page held. One a screen opened meanwhile whose own read holds it already stays as that read holds it, the
    /// failure unsaid. The lists no screen has open are let go once the person is read.
    private func readAgain() async throws(SailError) {
        moveOn()
        let asked = generation
        let resumed = meAt != nil
        switch await again(asked, { [client] () async throws(SailError) in try await client.read(.me) }) {
        case let .success((me, at))?:
            hold(me, at: at)
            (meAt, cursor) = (at, at)
            computerEnds = computerEnds.compactMapValues { $0.readAgain(at: at) }
            if resumed {
                // The stream is asked after this read: a checkpoint changed in the break is told by nothing.
                checkpointsTold.afterBreak = true
                knowledgeTold.afterBreak = true
                onChange(.checkpoints)
                onChange(.knowledge)
            }
        case let .failure(error)?:
            failed[.me] = error
            onChange(.me)
            throw error
        case nil: return
        }
        let shown = [openChannel].compactMap(\.self) + listed.subtracting([openChannel].compactMap(\.self)).sorted()
        for id in threads.keys where !shown.contains(id) { letGo(channel: id) }
        recent = [:]
        readChildrenAgain()
        readArtifactsAgain()
        readFoundationsAfterBreak()
        readChannelSetupsAgain()
        readTemplatesAfterBreak()
        readUnreadAgain()
        for channel in shown {
            let opening = opens[.channel(channel)]
            switch await again(asked, { [self] () async throws(SailError) in try await readChannel(channel) }) {
            case let .success((read, at))? where unchanged(.channel(channel), since: opening):
                hold(read.0, read.1, of: channel, at: at)
                joinActive(of: channel)
            case .failure(.refused)? where unchanged(.channel(channel), since: opening):
                letGo(channel: channel)
                if openChannel == channel { openChannel = nil }
                listed.remove(channel)
            case let .failure(error)? where fails(.channel(channel), since: opening): (failed[.channel(channel)], listsAt[channel]) = (error, nil)
            case nil: return
            default: break
            }
        }
        if let id = openThread {
            let opening = opens[.thread(id)]
            switch await again(asked, { [self] () async throws(SailError) in try await readThread(id) }) {
            case let .success((read, at))? where unchanged(.thread(id), since: opening): hold(read.0, read.1, at: at)
            case let .failure(.refused(refusal))? where unchanged(.thread(id), since: opening): letGo(thread: id, because: .refused(refusal))
            case let .failure(error)? where fails(.thread(id), since: opening): (failed[.thread(id)], threadAt) = (error, nil)
            case nil: return
            default: break
            }
        }
        if let scope = board?.scope {
            let opening = opens[.board(scope)]
            switch await again(asked, { [self] () async throws(SailError) in try await readBoard(scope) }) {
            case let .success((page, at))? where unchanged(.board(scope), since: opening): hold(page, of: scope, at: at)
            case .failure(.refused)? where unchanged(.board(scope), since: opening): letGoBoard()
            case let .failure(error)? where fails(.board(scope), since: opening):
                (failed[.board(scope)], failed[.cards(scope)]) = (error, nil)
                board?.at = nil
            case nil: return
            default: break
            }
        }
        if let channel = environment?.channel {
            let opening = opens[.environment(channel)]
            switch await again(asked, { [self] () async throws(SailError) in try await readEnvironment(channel) }) {
            case let .success((read, at))? where unchanged(.environment(channel), since: opening): hold(read, of: channel, at: at)
            case .failure(.refused)? where unchanged(.environment(channel), since: opening): letGoEnvironment()
            case let .failure(error)? where fails(.environment(channel), since: opening):
                failed[.environment(channel)] = error
                environment?.at = nil
            case nil: return
            default: break
            }
        }
        if let list = inbox?.list {
            let opening = opens[.inbox(list)]
            switch await again(asked, { [self] () async throws(SailError) in try await readInbox(list) }) {
            case let .success((page, at))? where unchanged(.inbox(list), since: opening): hold(page, of: list, at: at)
            case .failure(.refused)? where unchanged(.inbox(list), since: opening): letGoInbox()
            case let .failure(error)? where fails(.inbox(list), since: opening):
                (failed[.inbox(list)], failed[.inboxPage(list)]) = (error, nil)
                inbox?.at = nil
            case nil: return
            default: break
            }
        }
        if runningThreads != nil {
            let opening = opens[.running]
            switch await again(asked, { [self] () async throws(SailError) in try await readRunning() }) {
            case let .success((page, at))? where unchanged(.running, since: opening): hold(running: page, at: at)
            case let .failure(error)? where fails(.running, since: opening):
                (failed[.running], failed[.runningPage]) = (error, nil)
                runningThreads?.at = nil
            case nil: return
            default: break
            }
        }
        onChange(.held)
    }

    /// Whether the channel, thread, board, Environment or inbox `scope` is still the open one and has not been opened again since `opening` was counted.
    private func unchanged(_ scope: Scope, since opening: Int?) -> Bool {
        let open = switch scope {
        case let .channel(id): openChannel == id || listed.contains(id)
        case let .thread(id): openThread == id
        case let .board(scope): board?.scope == scope
        case let .environment(id): environment?.channel == id
        case let .inbox(list): inbox?.list == list
        case .running: runningThreads != nil
        default: false
        }
        return open && opens[scope] == opening
    }

    /// Whether a failure of the read again of `scope` is said: it is still the open one, not opened again since `opening` was
    /// counted, and not held by the read of a screen that opened it since everything was let go (``moveOn()`` counts no opening
    /// before it), which is newer than the failure and which the failure would otherwise put at no cursor.
    private func fails(_ scope: Scope, since opening: Int?) -> Bool {
        guard unchanged(scope, since: opening) else { return false }
        guard opens[scope] != nil else { return true }
        return switch scope {
        case let .channel(id): listsAt[id] == nil
        case .thread: threadAt == nil
        case .board: board?.at == nil
        case .environment: environment?.at == nil
        case .inbox: inbox?.at == nil
        case .running: runningThreads?.at == nil
        default: true
        }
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
            case "hello":
                let hello = try SailJSON.decode(Hello.self, from: Data(sent.data.utf8), route: Self.route)
                guard hello.serverID == me?.server.id else { return false }
                focusStream(opened: hello.streamID)
            case "live":
                _ = try SailJSON.decode(Live.self, from: Data(sent.data.utf8), route: Self.route)
                (failures, skipped) = (0, false)
                set(.live)
                resendUnattended()
            case "reset": return false
            case "words": onChange(hear(try SailJSON.decode(Words.self, from: Data(sent.data.utf8), route: Self.route)))
            case "change":
                let change = try Change(sent)
                cursor = change.id
                if reading > 0 { kept.append(change) }
                turnsMoved = false
                let changed = try apply(change)
                if change.type == "agent_auth.changed" {
                    agentsChangedNow()
                } else if !changed.isDisjoint(with: [.agents, .routines]) {
                    agentsChanged()
                    agentsPageChanged()
                }
                if changed.contains(.routines), let told = try? change.object(FoundationChange.self) { routineTold(told.id) }
                if changed.contains(.routines), let told = try? change.object(FoundationChange.self) { agentEditTold(told.id) }
                foundationsChanged(changed)
                channelSetupsTold(change, changed)
                templatesTold(change, changed)
                if turnsMoved || movesMembers(change.type, changed) { membersMoved(in: nil) }
                onChange(changed)
            default: break
            }
            return true
        } catch {
            if case .newerThanThisApp = error { throw error }
            guard ["hello", "live", "reset"].contains(sent.type) else {
                skipped = true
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
                place(thread, at: at, answer: true)
                if self.thread?.turn?.turnID == thread.turn?.turnID { self.spoken = Spoken(thread.turn) }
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
        if let first = firstUnheard, change.id > first.at { firstUnheard = nil }
        switch change.type {
        case "channel.added", "channel.changed":
            let channel = try change.object(Channel.self)
            let joined: Changed = change.type == "channel.added" && me?.channels.contains(where: { $0.id == channel.id }) == false ? .agents : []
            if !joined.isEmpty {
                readEveryChannelAgain(joined: change.id)
                readRunningAgain(joined: change.id)
                forgotten = forgotten.filter { $0.value != channel.id }
            }
            read(threadsOf: channel, at: change.id)
            guard fresh(&meAt, change.id) else { return (channel.readUpTo == nil ? Changed() : .threads).union(joined) }
            let behind = answeredAt[.me(channel.id)].map { change.id <= $0 } == true
            place(behind ? channel.behind(me?.channels.first { $0.id == channel.id }) : channel)
            return (channel.readUpTo == nil ? Changed.me : .held).union(joined)
        case "channel.removed":
            let held = board
            if let id = change.channelID, board?.scope == .everyChannel, board?.at.map({ change.id > $0 }) ?? true { board?.remove(channel: id) }
            let running = runningThreads
            if let id = change.channelID { removeRunning(channel: id, at: change.id) }
            let moved: Changed = (board == held ? Changed() : .board).union(runningThreads == running ? Changed() : .running)
            guard let id = change.channelID, fresh(&meAt, change.id) else { return moved }
            forget(channel: id)
            return Changed.held.union(.agents)
        case "thread.added", "thread.changed", "thread.read":
            let thread = try change.object(ChannelThread.self)
            turnMoved(thread, removed: false)
            forgotten[thread.id] = nil
            let retitled = retitles(computerOf: thread)
            place(thread, at: change.id, adds: change.type == "thread.added")
            if retitled { return Changed.held.union(.computers) }
        case "thread.removed":
            let thread = try change.object(ChannelThread.self)
            turnMoved(thread, removed: true)
            remove(thread, at: change.id)
            checkpointsTold.threads.remove(thread.id)
        case "message.added", "message.changed":
            place(try change.object(ChannelMessage.self), in: change.channelID, at: change.id, added: change.type == "message.added")
        case "member.added", "member.changed":
            place(try change.object(Member.self), at: change.id)
            return .threads
        case "task.changed", "task.removed": return try apply(task: change)
        case "computer.changed": return try apply(computer: change)
        case "counts.changed": return try apply(counts: change)
        case "environment.changed": return try apply(environment: change)
        case "inbox.added", "inbox.changed", "inbox.removed": return try apply(inbox: change)
        case "badge.changed": return try apply(badge: change)
        case "artifact.published": return try apply(artifact: change)
        case "artifact.deleted": return try apply(artifactDeleted: change)
        case "server.changed":
            let server = try change.object(ServerChange.self).server
            guard fresh(&meAt, change.id) else { return [] }
            me = me?.serving(server)
            return .me
        case "terminal.sessions.changed": return .terminals
        case "checkpoints.changed":
            checkpointsTold.threads.insert(try change.object(CheckpointsChange.self).threadID)
            return .checkpoints
        case "knowledge.changed":
            knowledgeTold.told(try change.object(KnowledgeChange.self))
            return .knowledge
        case "foundations.changed":
            return switch try change.object(FoundationChange.self).kind {
            case .known(.routine): .routines
            case .known(.skill): .skills
            case .known(.agent): .agents
            case .known(.connector): .connectors
            case .known(.template): .templates
            case .unknown: []
            }
        // The person's own sign-in of a harness came or went (WIRE.md 4u, K2b): the agents' list a screen shows says it per caller,
        // so it is read again (``agentsChanged()``) rather than written over from the event.
        case "agent_auth.changed": return .agents
        case "runner.changed": return .runners
        case "person.changed": return .people
        default: return []
        }
        return .held
    }

    /// Whether a change at `cursor` is news to the piece held at `held` and to its `object` there, when one is named. An event newer
    /// than the piece moves it, and changes the object unless a command's answer at or above it placed it in this piece; a command's
    /// `answer` newer than the piece moves nothing, and is kept as the object's in this piece alone (the class's rule).
    func fresh(_ held: inout Cursor?, _ cursor: Cursor, _ object: Placed? = nil, answer: Bool = false) -> Bool {
        guard let at = held, cursor > at else { return false }
        if !answer { held = cursor }
        if let floor = object.flatMap({ answeredAt[$0] }), answer ? cursor < floor : cursor <= floor { return false }
        if answer, let object { answeredAt[object] = cursor }
        return true
    }

    /// Channel `id` gone from the person's channels (removed, archived, or left), and all the store held of it.
    func forget(channel id: String) {
        let held = Set((threads[id] ?? []).map(\.id))
        forgetChildren(in: id, of: held)
        threadDoneWrites = threadDoneWrites.filter { !held.contains($0.key) }
        threadRenames = threadRenames.filter { !held.contains($0.key) }
        me = me?.replacing(me?.channels.filter { $0.id != id } ?? [])
        letGo(channel: id)
        pending.removeAll { $0.into.channel == id }
        recent = recent.filter { $0.value.thread.channelID != id }
        if openChannel == id { openChannel = nil }
        listed.remove(id)
        channelWrites[id] = nil
        if let open = thread, open.channelID == id { letGo(thread: open.id, because: .threadGone) }
        if board?.scope == .channel(id) { letGoBoard() }
        if environment?.channel == id { letGoEnvironment() }
        forgetSetup(of: id)
        for thread in held { forgotten[thread] = id }
    }

    func place(_ channel: Channel) {
        guard let me else { return }
        let held = me.channels.first { $0.id == channel.id }
        self.me = me.replacing(held == nil ? me.channels + [channel] : me.channels.map { $0.id == channel.id ? channel.keeping(held) : $0 })
    }

    /// A thread as the server tells it now: a row held is replaced, and a new one is added only when the thread was added, in place of
    /// the person's own row for it while it was being started, which stays while the open list's read is awaited. A thread a held
    /// list does not hold, which an event puts above the lowest position that list holds (someone was added to a restricted
    /// thread, which moves it up), is on no page after those held: it is read alone and joins the list as a thread a message
    /// moved up does (``read(row:of:adds:)``). One at or below that position is left to the page that lists it; a list held to its
    /// last page, an empty one too, holds every thread of its channel the person may see, so one it does not hold stands above
    /// its lowest position and is read; so is one below it that now asks something of the person in a list sorted by that
    /// (``asks(_:)``), as that list's read of the active threads would have held it. The bound: one read of a thread at a time,
    /// and one for each time such an event is applied to the list, which is once, or twice for an event heard while a read of the
    /// list was on its way, applied again to that read's answer; a read that fails or is refused is asked again by nothing else. A thread added, told with the
    /// person's own mark and not their channel and left unread by that mark, says their channel holds something unread. A
    /// sub-thread is no row of its channel's list: it is placed among its parent's (``place(child:of:at:adds:answer:)``).
    func place(_ thread: ChannelThread, at cursor: Cursor, adds: Bool = false, answer: Bool = false) {
        if adds, openChannel != thread.channelID || listsAt[thread.channelID] != nil { pending.removeAll { $0.clientID == thread.clientID } }
        let list = threads[thread.channelID] ?? []
        let held = list.first { $0.id == thread.id }
        if let parent = thread.parentThreadID {
            place(child: thread, of: parent, at: cursor, adds: adds, answer: answer)
        } else if held != nil || adds {
            if fresh(&listsAt[thread.channelID], cursor, .list(thread.id), answer: answer) {
                if held == nil, thread.lastReadSeq == nil { firstUnheard = (thread.id, cursor) }
                threads[thread.channelID] = (list.filter { $0.id != thread.id } + [thread.keeping(held, met: me?.person.id)]).sorted(by: Self.newest)
            }
        } else if !answer, (thread.activity ?? 0) > plainFloor(of: thread.channelID) || asks(thread), fresh(&listsAt[thread.channelID], cursor) {
            read(row: thread.id, of: thread.channelID, adds: true)
        }
        if openThread == thread.id, fresh(&threadAt, cursor, .thread(thread.id), answer: answer) {
            self.thread = keepingStart(thread.keeping(self.thread, met: me?.person.id), below: cursor)
            refusals[thread.id] = nil
            settleQueueWrites(of: thread)
            if let turn = thread.turn {
                if spoken?.turnID != turn.turnID { spoken = Spoken(turnID: turn.turnID, text: "", next: 0) }
            } else {
                spoken = nil
            }
            readWhy()
        }
        let unread = thread.channel?.unread ?? (adds && thread.lastReadSeq != nil && thread.isUnread ? true : nil)
        if let unread, let held = me?.channels.first(where: { $0.id == thread.channelID }), fresh(&meAt, cursor, .me(thread.channelID), answer: answer) {
            place(held.marked(unread))
        }
        placeCard(thread, at: cursor, answer: answer)
        placeRunning(thread, at: cursor, answer: answer)
    }

    /// Whether `thread`, as an event tells it, now asks something of the person in a list a screen sorts by that
    /// (``keepsActive(_:)``): an agent's turn is open, or an ask or its task waits on them. Such a thread is held wherever it stands.
    private func asks(_ thread: ChannelThread) -> Bool {
        guard keepsActive(thread.channelID), let me = me?.person.id else { return false }
        return thread.turn != nil || thread.ask?.to == me || thread.task?.waitsOn == me
    }

    /// A thread taken away. One told to the person alone says their channel's `unread`; one told to everyone does not, so the person
    /// is read again when the channel shows unread, unless they were read after it already.
    private func remove(_ thread: ChannelThread, at cursor: Cursor) {
        if fresh(&listsAt[thread.channelID], cursor) { threads[thread.channelID]?.removeAll { $0.id == thread.id } }
        remove(child: thread, at: cursor)
        recent[thread.id] = nil
        forgotten[thread.id] = thread.channelID
        if openThread == thread.id, fresh(&threadAt, cursor) { letGo(thread: thread.id, because: .threadGone) }
        removeCard(thread.id, in: thread.channelID, at: cursor)
        removeRunning(thread.id, at: cursor)
        if let channel = thread.channel {
            if fresh(&meAt, cursor, .me(channel.id)), let held = me?.channels.first(where: { $0.id == channel.id }) { place(held.marked(channel.unread)) }
        } else if let at = meAt, cursor > at, me?.channels.first(where: { $0.id == thread.channelID })?.unread == true {
            readMe()
        }
    }

    /// A member as the server tells it now, by an event or by the `answer` to an add, in a channel whose members are held; once,
    /// whichever tells it first (the class's rule).
    func place(_ member: Member, at cursor: Cursor, answer: Bool = false) {
        let channel = member.channelID
        guard let list = members[channel], fresh(&listsAt[channel], cursor, .member(channel, member.id), answer: answer) else { return }
        members[channel] = list.placing(member)
        memberTold(in: channel)
        settleAdds(to: channel)
    }

    /// The person read `channel` up to its `read_up_to`, told by its answer or by their own `channel.changed`, at any cursor: every
    /// thread of it is read as of that cursor (WIRE.md section 3). A thread held whose activity is at or below it is read to its last
    /// message, in its list and open, but one held as its `thread.added` left it, whose first message is the next event; one a
    /// message moved past it, and unread, is read again for its mark, once a cursor that rises, as which of its messages came before
    /// the cursor is not held; and what is heard later at or below it is read as it is heard. A mark only rises, so this holds
    /// whatever cursor the thread is held at. The read, told at `at`, is kept as the channel's rise when its cursor rises.
    func read(threadsOf channel: Channel, at: Cursor) {
        guard let upTo = channel.readUpTo else { return }
        let rises = upTo > readTo[channel.id] ?? 0
        readTo[channel.id] = max(readTo[channel.id] ?? 0, upTo)
        threads[channel.id] = threads[channel.id]?.map { firstUnheard?.thread == $0.id ? $0 : $0.read(upTo: upTo) }
        if thread?.channelID == channel.id { thread = thread?.read(upTo: upTo) }
        read(childrenIn: channel.id, upTo: upTo)
        guard rises else { return }
        readRise[channel.id] = at
        reread((threads[channel.id] ?? []) + [thread].compactMap(\.self), of: channel.id, at: nil)
    }

    /// Each of `rows` of `channel` that a read at `at` (none: the rise itself) holds unread past the channel's read cursor, taken
    /// before that cursor rose, is read again for its mark: once a rise, so a read that fails, or answers from before the rise
    /// again, asks no more until the cursor rises again or the store reads everything again.
    func reread(_ rows: [ChannelThread], of channel: String, at: Cursor?) {
        guard let rise = readRise[channel], let upTo = readTo[channel], at.map({ $0 < rise }) ?? true else { return }
        for row in rows where row.channelID == channel && row.isUnread && (row.activity ?? .max) > upTo && remarked[row.id] != rise {
            guard !asking.contains(Asked(scope: .row(row.id))) else { continue }
            remarked[row.id] = rise
            read(row: row.id, of: channel, adds: false)
        }
    }

    /// The thread `id` read alone, for its row in the list of `channel`, once at a time and its failure unsaid. It joins the list as a
    /// page of one, when the list holds it or a message moved it up (`adds`), never for a mark alone: in place of the row held,
    /// unless a command answered above it placed that row there, read as far as the channel's read reaches, and the list then held
    /// at the older of its cursor and the read's, the events after that applied again. The open thread, when it is this one, takes
    /// its mark. One read that is a sub-thread joins no list: it is known as one from then, and its messages ask no more.
    func read(row id: String, of channel: String, adds: Bool) {
        fetch(.row(id), failure: { _ in }, { [client] () async throws(SailError) in try await client.read(.thread(id)) }, still: { true }) { [self] read, at in
            let row = threads[channel]?.first { $0.id == id }
            if let parent = read.parentThreadID {
                parents[id] = parent
            } else if let held = listsAt[channel], let list = threads[channel], row != nil || adds {
                let placed = answered(.list(id), after: at) ? row ?? read : read.read(upTo: readTo[channel])
                threads[channel] = (list.filter { $0.id != id } + [placed]).sorted(by: Self.newest)
                listsAt[channel] = min(held, at)
                reread([placed], of: channel, at: at)
            }
            if openThread == id {
                thread = thread?.reading(read)
                if let thread { reread([thread], of: channel, at: at) }
            }
        }
    }

    /// The person read again while the stream runs, held when the answer is newer than what is.
    func readMe() {
        fetch(.me, { [client] () async throws(SailError) in try await client.read(.me) }, still: { true }) { [self] me, at in
            if fresh(&meAt, at) { hold(me, at: at) }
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
                thread = thread?.moved(by: message, reader: me?.person.id, readTo: channel.flatMap { readTo[$0] })
                if message.turnID == spoken?.turnID, message.kind == .known(.text) { spoken = nil }
                if message.spawned != nil { readSpawned() }
            }
        }
        guard added, let channel else { return }
        moveCard(by: message, in: channel, at: cursor, answer: answer)
        moveRunning(by: message, in: channel, at: cursor, answer: answer)
        if let parent = parents[message.threadID] {
            move(childBy: message, of: parent, in: channel, at: cursor, answer: answer)
        } else if fresh(&listsAt[channel], cursor, answer: answer), let list = threads[channel] {
            if list.contains(where: { $0.id == message.threadID }) {
                threads[channel] = list.map { $0.id == message.threadID ? $0.moved(by: message, reader: me?.person.id, readTo: readTo[channel]) : $0 }.sorted(by: Self.newest)
            } else {
                read(row: message.threadID, of: channel, adds: true)
            }
        }
        if message.author != me?.person.id, fresh(&meAt, cursor, .me(channel)), let held = me?.channels.first(where: { $0.id == channel }) {
            place(held.marked(true))
        }
    }
}

extension [Member] {
    /// `member` in place of the one held, or one new where the server lists it: among the people by the bytes of their ids, before
    /// the agents.
    func placing(_ member: Member) -> [Member] {
        var list = self
        if let index = firstIndex(where: { $0.id == member.id }) {
            list[index] = member
        } else {
            list.insert(member, at: firstIndex { $0.kind == .known(.agent) || member.id.utf8.lexicographicallyPrecedes($0.id.utf8) } ?? count)
        }
        return list
    }
}
