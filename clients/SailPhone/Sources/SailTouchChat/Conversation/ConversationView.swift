import SailDesign
import SailSession
import SailTouchLook
import SwiftUI

/// A thread's conversation: its lines, oldest first, in a lazily laid out scroll view that opens at the newest, follows new lines
/// and the agent's words as they arrive while the person is at the bottom, and lets go once they scroll up (a button then jumps
/// to the latest, saying how many lines came). Reaching the top asks for older lines, and the place the person was reading stays.
/// On a routine's desk, the quiet checks since its newest loud run stand after the lines, one calm line that is no line of its own:
/// it changing neither counts as one arrived nor moves the person, but stays in view while they are at the bottom.
///
/// A `List` and not a `LazyVStack`: both draw only the rows on screen, but a `LazyVStack` that opens at its end had realised every
/// row to find it. Measured in the simulator with 5,000 lines of every kind, the first row drew after about 0.9 s and the app held
/// 780 MB; the `List` (a collection view, which keeps the rows' heights apart from their views) drew after 0.1 s at 200 MB.
public struct ConversationView: View {
    private let lines: [ThreadLine]
    private let quiet: String?
    private let speaking: @MainActor () -> ThreadLine?
    private let working: String?
    private let older: Bool
    private let olderFailed: String?
    private let loadOlder: () -> Void
    private let actions: ChatActions
    private let opening: Opening
    private let atEnd: (Bool) -> Void

    @State private var pin: ScrollPin
    @State private var phase = ScrollPhase.idle
    @State private var load = OlderLoad()
    @State private var opened = false
    /// The conversation, laid out, was taken to its end and shows once that scroll is made.
    @State private var taken = false
    /// Where the steps' rows and the view stand, for the scroll an opened fold asks (``StepsReveal``).
    @State private var places = StepsPlaces()
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Where a conversation opens.
    public enum Opening: Sendable {
        /// At its newest line, as a thread opens.
        case latest
        /// At its first, for a screenshot or a test.
        case first
    }

    /// `atEnd` is told whether the newest line is in sight: true once the conversation is open and at its end, false once the person scrolls up.
    /// `quiet` is a desk's quiet checks since its newest loud run, in words, said after the lines.
    /// `speaking` reads the agent's open turn so far, apart from `lines` because its words change every frame: it is called only by the
    /// row that shows it and by what keeps it in view, never in this view's body, so a word draws that row and nothing over it. What it
    /// reads must be observable (`@Observable`, `@State`), or the words are not drawn as they change. `working` is the name of an agent
    /// whose turn is open with nothing said yet; `older` says there are lines before the first, which `loadOlder` reads, and
    /// `olderFailed` why the last of those reads did not come, said at the top with Try again.
    public init(
        lines: [ThreadLine], quiet: String? = nil, speaking: @escaping @MainActor () -> ThreadLine? = { nil }, working: String? = nil, older: Bool = false, olderFailed: String? = nil, loadOlder: @escaping () -> Void = {},
        actions: ChatActions = ChatActions(), opening: Opening = .latest, atEnd: @escaping (Bool) -> Void = { _ in }
    ) {
        self.atEnd = atEnd
        self.lines = lines
        self.quiet = quiet
        self.speaking = speaking
        self.working = working
        self.older = older
        self.olderFailed = olderFailed
        self.loadOlder = loadOlder
        self.actions = actions
        self.opening = opening
        _pin = State(initialValue: ScrollPin(following: opening == .latest))
    }

    public var body: some View {
        ScrollViewReader { proxy in
            let _ = ChatCounters.conversation()
            list(proxy)
        }
    }

