#if HAS_SQLITE
import Foundation
import SailAPI
import SailEvents
import SailLocalCopy

extension SailSync {
    static let route = "GET /v1/stream"

    /// One event of the connection applied. Nil to go on; an outcome when the connection ends by it.
    func take(_ sent: ServerSentEvent) -> Outcome? {
        let frame: Frame
        do {
            frame = try Frame.read(sent, route: Self.route)
        } catch {
            return unreadable(error, of: sent.type)
        }
        switch frame {
        case let .hello(hello): return greet(hello)
        case .live: replayed()
        case let .change(change): return apply(change)
        case let .reset(reset): return apply(reset)
        case let .words(words): hear(words)
        case .unknown: break
        }
        return nil
    }

    /// The replay is over, and what follows is told as it happens: by the `live` frame, or by a reset of everything, which
    /// ends a replay that cannot be told (a replay ends in one or the other, never both).
    private func replayed() {
        guard link.phase == .replaying else { return }
        set(.connected)
        copy.threadsWithOpenTurn().forEach { read(.thread($0)) }
    }

    /// A frame this app cannot read. A newer wire is the update notice. A `hello`, `live` or `reset` it cannot read
    /// is not skipped: what the copy holds can no longer be taken as true, so everything is dropped and the connection
    /// starts again from nothing (WIRE.md is silent on it). Any other frame is skipped, and said.
    private func unreadable(_ error: SailError, of type: String) -> Outcome? {
        if ends(with: error) { return .needsUpdate }
        if case let .undecodable(undecodable) = error { onUnreadable(undecodable) }
        guard ["hello", "live", "reset"].contains(type) else { return nil }
        interrupt(.unreadable)
        let at = link.cursor ?? copy.earliestCursor() ?? Cursor(0)
        do { try watchingWords { try copy.write { try $0.reset(.all, at: at) } } } catch { return .lost(.closed, wait: nil) }
        link.forgetCursor()
        return .lost(.closed, wait: nil)
    }

    /// The first frame: another server than the copy's drops the copy and the cursor, and everything
    /// is read again; the same one lets the connection start.
    private func greet(_ hello: Hello) -> Outcome? {
        if let held = copy.me()?.value.server.id, held != hello.serverID {
            interrupt(.anotherServer)
            do { try watchingWords { try copy.write { try $0.reset(.all, at: Cursor(hello.cursor)) } } } catch { return .lost(.closed, wait: nil) }
            link.forgetCursor()
            return .again
        }
        link.recovered()
        set(.replaying)
        resume(.reads)
        return nil
    }

    private func apply(_ change: Change) -> Outcome? {
        watchingWords(also: change.heard.thread) { applyChange(change) }
    }

    private func applyChange(_ change: Change) -> Outcome? {
        link.heard(at: change.id)
        if let removed = change.heard.channelRemoved { open.leftWith[removed] = open.threads.filter { copy.thread($0)?.value.channelID == removed } }
        let readsMe = change.heard.unsaysUnread(of: copy)
        do { try copy.write { try change.heard.store(in: $0, at: change.id) } } catch { return failed() }
        if readsMe { read(.me) }
        if case let .threadAdded(thread) = change.heard { askForWords(ofThread: thread.id) }
        if let joined = change.heard.joinedThread { read(.messages(thread: joined, before: nil)) }
        if let thread = change.heard.thread, open.threads.contains(thread) { read(.openingThread(thread)) }
        askForWhatAnAnswerMayLack(change.heard)
        if let added = change.heard.messageAdded { replaceWords(by: [added]) }
        if let added = change.heard.channelAdded { readAgain(channel: added) }
        return nil
    }

    /// A channel was removed and is added again: its list and members went with it, and so did the threads of it that a screen has open,
    /// so what the screen needs of it is read again (in a replay, after what was read at its start). Only that channel's threads: a thread
    /// of another channel is not held for reasons of its own.
    private func readAgain(channel id: String) {
        if open.channels.contains(id) { read(.openingChannel(id)) }
        for thread in (open.leftWith.removeValue(forKey: id) ?? []).intersection(open.threads).sorted() where copy.thread(thread) == nil {
            read(.openingThread(thread))
        }
    }

    private func apply(_ reset: Reset) -> Outcome? {
        watchingWords { applyReset(reset) }
    }

    private func applyReset(_ reset: Reset) -> Outcome? {
        let at = Cursor(reset.cursor)
        interrupt(reset.scope == .all ? .resetAll : .resetScope)
        do { try copy.write { try $0.reset(reset.scope, at: at) } } catch { return failed() }
        link.reset(to: at, everything: reset.scope == .all)
        if reset.scope == .all { replayed() }
        resume([.sends, .reads])
        return nil
    }

