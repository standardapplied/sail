import SailAPI

extension SessionStore {
    /// Posts `text` in the open thread, to reach its agent's open turn `when` said, naming `mentions` (an agent the person may add
    /// joins the thread by it) and referring to `refs` (WIRE.md 4zg, at most ``MessageRef/most``): it shows at once, and is replaced by the server's message when it is answered or heard. Nothing is
    /// posted, and nil is returned, while the thread is not ``writable``.
    @discardableResult
    public func post(_ text: String, when: Delivery = .now, mentions: [String] = [], refs: [MessageRef] = []) -> ClientID? {
        guard writable, let id = openThread else { return nil }
        return send(Outgoing(clientID: ClientID(), text: text, into: .thread(id, when: when), mentions: mentions, refs: refs, sent: uptime()))
    }

    /// Starts a thread in `channel` naming `mentions` and referring to `refs` as a post does: it shows at once at the top of the channel's list, and is
    /// replaced by the server's thread when it is answered or heard; the screen opens it by its client id once the channel holds it.
    /// Nil, none started, unless it ``asks``.
    @discardableResult
    public func startThread(in channel: String, text: String, title: String? = nil, mentions: [String] = [], refs: [MessageRef] = []) -> ClientID? {
        asks ? send(Outgoing(clientID: ClientID(), text: text, into: .channel(channel, title: title), mentions: mentions, refs: refs, sent: uptime())) : nil
    }

    /// Sends again, under the same client id, a post, a new thread or a new channel the server did not take; an added person, as
    /// they were sent.
    public func retry(_ clientID: ClientID) {
        guard asks, let index = pending.firstIndex(where: { $0.clientID == clientID && $0.failed != nil }) else { return }
        pending[index].failed = nil
        transmit(pending[index])
    }

    /// Lets go of a post that failed, of a new thread or channel that failed and made nothing, or of a new channel the server
    /// made. A new thread or channel on its way, or that may be the server's, is not let go: it is unattended from now, and sent
    /// again as the class's rule says. An added person is let go however their add stands, on its way too, and nothing more is
    /// sent for them (``add(_:to:)``).
    public func discard(_ clientID: ClientID) {
        guard let index = pending.firstIndex(where: { $0.clientID == clientID }) else { return }
        let outgoing = pending[index]
        if outgoing.into.addsAMember || outgoing.made != nil || outgoing.failed != nil && (outgoing.into.isPost || !outgoing.mayBeTaken) {
            return onChange(pending.remove(at: index).into.shows)
        }
        guard !outgoing.into.isPost else { return }
        pending[index].unattended = true
        retry(clientID)
    }

    /// A screen shows the new thread or channel sent as `clientID` again: it is the person's to send again, and no longer sent
    /// again by itself.
    public func attend(_ clientID: ClientID) {
        guard let index = pending.firstIndex(where: { $0.clientID == clientID }) else { return }
        pending[index].unattended = false
    }

    /// Answers the open thread's ask `id`: its decision is held while the answer is on its way, and a refusal is kept as the ask's
    /// until the ask changes. Nothing is sent while the thread is not ``writable``.
    public func answer(ask id: String, with answer: ChatAnswer) {
        guard writable, let thread = openThread, answering[id] == nil else { return }
        answering[id] = answer.decision
        let clientID = pressed[id].flatMap { $0.answer == answer ? $0.clientID : nil } ?? ClientID()
        pressed[id] = (answer, clientID)
        command(id, done: { [self] in answering[id] = nil }) { [self] () async throws(SailError) in
            let (posted, at) = try await answered(try .answer(ask: id, thread: thread, clientID: clientID, with: answer))
            placed(posted, at: at)
        }
    }

    /// Stops the agent's open turn in the open thread; a refusal is kept as the thread's until the thread changes. Nothing is sent
    /// while the thread is not ``writable``.
    public func interrupt() {
        guard writable, let id = openThread else { return }
        interrupt(thread: id)
    }

    /// Stops the agent's open turn in thread `id`, the open one or a sub-thread its owner takes over before it is opened; a
    /// refusal is kept as the thread's until the thread changes. Nothing is sent unless the store ``asks``, nor while a stop of the
    /// thread is on its way (``interrupting``).
    public func interrupt(thread id: String) {
        guard asks, interrupting.insert(id).inserted else { return }
        command(id, done: { [self] in interrupting.remove(id) }) { [self] () async throws(SailError) in
            let (thread, at) = try await answered(.interrupt(thread: id))
            place(thread, at: at, answer: true)
        }
        onChange(.thread)
    }