    private func list(_ proxy: ScrollViewProxy) -> some View {
        List {
            if older {
                OlderRow(failed: olderFailed, retry: retryOlder)
                    .onAppear(perform: askForOlder)
                    .id(opened)
                    .rowStyle(top: 0)
            }
            ForEach(lines, id: \.key) { line in
                row(line)
            }
            if let quiet {
                QuietChecksLine(quiet)
                    .rowStyle(top: ConversationMeasure.gap)
                    .id(Tail.quiet)
            }
            SpeakingRow(speaking: speaking, working: working, row: row)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
        .contentMargins(.bottom, Look.Space.m, for: .scrollContent)
        .opacity(opened ? 1 : 0)
        .arrives(on: opened)
        .onScrollGeometryChange(for: Standing.self) { geometry in
            Standing(
                room: geometry.containerSize.height, content: geometry.contentSize.height,
                distance: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.contentOffset.y - geometry.containerSize.height
            )
        } action: { _, standing in
            stand(standing, proxy)
        }
        .scrollDismissesKeyboard(.interactively)
        .onScrollPhaseChange { _, new in
            phase = new
            if new == .interacting {
                places.opening.personActed()
                places.ask.scrolledByPerson()
                places.settling?.cancel()
            }
        }
        .onScrollGeometryChange(for: Double.self) { geometry in
            geometry.contentSize.height + geometry.contentInsets.bottom - geometry.contentOffset.y - geometry.containerSize.height
        } action: { _, distance in
            // Taken to its end against guessed heights, it is taken there again as its rows take their own, before it shows too.
            if opened || taken, places.opening.repins(following: pin.following, distance: distance, idle: phase == .idle) { scrollToEnd(proxy) }
            // Before it has been taken to where it opens, what it measures is a guess.
            guard opened else { return }
            pin.moved(distance: distance, byPerson: phase == .interacting || phase == .decelerating || phase == .tracking)
        }
        .onScrollGeometryChange(for: Double.self) { $0.containerSize.height } action: { _, _ in
            if pin.following { scrollToEnd(proxy) }
        }
        // Whether the newest line is in sight (the conversation follows it): what marking the thread read waits on.
        .onChange(of: pin.following && opened, initial: true) { _, inSight in atEnd(inSight) }
        .onChange(of: lines.last?.key) { old, _ in follow(arrivedAfter: old, proxy) }
        // Outside the list, whose rows off screen hear of nothing: the words are followed even before their row is drawn.
        .background(SpeakingFollower(speaking: speaking) { follow(proxy) })
        .onChange(of: quiet) { _, _ in follow(proxy) }
        .onChange(of: lines.first?.key) { old, new in keepPlace(from: old, to: new, proxy) }
        .onChange(of: readyFold) { _, key in
            if let key { reveal(key, proxy) }
        }
        .onScrollGeometryChange(for: StepsView.self) { geometry in
            StepsView(height: geometry.containerSize.height, top: geometry.contentInsets.top, bottom: geometry.contentInsets.bottom)
        } action: { _, view in
            places.height = view.height
            places.insetTop = view.top
            places.insetBottom = view.bottom
        }
        .onGeometryChange(for: Double.self) { proxy in Double(proxy.frame(in: .global).minY) } action: { top in places.top = top }
        .overlay(alignment: .bottomTrailing) {
            if !pin.following {
                JumpButton(behind: pin.behind) {
                    pin.jumped()
                    TouchMotion.settled(reduced: reduceMotion) { scrollToEnd(proxy) }
                }
                .padding(Look.Space.l)
                .arrives()
            }
        }
        .fades(on: pin.following)
        .background(Color(look.ground))
    }

    /// A list does not open at its end by itself: unseen until it is laid out, it is taken to where it opens and shown as that
    /// scroll has been made (``FirstStand``); a landing short of its end is put right as its rows take their heights
    /// (``OpeningPin``). Each measure of its scroll until then asks what is next; nothing waits on a clock.
    private func stand(_ standing: Standing, _ proxy: ScrollViewProxy) {
        guard !opened, !taken else { return }
        let rows = older || !lines.isEmpty || quiet != nil || working != nil || speaking() != nil
        switch FirstStand.next(room: standing.room, content: standing.content, rows: rows, latest: opening == .latest) {
        case .wait: break
        case .toEnd:
            taken = true
            var scroll = Transaction()
            scroll.addAnimationCompletion { opened = true }
            withTransaction(scroll) { scrollToEnd(proxy) }
        case .show: opened = true
        }
    }

    private func row(_ line: ThreadLine) -> some View {
        let view = ThreadLineView(line, actions: Self.folds(line) ? asking(actions, line) : actions)
        return VStack(alignment: .leading, spacing: 0) {
            if let day = line.day, !view.saysDay {
                DateSeparator(ThreadWords.day(day, now: .now, calendar: .current))
                    .padding(.bottom, Look.Space.l)
            }
            view.equatable()
        }
        .modifier(FoldPlace(key: line.key, folds: Self.folds(line), places: places))
        .rowStyle(top: line.day == nil ? view.above : ConversationMeasure.gap)
        .id(line.key)
    }

    /// Whether `line` is an agent's folded steps, whose place the reveal reads.
    private static func folds(_ line: ThreadLine) -> Bool {
        if case .message(.steps) = line.facts { true } else { false }
    }

    /// `actions` with the fold's tap noted first (``StepsRevealAsk``), so only the person's own opening of it brings it into view.
    private func asking(_ actions: ChatActions, _ line: ThreadLine) -> ChatActions {
        var asking = actions
        let open: Bool = if case let .message(.steps(steps)) = line.facts { steps.open } else { false }
        let places = places, toggle = actions.toggleSteps
        asking.toggleSteps = { key in
            places.opening.personActed()
            places.ask.tapped(key, wasOpen: open)
            if open { places.settling?.cancel() }
            toggle(key)
        }
        return asking
    }

    /// The fold the person asked to see, once its steps are read; nil while none is asked or it is not ready. Looked for only while
    /// one is asked.
    private var readyFold: ThreadLine.Key? {
        guard let key = places.ask.pending, let line = lines.last(where: { $0.key == key }) else { return nil }
        return places.ask.ready(line) ? key : nil
    }

    /// The fold of `key` is open and read: once its height has settled (two frames alike), the conversation scrolls so it is in view,
    /// unless it is already; eased, and at once under Reduce Motion. Let go if the person scrolls or closes it meanwhile.
    private func reveal(_ key: ThreadLine.Key, _ proxy: ScrollViewProxy) {
        places.settling?.cancel()
        places.settling = Task { @MainActor [places, reduceMotion] in
            var last: ClosedRange<Double>?
            for _ in 0 ..< 60 {
                try? await Task.sleep(for: .seconds(Look.Timing.frame))
                guard !Task.isCancelled, places.ask.pending == key else { return }
                let now = places.folds[key]
                if let now, now == last { break }
                last = now
            }
            places.ask.revealed()
            guard let fold = places.folds[key], let view = places.visible, let anchor = StepsReveal.anchor(fold: fold, visible: view) else { return }
            TouchMotion.moved(Look.Timing.panel, reduced: reduceMotion) { proxy.scrollTo(key, anchor: anchor) }
        }
    }

    /// Lines arrived after the line `old`, which was the last: follows them, or counts them for the jump button.
    private func follow(arrivedAfter old: ThreadLine.Key?, _ proxy: ScrollViewProxy) {
        pin.arrived(Arrival.count(afterLast: old, in: lines.map(\.key)))
        guard pin.following else { return }
        TouchMotion.settled(reduced: reduceMotion) { scrollToEnd(proxy) }
    }

    /// The agent's words grew: they stay in view while the person is at the bottom.
    private func follow(_ proxy: ScrollViewProxy) {
        guard pin.following else { return }
        scrollToEnd(proxy)
    }

    /// To the newest line's foot, or the quiet checks' under it: by its id, which a list finds however many rows are above it (an
    /// edge it only estimates).
    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        if let key = speaking()?.key {
            proxy.scrollTo(key, anchor: .bottom)
        } else if quiet != nil {
            proxy.scrollTo(Tail.quiet, anchor: .bottom)
        } else if let key = lines.last?.key {
            proxy.scrollTo(key, anchor: .bottom)
        }
    }

