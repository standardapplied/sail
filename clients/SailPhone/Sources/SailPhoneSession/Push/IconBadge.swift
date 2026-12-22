/// The count on the app's icon, told to the system in order, so the last count wanted is the last the system is told. The system also
/// sets the badge itself from a push's `aps.badge`, so what was told last is no proof of what the icon says: only the counts of the
/// store (``show(_:)``) are told as they change, and a count the server sends, or the app coming to the front, sets the icon whatever
/// it said (``set(_:)``, ``showAgain()``). Where the person has not let the app badge its icon the system ignores it.
@MainActor
final class IconBadge {
    private let center: any NoticeCenter
    private var wanted = 0
    private var shown = 0
    private var telling: Task<Void, Never>?

    init(center: any NoticeCenter) {
        self.center = center
    }

    /// The store's count is `count`: the icon says it, nothing for 0; only a change of the store's own count is told.
    func show(_ count: Int) {
        let count = max(0, count)
        guard count != shown else { return }
        set(count)
    }

    /// The icon says `count`, whatever it said before: a count a push carries, which the system may have set itself.
    func set(_ count: Int) {
        wanted = max(0, count)
        shown = wanted
        tell()
    }

    /// The count wanted, told again whatever was told: the app came to the front, or the system refused it until now.
    func showAgain() {
        tell()
    }

    /// Waits until every count told has reached the system: what a test awaits.
    func settled() async {
        await telling?.value
    }

    private func tell() {
        let (count, before, center) = (wanted, telling, center)
        telling = Task { @MainActor in
            await before?.value
            await center.setBadge(count)
        }
    }
}
