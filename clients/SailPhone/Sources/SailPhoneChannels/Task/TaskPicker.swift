import SailAPI
import SailDesign
import SailPhoneSession
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// What a field of a task may be changed to, a pure function of what the store holds: for who is accountable or whom it waits on, the
/// people who act in its thread (the channel's people, or a restricted thread's participants; an agent is never accountable nor
/// waited on), the one it names now chosen, and for whom it waits on a way to clear it once it names someone; for what it waits for,
/// the other channel-visible tasks of its channel held on its board or in its list, each it waits for now chosen. A dropped task is
/// listed only where the task waits for it already, so it can stop: nothing waits for a dropped task anew (WIRE.md 4g).
struct TaskPickerFacts: Equatable {
    struct Choice: Equatable, Identifiable {
        let id: String
        let title: String
        let mark: BoardRowFacts.Mark?
        let chosen: Bool
    }

    let title: String
    let choices: [Choice]
    /// A row that clears the field, first, where it can be cleared.
    let clears: Bool
    /// Each pick is one of many: what it waits for.
    let many: Bool

    /// The picker of `edit` of `thread`'s task; with no task, nothing to pick.
    init(edit: TaskEdit, thread: ChannelThread, members: [Member], tasks: [ChannelThread], me: String) {
        let task = thread.task
        switch edit {
        case .accountable, .needs:
            let current = edit == .accountable ? task?.accountable : task?.waitsOn
            let restricted = thread.visibility == .known(.restricted)
            let people = members.filter { !$0.left && $0.kind == .known(.person) && (!restricted || thread.participants.contains($0.id)) }
            let mine = people.filter { $0.id == me }
            let others = people.filter { $0.id != me }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            title = edit == .accountable ? TaskWords.accountable : TaskWords.waitingOnLabel
            choices = (mine + others).map { person in
                Choice(id: person.id, title: person.id == me ? TaskWords.youTitle : person.name, mark: person.id == me ? nil : .person(person.name), chosen: person.id == current)
            }
            clears = edit == .needs && current != nil
            many = false
        case .waitsFor:
            let waited = task?.waitsFor ?? []
            var seen: Set<String> = [thread.id]
            var choices: [Choice] = []
            for other in tasks where !seen.contains(other.id) {
                seen.insert(other.id)
                guard let stage = other.task?.stage, other.visibility == .known(.channel) else { continue }
                let chosen = waited.contains(other.id)
                guard stage != .known(.dropped) || chosen else { continue }
                choices.append(Choice(id: other.id, title: ThreadWords.title(other.title), mark: nil, chosen: chosen))
            }
            title = TaskWords.waitsForLabel
            self.choices = choices
            clears = false
            many = true
        }
    }

    /// What `task` waits for once `id` is picked: added, or taken away where it waited for it already.
    static func toggled(_ waitsFor: [String], _ id: String) -> [String] {
        waitsFor.contains(id) ? waitsFor.filter { $0 != id } : waitsFor + [id]
    }
}

/// The picker of one field of a task, over its sheet: a pick list of what it may be (``TaskPickerFacts``), the one chosen checked. A
/// person picked is sent as the task's change and the picker goes once the server takes it; a task it waits for is added or taken away
/// in place, the picker staying. While a change is on its way the rows wait; the server's refusal is said over them in its words. It
/// goes by itself once the person may no longer change the field (the task moved on, or someone else was made accountable).
struct TaskPicker: View {
    let session: PhoneSession
    let thread: String
    let edit: TaskEdit
    /// A change of a single choice was sent: the picker goes once it is answered.
    @State private var sent = false
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    private static let kinds: SessionStore.Changed = [.thread, .threads, .board, .me]

    var body: some View {
        let _ = session.watch(Self.kinds)
        let store = session.store
        let held = store.held(thread: thread)
        let outcome = store.outcome(ofTask: thread)
        let me = store.me?.person.id ?? ""
        let allowed = held.flatMap { thread in thread.task.map { TaskEdit.allowed($0, me: me, restricted: thread.visibility == .known(.restricted)) } } ?? []
        let facts = held.flatMap { thread -> TaskPickerFacts? in
            guard thread.task != nil else { return nil }
            let cards = store.board.map { $0.scope == .channel(thread.channelID) ? $0.cards.map(\.thread) : [] } ?? []
            let listed = (store.threads[thread.channelID] ?? []).filter { $0.task != nil }
            return TaskPickerFacts(edit: edit, thread: thread, members: store.members[thread.channelID] ?? [], tasks: cards + listed, me: me)
        }
        NavigationStack {
            List {
                if let words = TaskSheet.refusal(outcome) {
                    Text(words).sailText(.small).foregroundStyle(Color(look.error)).pickRow(on: look.surface)
                }
                if let facts {
                    if facts.clears {
                        row(title: TaskWords.clear, mark: nil, chosen: false, busy: outcome == .underWay) { send(TaskChange(needs: ChannelThread.BoardTask.nobody)) }
                    }
                    ForEach(facts.choices) { choice in
                        row(title: choice.title, mark: choice.mark, chosen: choice.chosen, busy: outcome == .underWay) { pick(choice, task: held?.task) }
                    }
                    if facts.choices.isEmpty {
                        Text(facts.many ? TaskWords.noTasksToPick : TaskWords.nobodyToPick)
                            .sailText(.small)
                            .foregroundStyle(Color(look.textSecondary))
                            .pickRow(on: look.surface)
                    }
                }
            }
            .pickList(on: look.surface)
            .navigationTitle(facts?.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetClose { dismiss() }
                if let title = facts?.title { BarTitleItem(title) }
            }
        }
        .onChange(of: outcome) { _, now in if sent, now == nil { dismiss() } }
        .onChange(of: allowed.contains(edit)) { _, still in if !still { dismiss() } }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .accessibilityIdentifier("task-picker")
    }

    private func row(title: String, mark: BoardRowFacts.Mark?, chosen: Bool, busy: Bool, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: Look.Space.m) {
                if let mark { TaskMark(mark: mark) }
                Text(title).sailText(.body).foregroundStyle(Color(look.text)).frame(maxWidth: .infinity, alignment: .leading)
                if chosen {
                    Image(systemName: Symbol.check.rawValue).sailSymbol(.m, weight: .semibold).foregroundStyle(Color(look.text))
                }
            }
            .padding(.horizontal, PickList.inset)
            .frame(minHeight: Look.Size.bar)
            .contentShape(Rectangle())
        }
        .pickButton(on: look.surface)
        .disabled(busy)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func pick(_ choice: TaskPickerFacts.Choice, task: ChannelThread.BoardTask?) {
        guard let task else { return }
        if edit == .waitsFor { return session.store.change(task: thread, TaskChange(waitsFor: TaskPickerFacts.toggled(task.waitsFor, choice.id))) }
        if choice.chosen { return dismiss() }
        send(edit == .accountable ? TaskChange(accountable: choice.id) : TaskChange(needs: choice.id))
    }

    private func send(_ change: TaskChange) {
        sent = true
        session.store.change(task: thread, change)
    }
}
