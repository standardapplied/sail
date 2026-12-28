import SailAPI

/// The keys a machine's write is held by in ``SessionStore/runnerWrites``: a machine's id, or ``enrolling``.
public enum RunnerWrites {
    /// A machine being enrolled: one at a time.
    public static let enrolling = "enrolling"
}

/// The person's writes to the machines (WIRE.md 4o, AE6): enrolling one and revoking one, each answered to its caller. The machine an
/// enrolment made is held at once among the machines, a revoked one leaves them; its token is the caller's alone, to show once, and is
/// never held here. Nothing is sent unless the store ``asks``, nor while another write of the same machine is on its way: then nil.
extension SessionStore {
    /// Whether a write of `key` (a machine's id, or ``RunnerWrites/enrolling``) is on its way.
    public func writing(runner key: String) -> Bool {
        runnerWrites.contains(key)
    }

    /// Enrolls `enroll`.
    public func enrollRunner(_ enroll: RunnerEnroll) async -> Result<RunnerEnrolled, SailError>? {
        await runnerWrite(RunnerWrites.enrolling) { [client] () async throws(SailError) -> RunnerEnrolled in
            try await client.send(try .enrollRunner(enroll))
        } landed: { enrolled in
            guard var list = self.foundations.runners?.value else { return }
            list.removeAll { $0.id == enrolled.runner.id }
            list.append(enrolled.runner)
            self.foundations.runners = .read(list)
        }
    }

    /// Revokes machine `id` at once, sandboxes running on it or not.
    public func revokeRunner(_ id: String) async -> Result<NoContent, SailError>? {
        await runnerWrite(id) { [client] () async throws(SailError) -> NoContent in
            try await client.send(.revokeRunner(id))
        } landed: { _ in
            guard let list = self.foundations.runners?.value else { return }
            self.foundations.runners = .read(list.filter { $0.id != id })
        }
    }

    private func runnerWrite<Value: Sendable>(
        _ key: String, _ send: @MainActor () async throws(SailError) -> Value, landed: @MainActor (Value) -> Void
    ) async -> Result<Value, SailError>? {
        guard asks, !runnerWrites.contains(key) else { return nil }
        runnerWrites.insert(key)
        onChange(.runners)
        let answer = await Self.result(send)
        runnerWrites.remove(key)
        if case let .success(value) = answer { landed(value) }
        onChange(.runners)
        return answer
    }
}
