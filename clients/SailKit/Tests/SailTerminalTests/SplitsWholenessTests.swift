import Foundation
@testable import SailTerminal
import Testing

/// 10,000 seeded sequences of random operations on a split view, the value whole after every one and no pane under the minimum,
/// and what is kept restoring as itself when every session lives.
@Suite struct SplitsWholenessTests {
    /// SplitMix64: the same sequences on every run and every platform.
    struct Seeded: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }
    }

    /// What a whole view is, each breach in words: every ratio strictly inside (0, 1), each session in the tree once, the focused
    /// and the zoomed ones in it, and the history its sessions once each, the focused one last.
    static func breaches(_ view: SplitView) -> [String] {
        var said: [String] = []
        func ratios(_ layout: SplitLayout) {
            guard case let .split(_, ratio, first, second) = layout else { return }
            if !(ratio > 0 && ratio < 1) { said.append("a ratio of \(ratio)") }
            ratios(first)
            ratios(second)
        }
        ratios(view.layout)
        let leaves = view.layout.leaves
        if Set(leaves).count != leaves.count { said.append("a session is in two places: \(leaves)") }
        if !leaves.contains(view.focused) { said.append("it focuses \(view.focused), not in its tree") }
        if let zoomed = view.zoomed, !leaves.contains(zoomed) { said.append("it zooms \(zoomed), not in its tree") }
        if Set(view.history) != Set(leaves) || view.history.count != leaves.count || view.history.last != view.focused {
            said.append("its history \(view.history) is not its panes once, the focused one last")
        }
        return said
    }

    /// One window per sequence, as the app has: its view's size, the panes' minimum and the scale.
    struct Window {
        let size: Size
        let least: Size
        let scale: Double
    }

    /// Sizes from the least window's (420 by 572 beside the rail) to a large display's, with the 10x3 minimum at 15 pt and at a
    /// large font, at scale 1 and 2.
    static let windows = [
        Window(size: Size(width: 420, height: 572), least: Size(width: 110, height: 70), scale: 2),
        Window(size: Size(width: 1120, height: 772), least: Size(width: 110, height: 70), scale: 1),
        Window(size: Size(width: 1120, height: 772), least: Size(width: 73.3, height: 41.7), scale: 2),
        Window(size: Size(width: 2500, height: 1372), least: Size(width: 190, height: 120), scale: 2),
    ]

    /// The size invariant: no pane under the minimum.
    static func panesUnderTheMinimum(_ view: SplitView, _ window: Window) -> [String] {
        view.frames(in: window.size, scale: window.scale).panes.compactMap { session, frame in
            frame.width < window.least.width - 1e-9 || frame.height < window.least.height - 1e-9
                ? "\(session) is \(frame.width) by \(frame.height), under \(window.least)" : nil
        }
    }

    static func randomStep(_ view: inout SplitView, _ random: inout Seeded, made: inout Int, window: Window) -> String {
        let (size, least, scale) = (window.size, window.least, window.scale)
        let directions = SplitLayout.Direction.allCases
        switch Int.random(in: 0 ..< 16, using: &random) {
        case 0, 1, 2, 14:
            let axis: SplitLayout.Axis = Bool.random(using: &random) ? .sideBySide : .stacked
            made += 1
            view.split(axis, session: "mac-\(made)", in: size, minimum: least, scale: scale); return "split \(axis)"
        case 3: view.close(view.focused); return "close"
        case 4: if let session = view.sessions.randomElement(using: &random) { view.close(session) }; return "close any"
        case 5: if let session = view.sessions.randomElement(using: &random) { view.focus(session) }; return "focus"
        case 6:
            let direction = directions.randomElement(using: &random) ?? .left
            view.moveFocus(direction, in: size, scale: scale); return "move focus \(direction)"
        case 7: view.focusNeighbour(next: Bool.random(using: &random)); return "neighbour"
        case 8:
            let direction = directions.randomElement(using: &random) ?? .left
            view.moveDivider(direction, by: 10, in: size, minimum: least, scale: scale); return "divider \(direction)"
        case 9:
            if let divider = view.frames(in: size, scale: scale).dividers.randomElement(using: &random) {
                view.drag(divider.path, to: Double.random(in: -50 ... 1700, using: &random), in: size, minimum: least, scale: scale)
            }
            return "drag"
        case 10: view.equalize(in: size, minimum: least, scale: scale); return "equalize"
        case 11: view.toggleZoom(); return "zoom"
        case 12: view.fit(in: size, minimum: least, scale: scale); return "fit"
        case 13:
            if let restored = SplitView.restore([view.kept], live: view.sessions).first { view = restored }
            return "relaunch"
        default:
            let direction = directions.randomElement(using: &random) ?? .left
            view.moveDivider(direction, by: 400, in: size, minimum: least, scale: scale); return "far divider \(direction)"
        }
    }

    /// What the walk found: its first breach, every restore that differed, and how much it ran.
    struct Walked: Sendable {
        var issues: [String] = []
        var sequences = 0
        var stepsRun = 0
        var restoredPanes = 0
    }

    static func walk() -> Walked {
        var random = Seeded(state: 0x5A11)
        var walked = Walked()
        for sequence in 0 ..< 10000 {
            walked.sequences += 1
            var view = SplitView("mac-0")
            var made = 0
            let window = Self.windows[sequence % Self.windows.count]
            var trail: [String] = []
            for _ in 0 ..< Int.random(in: 1 ... 30, using: &random) {
                trail.append(Self.randomStep(&view, &random, made: &made, window: window))
                walked.stepsRun += 1
                let breaches = Self.breaches(view) + Self.panesUnderTheMinimum(view, window)
                guard breaches.isEmpty else {
                    walked.issues.append("sequence \(sequence) after \(trail.joined(separator: ", ")): \(breaches.joined(separator: "; "))")
                    return walked
                }
            }
            let restored = SplitView.restore([view.kept], live: view.sessions)
            walked.restoredPanes += restored.map(\.sessions.count).reduce(0, +)
            if restored.map(\.kept) != [view.kept] || !restored.flatMap(Self.breaches).isEmpty {
                walked.issues.append("sequence \(sequence) after \(trail.joined(separator: ", ")): restored \(restored)")
                return walked
            }
        }
        return walked
    }

    /// The walk runs on a thread of its own, so it holds none of the threads every other test shares while it computes.
    @Test func everyOperationKeepsTheViewWholeAndWhatIsKeptComesBackAsItself() async throws {
        let walked = try await onThread(Self.walk)
        print("SplitsWholenessTests walked \(walked.sequences) of 10000 seeded")
        #expect(walked.issues.isEmpty, "\(walked.issues.prefix(5))")
        #expect(walked.sequences == 10000)
        #expect(
            walked.stepsRun > 100_000 && walked.restoredPanes > walked.sequences + 10000,
            "\(walked.stepsRun) steps and \(walked.restoredPanes) panes restored"
        )
    }
}

