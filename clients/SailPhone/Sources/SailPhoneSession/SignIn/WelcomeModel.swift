import Foundation
import Observation
import SailAPI

/// The welcome as a view draws it: SailKit's ``Welcome`` (every sentence, field and step of it, as the Mac says them) with what only
/// a screen owns, the text typed in its fields. A thin shell over ``WelcomeFlow``, which decides everything.
@MainActor @Observable
public final class WelcomeModel {
    public private(set) var welcome: Welcome
    /// The server address as typed (on a first run Sail's own, ``Account/defaultServer``, to type over), and the enrollment ticket
    /// as pasted, which is cleared as the enrollment begins.
    public var address = ""
    public var ticket = ""
    /// Goes up when the field the screen asks of the person should take the keys again.
    public private(set) var claims = 0

    @ObservationIgnored let flow: WelcomeFlow

    init(flow: WelcomeFlow) {
        self.flow = flow
        welcome = flow.welcome
        if welcome.screen == .address { address = startingAddress }
        flow.onChange = { [weak self] claim in self?.changed(claim: claim) }
    }

    /// What the address field starts with: the server this device reached last, as a person types it, else Sail's own.
    private var startingAddress: String {
        welcome.typed.isEmpty ? Account.defaultServer : welcome.typed
    }

    /// A step is under way: the screen holds still and says which.
    public var isBusy: Bool {
        welcome.stage != nil
    }

    /// Enroll ended because this device already holds the person's passkey: nothing is left to paste, and the primary signs in.
    public var holdsPasskey: Bool {
        welcome.screen == .ticket && welcome.stage == nil && welcome.refusal?.reason == .alreadyHeld
    }

    /// Whether the primary can be pressed: a field that asks for text has some, and no step is under way.
    public var canContinue: Bool {
        guard !isBusy else { return false }
        let filled = { (text: String) in !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return switch welcome.screen {
        case .address: filled(address)
        case .ticket: holdsPasskey || filled(ticket)
        case .back: true
        }
    }

    /// The primary: Continue, Create passkey or Sign in with passkey, by the screen; on Enroll that found the passkey already held,
    /// the quiet line's Sign in.
    public func primary() {
        guard canContinue else { return }
        switch welcome.screen {
        case .address: continueTapped()
        case .ticket where holdsPasskey: other()
        case .ticket:
            flow.createPasskey { [self] in
                defer { ticket = "" }
                return ticket
            }
        case .back: flow.signInWithPasskey()
        }
    }

    /// Continue: the server typed is reached.
    public func continueTapped() {
        flow.reach(address)
    }

    /// The quiet line's link: to enroll from Welcome back, or to sign in from Enroll.
    public func other() {
        if welcome.screen == .back { flow.enrollInstead() } else { flow.signInWithPasskey() }
    }

    /// Change: the address again, with this one in its field.
    public func change() {
        if let typed = flow.change() { address = typed }
    }

    /// The address was edited: a check under way stops.
    public func addressEdited() {
        flow.addressEdited()
    }

    func reset() {
        flow.reset()
        if welcome.screen == .address { address = startingAddress }
    }

    /// A frame's state, drawn as the steps would leave it: on the address, the server it names in the field.
    func show(_ state: Welcome) {
        flow.show(state)
        if state.screen == .address, state.plane != nil { address = state.typed }
    }

    func checked(_ answer: Result<SignedIn?, AccountRefusal>, endedOn: Date?) {
        flow.checked(answer, endedOn: endedOn)
    }

    private func changed(claim: Bool) {
        welcome = flow.welcome
        if claim { claims += 1 }
    }
}