    private func askForOlder() {
        // Not before the conversation has been taken to its end: its first rows are laid out first, and the top is in view then.
        guard load.ask(opened: opened) else { return }
        loadOlder()
    }

    private func retryOlder() {
        load.retry()
        askForOlder()
    }

    /// Lines came in before the first one that was there: keeps the first one where it stood, so the words being read do not move.
    private func keepPlace(from old: ThreadLine.Key?, to new: ThreadLine.Key?, _ proxy: ScrollViewProxy) {
        load.answered()
        guard let old = OlderAnchor.keep(first: old, in: lines.map(\.key)) else { return }
        proxy.scrollTo(old, anchor: .top)
    }
}

/// Where the conversation's scroll stands while it is not yet shown: its room, its rows' height, and how far its foot is above
/// their end.
private struct Standing: Equatable {
    let room: Double
    let content: Double
    let distance: Double
}

/// What the conversation's view shows of its scroll, for the reveal: its height and the insets at its top and its foot.
private struct StepsView: Equatable {
    let height: Double
    let top: Double
    let bottom: Double
}

/// Keeps where a row of folded steps stands on screen, out of what the view observes.
private struct FoldPlace: ViewModifier {
    let key: ThreadLine.Key
    let folds: Bool
    let places: StepsPlaces

