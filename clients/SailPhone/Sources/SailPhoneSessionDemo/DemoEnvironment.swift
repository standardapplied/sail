import Foundation
import SailAccount
import SailAPI
import SailPhoneSession

public extension PhoneEnvironment {
    /// The demo's: the recorded wire (``DemoServer``), a passkey that asks nothing and a vault in memory. Signed in unless `signedOut`,
    /// as one who signed in on this device a month ago would be; the device's memory is a store of its own, cleared each launch.
    /// `suite` names the defaults the demo remembers in, emptied first: tests that run side by side each give their own.
    /// `titles` holds threads titled anew from the first, by thread (`""` untitled), as a rename would leave them. The session signed
    /// in lasts `lasts` from now; `refusesSignOut`, the vault will not forget it; `notices` says whether the person let Sail notify them.
    /// Returns the server too, which a test or a screen's demo writes frames to.
    @MainActor
    static func demo(
        goldens: DemoGoldens, health: DemoServer.Health = .ok, launch: DemoServer.Launch = .reads, signedOut: Bool = false, company: DemoCompany = DemoCompany(), inbox: DemoInbox = DemoInbox(),
        scripts: [any DemoScript] = [], chatLines: Int = 0, streamsWords: Bool = false, deskAtRest: Bool = false, quietFolds: Bool = false,
        titles: [String: String] = [:], device: Device = .iPhone(.faceID), passkeys: DemoPasskeys = DemoPasskeys(), reachWithin: Duration = Account.reachLimit,
        suite: String = "sh.standardapplied.sail.demo", lasts: TimeInterval = 30 * 86_400, refusesSignOut: Bool = false,
        notices: NoticePermission = .denied
    ) -> (environment: PhoneEnvironment, server: DemoServer) {
        let server = DemoServer(goldens: goldens, company: company, health: health, launch: launch, inbox: inbox, scripts: scripts, chatLines: chatLines, streamsWords: streamsWords, deskAtRest: deskAtRest, quietFolds: quietFolds, titles: titles)
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        let vault = MemoryVault(refusing: refusesSignOut ? DemoVault.refusal : nil)
        if !signedOut, let plane = try? ControlPlane(address: DemoServer.host) {
            let session = PasskeySession(sessionToken: "demo", fde: "uday", expiresAt: Date().addingTimeInterval(lasts))
            _ = vault.holding(session, at: plane)
            SignInMemory(defaults).signedIn(RememberedSignIn(handle: "uday", name: "Uday"), at: plane)
        }
        let environment = PhoneEnvironment(
            device: device, authenticator: passkeys, vault: vault, connect: { _ in server }, longPoll: { _ in server }, defaults: defaults,
            reachWithin: reachWithin, notices: DemoNotices(permission: notices)
        )
        return (environment, server)
    }
}

/// What the demo's vault says where it will not forget a session: a Keychain's refusal, in its status's words.
enum DemoVault {
    static let refusal = VaultFailure(status: "The demo's keychain is read-only (-25291)", remedy: "Restart your iPhone, then try again.")
}

/// The demo's notification center: it says nothing to the device and notifies no one, and says the person let Sail notify them or
/// not, as the launch asks (`-notices on|off`).
@MainActor
final class DemoNotices: NoticeCenter {
    private let allowed: NoticePermission

    init(permission: NoticePermission) {
        allowed = permission
    }

    func setBadge(_: Int) async {}
    func permission() async -> NoticePermission { allowed }
    func requestPermission() async -> Bool { allowed == .allowed }
    func registerForRemoteNotifications() {}
    func unregisterForRemoteNotifications() {}
    func setCategories(_: [PushCategory]) {}
    func delivered() async -> [DeliveredNotice] { [] }
    func removeDelivered(_: [String]) {}
    func post(_: LocalNotice) async {}
}
