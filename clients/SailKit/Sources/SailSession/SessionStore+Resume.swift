import SailAPI
import SailChat

/// The person's resume of a company agent the server paused (`POST /v1/routines/{id}:resume`, WIRE.md 4zh, O6), made from its row
/// among a channel's members, kept until the server answers it and the members held say it resumed, or, failed, until it is asked
/// again or its members' screen goes. One that failed in words made nothing (``SailError/tookNothing``); any other failure may follow
/// a resume the server did (`mayBeTaken`). The Inbox's resume of an `agent_paused` item is the same request (``resumed(routine:in:)``).
public struct RoutineResume: Equatable, Sendable {
    public let routine: String
    /// The channel whose members list the agent.
    public let channel: String
    public internal(set) var failed: SailError?
    public internal(set) var mayBeTaken = false
    /// The server took it: it waits for the members to say the agent is no longer paused.
    public internal(set) var taken = false
}

extension SessionStore {
    /// Resumes company agent `routine`, a member of `channel` that the server paused: the row says it is under way, then waits for
    /// the members, read again, to say it resumed; a refusal (only its owner or an admin may, `403`) is said on it in the server's
    /// words. Nothing is sent while a resume of it is on its way or taken, or unless the store ``asks``.
    public func resume(routine: String, in channel: String) {
        guard asks, routineResumes[routine].map({ $0.failed != nil }) ?? true else { return }
        routineResumes[routine] = RoutineResume(routine: routine, channel: channel)
        onChange(.threads)
        spawn { [self] in
            do throws(SailError) {
                try await resumed(routine: routine, in: channel)
                routineResumes[routine]?.taken = true
                settleResumes(in: channel)
            } catch {
                guard !Task.isCancelled, !ends(error), var failing = routineResumes[routine] else { return }
                failing.failed = error
                failing.mayBeTaken = !error.tookNothing
                routineResumes[routine] = failing
            }
            onChange(.threads)
        }
    }

    /// Where the resume of `routine` stands; nil when none is under way, taken or failed. Taken, it is under way until the members
    /// say the agent resumed.
    public func outcome(ofResume routine: String) -> CommandOutcome? {
        guard let resume = routineResumes[routine] else { return nil }
        guard let error = resume.failed else { return .underWay }
        let words = ChatWords.refusal(error) ?? error.description
        return resume.mayBeTaken ? .unconfirmed(words) : .refused(words)
    }

    /// The one way a paused company agent is resumed, from its member's row or its Inbox item: the request, then the members of its
    /// `channel`, where a screen keeps them live, read again so they say it.
    func resumed(routine: String, in channel: String?) async throws(SailError) {
        _ = try await answered(.resume(routine: routine))
        membersMoved(in: channel)
    }

    /// Lets go of each resume taken in `channel` whose agent its members held no longer list paused.
    func settleResumes(in channel: String) {
        guard routineResumes.values.contains(where: { $0.taken && $0.channel == channel }) else { return }
        let paused = Set((members[channel] ?? []).filter { $0.status == .known(.paused) }.map(\.id))
        routineResumes = routineResumes.filter { !$0.value.taken || $0.value.channel != channel || paused.contains($0.key) }
    }
}
