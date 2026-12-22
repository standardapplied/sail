import AuthenticationServices
import Foundation
import LocalAuthentication
import SailAccount
import SailAPI
import UIKit

/// What the app stands on: how passkeys are made, where sessions are kept, how a server is reached and where the app remembers what
/// it has reached. The real one is the device's; the demo's is the recorded wire, in memory. ``PhoneApp`` builds the same account,
/// welcome and session over either.
public struct PhoneEnvironment {
    public let device: Device
    public let authenticator: any PasskeyAuthenticator
    public let vault: any TokenVault
    public let connect: @Sendable (ControlPlane) -> any Transport
    public let longPoll: @Sendable (ControlPlane) -> any Transport
    public let defaults: UserDefaults
    public let reachWithin: Duration
    /// The device's notifications, which say the count on the icon.
    public let notices: any NoticeCenter
    /// Which APNs this build's tokens are of, nil where the build takes no pushes (the demo's, a profile without Push, the simulator).
    public let pushEnvironment: PushEnvironment?

    @MainActor
    public init(
        device: Device, authenticator: any PasskeyAuthenticator, vault: any TokenVault,
        connect: @escaping @Sendable (ControlPlane) -> any Transport, longPoll: @escaping @Sendable (ControlPlane) -> any Transport,
        defaults: UserDefaults, reachWithin: Duration = Account.reachLimit, notices: any NoticeCenter = NoNoticeCenter(),
        pushEnvironment: PushEnvironment? = nil
    ) {
        self.notices = notices
        self.pushEnvironment = pushEnvironment
        self.device = device
        self.authenticator = authenticator
        self.vault = vault
        self.connect = connect
        self.longPoll = longPoll
        self.defaults = defaults
        self.reachWithin = reachWithin
    }

    /// The device's own: its passkeys on the app's key window, its Keychain, the network.
    @MainActor
    public static func live() -> PhoneEnvironment {
        let device = Device.current()
        return PhoneEnvironment(
            device: device, authenticator: PlatformPasskeys(on: device, anchor: { PasskeyAnchor.keyWindow() }), vault: KeychainVault(),
            connect: { URLSessionTransport(base: $0.url) }, longPoll: { URLSessionTransport.longPoll(base: $0.url) }, defaults: .standard,
            notices: UserNoticeCenter(), pushEnvironment: PushEntitlement.environment(profile: PushEntitlement.embeddedProfile())
        )
    }
}

/// The window a passkey sheet is shown on.
enum PasskeyAnchor {
    @MainActor
    static func keyWindow() -> ASPresentationAnchor? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }
}

public extension Device {
    /// This device as the words name it: an iPad or an iPhone, unlocked with Face ID or Touch ID. Only UIKit and LocalAuthentication
    /// can tell, which is why the kit takes it from the app.
    @MainActor
    static func current() -> Device {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        let unlock: Unlock = context.biometryType == .touchID ? .touchID : .faceID
        return UIDevice.current.userInterfaceIdiom == .pad ? .iPad(unlock) : .iPhone(unlock)
    }
}