/// The review's generator, as it was before the shell's rewrite: one window size, one minimum and one scale per sequence (as the app
/// has), deep trees by biasing to splits, every operation, and a restore against a random subset of live sessions plus strays.
@Suite struct SplitsReviewPropertyTests {
    struct XorShift: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
    }

    /// The panes under `minimum` by more than `slack`, as `view` lays them out in `size`; none while a pane is zoomed.
    static func panesUnder(_ view: SplitView, _ minimum: Size, size: Size, scale: Double) -> (loose: [String], strict: [String]) {
        guard view.zoomed == nil else { return ([], []) }
        let panes = view.frames(in: size, scale: scale).panes
        func under(_ slack: Double) -> [String] {
            panes.compactMap { session, frame in
                frame.width + slack < minimum.width || frame.height + slack < minimum.height ? "\(session) is \(frame.width) by \(frame.height)" : nil
            }
        }
        return (under(1), under(0))
    }

    struct Counts: Sendable {
        var sequences = 0
        var breaches: [String] = []
        var under: [String] = []
        var underStrict: [String] = []
        var zoomKept: [String] = []
        var restoreWrong: [String] = []
        var ops: [String: Int] = [:]
    }

    /// Sequences of shard `shard` of four, each seeded apart: 5,000 each, 20,000 in all, as before the shell's rewrite.
    static func generate(shard: Int) -> Counts {
        var random = XorShift(state: 0xC0FFEE_1234_5678 &+ UInt64(shard) &* 0x9E37_79B9)
        var counts = Counts()
        let minimums = [Size(width: 10, height: 10), Size(width: 73.3, height: 41.7), Size(width: 110, height: 70)]
        let sizes = [Size(width: 1180, height: 760), Size(width: 640, height: 612), Size(width: 2560, height: 1400), Size(width: 401, height: 333)]
        for sequence in shard * 5000 ..< (shard + 1) * 5000 {
            counts.sequences += 1
            var made = 0
            let size = sizes.randomElement(using: &random) ?? sizes[0]
            let minimum = minimums.randomElement(using: &random) ?? minimums[0]
            let scale = Bool.random(using: &random) ? 1.0 : 2.0
            func session() -> String {
                made += 1
                return "mac-\(sequence)-\(made)"
            }
            var view = SplitView(session())
            var trail: [String] = []
            for _ in 0 ..< Int.random(in: 5 ... 60, using: &random) {
                let before = Self.panesUnder(view, minimum, size: size, scale: scale)
                let roll = Int.random(in: 0 ..< 100, using: &random)
                var op = ""
                var mustUnzoom = false
                switch roll {
                case 0 ..< 30, 90 ..< 100:
                    let axis: SplitLayout.Axis = Bool.random(using: &random) ? .sideBySide : .stacked
                    mustUnzoom = view.split(axis, session: session(), in: size, minimum: minimum, scale: scale)
                    op = "split \(axis)"
                case 30 ..< 40:
                    if let divider = view.frames(in: size, scale: scale).dividers.randomElement(using: &random) {
                        let extent = Double(divider.axis == .sideBySide ? size.width : size.height)
                        view.drag(divider.path, to: Double.random(in: -100 ... extent + 100, using: &random), in: size, minimum: minimum, scale: scale)
                    }
                    op = "drag"
                case 40 ..< 50:
                    let direction = SplitLayout.Direction.allCases.randomElement(using: &random) ?? .left
                    view.moveDivider(direction, by: [10.0, 50, 400].randomElement(using: &random) ?? 10, in: size, minimum: minimum, scale: scale)
                    op = "divider \(direction)"
                case 50 ..< 56:
                    mustUnzoom = view.close(view.focused); op = "close"
                case 56 ..< 58:
                    if let any = view.sessions.randomElement(using: &random) { mustUnzoom = view.close(any) }
                    op = "closeAny"
                case 58 ..< 63:
                    let direction = SplitLayout.Direction.allCases.randomElement(using: &random) ?? .left
                    mustUnzoom = view.moveFocus(direction, in: size, scale: scale); op = "focus \(direction)"
                case 63 ..< 66: view.focusNeighbour(next: Bool.random(using: &random)); op = "neighbour"
                case 66 ..< 70: view.equalize(in: size, minimum: minimum, scale: scale); op = "equalize"
                case 70 ..< 75: view.toggleZoom(); op = "zoom"
                default:
                    if let any = view.sessions.randomElement(using: &random) {
                        mustUnzoom = any != view.focused
                        view.focus(any)
                    }
                    op = "click"
                }
                counts.ops[op.components(separatedBy: " ")[0], default: 0] += 1
                trail.append(op)
                let breaches = SplitsWholenessTests.breaches(view)
                if !breaches.isEmpty, counts.breaches.count < 5 { counts.breaches.append("seq \(sequence) \(trail): \(breaches)") }
                let after = Self.panesUnder(view, minimum, size: size, scale: scale)
                if before.loose.isEmpty, !after.loose.isEmpty, counts.under.count < 5 {
                    counts.under.append("seq \(sequence) size \(size) min \(minimum) scale \(scale) after \(op): \(after.loose) trail \(trail.suffix(8))")
                }
                if before.strict.isEmpty, !after.strict.isEmpty, counts.underStrict.count < 3 {
                    counts.underStrict.append("seq \(sequence) after \(op): \(after.strict)")
                }
                if mustUnzoom, view.zoomed != nil, counts.zoomKept.count < 5 { counts.zoomKept.append("seq \(sequence) after \(op)") }
            }
            let all = view.sessions
            let live = all.filter { _ in Bool.random(using: &random) } + ["mac-stray-\(sequence)", "app-\(sequence)"]
            let restored = SplitView.restore([view.kept], live: live.shuffled(using: &random))
            let got = restored.flatMap(\.sessions)
            let wanted = Set(live.filter { all.contains($0) })
            if Set(got) != wanted || got.count != wanted.count || !restored.flatMap(SplitsWholenessTests.breaches).isEmpty, counts.restoreWrong.count < 5 {
                counts.restoreWrong.append("seq \(sequence): got \(got.sorted()) wanted \(wanted.sorted()) \(restored.flatMap(SplitsWholenessTests.breaches))")
            }
        }
        return counts
    }

    /// The generator runs in four shards, each on a thread of its own, so it holds none of the threads every other test shares
    /// while it computes.
    @Test(arguments: 0 ..< 4) func reviewersGenerator(shard: Int) async throws {
        let counts = try await onThread { Self.generate(shard: shard) }
        print("SplitsReviewPropertyTests shard \(shard) ran \(counts.sequences) of 5000 seeded")
        #expect(counts.sequences == 5000)
        #expect(counts.breaches.isEmpty, "\(counts.breaches)")
        #expect(counts.under.isEmpty, "\(counts.under)")
        #expect(counts.underStrict.isEmpty, "\(counts.underStrict)")
        #expect(counts.zoomKept.isEmpty, "\(counts.zoomKept)")
        #expect(counts.restoreWrong.isEmpty, "\(counts.restoreWrong)")
        #expect(["split", "drag", "divider", "close", "focus", "zoom", "click"].allSatisfy { counts.ops[$0, default: 0] > 2500 }, "\(counts.ops)")
    }

    /// A drag of an outer divider shrinks a nested split on the same axis proportionally, so its smaller side would go under the
    /// minimum unless the outer clamp counts both nested minimums.
    @Test func outerDragSqueezesANestedSplitUnderTheMinimum() throws {
        var view = SplitView("mac-a")
        let size = Size(width: 1001, height: 601), least = Size(width: 110, height: 70)
        let b = view.split(.sideBySide, session: "mac-b", in: size, minimum: least, scale: 1)
        try #require(b)
        let c = view.split(.sideBySide, session: "mac-c", in: size, minimum: least, scale: 1)
        try #require(c)
        view.drag([.second], to: 2000, in: size, minimum: least, scale: 1)
        view.drag([], to: 2000, in: size, minimum: least, scale: 1)
        let frames = view.frames(in: size, scale: 1).panes
        #expect((frames["mac-c"]?.width ?? 0) >= least.width, "the nested second pane is \(frames["mac-c"]?.width ?? 0) pt wide, under \(least.width)")
    }

    @Test func equalizeOnNestedMixedAxes() throws {
        var view = SplitView("mac-a")
        let size = Size(width: 1202, height: 801), least = Size(width: 10, height: 10)
        for (axis, session) in [(SplitLayout.Axis.sideBySide, "mac-b"), (.stacked, "mac-c"), (.sideBySide, "mac-d")] {
            let made = view.split(axis, session: session, in: size, minimum: least, scale: 1)
            try #require(made)
        }
        view.drag([], to: 100, in: size, minimum: least, scale: 1)
        view.equalize(in: size, minimum: least, scale: 1)
        let frames = view.frames(in: size, scale: 1).panes
        let said = "\(view.sessions.map { frames[$0].map { "\($0)" } ?? "-" })"
        #expect(frames["mac-a"]?.width == 400, "a pane beside a row of two takes a third: \(said)")
        #expect(frames.values.allSatisfy { $0.width >= least.width && $0.height >= least.height }, "\(said)")
    }

    @Test func zeroMinimumLetsNoDragMakeARatioOfZero() throws {
        var view = SplitView("mac-a")
        let size = Size(width: 1001, height: 601)
        let made = view.split(.sideBySide, session: "mac-b", in: size, minimum: .zero, scale: 1)
        try #require(made)
        view.drag([], to: -50, in: size, minimum: .zero, scale: 1)
        let ratio = try SplitsTests.ratio(view)
        #expect(ratio > 0 && ratio < 1, "ratio \(ratio)")
    }
}

