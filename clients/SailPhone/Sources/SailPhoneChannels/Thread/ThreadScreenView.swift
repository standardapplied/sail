import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// A thread: its title and, under it, its channel (a sub-thread's parent) and "Done" once it is, which open the title's rename where
/// the thread offers one (``ThreadRenameSheet``), with its people control (which opens People and agents) and More beside them in the
/// bar, More opening the thread's menu card (``ThreadMenuFacts``); marking it done or open again from there says so in a toast, with
/// Undo after Mark done;
/// the conversation (its lines, oldest first, pinned to the newest, older ones read as the person reaches them), the one line that
/// says what is happening in it, which opens "In this thread", and the composer. The sub-threads block and the sheet open a
/// sub-thread over this one, a page pushed on the shell's path (the system's back goes to this thread again); a sub-thread's line
/// says what it was started from and goes there.
///
/// It reads the store narrowly: the thread, its messages, its channel and its sub-threads redraw it; an agent's words
/// (`spoken`, every 50 ms) redraw the one line that shows them and nothing else, and no other screen or the drawer.
public struct ThreadScreenView: View {
    private static let kinds: SessionStore.Changed = [.thread, .messages, .threads, .me, .children, .connection, .agents, .artifacts]

    private struct Reading: Equatable {
        let atEnd: Bool
        let newest: Int?
        let active: Bool
    }

