import SailPhoneComposition
import SailPhoneSession
import SwiftUI

/// The app a person's phone runs: the composed app over the device's own environment, and nothing else. It reads no launch argument.
@main
struct SailPhoneApp: App {
    @State private var composition = PhoneComposition(environment: .live())
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            PhoneRoot(composition)
        }
    }
}
