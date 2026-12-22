import AppKit
import Network

/// Says when this Mac may reach its runners again after it could not: it woke from sleep, its
/// screen was unlocked (the Keychain, locked from the wake until then, gives up the sign-in again),
/// or its network came back or changed its way out. A connection that died meanwhile is otherwise
/// found only by its own timers, and one that stopped trying only by the person.
@MainActor
final class Reach {
    /// What macOS posts, to every app, as the screen is unlocked.
    static let unlocked = Notification.Name("com.apple.screenIsUnlocked")

    /// What of the network's path can end a connection: whether it reaches anywhere, the interfaces it may use, the one it
    /// prefers (a new connection goes out on it) and the gateways out. A report the system makes again with none of these changed (its cost, its constraint or its DNS changed, or nothing
    /// did) leaves every connection as it was.
    struct Route: Equatable {
        let reaches: Bool
        let interfaces: Set<String>
        let primary: String?
        let gateways: Set<String>

        init(reaches: Bool, interfaces: [String] = [], gateways: Set<String> = []) {
            self.reaches = reaches
            self.interfaces = Set(interfaces)
            primary = interfaces.first
            self.gateways = gateways
        }

        init(_ path: NWPath) {
            self.init(
                reaches: path.status == .satisfied, interfaces: path.availableInterfaces.map { "\($0.type) \($0.name)" },
                gateways: Set(path.gateways.map(\.debugDescription))
            )
        }
    }

    private let network: NWPathMonitor?
    private let reached: @MainActor () -> Void
    /// The route the network last reported; nil before its first report, which says where it stands and is no change.
    private var route: Route?

    /// Hears the wakes `center` posts, the unlocks `unlocks` posts and what `network` reports; a
    /// test hands in centres of its own and no network, and says the reports itself
    /// (``heard(_:)``).
    init(
        center: NotificationCenter = NSWorkspace.shared.notificationCenter, unlocks: NotificationCenter = DistributedNotificationCenter.default(),
        network: NWPathMonitor? = NWPathMonitor(), reached: @escaping @MainActor () -> Void
    ) {
        self.network = network
        self.reached = reached
        _ = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { reached() }
        }
        _ = unlocks.addObserver(forName: Self.unlocked, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { reached() }
        }
        network?.pathUpdateHandler = { [weak self] path in
            let route = Route(path)
            MainActor.assumeIsolated { self?.heard(route) }
        }
        network?.start(queue: .main)
    }

    /// The network's report. The first says where it stands; a later one that reaches somewhere is acted on when the network did
    /// not reach before or its interfaces, the one it prefers or its gateways changed, and a report of the same route again is not.
    func heard(_ route: Route) {
        defer { self.route = route }
        guard let before = self.route, route.reaches, route != before else { return }
        reached()
    }
}
