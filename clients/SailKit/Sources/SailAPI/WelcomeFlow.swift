import Foundation

/// The welcome's steps, as a person takes them on any device: Continue, Create Passkey, Sign In with
/// Passkey, each screen's link to the other, Change, and what a check of the session held says once
/// it leaves no one signed in. It holds the welcome a view draws and tells the view after each
/// change; a step asked while another is under way does nothing.
@MainActor
public final class WelcomeFlow {
    public private(set) var welcome: Welcome
    public let flow: AccountFlow
    /// Told after each change; `claim`, the field shown takes the keys.
    public var onChange: @MainActor (_ claim: Bool) -> Void = { _ in }

    private let device: Device

    public init(flow: AccountFlow, on device: Device) {
        self.flow = flow
        self.device = device
        welcome = flow.memory.welcome(on: device)
    }

    /// Signed out again: the screen the device's memory chooses, the field holding the keys.
    public func reset() {
        welcome = flow.memory.welcome(on: device)
        onChange(true)
    }

    /// A check's answer that left no one: an ended session's banner on Welcome back, or its refusal
    /// under the primary there.
    public func checked(_ answer: Result<SignedIn?, AccountRefusal>, endedOn: Date?) {
        guard case let .failure(refusal) = answer, flow.standing == nil else { return }
        welcome = flow.memory.welcome(on: device)
        if let endedOn {
            welcome.ended(on: endedOn)
        } else {
            welcome.signInInstead()
            welcome.refused(refusal)
        }
        onChange(false)
    }

    /// A drive's frames: any state, drawn as the steps would leave it.
    public func show(_ state: Welcome) {
        welcome = state
        onChange(false)
    }

    /// Continue: the control plane `typed`, reached.
    public func reach(_ typed: String) {
        guard !flow.isActing else { return }
        welcome.began(.connecting)
        onChange(false)
        flow.reach(typed) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(plane): welcome.reached(plane, person: flow.memory.signIn(at: plane))
            case let .failure(refusal): welcome.refused(refusal)
            }
            onChange(true)
        }
    }

    /// Create Passkey: `ticket` reads the ticket and clears it from its field at once, asked only
    /// when the enrollment begins.
    public func createPasskey(ticket: @MainActor () -> String) {
        guard !flow.isActing, let plane = welcome.plane else { return }
        let pasted = ticket()
        welcome.began(.creating)
        onChange(false)
        flow.enroll(ticket: pasted, at: plane) { [weak self] handle in
            self?.welcome.began(.signingAfterEnrolling(handle: handle))
            self?.onChange(false)
        } refused: { [weak self] refusal in
            self?.welcome.refused(refusal)
            self?.onChange(true)
        }
    }

    /// Sign In with Passkey, the primary of Welcome back or the link of Enroll: the sign-in runs at
    /// once, on Welcome back.
    public func signInWithPasskey() {
        guard !flow.isActing, let plane = welcome.plane else { return }
        if welcome.screen != .back { welcome.signInInstead() }
        welcome.began(.signingIn)
        onChange(false)
        flow.signIn(at: plane) { [weak self] refusal in
            self?.welcome.refused(refusal)
            self?.onChange(false)
        }
    }

    public func enrollInstead() {
        guard !flow.isActing else { return }
        welcome.enrollInstead()
        onChange(true)
    }

    /// Change: Welcome again. The control plane as a person types it, for the view to put back in
    /// its field; nil while a step is under way, when nothing changes.
    public func change() -> String? {
        guard !flow.isActing else { return nil }
        let typed = welcome.typed
        welcome.change()
        onChange(false)
        return typed
    }

    /// The address edited: while Continue's check is under way the check stops, and the welcome
    /// asks again.
    public func addressEdited() {
        guard welcome.stage == .connecting else { return }
        flow.stopReaching()
        welcome.change()
        onChange(false)
    }
}