    /// The message a post or an answer made, and the person's channel as it leaves it.
    func placed(_ answer: PostAnswer, at: Cursor) {
        place(answer.message, in: answer.channel.id, at: at, added: true, answer: true)
        if let held = me?.channels.first(where: { $0.id == answer.channel.id }), fresh(&meAt, at, .me(answer.channel.id), answer: true) {
            place(held.marked(answer.channel.unread))
        }
    }

    func send(_ outgoing: Outgoing) -> ClientID {
        pending.append(outgoing)
        transmit(outgoing)
        return outgoing.clientID
    }

    private func transmit(_ outgoing: Outgoing) {
        onChange(outgoing.into.shows)
        spawn { [self] in
            do throws(SailError) {
                switch outgoing.into {
                case let .thread(id, when):
                    let post = try Endpoint<PostAnswer>.postMessage(
                        outgoing.text, thread: id, clientID: outgoing.clientID, when: when, mentions: outgoing.mentions, refs: outgoing.refs
                    )
                    let (answer, at) = try await answered(post)
                    placed(answer, at: at)
                case let .channel(id, title):
                    let start = try Endpoint<ChannelThread>.startThread(
                        channel: id, clientID: outgoing.clientID, title: title, text: outgoing.text, mentions: outgoing.mentions, refs: outgoing.refs
                    )
                    let (thread, at) = try await answered(start)
                    place(thread, at: at, adds: true, answer: true)
                case .channels:
                    let (channel, at) = try await answered(try .createChannel(outgoing.text, clientID: outgoing.clientID))
                    created(channel, as: outgoing.clientID, at: at)
                case let .member(channel):
                    let (member, at) = try await answered(try .addMember(outgoing.text, channel: channel))
                    place(member, at: at, answer: true)
                    made(member.id, as: outgoing.clientID)
                }
                onChange(.held)
            } catch {
                guard !Task.isCancelled, !ends(error), let index = pending.firstIndex(where: { $0.clientID == outgoing.clientID && $0.made == nil }) else { return }
                pending[index].failed = error
                pending[index].mayBeTaken = error.tookNothing ? pending[index].mayBeTaken && !(error.settlesARetry && !outgoing.into.addsAMember) : true
                if pending[index].unattended { leftFailed(at: index, with: error) }
                onChange(outgoing.into.shows)
            }
        }
    }

    /// A command's answer, not used once the store is stopped, as a cancelled request's would not be.
    func answered<Response>(_ endpoint: Endpoint<Response>) async throws(SailError) -> (Response, Cursor) {
        let answer = try await client.read(endpoint)
        guard !Task.isCancelled else { throw .unreachable("cancelled") }
        return answer
    }

    /// A command about `key`, an ask or a thread: its last refusal is let go when it is sent, and kept when the server refuses it.
    private func command(_ key: String, done: @escaping @MainActor () -> Void = {}, _ work: @escaping @MainActor () async throws(SailError) -> Void) {
        refusals[key] = nil
        onChange(.messages)
        spawn { [self] in
            do throws(SailError) {
                try await work()
                done()
                onChange(.held)
            } catch {
                done()
                guard !Task.isCancelled, !ends(error) else { return }
                refusals[key] = error
                onChange(.messages)
            }
        }
    }
}

extension SessionStore.Outgoing.Into {
    /// What shows it: a channel's list or the open thread, the sidebar for a new channel, or a channel's members for an added person.
    var shows: SessionStore.Changed {
        switch self {
        case .channels: .me
        case .member: .threads
        case .thread, .channel: [.messages, .threads]
        }
    }

    /// Whether it adds a person to a channel: sent with no client id, so never sent again by the store, and no refusal of a later
    /// send says what came of an earlier one.
    var addsAMember: Bool {
        if case .member = self { true } else { false }
    }

    /// The channel a new thread, or an added person, is for.
    var channel: String? {
        switch self {
        case let .channel(id, _), let .member(id): id
        case .thread, .channels: nil
        }
    }

    /// Whether it is a message in a thread, which reaches the app by its event when the server has it.
    var isPost: Bool {
        if case .thread = self { true } else { false }
    }
}
