import Foundation
import SailAPI

/// The sign-in's states for the simulator's frames (`-welcome NAME`), each as the steps would leave it, at the demo's server: Welcome
/// back (`back`, `back-signing`, `back-refused`, `back-cancelled`, `back-ended`, `back-created`), Enroll (`enroll`,
/// `enroll-creating`, `enroll-confirming`, `enroll-refused`, `enroll-cancelled`, `enroll-already-held`), Change (`change`) and Continue under way
/// (`connecting`, with `-address`). Nothing here is a credential: the demo's passkey asks nothing and no ticket is ever typed.
public enum DemoWelcome {
    public static func state(_ name: String, on device: Device) -> Welcome? {
        guard let plane = try? ControlPlane(address: DemoServer.host) else { return nil }
        var back = Welcome(plane: plane, person: RememberedSignIn(handle: "uday", name: "Uday"), on: device)
        var enroll = Welcome(plane: plane, person: nil, on: device)
        switch name {
        case "back": return back
        case "back-signing":
            back.began(.signingIn)
            return back
        case "back-refused":
            back.began(.signingIn)
            back.refused(AccountRefusal(.refused(Refusal(code: .known(.authenticationFailed), message: "Passkey not accepted.")), at: plane, step: .signingIn))
            return back
        case "back-cancelled":
            back.began(.signingIn)
            back.refused(AccountRefusal(.cancelled, signingIn: true, at: plane))
            return back
        case "back-ended":
            back.ended(on: Date())
            return back
        case "back-created":
            enroll.began(.signingAfterEnrolling(handle: "uday"))
            enroll.refused(AccountRefusal(.cancelled, signingIn: true, at: plane))
            return enroll
        case "enroll": return enroll
        case "enroll-creating":
            enroll.began(.creating)
            return enroll
        case "enroll-confirming":
            enroll.began(.signingAfterEnrolling(handle: "uday"))
            return enroll
        case "enroll-refused":
            enroll.began(.creating)
            enroll.refused(AccountRefusal(.refused(Refusal(code: .known(.forbidden), message: "Ticket refused.")), at: plane, step: .enrolling))
            return enroll
        case "enroll-cancelled":
            enroll.began(.creating)
            enroll.refused(AccountRefusal(.cancelled, signingIn: false, at: plane))
            return enroll
        case "enroll-already-held":
            enroll.began(.creating)
            enroll.refused(AccountRefusal(.alreadyHeld, signingIn: false, at: plane))
            return enroll
        case "change":
            back.change()
            return back
        case "connecting":
            var first = Welcome(plane: nil, person: nil, on: device)
            first.began(.connecting)
            return first
        default: return nil
        }
    }
}