    /// A thread changed that the copy does not hold, while the thread itself or the list of its channel is being read: the answer is
    /// older than the change and brings the thread as it was, so the thread is asked for as it is once that answer is in. Of a list, only
    /// when it brings the thread (``readAgainWhatAListBrought(in:_:)``): one that does not costs nothing.
    private func askForWhatAnAnswerMayLack(_ heard: Heard) {
        guard case let .threadChanged(thread) = heard, thread.lastReadSeq == nil, copy.thread(thread.id) == nil else { return }
        if reads.has(.thread(thread.id)) {
            reads.askAgainWhenDone(.thread(thread.id))
        } else if reads.has(.openingThread(thread.id)) {
            read(.thread(thread.id))
        } else if reads.hasAny(where: { $0.readsList(of: thread.channelID) }) {
            reads.changedMeanwhile(thread.id, in: thread.channelID)
        }
    }

    /// The threads a page of the list of `channel` brought that changed while it was being read are read again, as they are now.
    func readAgainWhatAListBrought(in channel: String, _ threads: [ChannelThread]) {
        for thread in threads where reads.hasChanged(thread.id, in: channel) { read(.thread(thread.id)) }
    }

    /// A write the store refused: what was heard is not in it, so the stream is asked again from what
    /// it holds.
    private func failed() -> Outcome {
        link.forgetCursor()
        return .lost(.closed, wait: nil)
    }

    /// A frame of words: the copy says whether its turn is open, and the lane holds words only for a thread the copy holds with that
    /// turn open. A thread the copy holds with another turn open, or none, has had that turn's end told already (the server tells
    /// every change of a batch before its words); a thread the copy does not hold is not on a screen, and its turn's words are read
    /// when the thread comes to be held. The guard is not what keeps the words from showing (the prune does that) but what keeps a frame
    /// of a thread the copy does not hold from asking for a read of it.
    private func hear(_ words: Words) {
        watchingWords(also: words.threadID) {
            guard copy.thread(words.threadID)?.value.turn?.turnID == words.turnID else { return }
            if lane.take(words) { read(.thread(words.threadID)) }
        }
    }

    /// A thread the copy holds with a turn open whose words are not known is read: the server never sends them but in the answer to a
    /// read of the thread. A turn that opens while the app listens starts at index 0 and needs no read, so this is asked only of a
    /// thread the app first holds, which may be mid-turn: one told by `thread.added` and each of a page of a list. (The end of a replay
    /// reads every thread the copy holds with a turn open.)
    func askForWords(ofThread id: String) {
        guard let turn = copy.thread(id)?.value.turn?.turnID, !lane.knows(turn: turn, in: id) else { return }
        read(.thread(id))
    }

    /// What a read of the thread says of its open turn: the lane takes the answer's words, and the prune that follows keeps them only if
    /// the copy says that turn is open (an answer older than what the stream told since, which the copy refuses, is of a turn that may be
    /// over). Whatever the answer says, if the lane then holds words of the copy's turn that leave a hole (frames heard since reach past
    /// what is known), the thread is read once more.
    func seedWords(from thread: ChannelThread) {
        watchingWords(also: thread.id) {
            guard let open = copy.thread(thread.id)?.value.turn else { return }
            if let turn = thread.turn { lane.seed(turn, in: thread.id) }
            guard lane.hasHole(turn: open.turnID, in: thread.id) else { return }
            if reads.has(.thread(thread.id)) { reads.askAgainWhenDone(.thread(thread.id)) } else { read(.thread(thread.id)) }
        }
    }

    /// Runs `body`, then makes the lane what the copy says (words only for a thread it holds with that turn open), and tells of every
    /// thread whose spoken words it changed: those the lane held words of, and `thread`.
    func watchingWords<Value>(also thread: String? = nil, _ body: () throws -> Value) rethrows -> Value {
        let threads = Set(lane.threads() + [thread].compactMap { $0 })
        let before = Dictionary(uniqueKeysWithValues: threads.map { ($0, spoken(in: $0)) })
        let value = try body()
        for held in lane.threads() { prune(thread: held) }
        for id in threads.union(lane.threads()).sorted() where spoken(in: id) != (before[id] ?? []) { onSpoken(id) }
        return value
    }

    /// The lane holds words of the thread only while the copy says a turn is open in it.
    private func prune(thread: String) {
        if let turn = copy.thread(thread)?.value.turn?.turnID { lane.keepOnly(turn: turn, in: thread) } else { lane.drop(thread: thread) }
    }

    /// 4b: the turn's `text` message replaces its words, whether it arrives as an event or in a page of messages (a person's post never
    /// carries a `turn_id`, so its answer is neither): the words of a turn the copy says is open are finished by it, and no frame of the
    /// turn is taken after. A `steps`, a `note` and an `ask` carry the turn's id while it goes on and replace nothing. This is the one
    /// place the rule is; it runs inside ``watchingWords(also:_:)``.
    func replaceWords(by messages: [ChannelMessage]) {
        for message in messages where message.kind == .known(.text) {
            guard let turn = message.turnID, copy.thread(message.threadID)?.value.turn?.turnID == turn else { continue }
            lane.finish(thread: message.threadID, turn: turn)
        }
    }

}
#endif