/// The reviewer's second-look probes, taken in as assertions.
@Suite struct SplitsReview2Probes {
    static let least = Size(width: 110, height: 70)

    static func widths(_ view: SplitView, _ size: Size) -> [Double] {
        view.sessions.compactMap { view.frames(in: size, scale: 1).panes[$0].map { Double($0.width) } }
    }

    static func view(_ size: Size, _ splits: [(SplitLayout.Axis, String)]) throws -> SplitView {
        var view = SplitView("mac-a")
        for (axis, session) in splits {
            let made = view.split(axis, session: session, in: size, minimum: least, scale: 1)
            try #require(made)
        }
        return view
    }

    @Test(arguments: [Size(width: 420, height: 572), Size(width: 1001, height: 601), Size(width: 1792, height: 1080), Size(width: 2500, height: 1372)])
    func theSqueezeAtEachSize(_ size: Size) {
        var view = SplitView("mac-a")
        view.split(.sideBySide, session: "mac-b", in: size, minimum: Self.least, scale: 1)
        view.split(.sideBySide, session: "mac-c", in: size, minimum: Self.least, scale: 1)
        view.drag([.second], to: 5000, in: size, minimum: Self.least, scale: 1)
        view.drag([], to: 5000, in: size, minimum: Self.least, scale: 1)
        view.drag([], to: -5000, in: size, minimum: Self.least, scale: 1)
        let widths = Self.widths(view, size)
        #expect(widths.allSatisfy { $0 >= Self.least.width }, "\(widths)")
    }

