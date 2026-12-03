import LocalAuthentication
import Network
import SailAccount
import SailAPI
import SailDesign
import SailRenderer
import SailTouch
import UIKit

/// The app as iOS starts it: one scene, one window, the shell under it. The scene is configured
/// here in code, so the bundle's Info.plist names no class.
@MainActor
public final class PhoneApp: UIResponder, UIApplicationDelegate, UIWindowSceneDelegate {
    /// What a build other than the shipped one puts under the window: a drive's fakes.
    public static var make: @MainActor (UIWindow) throws -> PhoneShell = shipped

    public var window: UIWindow?
    public private(set) var shell: PhoneShell?
    private let network = NWPathMonitor()
    /// Told once the shell is up: a drive begins here.
    public static var onStarted: @MainActor (PhoneShell) -> Void = { _ in }

    public static func run() -> Never {
        exit(UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(PhoneApp.self)))
    }

    public func application(_: UIApplication, configurationForConnecting session: UISceneSession, options _: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let scene = UISceneConfiguration(name: nil, sessionRole: session.role)
        scene.delegateClass = PhoneApp.self
        return scene
    }

    public func scene(_ scene: UIScene, willConnectTo _: UISceneSession, options _: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        self.window = window
        do {
            let shell = try Self.make(window)
            self.shell = shell
            shell.start()
            network.pathUpdateHandler = { [weak shell] path in
                guard path.status == .satisfied else { return }
                Task { @MainActor in shell?.reached() }
            }
            network.start(queue: .main)
            Self.onStarted(shell)
        } catch {
            fatalError("Sail cannot start: \(error)")
        }
    }

    public func sceneDidBecomeActive(_: UIScene) {
        shell?.activated()
    }

    public func application(_: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        TerminalScreen.orientations(over: window)
    }

    /// The fonts the bundle ships, beside its executable.
    public static func type() throws(LookError) -> TouchType {
        try TouchType(directory: Bundle.main.bundleURL.appending(path: "Fonts"))
    }

    /// The terminal's faces, from the same fonts.
    public static func terminalFonts() throws(LookError) -> TerminalFonts {
        try TerminalFonts(directory: Bundle.main.bundleURL.appending(path: "Fonts"))
    }

    /// The device as the kit's words name it: an iPhone or an iPad, and what unlocks it.
    public static func device() -> Device {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        let unlock: Device.Unlock = context.biometryType == .touchID ? .touchID : .faceID
        return UIDevice.current.userInterfaceIdiom == .pad ? .iPad(unlock) : .iPhone(unlock)
    }

    private static func shipped(_ window: UIWindow) throws -> PhoneShell {
        let device = device()
        let passkeys = PlatformPasskeys(on: device) { [weak window] in window }
        return PhoneShell(window: window, account: Account(authenticator: passkeys, vault: KeychainVault(), on: device), defaults: .standard, on: device, type: try type(), fonts: try terminalFonts())
    }
}
