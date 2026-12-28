import SailAPI
import SailDesign
import SailPhoneSession
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// A thread's task, from the line under its bar: a sheet as tall as what it holds (``TaskSheetFacts``). Its title, its stage line, a
/// row for each field that holds a value, which opens its picker where the person may change it; the one thing its state is for, its
/// pair beside it and the rare one quiet under them; the rest in More, dropping and taking it off asked first. A write turns its button
/// busy in place; the server's refusal is said under the buttons in its own words, until the person asks again, the task changes, or
/// the sheet is put away. Live: a change told by the stream redraws it, and a thread taken off the board puts it away.
struct TaskSheet: View {
    let session: PhoneSession
    let thread: String
    /// Its first button is pressed as it shows: the launch asked for it.
    var presses = false
    /// The button last pressed, which shows busy while its write is on its way.
    @State private var pressed: TaskOffer?
    /// What takes the task away, asked first: dropping it or taking it off the board.
    @State private var asking: TaskOffer?
    @State private var picking: Picking?
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    private static let kinds: SessionStore.Changed = [.thread, .threads, .board, .me]

    var body: some View {
        let _ = session.watch(Self.kinds)
        let store = session.store
        let held = store.held(thread: thread)
        let me = store.me?.person.id ?? ""
        let said = held.map { TaskSaid.of(store, channel: $0.channelID, me: me, waited: Set($0.task?.waitsFor ?? [])) }
        let facts = held.flatMap { thread in said.flatMap { TaskSheetFacts(thread: thread, me: me, now: Date(), waitedOn: store.waitedOn(thread), blocked: store.blocked(thread), said: $0) } }
        let outcome = store.outcome(ofTask: thread)
        VStack(alignment: .leading, spacing: 0) {
            if let facts { sheet(facts, outcome: outcome) }
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xxl)
        .padding(.bottom, Look.Space.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .easesSteps(on: facts)
        .fittedSheet(first: Look.Size.bar * 6)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .onChange(of: facts == nil) { _, gone in if gone { dismiss() } }
        .onChange(of: facts?.buttons.first?.offer, initial: true) { _, first in
            guard presses, pressed == nil, let first else { return }
            act(first)
        }
        .onChange(of: held?.task) { _, _ in if Self.refusal(outcome) != nil { store.discard(task: thread) } }
        .onDisappear { session.store.discard(task: thread) }
        .sheet(item: $picking) { picked in
            TaskPicker(session: session, thread: thread, edit: picked.edit)
        }
        .takeAwayAsked($asking) { act($0) }
        .accessibilityIdentifier("task-sheet")
    }

    @ViewBuilder
    private func sheet(_ facts: TaskSheetFacts, outcome: CommandOutcome?) -> some View {
        let busy = outcome == .underWay
        HStack(alignment: .firstTextBaseline, spacing: Look.Space.m) {
            Text(facts.title)
                .sailTitle(.heading)
                .foregroundStyle(Color(look.text))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            if !facts.more.isEmpty { more(facts.more, busy: busy) }
        }
        if let stage = facts.stage {
            HStack(spacing: Look.Space.xs) {
                StatusGlyphView(glyph: StatusGlyph(stage))
                Text(facts.stageLine).sailText(.small).foregroundStyle(Color(look.textSecondary))
            }
            .padding(.top, Look.Space.xs)
            .accessibilityElement(children: .combine)
        }
        VStack(spacing: 0) {
            ForEach(facts.rows) { row in
                TaskFieldRow(row: row) { picking = Picking(edit: row.edit) }
                    .disabled(busy)
            }
        }
        .padding(.top, Look.Space.m)
        if !facts.buttons.isEmpty {
            HStack(spacing: Look.Space.s) {
                ForEach(facts.buttons) { action in
                    Button { act(action.offer) } label: {
                        BusyLabel(action.title, busy: busy && pressed == action.offer, saying: action.offer.busy).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(CardButtonStyle(kind: action.weight == .primary ? .primary : .secondary, look: look, outlined: action.weight != .primary))
                    .disabled(busy)
                    .accessibilityIdentifier("task-" + TaskWords.title(action.offer))
                }
            }
            .padding(.top, Look.Space.l)
        }
        ForEach(facts.quiet) { action in
            Button { act(action.offer) } label: {
                BusyLabel(action.title, busy: busy && pressed == action.offer, saying: action.offer.busy)
                    .sailText(.label)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(maxWidth: .infinity, minHeight: Look.Size.bar)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .padding(.top, facts.buttons.isEmpty ? Look.Space.m : Look.Space.xs)
            .accessibilityIdentifier("task-" + TaskWords.title(action.offer))
        }
        if let words = Self.refusal(outcome) {
            Text(words)
                .sailText(.small)
                .foregroundStyle(Color(look.error))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Look.Space.s)
                .frame(maxWidth: .infinity, alignment: facts.buttons.isEmpty ? .leading : .center)
                .accessibilityIdentifier("task-refusal")
        }
    }

    private func more(_ items: [TaskSheetFacts.MoreItem], busy: Bool) -> some View {
        Menu {
            ForEach(items) { item in
                Button(item.title, role: item.confirms ? .destructive : nil) { choose(item) }
            }
        } label: {
            Image(systemName: Symbol.more.rawValue)
                .sailSymbol(.l, weight: .medium)
                .foregroundStyle(Color(look.textSecondary))
                .frame(width: Look.Size.bar, height: Look.Size.bar)
                .contentShape(Rectangle())
        }
        .padding(.vertical, -TaskSheetMeasure.moreReach)
        .disabled(busy)
        .tip(TaskWords.more)
        .accessibilityIdentifier("task-more")
    }

    private func choose(_ item: TaskSheetFacts.MoreItem) {
        switch item {
        case let .offer(offer) where offer.takesAway: asking = offer
        case let .offer(offer): act(offer)
        case let .edit(edit): picking = Picking(edit: edit)
        }
    }

    private func act(_ offer: TaskOffer) {
        pressed = offer
        session.store.act(offer, on: thread)
    }

    /// What the last write's failure says, in the server's words; none while one is on its way or none failed.
    static func refusal(_ outcome: CommandOutcome?) -> String? {
        switch outcome {
        case let .refused(words)?, let .unconfirmed(words)?: words
        default: nil
        }
    }
}

/// A field whose picker is up over the sheet.
private struct Picking: Identifiable {
    let edit: TaskEdit

    var id: String {
        "\(edit)"
    }
}

/// A field of the task as the sheet lists it: its label, the person's mark where it names one, its value, and a chevron where the person
/// may change it, the whole row then a button that opens its picker. A finger's height at the least; at the accessibility sizes the
/// value goes under the label.
private struct TaskFieldRow: View {
    let row: TaskSheetFacts.Row
    let edit: () -> Void
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var labelWidth = TaskSheetMeasure.label

    var body: some View {
        if row.editable {
            Button(action: edit) { content }
                .buttonStyle(.row(.reaching))
                .accessibilityHint("Changes it")
                .accessibilityIdentifier("task-row-" + row.label)
        } else {
            content
        }
    }

    private var content: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: Look.Size.touchLineGap)) : AnyLayout(HStackLayout(spacing: Look.Space.m))
        return HStack(spacing: Look.Space.s) {
            layout {
                Text(row.label)
                    .sailText(.body)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: stacked ? nil : labelWidth, alignment: .leading)
                HStack(spacing: Look.Space.s) {
                    if let mark = row.mark { TaskMark(mark: mark) }
                    Text(row.value)
                        .sailText(.body)
                        .foregroundStyle(Color(look.text))
                        .lineLimit(stacked ? 3 : 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if row.editable {
                Image(systemName: Symbol.chevronTrailing.rawValue)
                    .sailSymbol(TouchCard.chevron, weight: .semibold)
                    .foregroundStyle(Color(look.textTertiary))
            }
        }
        .padding(.vertical, stacked ? Look.Space.s : 0)
        .frame(minHeight: Look.Size.bar)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The task sheet's own measure: the room its rows' labels stand in, so their values line up.
enum TaskSheetMeasure {
    static let label = 104.0
    /// How far More's target reaches over and under the title's line.
    static let moreReach = Look.Space.m
}

extension TaskSaid {
    /// How `store` says the people and threads of a task in `channel` to `me`: its members name them; a thread of `waited` (what the
    /// task waits for; none for the thread's line, which names no thread) is called by its card on the board, or its row in the
    /// channel's list, where either is held.
    @MainActor
    static func of(_ store: SessionStore, channel: String, me: String, waited: Set<String> = []) -> TaskSaid {
        let cards = waited.isEmpty ? [] : store.board.map { $0.scope == .channel(channel) ? $0.cards : [] } ?? []
        return BoardScreen.said(store, channel, cards, me: me, waited: waited)
    }
}

extension View {
    /// Asks before what takes a task away (`asking`: dropping it or taking it off the board), and on yes sends it (`act`).
    func takeAwayAsked(_ asking: Binding<TaskOffer?>, act: @escaping (TaskOffer) -> Void) -> some View {
        let offer = asking.wrappedValue
        let up = Binding<Bool>(get: { () -> Bool in asking.wrappedValue != nil }, set: { (shown: Bool) in if !shown { asking.wrappedValue = nil } })
        let question = offer == .drop ? TaskWords.dropAsk : TaskWords.takeOffAsk
        return confirmationDialog(question, isPresented: up, titleVisibility: .visible) {
            if let offer { Button(TaskWords.title(offer), role: .destructive) { act(offer) } }
        } message: {
            Text(offer == .drop ? TaskWords.dropSaid : TaskWords.takeOffSaid)
        }
    }
}

extension SessionStore {
    /// Whether the app knows `thread`'s task waits for a task not done: its card on the open board says so, or a task it waits for is
    /// held (on the board or in its channel's list) and not done. Not known otherwise, when the server says it.
    func blocked(_ thread: ChannelThread) -> Bool {
        guard let waits = thread.task?.waitsFor, !waits.isEmpty else { return false }
        let cards = board.map { $0.scope.covers(thread.channelID) ? $0.cards : [] } ?? []
        if let card = cards.first(where: { $0.thread.id == thread.id }) { return !card.blockedBy.isEmpty }
        let listed = threads[thread.channelID] ?? []
        return waits.contains { id in
            let held = cards.first { $0.thread.id == id }?.thread ?? listed.first { $0.id == id }
            guard let stage = held?.task?.stage else { return false }
            return stage != .known(.done)
        }
    }

    /// Whether the open board of `thread`'s channel holds a task, neither done nor dropped, that waits for it: dropping it or taking it
    /// off is then refused. Not known where no such board is held, when the server says it.
    func waitedOn(_ thread: ChannelThread) -> Bool {
        guard let board, board.scope.covers(thread.channelID) else { return false }
        return board.cards.contains { card in
            guard let task = card.thread.task, task.waitsFor.contains(thread.id) else { return false }
            return task.stage != .known(.done) && task.stage != .known(.dropped)
        }
    }
}
