import AppKit
import Network

/// Says when this Mac may reach its runners again after it could not: it woke from sleep, or its
/// network changed and reaches somewhere. A connection that died meanwhile is otherwise found
/// only by its own timers, and one that stopped trying only by the person.
@MainActor
final class Reach {
    private let network: NWPathMonitor?
    private let reached: @MainActor () -> Void
    /// Whether the network said where it stands: its first report is no change.
    private var stood = false

    /// Hears the wakes `center` posts and what `network` reports; a test hands in a centre of its
    /// own and no network, and says the reports itself (``heard(reaches:)``).
    init(
        center: NotificationCenter = NSWorkspace.shared.notificationCenter, network: NWPathMonitor? = NWPathMonitor(),
        reached: @escaping @MainActor () -> Void
    ) {
        self.network = network
        self.reached = reached
        _ = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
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