    /// A view made at 2560 pt with a narrow pane, the window then halved: a drag or a key gives the narrow pane its room back, and
    /// none takes more from it.
    @Test func aShrunkWindowStillLetsAMoveGrowTheNarrowPane() throws {
        let big = Size(width: 2560, height: 1400), half = Size(width: 1220, height: 1400)
        var view = try Self.view(big, [(.sideBySide, "mac-b")])
        view.drag([], to: 2400, in: big, minimum: Self.least, scale: 1)
        let moved = view.drag([], to: 900, in: half, minimum: Self.least, scale: 1)
        let keyed = view.moveDivider(.left, by: 10, in: half, minimum: Self.least, scale: 1)
        #expect(moved, "a drag that only grows the pane under the minimum is refused")
        #expect(keyed, "a key that only grows the pane under the minimum is refused")
        var under = try Self.view(big, [(.sideBySide, "mac-b")])
        under.drag([], to: 2400, in: big, minimum: Self.least, scale: 1)
        let squeezed = under.layout
        let narrowed = under.drag([], to: 1180, in: half, minimum: Self.least, scale: 1)
        let keyedNarrower = under.moveDivider(.right, by: 10, in: half, minimum: Self.least, scale: 1)
        #expect(!narrowed && !keyedNarrower, "a drag or a key narrowed the pane already under the minimum")
        #expect(under.layout == squeezed)
        let grown = under.moveDivider(.left, by: 10, in: half, minimum: Self.least, scale: 1)
        #expect(grown, "a key that grows the pane under the minimum, though not to it, is refused")
        #expect(Self.widths(under, half) == [1133, 86])
        let long = under.drag([], to: 50, in: half, minimum: Self.least, scale: 1)
        #expect(long, "a long drag stops where the other pane reaches the minimum")
        #expect(Self.widths(under, half) == [110, 1109])
    }

