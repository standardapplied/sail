import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// A thread's computer (``ComputerPageModel``), pushed over the thread, on the grouped cards' ground (owner, 27 Dec): one card of where
/// it stands in a word ("Running", no dot) and, beside it, since when and from which environment, with its acts under them as equal
/// outlined buttons (Terminal and Stop while it runs, one Start while it does not), each busy in place while what it sent is on its way;
/// then one card of what is in it (its files, its open terminals) and its restore points; and a quiet line of what it is. Delete computer
/// is in the bar's More, offered only while the computer is stopped; it shows what would be lost before anything is deleted. Its owner
/// alone is offered anything; anyone else reads where it stands and whose it is. It draws at once from the store and follows the
/// stream (`computer.changed`), never a clock but the one that says how long it has stood so. Its restore points are offered to its
/// owner where the server keeps them (not on a person's own Mac, as the computer says of itself), and read again as the stream tells
/// them changed (`checkpoints.changed`).
struct ComputerScreen: View {
    private static let kinds: SessionStore.Changed = [.thread, .threads, .children, .computers, .me, .people, .connection]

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
        .background(Color(look.panel).ignoresSafeArea())
        .pageHead(ComputerPageWords.title, thread: held.map { ThreadWords.title($0.title) })
        .toolbar {
            if let model, Self.deletable(model) {
                ToolbarItem(placement: .topBarTrailing) { DeleteMore(busy: model.foot?.press.busy == true) { deleting = true } }
            }
        }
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
        .onAppear { kept.watch(session) }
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
        let kept = offersKept ? points : nil
        if !model.inIt.isEmpty || kept.map(KeptRow.drawn) == true {
            TouchCardGroup {
                ForEach(model.inIt, id: \.kind) { row in
                    Button { open(row.kind) } label: {
                        TouchCardRow(row.title, value: row.count, opens: true) { TouchCardGlyph(row.kind == .files ? .folder : .terminals) }
                    }
                    .buttonStyle(TouchCardPress())
                    .accessibilityIdentifier("computer-\(row.kind == .files ? "files" : "terminals")")
                }
                if let kept, KeptRow.drawn(kept) {
                    KeptRow(visit: kept) { shell?.push(.kept(thread: thread)) }
                }
            }
            .padding(.horizontal, TouchCard.side)
            .padding(.top, Look.Space.xl)
        }
        if let kept, case let .unkept(words) = kept.list { PageLine(words: words).accessibilityIdentifier("computer-kept-unkept") }
        if Self.belongs(model.stand) { PageLine(words: ComputerPageWords.belongs).accessibilityIdentifier("computer-belongs") }
    }

    /// Whether More offers Delete computer: to its owner, while there is a computer. A running one is asked to stop first, in the
    /// delete's own sheet (``DeleteComputerSheet``).
    static func deletable(_ model: ComputerPageModel) -> Bool {
        guard model.owner else { return false }
        switch model.stand {
        case .running, .stopping, .stopped, .deleting: return true
        case .none, .starting, .failed, .deleted: return false
        }
    }

    /// Whether the page says what the computer is at its foot: while there is one.
    private static func belongs(_ stand: ComputerPageModel.Stand) -> Bool {
        switch stand {
        case .starting, .running, .stopping, .stopped, .failed: true
        case .none, .deleting, .deleted: false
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

/// Restore points: one row of the computer's card opening the thread's restore points, saying under it that one is saved before each
/// agent turn and how long ago the newest was; the age's shape held while they are read. Drawn only where the points are read or being
/// read: where the server keeps none of this computer its words stand under the card, and nothing where the read failed.
private struct KeptRow: View {
    let visit: ThreadCheckpointsVisit
    let open: () -> Void

    /// Whether the row is drawn for `visit`.
    static func drawn(_ visit: ThreadCheckpointsVisit) -> Bool {
        switch visit.list {
        case .reading, .listed: true
        case .failed, .unkept: false
        }
    }

    var body: some View {
        switch visit.list {
        case .reading:
            row(detail: CheckpointWords.savedBefore + " · " + Ago.said(40 * 60), reading: true)
        case let .listed(points):
            let newest = points.max { $0.createdAt < $1.createdAt }.map { (point: Checkpoint) -> CheckpointRow in CheckpointRow(point, now: Date(), timeZone: .current) }
            row(detail: newest.map { CheckpointWords.savedBefore + " · " + $0.when } ?? CheckpointWords.empty, reading: false)
        case .failed, .unkept:
            EmptyView()
        }
    }

    private func row(detail: String, reading: Bool) -> some View {
        Button(action: open) {
            TouchCardRow(CheckpointWords.row, detail: detail, opens: true) { TouchCardGlyph(.routine) }
                .redacted(reason: reading ? .placeholder : [])
        }
        .buttonStyle(TouchCardPress())
        .accessibilityIdentifier("computer-kept")
    }
}

/// Where the computer stands: its state in a word, and beside it how long and from which environment (under it where they do not fit
/// beside); its acts under them, equal outlined buttons each with its glyph, busy in place while what it sent is on its way. A card of
/// the grouped ground, no dot.
private struct StateCard: View {
    let model: ComputerPageModel
    let opening: Bool
    let act: (ComputerPageModel.Act) -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.l) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Look.Space.m) { title; detail }
                VStack(alignment: .leading, spacing: Look.Space.xs) { title; detail }
            }
            if !presses.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Look.Space.m) { buttons }
                    VStack(spacing: Look.Space.s) { buttons }
                }
            }
        }
        .padding(PageMeasure.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(look.surface), in: TouchCard.shape)
        .overlay { TouchCard.shape.strokeBorder(Color(look.separator), lineWidth: Look.hairline) }
        .padding(.horizontal, TouchCard.side)
        .padding(.top, Look.Space.s)
        .accessibilityElement(children: .contain)
    }

    private var title: some View {
        Text(model.title)
            .sailText(.panelTitle)
            .foregroundStyle(Color(look.text))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("computer-state")
    }

    @ViewBuilder private var detail: some View {
        if let detail = model.detail {
            Text(detail)
                .sailText(.small)
                .monospacedDigit()
                .foregroundStyle(Color(look.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("computer-detail")
        }
    }

    /// The card's acts in the order they stand: Terminal before Stop.
    private var presses: [ComputerPageModel.Press] {
        [model.primary, model.secondary].compactMap(\.self)
    }

    private var buttons: some View {
        ForEach(presses, id: \.act) { press in button(press) }
    }

    private func button(_ press: ComputerPageModel.Press) -> some View {
        let busy = press.busy || (press.act == .openTerminal && opening)
        return Button { act(press.act) } label: {
            Group {
                if busy {
                    BusyLabel(press.words, busy: true, saying: press.busyWords)
                } else {
                    HStack(spacing: Look.Space.s) {
                        if let glyph = Self.glyph(press.act) { Image(systemName: glyph.rawValue).sailSymbol(.l, weight: .medium) }
                        Text(press.words).lineLimit(1)
                    }
                }
            }
            .sailText(.labelStrong)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
        .disabled(!press.enabled || busy)
        .accessibilityIdentifier("computer-\(Self.id(press.act))")
    }

    /// The glyph an act's button leads with, as the page's drawing has it: Terminal and Stop; none for Start.
    static func glyph(_ act: ComputerPageModel.Act) -> Symbol? {
        switch act {
        case .openTerminal: .terminals
        case .stop: .stop
        case .start, .delete: nil
        }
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

/// The bar's More: Delete computer, which asks first in its sheet (stopped, showing what would be lost; running, asking to stop it
/// first); busy in place while its delete is on its way.
private struct DeleteMore: View {
    let busy: Bool
    let press: () -> Void

    var body: some View {
        Menu {
            Button(ComputerWords.delete, systemImage: Symbol.trash.rawValue, role: .destructive, action: press)
                .accessibilityIdentifier("computer-delete")
        } label: {
            if busy { ProgressView().controlSize(.small) } else { BarSymbol.more.image }
        }
        .disabled(busy)
        .tip(ThreadWords.more)
        .accessibilityLabel(busy ? ComputerPageWords.deleting : ThreadWords.more)
        .accessibilityIdentifier("computer-more")
    }
}