    let session: PhoneSession
    let thread: String
    let fromParent: Bool
    @State private var model: ThreadModel
    /// The screen last drawn, kept while a sub-thread over this one has the store's one open thread.
    @State private var kept = Kept<ThreadScreen>()
    /// The newest line is in sight: the thread is read once it is, and each time a newer one comes while it is.
    @State private var atEnd = false
    /// The people's sheet, up from the first where the launch asks for it.
    @State private var people: Bool
    /// "In this thread", up from the first where the launch asks for it.
    @State private var activity: Bool
    /// The rename of the thread's title, up over it.
    @State private var renaming = false
    /// The rename the launch asks for, up once the thread is held and offers it.
    @State private var renameLaunch: ChannelsLaunch.Rename?
    /// Edit first, over an ask's post: the screen's, so the ask's card leaving the lazy list does not put it away.
    @State private var editing: EditFirst?
    /// The day the conversation's days and the activity line's times are said on, moved on as it turns (``DayTurn``).
    @State private var day = DayTurn.today()
    /// Whether this thread still shows on top, which a note's sign-in asks before its late answer takes the person to its terminal.
    @State private var still = StillShown()
    /// Its hold of the agents' list while a note of its may offer Sign in (``SessionStore/watchCompanyAgents()``).
    @State private var agents: Int?
    /// The task's sheet, up from the first where the launch asks for it.
    @State private var taskSheet: Bool
    /// The task's sheet presses its first button as it shows: the launch asked for it.
    private let taskPress: Bool
    /// The menu card is up.
    @State private var menu: Bool
    /// What a choice on the menu card opens once the card is gone.
    @State private var afterMenu: AfterMenu?
    /// The launch asks Mark done pressed once the thread is held.
    @State private var marksDone: Bool
    /// The launch asks the first agent's steps opened once they are drawn.
    @State private var stepsOpen: Bool
    /// The write of the task the bar's menu sent (on the board, or off it), which the line under the bar says busy or refused.
    @State private var boardWrite: TaskOffer?
    /// Taking the task off the board, asked first.
    @State private var asking: TaskOffer?
    /// The composer is focused from the first: the launch put a draft in it.
    private let autofocus: Bool
    /// "In this thread" opens at its large height: the launch asked for it.
    private let large: Bool
    /// People and agents opens at its large height: the launch asked for it.
    private let peopleLarge: Bool
    private let peopleAdding: Bool
    @Environment(\.look) private var look
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.threadIsOnTop) private var onTop
    @Environment(\.phoneShell) private var shell
    @Environment(\.dismiss) private var dismiss
    @Environment(\.toasts) private var toasts

    /// What a choice on the menu card opens once the card is gone.
    private enum AfterMenu {
        case rename, people, computer, artifacts, board(TaskOffer)
    }

    public init(session: PhoneSession, thread: String) {
        self.init(session: session, thread: thread, fromParent: false)
    }

    init(session: PhoneSession, thread: String, fromParent: Bool, launch: ChannelsLaunch = ChannelsLaunch(), files: ThreadFilesReach? = nil) {
        self.session = session
        self.thread = thread
        self.fromParent = fromParent
        let model = ThreadModel(session: session, id: thread, files: files)
        if let draft = launch.draft { model.drafts.keep(draft, for: thread, persist: false) }
        _model = State(initialValue: model)
        _people = State(initialValue: launch.members)
        _activity = State(initialValue: launch.activity != nil)
        large = launch.activity == .large
        peopleLarge = launch.membersLarge
        peopleAdding = launch.membersAdding
        autofocus = launch.draft != nil
        _renameLaunch = State(initialValue: launch.rename)
        _taskSheet = State(initialValue: launch.taskSheet)
        taskPress = launch.taskPress
        _menu = State(initialValue: launch.threadMenu)
        _marksDone = State(initialValue: launch.marksDone)
        _stepsOpen = State(initialValue: launch.stepsOpen)
    }

    public var body: some View {
        let _ = session.watch(Self.kinds)
        let _ = day
        let live = model.screen()
        // The store holds one thread open: while a sub-thread is on top, this one is drawn as it was (so its place is not lost) and,
        // having no live screen, is not marked read.
        let screen = kept.show(live, covered: !onTop)
        content(screen)
            .safeAreaInset(edge: .top, spacing: 0) { taskSlot }
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(screen?.head?.title ?? "")
            .toolbar { bar(screen) }
            .touchMenuCard(isPresented: $menu, onDismiss: openAfterMenu) {
                let facts = menuFacts(screen)
                TouchMenuCard(title: facts.title, detail: facts.detail, actions: facts.actions, groups: facts.groups, heads: facts.heads, close: { menu = false }, act: choose, pick: choose)
            }
            .onChange(of: DoneShown(done: model.isDone, outcome: session.store.outcome(ofDone: thread))) { _, shown in toast(shown) }
            .onChange(of: stepsOpen ? Self.firstFold(live) : nil, initial: true) { _, fold in
                guard stepsOpen, let fold else { return }
                stepsOpen = false
                session.store.toggle(steps: fold)
            }
            .onChange(of: model.held != nil, initial: true) { _, held in
                guard held, marksDone else { return }
                marksDone = false
                mark(done: true)
            }
            .sheet(isPresented: $people) {
                PeopleSheet(session: session, place: .thread(model), large: peopleLarge, adding: peopleAdding) { id in
                    people = false
                    shell?.push(.thread(id))
                }
            }
            .sheet(item: $editing) { edit in
                EditFirstSheet(question: edit.question, draft: edit.draft) { words in
                    editing = nil
                    model.answer(edit.key, with: .allowEdited(words))
                }
            }
            .takeAwayAsked($asking) { sendBoard($0) }
            .sheet(isPresented: $taskSheet) {
                TaskSheet(session: session, thread: thread, presses: taskPress)
            }
            .sheet(isPresented: $renaming) {
                ThreadRenameSheet(session: session, model: model, launch: Self.words(of: renameLaunch))
                    .onDisappear { renameLaunch = nil }
            }
            .onChange(of: model.renames, initial: true) { _, offers in
                if offers, renameLaunch != nil, !renaming { renaming = true }
            }
            .sheet(isPresented: $activity) {
                ThreadActivitySheet(session: session, model: model, large: large, open: { child in
                    activity = false
                    shell?.push(.subthread(child))
                }, computer: {
                    activity = false
                    shell?.push(.computer(thread: thread))
                })
            }
            // The thread is asked for as this screen becomes the one on top (a screen coming back to the top of its path does not always
            // appear again), and again while it is on top and the store holds none: the store lets a thread go by itself. Never
            // because the store is on another thread, which is a screen over this one, or one alone on top of its own path.
            .onChange(of: onTop, initial: true) { _, top in
                still.shown = top
                if top { model.open() }
            }
            .onChange(of: live?.asksSignIn == true, initial: true) { _, asks in hold(agents: asks) }
            .onDisappear {
                still.shown = false
                hold(agents: false)
            }
            .artifactsReferred(by: live, in: thread, store: session.store)
            .onChange(of: model.held?.computer) { _, computer in model.finder.files?.computerMoved(computer) }
            .onChange(of: model.wantsThread(onTop: onTop)) { _, wants in if wants { model.openThread() } }
            .onChange(of: model.wantsChannel(onTop: onTop), initial: true) { _, wants in if wants { model.openChannel() } }
            .onChange(of: Reading(atEnd: atEnd, newest: live?.newest, active: scenePhase == .active)) { _, reading in
                if reading.atEnd, reading.active, let live { model.markRead(live) }
            }
            .turnsWithTheDay($day)
            .remembered(Recent(kind: .thread, place: thread, title: screen?.head?.title ?? "", subtitle: model.channel.map { "# " + $0.name } ?? ""))
            .accessibilityIdentifier("thread-screen")
    }

    @ViewBuilder
    private func content(_ screen: ThreadScreen?) -> some View {
        // While the thread is first read the same conversation view stands, its lines' skeleton over the composer, so the composer
        // is where it stays from the first frame and the lines come in over it.
        if screen != nil || model.lack == .reading {
            ThreadChatView(
                chat: model.chat(
                    for: screen, shown: still, atEnd: { atEnd = $0 }, activity: { activity = true }, editFirst: { editing = $0 }, parent: toParent, opens: open
                ) { shell?.push(.subthread($0)) },
                autofocus: autofocus
            )
        } else {
            switch model.lack {
            case .reading: EmptyView()
            case let .failed(error): ThreadLack(title: "Sail can’t open this thread", words: error.description, again: error.mayTryAgain ? { model.tryAgain() } : nil)
            case .needsUpdate: ThreadLack(title: ChannelConnection.needsUpdate.said ?? "", words: nil, again: nil)
            case .gone: ThreadLack(title: ThreadWords.gone, words: nil, again: nil)
            }
        }
    }

    /// The slot under the bar: the task's line, which opens its sheet, or the bar's menu's write of the task on its way or refused.
    /// Nothing is read for a thread off the board with no such write; the line names only who holds the task and whom it waits on.
    @ViewBuilder
    private var taskSlot: some View {
        let store = session.store
        let held = model.held
        let outcome = store.outcome(ofTask: thread)
        if held?.task != nil || outcome != nil, let slot = TaskSlot(thread: held, me: store.me?.person.id ?? "", outcome: outcome, sent: taskSheet ? nil : boardWrite, said: lineSaid(held)) {
            TaskLineView(slot: slot, open: {
                boardWrite = nil
                taskSheet = true
            }, dismiss: {
                boardWrite = nil
                store.discard(task: thread)
            })
            .transition(.opacity)
        }
    }

    /// The bar's menu's write of the task, which the line says busy or refused.
    private func sendBoard(_ offer: TaskOffer) {
        boardWrite = offer
        session.store.act(offer, on: thread)
    }

    /// How the task line names the two people it may: each by the store's name for them in the thread's channel.
    private func lineSaid(_ held: ChannelThread?) -> TaskSaid {
        let store = session.store
        let channel = held?.channelID ?? ""
        var names: [String: String] = [:]
        for id in [held?.task?.claimant, held?.task?.waitsOn].compactMap(\.self) { names[id] = store.name(of: id, in: channel) ?? SessionStore.someone }
        return TaskSaid(
            me: store.me?.person.id ?? "", name: { (id: String) -> String in names[id] ?? SessionStore.someone }, isAgent: { (_: String) -> Bool in false },
            title: { (_: String) -> String? in nil }
        )
    }

    /// The agents' list held while a note may offer Sign in, which it does only while the person is signed out still; let go after.
    private func hold(agents asks: Bool) {
        if asks, agents == nil { agents = session.store.watchCompanyAgents() }
        if !asks, let token = agents {
            session.store.unwatchCompanyAgents(token)
            agents = nil
        }
    }

    /// What a message's reference opens, pushed over this thread: an artifact's preview, or the thread it names.
    private func open(_ opens: ThreadRef.Opens) {
        switch opens {
        case let .artifact(id): shell?.push(.artifact(id))
        case let .thread(id) where id != thread: shell?.push(.thread(id))
        case .thread, .nothing: break
        }
    }

    /// To the thread this sub-thread was started from: back, where it was opened from there; else that thread, pushed.
    private func toParent() {
        guard let parent = model.parent else { return }
        if fromParent { dismiss() } else { shell?.push(.thread(parent.id)) }
    }

    /// The words the launch's rename puts in its field and saves; none where it opens on the thread's title.
    private static func words(of launch: ChannelsLaunch.Rename?) -> String? {
        if case let .save(words)? = launch { words } else { nil }
    }

    @ToolbarContentBuilder
    private func bar(_ screen: ThreadScreen?) -> some ToolbarContent {
        // One leading column, its two lines' room held from the first frame and its width all the bar leaves it (the pile's room
        // is held too), so nothing in the head moves when the thread, its channel or its people arrive, or its title changes. Where
        // the thread offers its rename the column is the button that opens it, pressed anywhere in it, drawn the same: no glass under
        // it, which the bar gives its buttons.
        ToolbarItem(placement: .principal) {
            let head = ThreadHead(title: screen?.head?.title, subtitle: model.headSubtitle)
            if model.renames {
                Button { renaming = true } label: { head }
                    .buttonStyle(HeadPressStyle())
                    .accessibilityLabel(RenameWords.label(screen?.head?.title ?? ""))
                    .accessibilityValue(model.headSubtitle ?? "")
                    .accessibilityHint(RenameWords.hint)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("thread-title")
            } else {
                head
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { people = true } label: {
                PeopleCountLabel(people: screen?.members.map(PeopleCount.init(thread:)) ?? .waiting).equatable()
            }
            .tip(ThreadWords.members)
            .accessibilityIdentifier("thread-people")
            Button { menu = true } label: { BarSymbol.more.image }
                .tip(ThreadWords.more)
                .accessibilityIdentifier("thread-more")
        }
    }
}

