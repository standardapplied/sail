import SailAPI

/// A channel's members kept live while a screen shows them (People and agents): what each agent works on (`working_threads`), a
/// company agent's state and next check, and when each person was last active move with no event of the member's own, so the members
/// are read again as the stream says the channel's open turns moved (WIRE.md 4zh, O4): a `thread.*` of the channel whose turn opened,
/// closed or changed hands, the person's `counts.changed`, or a `foundations.changed` of a routine or of the agents offered. One channel at a time, and only while it is watched; the reads are
/// coalesced: a burst of events is one read, never one an event, and no two go closer than ``membersFloor``.
extension SessionStore {
    /// The least time between two reads again of the members watched: what a burst of turns opening and closing costs at most.
    public static let membersFloor: Duration = .seconds(2)

    /// A screen shows the members of `channel` and keeps them live: they are read again once now (no event says when a person was
    /// last active) and as the stream says the channel's open turns or its company agents moved, until ``unwatchMembers(_:)`` is
    /// given the token this returns. The screen that watched last owns the watch: an earlier screen's unwatch, late, ends nothing.
    /// Members not held are not read; another channel watched before is let go.
    public func watchMembers(of channel: String) -> Int {
        membersWatches += 1
        membersWatcher = membersWatches
        if watchedMembers != channel {
            letGoMembersRead()
            watchedMembers = channel
        }
        membersMoved(in: channel)
        return membersWatcher
    }

    /// The screen that `watch` was given to no longer shows the members: unless a later screen watches them now, nothing more is read
    /// for them and a read on its way is not held.
    public func unwatchMembers(_ watch: Int) {
        guard watch == membersWatcher, let channel = watchedMembers else { return }
        letGoMembersRead()
        watchedMembers = nil
        letGoResumes(in: channel)
        onChange(.threads)
    }

    /// Notes, while a change is applied, whether `thread` (as the event tells it) moves the open turns of the channel watched: its
    /// turn opened, closed or is another than the one held, or it is not held. Only the watched channel's own threads are looked at,
    /// and nothing is done for another channel's.
    func turnMoved(_ thread: ChannelThread, removed: Bool) {
        guard let watched = watchedMembers, thread.channelID == watched, !turnsMoved else { return }
        let held = self.thread?.id == thread.id ? self.thread : threads[watched]?.first { $0.id == thread.id }
            ?? parents[thread.id].flatMap { children[$0]?.first { $0.id == thread.id } }
        guard let held else { turnsMoved = true; return }
        turnsMoved = held.turn?.turnID != (removed ? nil : thread.turn)?.turnID
    }

    /// Whether a change of `type` that touched `changed` may move the members watched with no thread of their channel: the person's
    /// counts of running work (`counts.changed`, WIRE.md 4zh), or a company agent's routine or a channel's offered agents
    /// (`foundations.changed`, which a run that starts, ends, fails or pauses sends on its home channel, which may be another).
    func movesMembers(_ type: String, _ changed: Changed) -> Bool {
        watchedMembers != nil && (type == "counts.changed" || !changed.isDisjoint(with: [.routines, .agents]))
    }

    /// The members of `channel` may have moved: read again where it is the one watched and they are held, coalesced. One due (waiting
    /// out the floor) takes this in; one on its way asks one more after it.
    func membersMoved(in channel: String?) {
        guard asks, let watched = watchedMembers, channel == nil || channel == watched, members[watched] != nil else { return }
        if membersDue {
            if membersSent { membersStale = true }
        } else {
            readMembersAgain(watched)
        }
    }

    /// A member of `channel` told by the stream, or by an add's answer: a read again of the members watched on its way is overtaken.
    func memberTold(in channel: String) {
        if channel == watchedMembers { membersTold += 1 }
    }

    /// A read again is not held, and none is due.
    func letGoMembersRead() {
        membersAsked += 1
        (membersDue, membersSent, membersStale) = (false, false, false)
    }

    /// The members of `channel` read again, once ``membersFloor`` has passed since the last read went; held unless a member's own
    /// event came while it was on its way, which asks another; a failure keeps them as held.
    private func readMembersAgain(_ channel: String) {
        membersAsked += 1
        let asked = membersAsked
        (membersDue, membersSent, membersStale) = (true, false, false)
        spawn { [self] in
            let wait = (membersReadAt.map { $0 + Self.membersFloor } ?? .zero) - uptime()
            if wait > .zero { guard (try? await sleep(wait)) != nil else { return } }
            guard !Task.isCancelled, asked == membersAsked else { return }
            (membersSent, membersReadAt) = (true, uptime())
            let told = membersTold
            let read: (MemberList, Cursor)?
            do throws(SailError) {
                read = try await client.read(.members(channel: channel))
            } catch {
                read = nil
                _ = ends(error)
            }
            guard !Task.isCancelled, asked == membersAsked else { return }
            (membersDue, membersSent) = (false, false)
            if let read {
                if membersTold == told { hold(read.0, of: channel, at: read.1) } else { membersStale = true }
            }
            if membersStale { membersMoved(in: channel) }
        }
    }

    /// Channel `channel`'s members as a read again at `at` tells them, but for what a command answered above it placed; nothing where
    /// the channel is no longer held.
    private func hold(_ list: MemberList, of channel: String, at: Cursor) {
        guard let held = members[channel], listsAt[channel] != nil else { return }
        members[channel] = held.filter { answered(.member(channel, $0.id), after: at) }.reduce(list.members) { $0.placing($1) }
        settleAdds(to: channel)
        onChange(.threads)
    }
}
