import SailAPI

extension SessionStore {
    /// The open thread's posts not answered yet, or not taken.
    public var outgoing: [Outgoing] {
        pending.filter { if case let .thread(id, _) = $0.into { id == openThread } else { false } }
    }

    /// The threads started in `channel` not answered yet, or not taken: the top of its list.
    public func starting(in channel: String) -> [Outgoing] {
        pending.filter { if case .channel(channel, _) = $0.into { true } else { false } }
    }

    /// Posts `text` in the open thread, to reach its agent's open turn `when` said: it shows at once, and is replaced by the server's
    /// message when it is answered or heard. Nothing is posted, and nil is returned, while the thread is not held at a cursor.
    @discardableResult
    public func post(_ text: String, when: Delivery = .now) -> ClientID? {
        guard let id = openThread, threadAt != nil else { return nil }
        return send(Outgoing(clientID: ClientID(), text: text, into: .thread(id, when: when)))
    }

    /// Starts a thread in `channel`: it shows at once at the top of the channel's list, and is replaced by the server's thread when it
    /// is answered or heard; the screen opens it by its client id once the channel holds it.
    @discardableResult
    public func startThread(in channel: String, text: String, title: String? = nil) -> ClientID {
        send(Outgoing(clientID: ClientID(), text: text, into: .channel(channel, title: title)))
    }

    /// Sends again, under the same client id, a post or a new thread the server did not take.
    public func retry(_ clientID: ClientID) {
        guard let index = pending.firstIndex(where: { $0.clientID == clientID && $0.failed != nil }) else { return }
        pending[index].failed = nil
        transmit(pending[index])
    }

    /// Lets go of a post or a new thread the server did not take.
    public func discard(_ clientID: ClientID) {
        pending.removeAll { $0.clientID == clientID && $0.failed != nil }
        onChange([.messages, .threads])
    }

    /// Answers the open thread's ask `id`: its decision is held while the answer is on its way, and a refusal is kept as the ask's
    /// until the ask changes. Nothing is sent while the thread is not held at a cursor.
    public func answer(ask id: String, with answer: ChatAnswer) {
        guard let thread = openThread, threadAt != nil, answering[id] == nil else { return }
        answering[id] = answer.decision
        let clientID = pressed[id].flatMap { $0.answer == answer ? $0.clientID : nil } ?? ClientID()
        pressed[id] = (answer, clientID)
        command(id, done: { [self] in answering[id] = nil }) { [self] () async throws(SailError) in
            let (posted, at) = try await answered(try .answer(ask: id, thread: thread, clientID: clientID, with: answer))
            placed(posted, at: at)
        }
    }

    /// Stops the agent's open turn in the open thread; a refusal is kept as the thread's until the thread changes. Nothing is sent
    /// while the thread is not held at a cursor.
    public func interrupt() {
        guard let id = openThread, threadAt != nil else { return }
        command(id) { [self] () async throws(SailError) in
            let (thread, at) = try await answered(.interrupt(thread: id))
            place(thread, at: at, answer: true)
        }
    }

    /// The message a post or an answer made, and the person's channel as it leaves it.
    func placed(_ answer: PostAnswer, at: Cursor) {
        place(answer.message, in: answer.channel.id, at: at, added: true, answer: true)
        if fresh(&meAt, at, answer.channel.id, answer: true), let held = me?.channels.first(where: { $0.id == answer.channel.id }) { place(held.marked(answer.channel.unread)) }
    }

    private func send(_ outgoing: Outgoing) -> ClientID {
        pending.append(outgoing)
        transmit(outgoing)
        return outgoing.clientID
    }

    private func transmit(_ outgoing: Outgoing) {
        onChange([.messages, .threads])
        spawn { [self] in
            do throws(SailError) {
                switch outgoing.into {
                case let .thread(id, when):
                    let (answer, at) = try await answered(try .postMessage(outgoing.text, thread: id, clientID: outgoing.clientID, when: when))
                    placed(answer, at: at)
                case let .channel(id, title):
                    let (thread, at) = try await answered(try .startThread(channel: id, clientID: outgoing.clientID, title: title, text: outgoing.text))
                    place(thread, at: at, adds: true, answer: true)
                }
                onChange(.held)
            } catch {
                guard !Task.isCancelled, !ends(error), let index = pending.firstIndex(where: { $0.clientID == outgoing.clientID }) else { return }
                pending[index].failed = error
                onChange([.messages, .threads])
            }
        }
    }

    /// A command's answer, not used once the store is stopped, as a cancelled request's would not be.
    private func answered<Response>(_ endpoint: Endpoint<Response>) async throws(SailError) -> (Response, Cursor) {
        let answer = try await client.read(endpoint)
        guard !Task.isCancelled else { throw .unreachable("cancelled") }
        return answer
    }

    /// A command about `key`, an ask or a thread: its last refusal is let go when it is sent, and kept when the server refuses it.
    private func command(_ key: String, done: @escaping @MainActor () -> Void = {}, _ work: @escaping @MainActor () async throws(SailError) -> Void) {
        refusals[key] = nil
        onChange(.messages)
        spawn { [self] in
            defer { done() }
            do throws(SailError) {
                try await work()
                onChange(.held)
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
                refusals[key] = error
                onChange(.messages)
            }
        }
    }
}
