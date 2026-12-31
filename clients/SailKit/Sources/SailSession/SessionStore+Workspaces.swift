import SailAPI

/// A workspace the person creates: a thread of theirs alone in `channel`, titled `title`, whose sandbox is started with it and kept
/// (WIRE.md 4zza), from `template` in place of the channel's and on `runner` in place of the server's own choice. No agent answers in
/// it. `again` once it was sent before under `clientID`, the same but for its machine.
public struct NewWorkspace: Equatable, Sendable {
    public let clientID: ClientID
    public let channel: String
    public let title: String
    public let template: String?
    public let runner: String?
    public let again: Bool

    public init(clientID: ClientID, channel: String, title: String, template: String? = nil, runner: String? = nil, again: Bool = false) {
        self.clientID = clientID
        self.channel = channel
        self.title = title
        self.template = template
        self.runner = runner
        self.again = again
    }
}

extension SessionStore {
    /// Creates `new`, its title its thread's first message too, as the server takes no thread without one. The thread is held among its
    /// channel's at once, or the server's refusal is answered. The server starts the sandbox of a thread it makes, and refuses the
    /// start with the thread already made; so one sent `again` may name a thread with no sandbox, whose start is then asked, which
    /// starts nothing twice. One found with a sandbox, made by a send whose answer was lost, stays on the machine it is on, whichever
    /// is picked now: the server moves none, and refuses a start that names another. Nil, nothing to say, unless the store ``asks``, before and after.
    public func createWorkspace(_ new: NewWorkspace) async -> Result<ChannelThread, SailError>? {
        guard asks else { return nil }
        do throws(SailError) {
            let (thread, at) = try await answered(.startThread(
                channel: new.channel, clientID: new.clientID, title: new.title, text: new.title, visibility: .restricted, noAgent: true,
                sandbox: NewThreadSandbox(kept: true, template: new.template, runner: new.runner)
            ))
            guard asks else { return nil }
            place(thread, at: at, adds: true, answer: true)
            onChange(.held)
            if new.again {
                let runner = thread.computer.state == .known(.none) ? new.runner : nil
                _ = try await answered(.startComputer(thread.id, on: runner, kept: true))
            }
            return asks ? .success(thread) : nil
        } catch {
            return ends(error) || !asks ? nil : .failure(error)
        }
    }
}
