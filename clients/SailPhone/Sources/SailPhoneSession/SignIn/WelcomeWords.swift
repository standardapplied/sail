import SailAPI

/// The welcome's words on the iPhone where they are its own, not SailKit's ``Welcome`` (which the Mac says): each screen a short
/// title, at most one short sentence, a field with a short placeholder, a primary of a few words and at most one short line under it
/// (owner, 24 Dec). The titles, the busy words, the refusals, the banner and the field's names stay the kit's.
enum WelcomeWords {
    /// The sentence under the title; none on Welcome back, where the title, the server and the primary say it all.
    static func lede(_ screen: Welcome.Screen) -> String? {
        switch screen {
        case .address: "Start with your team's server."
        case .ticket: "Paste your enrollment ticket."
        case .back: nil
        }
    }

    /// What Enroll says where this device already holds the person's passkey, in place of its sentence: no refusal, the one way on
    /// is to sign in.
    static func alreadyHeld(on device: Device) -> String {
        "\(device.thisAtStart) already has your passkey."
    }

    /// The field's placeholder: the address as one is spelled, or what is pasted.
    static func placeholder(_ screen: Welcome.Screen) -> String {
        screen == .ticket ? "Ticket" : Welcome.addressField.placeholder
    }

    static func primary(_ screen: Welcome.Screen) -> String {
        switch screen {
        case .address: "Continue"
        case .ticket: "Create passkey"
        case .back: signIn
        }
    }

    static let signIn = "Sign in", enroll = "Enroll"

    /// The quiet line under the primary: its words and its link. None on the address, where the iPhone has no shells of its own to
    /// offer.
    static func other(_ screen: Welcome.Screen, on device: Device) -> (before: String, link: String)? {
        switch screen {
        case .address: nil
        case .ticket: ("Already enrolled?", signIn)
        case .back: ("New on \(device.this)?", enroll)
        }
    }

    /// Why a system sheet is up, said under the primary while it is.
    static func note(_ stage: Welcome.Stage?, on device: Device) -> String? {
        switch stage {
        case .creating?, .signingIn?: "Confirm with \(device.unlock)."
        case .signingAfterEnrolling?: "Passkey created. Confirm once more."
        case .connecting?, nil: nil
        }
    }

    /// What a cancelled sheet left: on Enroll that nothing changed, said short; after enrolling, the kit's words, which name whose
    /// passkey was made.
    static func cancelled(_ welcome: Welcome) -> String? {
        guard let cancelled = welcome.cancelled else { return nil }
        return welcome.screen == .ticket ? "Nothing changed. Paste the ticket again." : cancelled
    }
}
