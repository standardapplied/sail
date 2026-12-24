import SailAPI

/// The welcome's words on the iPhone where they must differ from SailKit's ``Welcome``, which both apps say: every other title,
/// sentence, placeholder, primary and quiet line is the kit's.
enum WelcomeWords {
    /// The title: Enroll that found this device already holding the person's passkey says so, since its one sentence names the
    /// device; every other screen, the kit's.
    static func title(_ welcome: Welcome, holdsPasskey: Bool) -> String {
        holdsPasskey ? "Already enrolled" : welcome.title
    }
}
