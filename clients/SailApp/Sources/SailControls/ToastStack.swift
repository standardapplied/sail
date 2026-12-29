import AppKit
import SailLook

/// What wakes a stack once a result has been read: `after` so many seconds it runs what it is
/// given, unless what it returns is called first. A test gives a clock of its own, so none waits.
public struct ToastClock: Sendable {
    public let after: @MainActor (Double, @escaping @MainActor () -> Void) -> @MainActor () -> Void

    public init(after: @escaping @MainActor (Double, @escaping @MainActor () -> Void) -> @MainActor () -> Void) {
        self.after = after
    }

    public static let real = waiting { try await Task.sleep(for: $0) }

    /// The clock that waits as `sleep` does.
    public static func waiting(_ sleep: @escaping @Sendable (Duration) async throws -> Void) -> ToastClock {
        ToastClock { seconds, wake in
            let wait = Task { @MainActor in
                guard (try? await sleep(.seconds(seconds))) != nil, !Task.isCancelled else { return }
                wake()
            }
            return { wait.cancel() }
        }
    }
}

/// The toasts of one place, floating over its bottom trailing corner (its leading one right to
/// left), `ToastMeasure.inset` in from both edges: the newest nearest the corner, the older above
/// it, at most `ToastMeasure.most`, the oldest shown counting those it stands for on a line of
/// its own under its words; each as tall as its words need at the width it is given. It is laid over
/// the whole place, hidden while it holds none, and takes a click only on its toasts; it never takes the keys, and nothing
/// under it is framed or drawn again as a toast comes, changes or goes. It shows the items it is
/// given and keeps none of its own: one comes fading in as it rises, one no longer among them
/// fades out, and those that stay slide to their place, all at once while motion is reduced or
/// where its holder says so (another tab's toasts come with their tab). A
/// result's time is up `Look.Timing.toastStays` after it shows, or as the pointer leaves it when it
/// was over it then: it tells ``onLeft`` and whoever holds the items takes it out.
@MainActor
public final class ToastStack: NSView {
    public struct Item: Equatable, Sendable {
        public let id: Int
        public let says: Toast.Says

        public init(id: Int, says: Toast.Says) {
            self.id = id
            self.says = says
        }
    }

    /// The keys of a toast's coming, going and moving to its place.
    package static let arriveKey = "arrive", leaveKey = "leave", slideKey = "slide"

    public var look: Look {
        didSet {
            guard look != oldValue else { return }
            for toast in shown.map(\.toast) + leaving {
                toast.look = look
            }
        }
    }

    /// The action of the item with this id was pressed; its close; its time is up.
    public var onAction: @MainActor (Int) -> Void = { _ in }
    public var onClose: @MainActor (Int) -> Void = { _ in }
    public var onLeft: @MainActor (Int) -> Void = { _ in }

    public private(set) var items: [Item] = []
    /// The toasts shown, oldest first.
    private var shown: [(id: Int, toast: Toast)] = []
    /// The toasts fading out: they take no click and say nothing more.
    private var leaving: [Toast] = []
    /// What calls off the wait of each result shown.
    private var waits: [Int: @MainActor () -> Void] = [:]
    /// The results whose time ran out under the pointer.
    private var held: Set<Int> = []
    /// The app's one setting and the real clock, unless a test gives the stack its own.
    package var motion: Motion
    package var clock: ToastClock
    /// Whether what is shown now comes, goes and moves with no motion.
    private var still = false

