import SailAPI

/// A pull to refresh waiting for the read it asked: what ends it, and, for a read that is not one answer (the foundations'), what
/// says it is over.
struct Pull {
    var settled: (@MainActor () -> Bool)?
    let done: CheckedContinuation<Void, Never>
}

extension SessionStore {
    /// Waits for what a pull to refresh asked. `ask` asks it, given `done` to tell as its read is over; where it is over by a state
    /// of the store, `settled` says so, looked at as it is asked and wherever that state changes (``settlePulls()``). It returns once
    /// either says so, and always: as the store moves on (a break in the connection, a stop: ``moveOn()``), and as the pull's own
    /// task is cancelled (its page left). No pull is ended twice, and none is left waiting.
    func pulled(until settled: (@MainActor () -> Bool)? = nil, _ ask: (_ done: @escaping @MainActor () -> Void) -> Void) async {
        pullsMade += 1
        let id = pullsMade
        await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                pulls[id] = Pull(settled: settled, done: done)
                ask { [self] in endPull(id) }
                if settled?() == true { endPull(id) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.endPull(id) }
        }
    }

    /// Pull `id` is over: it returns, once.
    private func endPull(_ id: Int) {
        pulls.removeValue(forKey: id)?.done.resume()
    }

    /// A state a pull may wait on changed: each whose `settled` now holds is over.
    func settlePulls() {
        for id in pulls.filter({ $0.value.settled?() == true }).keys.sorted() { endPull(id) }
    }

    /// Every pull is over: the store moved on, and what they asked is answered to nobody.
    func letGoPulls() {
        for id in pulls.keys.sorted() { endPull(id) }
    }

    /// One read a pull asked for, whatever is held: placed by `place` where `still` holds once it answers, what is held showing as
    /// it was meanwhile; `failed` is given its failure. Nothing is asked, and nothing waited for, unless the store ``asks``.
    func refresh<Answer>(
        _ read: @escaping @MainActor () async throws(SailError) -> (Answer, Cursor), still: @escaping @MainActor () -> Bool,
        failed: @escaping @MainActor (SailError) -> Void, _ place: @escaping @MainActor (Answer, Cursor) -> Void
    ) async {
        guard asks else { return }
        await pulled { done in fetch(nil, failure: failed, read, still: still, ended: done, place) }
    }

    /// Pull to refresh on a channel's threads: its first page and its members read from the server whatever is held, in place of
    /// them once they land (as a first read is held: ``hold(_:_:of:at:)``); what is held shows as it was meanwhile. It returns once
    /// the read has landed or failed, the store moved on, or the pull was cancelled. A failure is said only where nothing of the
    /// channel is held; a channel no screen shows any more is read into nothing.
    public func refresh(channel id: String) async {
        await refresh(
            { [self] () async throws(SailError) in try await readChannel(id) }, still: { [self] in openChannel == id || listed.contains(id) },
            failed: { [self] error in
                guard listsAt[id] == nil else { return }
                failed[.channel(id)] = error
                onChange(.threads)
            }
        ) { [self] read, at in
            hold(read.0, read.1, of: id, at: at)
            joinActive(of: id)
        }
    }

    /// Pull to refresh on the open board: its first page read from the server whatever is held, in place of its cards once it lands;
    /// they stand as they were meanwhile, at their cursor, so a break in the connection meanwhile reads the board as it reads any
    /// other. It returns once the read has landed or failed, the store moved on, or the pull was cancelled; at once with no board
    /// open. A failure is said only of a board not held.
    public func refreshBoard() async {
        guard let scope = board?.scope else { return }
        await refresh(
            { [self] () async throws(SailError) in try await readBoard(scope) }, still: { [self] in board?.scope == scope },
            failed: { [self] error in
                guard board?.scope == scope, board?.at == nil else { return }
                failed[.board(scope)] = error
                onChange(.board)
            }
        ) { [self] page, at in
            hold(page, of: scope, at: at)
        }
    }

    /// Pull to refresh on `channel`'s Environment: read from the server whatever is held, in place of it once it lands, but for what
    /// a change of the person's answered above the read placed. It returns once the read has landed or failed, the store moved on,
    /// or the pull was cancelled; an Environment no screen shows any more is read into nothing. A failure is said only of one not
    /// held.
    public func refresh(environment channel: String) async {
        await refresh(
            { [self] () async throws(SailError) in try await readEnvironment(channel) }, still: { [self] in environment?.channel == channel },
            failed: { [self] error in
                guard environment?.channel == channel, environment?.at == nil else { return }
                failed[.environment(channel)] = error
                onChange(.environment)
            }
        ) { [self] read, at in
            hold(read, of: channel, at: at)
        }
    }

    /// Pull to refresh on a page of foundations: every kind a page shows is read again (``readFoundationsAgain()``), and this
    /// returns once none of them is being read: each landed, failed or was let go as its page went. It returns at once where no
    /// page shows any, and as the store moves on or the pull is cancelled. The floor bounds how often a pull reads.
    public func refreshFoundations() async {
        guard asks else { return }
        await pulled(until: { [self] in foundationsHold.shown.allSatisfy { foundationsHold.reads[$0]?.reading != true } }) { _ in readFoundationsAgain() }
    }
}
