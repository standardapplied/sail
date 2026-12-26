import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// A thread's computer (``ComputerPageModel``), pushed over the thread: one calm card of where it stands and since when, its one primary
/// in ink (Open terminal while it runs, Start while it does not) and at most one quiet act beside it; what is in it while it runs (its
/// files, its terminals); and, quiet at the foot, Delete computer, which shows what would be lost before anything is deleted. Its owner
/// alone is offered anything; anyone else reads where it stands and whose it is. It draws at once from the store and follows the
/// stream (`computer.changed`), never a clock but the one that says how long it has stood so. Its kept points are offered to its owner
/// where the server keeps them (not on a person's own Mac, as the computer says of itself), and read again as the stream tells them
/// changed (`checkpoints.changed`).
struct ComputerScreen: View {
    private static let kinds: SessionStore.Changed = [.thread, .threads, .children, .computers, .me, .people, .connection, .checkpoints]

    let session: PhoneSession
    let thread: String
    let terminals: ComputerTerminals
    let kept: KeptHub
    @State private var deleting: Bool
    /// A delete asked from this page came back with the computer gone: the page says it was deleted, not that there never was one.
    @State private var deleted = false
    @State private var asked = false
    /// A launch asks Stop pressed as the computer is first seen running.
    @State private var stops: Bool
    @State private var now = Date()
    /// The thread's kept points, taken from the hub once the page offers them (its owner's, a computer that keeps points).
    @State private var points: ThreadCheckpointsVisit?
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.threadIsOnTop) private var onTop

    init(session: PhoneSession, thread: String, terminals: ComputerTerminals, kept: KeptHub, deleting: Bool = false, stops: Bool = false) {
        self.session = session
        self.thread = thread
        self.terminals = terminals
        self.kept = kept
        _deleting = State(initialValue: deleting)
        _stops = State(initialValue: stops)
    }

    var body: some View {
        let _ = session.watch(Self.kinds)
        let store = session.store
        let held = store.held(thread: thread)
        let model: ComputerPageModel? = held.map { (thread: ChannelThread) -> ComputerPageModel in page(of: thread, in: store) }
        let keepsPoints = held?.computer.keepsPoints ?? false
        let offers = model.map { (shown: ComputerPageModel) -> Bool in Self.offersKept(shown, keepsPoints: keepsPoints) } ?? false
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let model {
                    shown(model, offersKept: offers)
                } else {
                    TouchLoader([.page(glyph: false), .page(glyph: true)], waitsOn: "Waiting for the server", said: "Reading this thread’s computer")
                        .padding(.horizontal, Look.Space.xl)
                        .padding(.top, Look.Space.l)
                }
            }
            .padding(.bottom, Look.Space.xxl)
            .easesSteps(on: model?.stand)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            if let foot = model?.foot { DeleteFoot(foot: foot) { deleting = true } }
        }
        .background(Color(look.surface).ignoresSafeArea())
        .pageHead(ComputerPageWords.title, thread: held.map { ThreadWords.title($0.title) })
        .sheet(isPresented: $deleting) {
            DeleteComputerSheet(session: session, thread: thread) { asked = true }
        }
        .onChange(of: held?.computer.state) { _, state in
            if asked, state == .known(.none) { deleted = true }
            if state != .known(.none), state != .known(.stopped) { asked = false }
        }
        .onChange(of: onTop, initial: true) { _, top in
            if top, store.openThread != thread { store.open(thread: thread) }
        }
        .onChange(of: offers, initial: true) { _, offered in
            if offered, points == nil { points = kept.points(thread) }
        }
        .onChange(of: store.checkpointsTold[thread]) { _, count in
            if let count { kept.told(thread, count: count) }
        }
        .onDisappear { kept.leave(thread) }
        .onChange(of: model?.stand == .running && store.writable && store.openThread == thread, initial: true) { _, ready in
            if stops, ready {
                stops = false
                act(.stop)
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Look.Timing.ages))
                now = Date()
            }
        }
        .accessibilityIdentifier("computer-page")
    }

    private func page(of held: ChannelThread, in store: SessionStore) -> ComputerPageModel {
        let end = store.computerEnds[thread]
        let owner = store.members[held.channelID]?.first { $0.id == held.owner }?.name
        return ComputerPageModel(
            thread: held, me: store.me?.person.id, facts: store.computerFacts(of: thread), ending: end?.verb, endOutcome: store.outcome(ofComputerEnd: thread),
            deleted: deleted, ownerName: owner, terminals: terminals.count(thread), now: now
        )
    }

    @ViewBuilder
    private func shown(_ model: ComputerPageModel, offersKept: Bool) -> some View {
        StateCard(model: model, opening: terminals.opening(thread), act: act)
        if let newer = model.newer { PageLine(words: newer) }
        if let refusal = model.refusal { PageLine(words: refusal, error: true).accessibilityIdentifier("computer-refusal") }
        if let ended = model.ended { PageLine(words: ended).accessibilityIdentifier("computer-ended") }
        if model.primary?.act == .openTerminal, let failed = terminals.failure() { PageLine(words: failed, error: true) }
        if let whose = model.whose { PageLine(words: whose).accessibilityIdentifier("computer-whose") }
        if !model.inIt.isEmpty {
            SectionHead(title: ComputerPageWords.inIt)
            ForEach(model.inIt, id: \.kind) { row in
                Button { open(row.kind) } label: {
                    PageRow(symbol: row.kind == .files ? .folder : .terminals, title: row.title) {
                        HStack(spacing: Look.Space.s) {
                            if let count = row.count { RowWord(words: count) }
                            Chevron()
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("computer-\(row.kind == .files ? "files" : "terminals")")
            }
        }
        if offersKept, let points {
            KeptSection(visit: points) { shell?.push(.kept(thread: thread)) }
        }
    }

    /// Whether the page offers the thread's kept points: to its owner, of a computer that keeps them, where the server keeps any
    /// (`keepsPoints`: not on a person's own Mac, ``SailAPI/ChannelThread/Computer/keepsPoints``).
    static func offersKept(_ model: ComputerPageModel, keepsPoints: Bool = true) -> Bool {
        model.owner && keepsPoints && keeps(model.stand)
    }

    /// Whether the computer has points to keep and go back to: one that runs or is stopped.
    private static func keeps(_ stand: ComputerPageModel.Stand) -> Bool {
        switch stand {
        case .running, .stopping, .stopped: true
        case .none, .starting, .failed, .deleting, .deleted: false
        }
    }

    private func act(_ act: ComputerPageModel.Act) {
        let store = session.store
        switch act {
        case .start:
            deleted = false
            store.startComputer(thread: thread)
        case .stop: store.stopComputer(thread: thread)
        case .openTerminal: terminals.open(thread) { [weak shell] id in shell?.push(.terminal(id)) }
        case .delete: deleting = true
        }
    }

    private func open(_ kind: ComputerPageModel.InIt.Kind) {
        switch kind {
        case .files: shell?.push(.threadFiles(thread: thread, folder: nil))
        case .terminals: terminals.list()
        }
    }
}

/// Kept: one row opening the thread's kept points, its newest point's name and age under it; the age's shape held while they are read.
/// Where the server still says it keeps no points of this computer, its words, quiet, with nothing to try again; nothing at all where
/// the read failed otherwise, so no room is held for it.
private struct KeptSection: View {
    let visit: ThreadCheckpointsVisit
    let open: () -> Void

    var body: some View {
        switch visit.list {
        case .failed:
            EmptyView()
        case let .unkept(words):
            SectionHead(title: CheckpointWords.title)
            PageLine(words: words).accessibilityIdentifier("computer-kept-unkept")
        case .reading:
            SectionHead(title: CheckpointWords.title)
            row(detail: CheckpointWords.untitled + " · " + Ago.said(40 * 60), reading: true)
        case let .listed(points):
            SectionHead(title: CheckpointWords.title)
            let newest = points.max { $0.createdAt < $1.createdAt }.map { (point: Checkpoint) -> CheckpointRow in CheckpointRow(point, now: Date(), timeZone: .current) }
            row(detail: newest.map { [$0.title, $0.when].joined(separator: " · ") } ?? CheckpointWords.empty, reading: false)
        }
    }

    private func row(detail: String, reading: Bool) -> some View {
        Button(action: open) {
            PageRow(symbol: .clock, title: CheckpointWords.row, detail: detail) { Chevron() }
                .redacted(reason: reading ? .placeholder : [])
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("computer-kept")
    }
}

/// Where the computer stands: its state's mark and words, how long and from which environment under them, and its acts, the quiet one
/// beside the primary, each busy in place while what it sent is on its way. A box of the page's well, no edge.
private struct StateCard: View {
    let model: ComputerPageModel
    let opening: Bool
    let act: (ComputerPageModel.Act) -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            HStack(spacing: Look.Space.s) {
                StateMark(stand: model.stand)
                Text(model.title)
                    .sailText(.panelTitle)
                    .foregroundStyle(Color(look.text))
                    .accessibilityIdentifier("computer-state")
            }
            if let detail = model.detail {
                Text(detail)
                    .sailText(.small)
                    .monospacedDigit()
                    .foregroundStyle(Color(look.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("computer-detail")
            }
            if model.primary != nil || model.secondary != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Look.Space.s) { presses }
                    VStack(spacing: Look.Space.s) { presses }
                }
                .padding(.top, Look.Space.m)
            }
        }
        .padding(PageMeasure.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
        .padding(.horizontal, PageMeasure.cardInset)
        .padding(.top, Look.Space.s)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var presses: some View {
        if let secondary = model.secondary { button(secondary, kind: .secondary) }
        if let primary = model.primary { button(primary, kind: .primary) }
    }

    private func button(_ press: ComputerPageModel.Press, kind: ButtonKind) -> some View {
        let busy = press.busy || (press.act == .openTerminal && opening)
        return Button { act(press.act) } label: {
            BusyLabel(press.words, busy: busy, saying: press.busyWords).frame(maxWidth: .infinity)
        }
        .buttonStyle(CardButtonStyle(kind: kind, look: look, outlined: kind != .primary))
        .disabled(!press.enabled || busy)
        .accessibilityIdentifier("computer-\(Self.id(press.act))")
    }

    static func id(_ act: ComputerPageModel.Act) -> String {
        switch act {
        case .start: "start"
        case .stop: "stop"
        case .openTerminal: "terminal"
        case .delete: "delete"
        }
    }
}

/// The state's mark before its words: a dot in the ink while it runs, the working ring while it is being started, stopped or deleted,
/// an empty ring while it is stopped or has none, and the error's mark when it could not start. Said to no one: the words say it.
private struct StateMark: View {
    let stand: ComputerPageModel.Stand
    @Environment(\.look) private var look

    var body: some View {
        ZStack {
            switch stand {
            case .running: Circle().fill(Color(look.text)).frame(width: PageMeasure.dot, height: PageMeasure.dot)
            case .starting, .stopping, .deleting: TouchBusyMark(side: ButtonSize.mark)
            case .failed: Image(systemName: Symbol.error.rawValue).sailSymbol(.m, weight: .semibold).foregroundStyle(Color(look.error))
            case .stopped, .none, .deleted:
                Circle().stroke(Color(look.textTertiary), lineWidth: 1.5).frame(width: PageMeasure.dot, height: PageMeasure.dot)
            }
        }
        .frame(width: ButtonSize.mark, height: ButtonSize.mark)
        .accessibilityHidden(true)
    }
}

/// Delete computer, quiet at the foot of the page in the error's ink, with the line under it saying what it does first, or why it
/// cannot be pressed while the computer runs.
private struct DeleteFoot: View {
    let foot: ComputerPageModel.Foot
    let press: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: press) {
                BusyLabel(foot.press.words, busy: foot.press.busy, saying: foot.press.busyWords)
                    .sailText(.label)
                    .foregroundStyle(Color(look.error))
                    .tint(Color(look.error))
                    .frame(minHeight: Look.Size.bar, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!foot.press.enabled || foot.press.busy)
            .opacity(foot.press.enabled || foot.press.busy ? 1 : Look.dim)
            .accessibilityHint(foot.note)
            .accessibilityIdentifier("computer-delete")
            Text(foot.note)
                .sailText(.small)
                .foregroundStyle(Color(look.textTertiary))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.s)
        .padding(.bottom, Look.Space.s)
        .background(Color(look.surface))
    }
}
