import SailDesign
import SwiftUI

/// The phone's curves (DESIGN-SYSTEM.md section 3.7, Curves): a screen never names one, it asks here, and each answers nothing
/// under Reduce Motion where it moves something. What only fades (``leave(_:)``) keeps its time under Reduce Motion, as the design
/// keeps an opacity and drops its transform. No bounce anywhere: the one spring (``settle(velocity:reduced:)``) is critically damped
/// and exists so a released finger keeps its speed.
public enum TouchMotion {
    /// What arrives or comes to rest (a row, a card, a fold opening, a menu card, a toast): the mechanical curve over `step`, a step of
    /// ``Look/Timing``. Nothing under Reduce Motion: what moved stands at its new place.
    public static func enter(_ step: Double = Look.Timing.fade, reduced: Bool) -> Animation? {
        reduced ? nil : mechanical(step)
    }

    /// The opacity of what leaves, and any fade that moves nothing: linear over `step`. Kept under Reduce Motion.
    public static func leave(_ step: Double = Look.Timing.fade) -> Animation {
        .linear(duration: step)
    }

    /// Only what a finger let go of (the drawer, the side column, a sheet's height, Jump to latest): a spring with no bounce, its
    /// response ``Look/Timing/drawer``, starting from the finger's speed where it has one (`velocity`, in the animated value's own
    /// span a second). Nothing under Reduce Motion.
    public static func settle(velocity: Double = 0, reduced: Bool) -> Animation? {
        guard !reduced else { return nil }
        guard velocity != 0 else { return .spring(duration: Look.Timing.drawer, bounce: 0) }
        return .interpolatingSpring(duration: Look.Timing.drawer, bounce: 0, initialVelocity: velocity)
    }

    /// A loop (a skeleton's pulse, a cursor's breath): the breathe curve there and back in `step`, again and again. Nothing under
    /// Reduce Motion: a loop stands still at full strength.
    public static func loop(_ step: Double = Look.Timing.pulse, reduced: Bool) -> Animation? {
        guard !reduced else { return nil }
        let curve = Look.Ease.breathe, there = step / 2
        return .timingCurve(curve.x1, curve.y1, curve.x2, curve.y2, duration: there).repeatForever(autoreverses: true)
    }

    /// A spinner's turn: linear, once round in ``Look/Timing/turn``, again and again. Nothing under Reduce Motion: its arc stands still.
    public static func turn(reduced: Bool) -> Animation? {
        reduced ? nil : .linear(duration: Look.Timing.turn).repeatForever(autoreverses: false)
    }

    /// One state of a place giving way to the next (a sheet's step, a section folding): ``enter(_:reduced:)`` over a fold.
    public static func step(reduced: Bool) -> Animation? {
        enter(Look.Timing.fold, reduced: reduced)
    }

    /// A press's answer: there at once as the finger lands, let go over `fast`; at once both ways under Reduce Motion.
    public static func release(pressed: Bool, reduced: Bool) -> Animation? {
        pressed || reduced ? nil : leave()
    }

    /// The mechanical curve over `step`, whatever the motion setting: for what only fades in (content after a loader), and for
    /// ``enter(_:reduced:)``.
    static func mechanical(_ step: Double) -> Animation {
        let curve = Look.Ease.mechanical
        return .timingCurve(curve.x1, curve.y1, curve.x2, curve.y2, duration: step)
    }

    /// Makes `change` as something coming to rest: ``enter(_:reduced:)`` over `step`.
    @MainActor public static func moved(_ step: Double = Look.Timing.fold, reduced: Bool, _ change: () -> Void) {
        withAnimation(enter(step, reduced: reduced), change)
    }

    /// Makes `change` as what a finger let go of: ``settle(velocity:reduced:)``.
    @MainActor public static func settled(velocity: Double = 0, reduced: Bool, _ change: () -> Void) {
        withAnimation(settle(velocity: velocity, reduced: reduced), change)
    }

    /// Makes `change` as a fade (``leave(_:)``) and tells `done` once it is over.
    @MainActor public static func faded(_ step: Double = Look.Timing.fade, _ change: () -> Void, then done: @escaping () -> Void = {}) {
        withAnimation(leave(step), change, completion: done)
    }
}