extension ThreadScreenView {
    /// Whether the thread is done, and where a mark of it stands.
    fileprivate struct DoneShown: Equatable {
        let done: Bool
        let outcome: CommandOutcome?
    }

    /// The message whose agent's steps are the first folded line of `screen`; nil where it has none.
    fileprivate static func firstFold(_ screen: ThreadScreen?) -> String? {
        for line in screen?.lines ?? [] {
            if case .message(.steps) = line.facts, case let .message(id) = line.key { return id }
        }
        return nil
    }

    /// The thread's menu card as the screen holds it.
    fileprivate func menuFacts(_ screen: ThreadScreen?) -> ThreadMenuFacts {
        let store = session.store
        let held = model.held
        let me = store.me?.person.id ?? ""
        let starter: String? = held.flatMap { thread in
            thread.owner == me ? nil : store.name(of: thread.owner, in: thread.channelID) ?? SessionStore.someone
        }
        let artifacts = store.artifactsScreen(thread: thread)
        return ThreadMenuFacts(
            title: screen?.head?.title ?? model.title, place: model.subtitle, starter: starter, renames: model.renames, done: model.isDone, computer: held?.computer,
            artifacts: artifacts.more ? nil : artifacts.rows?.count, people: screen?.members?.count, offers: TaskWords.menuOffers(held?.task, me: me)
        )
    }