    /// A stored ratio from a large window restored into the least window.
    @Test func aStoredNarrowRatioRestoredIntoTheLeastWindow() throws {
        let small = Size(width: 420, height: 572)
        for ratio in [0.04, 1e-4, 1e-7] {
            let node = SplitLayout.Node.split(axis: .sideBySide, ratio: ratio,
                first: .pane(session: "mac-a"), second: .split(axis: .sideBySide, ratio: 0.5,
                    first: .pane(session: "mac-b"), second: .split(axis: .sideBySide, ratio: 0.5,
                        first: .pane(session: "mac-c"), second: .pane(session: "mac-d"))))
            let kept = SplitView.Kept(focused: "mac-a", layout: node)
            var view = try #require(SplitView.restore([kept], live: ["mac-a", "mac-b", "mac-c", "mac-d"]).first)
            view.fit(in: small, minimum: Self.least, scale: 1)
            #expect(Self.widths(view, small).allSatisfy { $0 >= SplitLayout.dividerHitWidth }, "a pane laid out with no room to see or grab at \(ratio)")
        }
    }

    @Test func equalizeOnMixedAxesWhereEqualDoesNotFit() throws {
        let size = Size(width: 460, height: 400)
        var view = try Self.view(size, [(.sideBySide, "mac-b"), (.stacked, "mac-c"), (.sideBySide, "mac-d")])
        view.equalize(in: size, minimum: Self.least, scale: 1)
        #expect(view.frames(in: size, scale: 1).panes.values.allSatisfy { $0.width >= Self.least.width && $0.height >= Self.least.height })
    }
}