    public init(look: Look, motion: Motion = .shared, clock: ToastClock = .real) {
        self.look = look
        self.motion = motion
        self.clock = clock
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// The toasts shown, oldest first: the last is the one at the corner.
    public var toasts: [Toast] {
        shown.map(\.toast)
    }

    /// What the oldest toast shown says under its own words while `count` older ones are not
    /// shown.
    public static func more(_ count: Int) -> String {
        "and \(count) more"
    }

    /// Shows `items`, oldest first; `atOnce`, with no motion.
    public func show(_ items: [Item], atOnce: Bool = false) {
        guard items != self.items else { return }
        self.items = items
        still = atOnce
        defer { still = false }
        let kept = items.suffix(ToastMeasure.most), more = items.count - kept.count
        for (id, toast) in shown where !kept.contains(where: { $0.id == id }) {
            forget(id)
            leave(toast)
        }
        var made: [Toast] = []
        let before = shown
        shown = kept.enumerated().map { index, item -> (id: Int, toast: Toast) in
            let toast = before.first { $0.id == item.id }?.toast ?? make(item.says, id: item.id)
            if toast.superview == nil {
                addSubview(toast)
                made.append(toast)
            }
            toast.say(item.says)
            toast.counted = index == 0 && more > 0 ? Self.more(more) : nil
            return (item.id, toast)
        }
        for item in kept {
            time(item)
        }
        place()
        made.forEach(arrive)
        rest()
    }

    /// It is hidden while it holds no toast: laid over the whole place, its layer would else lie
    /// over a terminal there with every frame the terminal presents.
    private func rest() {
        let empty = shown.isEmpty && leaving.isEmpty
        if isHidden != empty { isHidden = empty }
    }

    private func make(_ says: Toast.Says, id: Int) -> Toast {
        let toast = Toast(says, look: look)
        toast.onAction = { [weak self, weak toast] in
            guard let self, let toast, toasts.contains(toast) else { return }
            onAction(id)
        }
        toast.onClose = { [weak self, weak toast] in
            guard let self, let toast, toasts.contains(toast) else { return }
            onClose(id)
        }
        Hover(over: toast) { [weak self] in self?.pointerMoved(id) }
        return toast
    }

    // MARK: A result's time

    /// A result waits its time from when it shows; anything else waits for nothing.
    private func time(_ item: Item) {
        guard item.says.state == .done else { return forget(item.id) }
        guard waits[item.id] == nil, !held.contains(item.id) else { return }
        waits[item.id] = clock.after(Look.Timing.toastStays) { [weak self] in self?.timeUp(item.id) }
    }

    private func forget(_ id: Int) {
        waits.removeValue(forKey: id)?()
        held.remove(id)
    }

    private func timeUp(_ id: Int) {
        waits[id] = nil
        guard let toast = shown.first(where: { $0.id == id })?.toast else { return }
        if Hover.of(toast)?.inside == true { held.insert(id) } else { onLeft(id) }
    }

    private func pointerMoved(_ id: Int) {
        guard held.contains(id), let toast = shown.first(where: { $0.id == id })?.toast, Hover.of(toast)?.inside != true else { return }
        held.remove(id)
        onLeft(id)
    }

    // MARK: Where they stand

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// Its toasts stand in the other corner as its direction turns.
    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { if userInterfaceLayoutDirection != oldValue { needsLayout = true } }
    }

    override public func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        place()
    }

    /// Each toast in its place, the newest at the corner; one that stood elsewhere slides there.
    private func place() {
        let width = min(ToastMeasure.width, max(Double(bounds.width) - 2 * ToastMeasure.inset, 0))
        let x = rightToLeft ? ToastMeasure.inset : Double(bounds.width) - ToastMeasure.inset - width
        var y = ToastMeasure.inset
        for toast in toasts.reversed() {
            toast.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            let frame = NSRect(x: x, y: y, width: width, height: toast.height(at: width)), was = toast.frame
            y += Double(frame.height) + ToastMeasure.between
            guard was != frame else { continue }
            toast.frame = frame
            if !was.isEmpty, was.minY != frame.minY { slide(toast, by: Double(was.minY - frame.minY)) }
        }
    }

    // MARK: Motion

    /// Whether a toast travels: not where motion is reduced, where it only fades, nor shown at once.
    private var moves: Bool {
        !motion.reduced && !still
    }

    /// `toast` fading in as it rises, fading in where it stands while motion is reduced.
    private func arrive(_ toast: Toast) {
        guard !still, let layer = toast.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity"), rise = CABasicAnimation(keyPath: "transform.translation.y")
        fade.fromValue = 0
        fade.toValue = 1
        rise.fromValue = -ToastMeasure.rise
        rise.toValue = 0
        let arrive = CAAnimationGroup()
        arrive.animations = moves ? [fade, rise] : [fade]
        arrive.duration = Look.Timing.toastIn
        arrive.timingFunction = Motion.mechanical
        layer.add(arrive, forKey: Self.arriveKey)
    }

    /// `toast` from `by` points off its place to it, from where a slide under way has it now.
    private func slide(_ toast: Toast, by: Double) {
        guard moves, let layer = toast.layer else { return }
        let under = layer.presentation()?.value(forKeyPath: "transform.translation.y") as? Double ?? 0
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = by + under
        slide.toValue = 0
        slide.duration = Look.Timing.slide
        slide.timingFunction = Motion.mechanical
        layer.add(slide, forKey: Self.slideKey)
    }

    /// `toast` fading out where it stands and gone at the fade's end, with motion reduced too.
    private func leave(_ toast: Toast) {
        guard !still, let layer = toast.layer else { return toast.removeFromSuperview() }
        leaving.append(toast)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? 1
        fade.toValue = 0
        fade.duration = Look.Timing.toastOut
        fade.timingFunction = Motion.linear
        toast.alphaValue = 0
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak toast] in
            MainActor.assumeIsolated {
                if let toast { self?.gone(toast) }
            }
        }
        layer.add(fade, forKey: Self.leaveKey)
        CATransaction.commit()
    }

    private func gone(_ toast: Toast) {
        guard let index = leaving.firstIndex(of: toast) else { return }
        leaving.remove(at: index)
        toast.removeFromSuperview()
        rest()
    }

    /// Every fade out ended now, as its end leaves it.
    package func settle() {
        leaving.forEach(gone)
    }

    // MARK: Clicks and keys

    /// Only a toast shown is hit: a click beside one, or on one that is going, is what is under
    /// the stack's.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        let here = superview.map { convert(point, from: $0) } ?? point
        return toasts.last { $0.frame.contains(here) }?.hitTest(here)
    }

    override public var acceptsFirstResponder: Bool {
        false
    }
}