    /// A choice on the menu card: Mark done or Reopen at once; anything else opened once the card is gone.
    fileprivate func choose(_ id: String) {
        typealias ID = ThreadMenuFacts.ID
        switch id {
        case ID.done: mark(done: !model.isDone)
        case ID.rename: afterMenu = .rename
        case ID.people: afterMenu = .people
        case ID.computer: afterMenu = .computer
        case ID.artifacts: afterMenu = .artifacts
        default:
            let offers = TaskWords.menuOffers(model.held?.task, me: session.store.me?.person.id ?? "")
            if let offer = offers.first(where: { ThreadMenuFacts.id(of: $0) == id }) { afterMenu = .board(offer) }
        }
        menu = false
    }

    fileprivate func openAfterMenu() {
        guard let then = afterMenu else { return }
        afterMenu = nil
        switch then {
        case .rename: renaming = true
        case .people: people = true
        case .computer: shell?.push(.computer(thread: thread))
        case .artifacts: shell?.push(.artifacts(thread: thread))
        case let .board(offer): if offer.takesAway { asking = offer } else { sendBoard(offer) }
        }
    }

    /// Marks the thread done or open again; the toast waits on the server's answer (``DoneToast``).
    fileprivate func mark(done: Bool) {
        model.doneToast.marked(done: done, sent: model.mark(done: done))
    }

