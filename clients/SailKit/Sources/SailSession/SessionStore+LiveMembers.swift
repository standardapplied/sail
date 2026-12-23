import SailAPI

/// A channel's members kept live while a screen shows them (People and agents): what each agent works on (`working_threads`), a
/// company agent's state and next check, and when each person was last active move with no event of the member's own, so the members
/// are read again as the stream says the channel's open turns moved (WIRE.md 4zh, O4): a `thread.*` of the channel whose turn opened,
/// closed or changed hands, or the person's `counts.changed`. One channel at a time, and only while it is watched; the reads are
/// coalesced: a burst of events is one read, never one an event, and no two go closer than ``membersFloor``.
extension SessionStore {
    /// The least time between two reads again of the members watched: what a burst of turns opening and closing costs at most.
    public static let membersFloor: Duration = .seconds(2)

    /// A screen shows the members of `channel` and keeps them live: they are read again once now (no event says when a person was
    /// last active) and as the stream says the channel's open turns moved, until ``unwatchMembers(of:)``. Members not held are not
    /// read; another channel watched before is let go.
    public func watchMembers(of channel: String) {
        guard watchedMembers != channel else { return }
        letGoMembersRead()
        watchedMembers = channel
        membersMoved(in: channel)
    }

    /// No screen shows the members of `channel` any more: nothing more is read for them, a read on its way is not held, and each
    /// resume of its agents that waits on nothing more from the server (taken, or failed) is let go.
    public func unwatchMembers(of channel: String) {
        guard watchedMembers == channel else { return }
        letGoMembersRead()
        watchedMembers = nil
        let waiting = routineResumes.filter { $0.value.channel == channel && ($0.value.taken || $0.value.failed != nil) }.map(\.key)
        guard !waiting.isEmpty else { return }
        for routine in waiting { routineResumes[routine] = nil }
        onChange(.threads)
    }

    /// Whether `change`, about to be applied, moves the open turns of the channel watched: a thread of it whose turn opened, closed
    /// or is another, as held; a thread not held whose turn may have; or the person's counts. Nothing is decoded unless one is watched.
    func movesTurns(_ change: Change) -> Bool {
        guard let watched = watchedMembers else { return false }
        if change.type == "counts.changed" { return true }
        guard change.channelID == watched, ["thread.added", "thread.changed", "thread.removed"].contains(change.type),
              let thread = try? change.object(ChannelThread.self)
        else { return false }
        guard let held = held(thread: thread.id) else { return true }
        let now = change.type == "thread.removed" ? nil : thread.turn
        return held.turn?.turnID != now?.turnID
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
        settleResumes(in: channel)
        onChange(.threads)
    }
}
