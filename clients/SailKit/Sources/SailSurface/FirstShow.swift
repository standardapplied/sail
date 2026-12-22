import Observation
import SailDesign
import SailTerminal

/// When a pane first shows its session's screen, once, after its first attach: never while the replay paints (raw bytes, maybe
/// written at other sizes, WIRE.md section 4n) nor before the screen took the session's size, which the host says before it says
/// who holds the keyboard (`WriterChanged`, sent after the replay on every attach, I26 and the hosts before it); and, where this
/// client took the keyboard (which has the host raise `SIGWINCH`, I27, so a full-screen program redraws at its size), not before
/// that redraw reached the screen, waiting for it at most ``Look/Timing/redraw``. A session that ends shows what it has; one that
/// never says who holds the keyboard shows once ``Look/Timing/firstShown`` passed after attaching with no output meanwhile. Shown
/// means drawn: once it is decided, the screen shows only with the next frame drawn, which reads the screen as it is then, never
/// with the frame drawn before (the replay's, as the screen model took the redraw a frame earlier than the view drew it). A pane
/// shown once shows from then on, whatever follows (a reconnect's replay, another place borrowing it).
public struct FirstShow: Equatable, Sendable {
    enum Stage: Equatable, Sendable {
        case waiting, redrawing, drawing, shown
    }

    /// What it waits for: the session to settle after attaching (``Look/Timing/firstShown`` with no output), or a redraw.
    public enum Wait: Equatable, Sendable {
        case settled, redraw
    }

    /// What the pane does now: nothing, draw its screen and tell it ``drawn()``, or wait this many seconds and then tell it
    /// ``waited(_:outputs:)``.
    public enum Step: Equatable, Sendable {
        case none, show
        case wait(Double, Wait)
    }

    private(set) var stage = Stage.waiting
    /// How many outputs the screen had taken when the redraw was asked for, or the wait to settle began: only one after them counts.
    private var before = 0

    public init() {}

    public var shown: Bool {
        stage == .shown
    }

    /// The session said `event`, its screen having taken `outputs` outputs by now (``SessionState/outputs``): a replay's output
    /// whose drawing is told after the keyboard's change is never taken for the redraw.
    public mutating func heard(_ event: SessionEvent, outputs: Int) -> Step {
        guard stage == .waiting else { return .none }
        switch event {
        case .phase(.attached):
            before = outputs
            return .wait(Look.Timing.firstShown, .settled)
        case .phase(.ended): return show()
        case let .writerChanged(_, yours) where yours:
            (stage, before) = (.redrawing, outputs)
            return .wait(Look.Timing.redraw, .redraw)
        case .writerChanged: return show()
        default: return .none
        }
    }

    /// Output reached the screen, its outputs `through` that many: the redraw waited for, where one is and this is after it.
    public mutating func output(through outputs: Int) -> Step {
        stage == .redrawing && outputs > before ? show() : .none
    }

    /// A wait it asked for ended, the screen having taken `outputs` outputs by now: the redraw's shows the screen; the wait to
    /// settle shows it only where no output came during it (a replay still arriving waits on), and only while no redraw is awaited.
    public mutating func waited(_ wait: Wait, outputs: Int) -> Step {
        switch (wait, stage) {
        case (_, .shown), (_, .drawing), (.settled, .redrawing): return .none
        case (.redraw, _): return show()
        case (.settled, .waiting):
            guard outputs == before else {
                before = outputs
                return .wait(Look.Timing.firstShown, .settled)
            }
            return show()
        }
    }

    /// A frame was drawn: true for the first one after the show was decided, which shows the screen.
    public mutating func drawn() -> Bool {
        guard stage == .drawing else { return false }
        stage = .shown
        return true
    }

    private mutating func show() -> Step {
        stage = .drawing
        return .show
    }
}

/// ``FirstShow`` run for one session: the waits it asks for slept and answered, the frame it asks for requested, and whether the
/// screen shows yet kept, so the Mac's pane and the phone's screen cover and lift alike. The owner tells it what the session says
/// (``heard(_:)``), that the screen took output (``output()``) and that a frame was drawn (``drawn()``), the last of which says
/// true once, for the frame that shows the screen; then the owner lifts its cover. It is made per session and outlives the view that
/// draws it, so a screen that comes back to a session already shown is shown at once.
@MainActor
@Observable
public final class FirstShowGate {
    /// Whether the screen shows now: once it did, it shows from then on.
    public private(set) var shown = false

    /// How many outputs the session's screen has taken (``SessionState/outputs``).
    @ObservationIgnored public var outputs: @MainActor () -> Int
    /// Asks for a frame of the screen as it is now: the one that shows it.
    @ObservationIgnored public var wantsFrame: @MainActor () -> Void
    /// How a wait of ``FirstShow`` is slept: a test's to hold.
    @ObservationIgnored public var wait: @MainActor (Duration) async -> Void
    @ObservationIgnored private var decision = FirstShow()
    /// How many times it began: a wait of an earlier one does nothing.
    @ObservationIgnored private var begun = 0

    public init(
        outputs: @escaping @MainActor () -> Int = { 0 }, wantsFrame: @escaping @MainActor () -> Void = {},
        wait: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.outputs = outputs
        self.wantsFrame = wantsFrame
        self.wait = wait
    }

    /// A first attach begun, the screen not shown.
    public func begin() {
        decision = FirstShow()
        begun += 1
        shown = false
    }

    /// The session said `event`.
    public func heard(_ event: SessionEvent) {
        run(decision.heard(event, outputs: outputs()))
    }

    /// The screen took output.
    public func output() {
        run(decision.output(through: outputs()))
    }

    /// A frame was drawn of the screen as it was read for it: true for the first one after the show was decided, which shows it.
    @discardableResult
    public func drawn() -> Bool {
        guard decision.drawn() else { return false }
        shown = true
        return true
    }

    private func run(_ step: FirstShow.Step) {
        switch step {
        case .none: break
        case .show: wantsFrame()
        case let .wait(seconds, kind):
            let first = begun, wait = wait
            Task { [weak self] in
                await wait(.seconds(seconds))
                guard let self, first == begun else { return }
                run(decision.waited(kind, outputs: outputs()))
            }
        }
    }
}
