import AppKit
import Network

/// Says when this Mac may reach its runners again after it could not: it woke from sleep, its
/// screen was unlocked (the Keychain, locked from the wake until then, gives up the sign-in again),
/// or its network changed and reaches somewhere. A connection that died meanwhile is otherwise
/// found only by its own timers, and one that stopped trying only by the person.
@MainActor
final class Reach {
    /// What macOS posts, to every app, as the screen is unlocked.
    static let unlocked = Notification.Name("com.apple.screenIsUnlocked")

    private let network: NWPathMonitor?
    private let reached: @MainActor () -> Void
    /// Whether the network said where it stands: its first report is no change.
    private var stood = false

    /// Hears the wakes `center` posts, the unlocks `unlocks` posts and what `network` reports; a
    /// test hands in centres of its own and no network, and says the reports itself
    /// (``heard(reaches:)``).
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
            let reaches = path.status == .satisfied
            MainActor.assumeIsolated { self?.heard(reaches: reaches) }
        }
        network?.start(queue: .main)
    }

    /// The network's report: the first says where it stands, a later one that reaches somewhere
    /// is the change to act on.
    func heard(reaches: Bool) {
        defer { stood = true }
        if stood, reaches { reached() }
    }
}