    func body(content: Content) -> some View {
        if folds {
            content.onGeometryChange(for: ClosedRange<Double>.self) { proxy in
                let frame = proxy.frame(in: .global)
                return Double(frame.minY) ... Double(max(frame.maxY, frame.minY))
            } action: { place in places.folds[key] = place }
        } else {
            content
        }
    }
}

/// The rows after the lines that are none of them, by their ids.
private enum Tail: Hashable {
    case quiet
}

/// The button that jumps to the newest line, with how many came while the person was reading above.
private struct JumpButton: View {
    let behind: Int
    let action: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            HStack(spacing: Look.Space.xs) {
                Image(systemName: "arrow.down")
                    .sailSymbol(.m, weight: .semibold)
                if behind > 0 {
                    Text("\(behind)")
                        .sailText(.small.weighted(.semibold))
                        .monospacedDigit()
                }
            }
            .foregroundStyle(Color(look.text))
            .padding(.horizontal, Look.Space.m)
            .frame(minWidth: Look.Size.bar, minHeight: Look.Size.bar)
            .background(Color(look.surfacePop), in: Capsule())
            .overlay(Capsule().stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
            .sailDepth(.raised)
        }
        .buttonStyle(.dim)
        .accessibilityLabel(behind > 0 ? "Jump to latest, \(behind) new" : "Jump to latest")
        .accessibilityIdentifier("jump-to-latest")
    }
}

/// An agent's turn is open and it has said nothing yet: its mark and a breathing cursor.
struct WorkingRow: View {
    let name: String

    var body: some View {
        HStack(spacing: MessageRowMeasure.avatarGap) {
            AgentMark(name: name)
            WorkingCursor()
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) is working")
    }
}

extension View {
    /// A conversation's row in a list: no separator, no ground, the conversation's own margins and the gap `top` over it.
    func rowStyle(top: Double) -> some View {
        listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: top, leading: Look.Space.l, bottom: 0, trailing: Look.Space.l))
    }
}

/// The top of a conversation with older lines to read: two messages' skeleton while they are asked for, standing still, and where
/// the read failed its reason and Try again, which asks once more.
private struct OlderRow: View {
    /// The shape that stands for the older lines on their way.
    static let reading: [SkeletonRow] = [.message(lines: 1), .message(lines: 2)]
    static let said = "Reading older messages"

    let failed: String?
    let retry: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        if let failed {
            VStack(spacing: Look.Space.xs) {
                Text(failed)
                    .sailText(.small)
                    .foregroundStyle(Color(look.error))
                    .multilineTextAlignment(.center)
                Button("Try again", action: retry)
                    .buttonStyle(.dim)
                    .sailText(.label.weighted(.semibold))
                    .foregroundStyle(Color(look.text))
                    .frame(minHeight: Look.Size.bar)
                    .accessibilityIdentifier("older-try-again")
            }
            .frame(maxWidth: .infinity)
        } else {
            TouchSkeletonRows(Self.reading)
                .padding(.top, ConversationMeasure.gap)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Self.said)
        }
    }
}
