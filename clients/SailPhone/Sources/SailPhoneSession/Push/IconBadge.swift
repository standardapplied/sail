/// The count on the app's icon: told to the system as it changes, in order, so the last count wanted is the last the system is told.
/// Where the person has not let the app badge its icon the system ignores it, and it is told again once they do (``showAgain()``).
@MainActor
final class IconBadge {
    private let center: any NoticeCenter
    private var wanted = 0
    private var told = 0
    private var telling: Task<Void, Never>?

    init(center: any NoticeCenter) {
        self.center = center
    }

    /// The icon says `count`, nothing for 0; only a change is told.
    func show(_ count: Int) {
        wanted = max(0, count)
        guard wanted != told else { return }
        tell()
    }

    /// The count wanted, told again whatever was told: the system may have refused it until now.
    func showAgain() {
        guard wanted != 0 || told != 0 else { return }
        tell()
    }

    private func tell() {
        told = wanted
        let (count, before, center) = (wanted, telling, center)
        telling = Task { @MainActor in
            await before?.value
            await center.setBadge(count)
        }
    }
}