    /// What the thread's mark, as the person asked it here, says in the toast once answered: Mark done with Undo, Reopen, or Undo
    /// refused in the server's words.
    fileprivate func toast(_ shown: DoneShown) {
        guard let say = model.doneToast.settle(done: shown.done, outcome: shown.outcome) else { return }
        switch say {
        case .marked:
            toasts?.show(ThreadDoneWords.marked, action: ThreadDoneWords.undo) { [model] in model.doneToast.undid(sent: model.mark(done: false)) }
        case .reopened: toasts?.show(ThreadDoneWords.reopened)
        case let .undoFailed(words): toasts?.show(ThreadDoneWords.notReopened(words))
        }
    }
}

/// The bar's head: the thread's title and, under it, its channel (a sub-thread's parent), each one line, their room held from the first
/// frame; a finger's height at the least, pressed anywhere in it where it opens the rename.
private struct ThreadHead: View {
    let title: String?
    let subtitle: String?
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BarTitle(title ?? " ")
            Text(subtitle ?? " ")
                .sailText(.small)
                .foregroundStyle(Color(look.textSecondary))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// The head pressed: dimmed while held, as the system's bar items are, and drawn as it is at rest otherwise.
private struct HeadPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? Look.dim : 1)
    }
}

/// A thread with nothing to draw but what is said of it: it could not be read, why, and the way to ask again where asking again may
/// mend it; or it is gone, which only the bar's back answers.
private struct ThreadLack: View {
    let title: String
    let words: String?
    let again: (() -> Void)?
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.m) {
            Text(title)
                .sailTitle(.heading)
                .foregroundStyle(Color(look.text))
            if let words {
                Text(words)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .multilineTextAlignment(.center)
            }
            if let again {
                Button(Said.tryAgain, action: again)
                    .sailText(.labelStrong)
                    .frame(minHeight: Look.Size.bar)
            }
        }
        .padding(Look.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thread-lack")
    }
}

/// A value shown while something covers it and it has none of its own: the last one it had. A screen whose sub-thread is open has no
/// live screen (the store's one open thread is the sub-thread's), and drawing a spinner there would lose where the person was reading.
final class Kept<Value> {
    private var last: Value?

    /// `live` where there is one (remembered); else, while `covered`, the last; else nothing, and what was kept is let go.
    func show(_ live: Value?, covered: Bool) -> Value? {
        if let live {
            last = live
            return live
        }
        if covered { return last }
        last = nil
        return nil
    }
}