/// How a thing comes and goes where it is put in and taken out (``Passing``, ``SwiftUI/View/arrives(_:from:)``): in on the
/// mechanical curve, out by a linear fade about two thirds as long, and under Reduce Motion a fade both ways over the same times,
/// nothing travelling or growing.
public enum TouchPassage: Equatable, Sendable, CaseIterable {
    /// A row put in or taken out, words said under a field, one content in another's place: a fade over `fast`.
    case fade
    /// A fold's rows opening and closing: a fade over the fold's time, its height eased by ``SwiftUI/View/easesSteps(on:)``.
    case fold
    /// What comes up from the foot (a toast, a strip over the composer): in over `base`, rising ``Look/Ease/toastRise``; out over
    /// `fast`, in place.
    case rise
    /// A menu or a popover (DESIGN-SYSTEM.md section 3.6, Small interactions): in over `fast`, growing from ``Look/Ease/menuScale``
    /// at the corner nearest what opened it; out over `fastOut`, a fade alone.
    case menu

    /// How long it takes coming and going.
    public var timing: (enter: Double, exit: Double) {
        switch self {
        case .fade: (Look.Timing.fade, Look.Timing.fade)
        case .fold: (Look.Timing.fold, Look.Timing.fold)
        case .rise: (Look.Timing.toastIn, Look.Timing.toastOut)
        case .menu: (Look.Timing.menuIn, Look.Timing.menuOut)
        }
    }

    /// How it changes as it comes: on the mechanical curve, and under Reduce Motion as a fade over the same time.
    public func coming(reduced: Bool) -> Animation {
        TouchMotion.enter(timing.enter, reduced: reduced) ?? TouchMotion.leave(timing.enter)
    }

    /// How it changes as it goes: a linear fade.
    public var going: Animation {
        TouchMotion.leave(timing.exit)
    }

    /// The size it grows from as it comes, as a share of its own: its whole size under Reduce Motion, and for all but a menu.
    public func scale(reduced: Bool) -> Double {
        reduced || self != .menu ? 1 : Look.Ease.menuScale
    }

    /// How far it travels up into place as it comes: nothing under Reduce Motion.
    public func travel(reduced: Bool) -> Double {
        reduced || self != .rise ? 0 : Look.Ease.toastRise
    }

    /// The transition, what grows growing from `anchor`. It carries its own curves, so the view it is given to comes and goes by
    /// them with no `withAnimation` and no `.animation` round it.
    public func transition(reduced: Bool, from anchor: UnitPoint = .center) -> AnyTransition {
        let travel = travel(reduced: reduced), scale = scale(reduced: reduced)
        var coming = AnyTransition.opacity
        if travel != 0 { coming = coming.combined(with: .offset(y: travel)) }
        if scale != 1 { coming = coming.combined(with: .scale(scale: scale, anchor: anchor)) }
        return .asymmetric(insertion: coming.animation(self.coming(reduced: reduced)), removal: .opacity.animation(going))
    }
}

/// What stands in a place only while `shown`, coming and going by a passage (``TouchPassage``): a menu over a page, a line under a
/// field. It holds the condition itself and gives the passage to the very view it puts in and takes out, which is where SwiftUI
/// runs one, so a screen cannot lay the passage where it would do nothing. While it holds nothing it is no view: it takes no room and
/// no gap in a stack. `gone` is told once what it held has left the screen, its way out over: for what keeps room for it until then.
public struct Passing<Content: View>: View {
    let shown: Bool
    let passage: TouchPassage
    let anchor: UnitPoint
    let gone: (() -> Void)?
    @ViewBuilder let content: () -> Content

    public init(_ shown: Bool, by passage: TouchPassage = .fade, from anchor: UnitPoint = .center, gone: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.shown = shown
        self.passage = passage
        self.anchor = anchor
        self.gone = gone
        self.content = content
    }

    public var body: some View {
        if shown {
            content()
                .onDisappear { gone?() }
                .arrives(passage, from: anchor)
        }
    }
}

public extension View {
    /// Eases what changes here as `value` changes, as ``TouchMotion/step(reduced:)``: nothing under Reduce Motion.
    func easesSteps(on value: some Equatable) -> some View {
        modifier(Moved(value: value, curve: .enter(Look.Timing.fold)))
    }

    /// Eases what changes here as `value` changes as something coming to rest (``TouchMotion/enter(_:reduced:)``) over `step`: a row
    /// put in, a chevron turning, a tab's underline sliding. Nothing under Reduce Motion.
    func enters(on value: some Equatable, over step: Double = Look.Timing.fade) -> some View {
        modifier(Moved(value: value, curve: .enter(step)))
    }

