import SailAPI
import SailChat

/// The person's resume of a company agent the server paused (`POST /v1/routines/{id}:resume`, WIRE.md 4zh, O6), made from its row
/// among a channel's members: under way until its own answer comes, then gone. Taken, the member held is placed resumed at the
/// answer's cursor (the answer says it is), and the members watched are read again for the rest (its next check); a read again
/// only corrects the row, it never holds a resume under way. Failed, it is said on the row while a screen watches its channel, and
/// let go as it lands where none does. One that failed in words made nothing (``SailError/tookNothing``); any other failure may
/// follow a resume the server did (`mayBeTaken`). The Inbox's resume of an `agent_paused` item is the same request
/// (``resumed(routine:in:)``).
public struct RoutineResume: Equatable, Sendable {
    public let routine: String
    /// The channel whose members list the agent.
    public let channel: String
    public internal(set) var failed: SailError?
    public internal(set) var mayBeTaken = false
}

extension SessionStore {
    /// Resumes company agent `routine`, a member of `channel` that the server paused; a refusal (only its owner or an admin may,
    /// `403`) is said on its row in the server's words. Nothing is sent while a resume of it is on its way, or unless the store
    /// ``asks``.
    public func resume(routine: String, in channel: String) {
        guard asks, routineResumes[routine].map({ $0.failed != nil }) ?? true else { return }
        routineResumes[routine] = RoutineResume(routine: routine, channel: channel)
        onChange(.threads)
        spawn { [self] in
            do throws(SailError) {
                try await resumed(routine: routine, in: channel)
                routineResumes[routine] = nil
            } catch {
                guard !Task.isCancelled, !ends(error), var failing = routineResumes[routine] else { return }
                if watchedMembers == channel {
                    failing.failed = error
                    failing.mayBeTaken = !error.tookNothing
                    routineResumes[routine] = failing
                } else {
                    routineResumes[routine] = nil
                }
            }
            onChange(.threads)
        }
    }

    /// Where the resume of `routine` stands; nil when none is under way or failed.
    public func outcome(ofResume routine: String) -> CommandOutcome? {
        guard let resume = routineResumes[routine] else { return nil }
        guard let error = resume.failed else { return .underWay }
        let words = ChatWords.refusal(error) ?? error.description
        return resume.mayBeTaken ? .unconfirmed(words) : .refused(words)
    }

    /// The one way a paused company agent is resumed, from its member's row or its Inbox item: the request; then its member of
    /// `channel`, where held, placed as the answer says it is (on, its pause and failures cleared), and the members watched read
    /// again for what the answer does not say of a member.
    func resumed(routine: String, in channel: String?) async throws(SailError) {
        let (_, at) = try await answered(.resume(routine: routine))
        if let channel, let held = members[channel]?.first(where: { $0.id == routine }), held.status == .known(.paused) {
            place(held.resumed, at: at, answer: true)
            onChange(.threads)
        }
        membersMoved(in: channel)
    }

    /// The screen that watched `channel`'s members goes: each resume of its agents that failed is let go.
    func letGoResumes(in channel: String) {
        routineResumes = routineResumes.filter { $0.value.channel != channel || $0.value.failed == nil }
    }
}

private extension Member {
    /// As the server's answer to its resume says it is: idle, its pause's reason and failures cleared. Its next run is the server's
    /// to say, on the read again.
    var resumed: Member {
        Member(
            channelID: channelID, kind: kind, id: id, name: name, handle: handle, left: left, forPerson: forPerson, harness: harness,
            asksFirst: asksFirst, status: .known(.idle), threadID: threadID, workingThreads: workingThreads, lastActiveAt: lastActiveAt
        )
    }
}
