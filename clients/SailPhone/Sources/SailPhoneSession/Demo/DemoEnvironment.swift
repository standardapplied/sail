import Foundation
import SailAccount
import SailAPI

public extension PhoneEnvironment {
    /// The demo's: the recorded wire (``DemoServer``), a passkey that asks nothing and a vault in memory. Signed in unless `signedOut`,
    /// as one who signed in on this device a month ago would be; the device's memory is a store of its own, cleared each launch.
    /// `suite` names the defaults the demo remembers in, emptied first: tests that run side by side each give their own.
    /// Returns the server too, which a test or a screen's demo writes frames to.
    @MainActor
    static func demo(
        goldens: DemoGoldens, health: DemoServer.Health = .ok, signedOut: Bool = false, company: DemoCompany = DemoCompany(), inbox: DemoInbox = DemoInbox(),
        scripts: [any DemoScript] = [], chatLines: Int = 0, streamsWords: Bool = false,
        device: Device = .iPhone(.faceID), passkeys: DemoPasskeys = DemoPasskeys(), reachWithin: Duration = Account.reachLimit,
        suite: String = "sh.standardapplied.sail.demo"
    ) -> (environment: PhoneEnvironment, server: DemoServer) {
        let server = DemoServer(goldens: goldens, company: company, health: health, inbox: inbox, scripts: scripts, chatLines: chatLines, streamsWords: streamsWords)
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        let vault = MemoryVault()
        if !signedOut, let plane = try? ControlPlane(address: DemoServer.host) {
            let session = PasskeySession(sessionToken: "demo", fde: "uday", expiresAt: Date().addingTimeInterval(30 * 86_400))
            _ = vault.holding(session, at: plane)
            SignInMemory(defaults).signedIn(RememberedSignIn(handle: "uday", name: "Uday"), at: plane)
        }
        let environment = PhoneEnvironment(
            device: device, authenticator: passkeys, vault: vault, connect: { _ in server }, longPoll: { _ in server }, defaults: defaults,
            reachWithin: reachWithin
        )
        return (environment, server)
    }
}

public extension PhoneEnvironment {
    /// The environment `launch` asks for: the device's own, or with `-fake` the demo on the goldens in the app's bundle. A `-fake`
    /// build without them stops, saying so: the demo never falls back to a real server.
    @MainActor
    static func make(for launch: PhoneLaunch, scripts: [any DemoScript] = []) -> PhoneEnvironment {
        guard launch.fake else { return .live() }
        guard let goldens = DemoGoldens.bundled() else {
            fatalError("-fake needs the recorded goldens in the app's resources: build the app with ci/bundle")
        }
        return demo(goldens: goldens, health: launch.health, signedOut: launch.signedOut, inbox: DemoInbox(launch.inbox), scripts: scripts, chatLines: launch.chatLines, streamsWords: launch.streamsWords, device: Device.current()).environment
    }
}