    /// Fades what changes here as `value` changes (``TouchMotion/leave(_:)``) over `step`: for what changes its opacity or its words
    /// and moves nothing. Kept under Reduce Motion.
    func fades(on value: some Equatable, over step: Double = Look.Timing.fade) -> some View {
        modifier(Moved(value: value, curve: .leave(step)))
    }

    /// Fades in what shows here as `value` changes, as content arriving in its place does (DESIGN-SYSTEM.md section 3.6, Loading,
    /// rule 5): its opacity over `fast` on the mechanical curve, nothing moving. Kept under Reduce Motion, as every fade is.
    func arrives(on value: some Equatable) -> some View {
        modifier(Moved(value: value, curve: .arrive))
    }

    /// Settles what changes here as `value` changes, as what a finger let go of (``TouchMotion/settle(velocity:reduced:)``): the
    /// side column pinned or brought out. Nothing under Reduce Motion.
    func settles(on value: some Equatable) -> some View {
        modifier(Moved(value: value, curve: .settle))
    }

    /// How this comes and goes (``TouchPassage``, what grows growing from `anchor`), for the view an `if`, a `switch` or a `ForEach`
    /// itself puts in and takes out: a row of a list, the one view of a branch. The passage carries its own curves and runs with
    /// nothing round it eased. SwiftUI runs the passage of the view put in, never of a view inside it: given to a view within a
    /// stack that is what comes and goes, it does nothing. Where the condition is the screen's to write, ``Passing`` writes it and
    /// cannot be laid wrong. Reduce Motion is read here.
    func arrives(_ passage: TouchPassage = .fade, from anchor: UnitPoint = .center) -> some View {
        modifier(Arrives(passage: passage, anchor: anchor))
    }

    /// Breathes this between full strength and `low` (a cursor at work), there and back in `step`, only while `on`, on screen and
    /// the app in front; still at full strength under Reduce Motion.
    func breathes(_ on: Bool = true, to low: Double = Look.breath, over step: Double = Look.Timing.pulse) -> some View {
        modifier(Breathes(on: on, low: low, step: step))
    }
}

/// The curve a ``Moved`` takes, by name.
private enum MovedCurve {
    case enter(Double), leave(Double), settle, arrive

    func animation(reduced: Bool) -> Animation? {
        switch self {
        case let .enter(step): TouchMotion.enter(step, reduced: reduced)
        case let .leave(step): TouchMotion.leave(step)
        case .settle: TouchMotion.settle(reduced: reduced)
        case .arrive: TouchMotion.mechanical(Look.Timing.fade)
        }
    }
}

private struct Moved<Value: Equatable>: ViewModifier {
    let value: Value
    let curve: MovedCurve
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        content.animation(curve.animation(reduced: reduced), value: value)
    }
}

private struct Arrives: ViewModifier {
    let passage: TouchPassage
    let anchor: UnitPoint
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        content.transition(passage.transition(reduced: reduced, from: anchor))
    }
}

private struct Breathes: ViewModifier {
    let on: Bool
    let low: Double
    let step: Double
    @State private var faint = false

    func body(content: Content) -> some View {
        content
            .animation(faint ? TouchMotion.loop(step, reduced: false) : nil) { $0.opacity(faint ? low : 1) }
            .loops(on) { faint = $0 }
    }
}

/// When a loop runs (DESIGN-SYSTEM.md section 3.7, snappiness): only asked for, on screen, with the app in front and motion not
/// reduced.
enum TouchLoop {
    static func runs(on: Bool, seen: Bool, active: Bool, reduced: Bool) -> Bool {
        on && seen && active && !reduced
    }
}

extension View {
    /// Says when a loop here may run (``TouchLoop``, which reads Reduce Motion): `run(true)` as it may, `run(false)` as it may no
    /// longer. What loops gives its repeating animation to the one value that loops and nothing else (`animation(_:body:)`, the
    /// loop's curve while running and none otherwise), so the looped value stands at rest once stopped and nothing laid out in the
    /// same pass, a row just put in, takes the repeat. The loop is one animation the system carries; no view is rebuilt as it turns.
    func loops(_ on: Bool, _ run: @escaping (Bool) -> Void) -> some View {
        modifier(Loops(on: on, run: run))
    }
}

private struct Loops: ViewModifier {
    let on: Bool
    let run: (Bool) -> Void
    @State private var seen = false
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        content
            .onAppear { seen = true }
            .onDisappear { seen = false }
            .onChange(of: TouchLoop.runs(on: on, seen: seen, active: scene == .active, reduced: reduced), initial: true) { _, runs in
                run(runs)
            }
    }
}
