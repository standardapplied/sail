import Foundation
import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailTouchChat
import SailPhoneSession
import SailSession

/// What a thread screen does with the store, and no more: opens the thread and its channel, reads the screen the store shows of it,
/// and says what the person does (post, retry, answer, stop, queue, older, read) as the store's own calls; and what is happening in
/// it, the line over its composer and the sheet that line opens (``ThreadActivity``). It decides nothing the store decides: a post
/// is refused by the store while the thread is not writable, and the screen shows what the store then says.
///
/// One thread is open in the store at a time: opening one lets go of the one before. So a thread screen asks for its thread when it
/// becomes the one on top (``open()``), and after that only while the store holds no thread at all (``wantsThread(onTop:)``), as
/// the store lets one go by itself (a refused read again, a removal). It never asks because the store is on another thread: two
/// screens that think they are on top would take it from each other, and a covered one would take it from the one over it.
@MainActor
final class ThreadModel {
    /// Why a thread has no screen to draw.
    enum Lack: Equatable {
        /// It is being read, or about to be asked for.
        case reading
        /// Its read failed (or the person's did, or they are signed out); the error says why and whether asking again may mend it.
        case failed(SailError)
        /// Only a newer Sail can read what the server sends.
        case needsUpdate
        /// The server no longer has it for the person: removed, or no longer theirs to read.
        case gone
    }

    let session: PhoneSession
    let id: String
    let drafts: SessionDrafts
    private let files: ThreadFilesReach?
    private let now: @MainActor () -> Date
    private var store: SessionStore { session.store }

    /// `files` reaches the thread's files for the `@` list; none, the list offers none.
    init(
        session: PhoneSession, id: String, drafts: SessionDrafts? = nil, files: ThreadFilesReach? = nil, now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.session = session
        self.id = id
        self.drafts = drafts ?? session.drafts
        self.files = files
        self.now = now
    }

    /// This thread open in the store, and its channel beside it, which holds its members for the `@` list and the names on its
    /// lines: asked as the screen becomes the one on top. Where it already is, nothing is asked again.
    func open() {
        openThread()
        openChannel()
    }

    /// This thread open in the store, unless it already is.
    func openThread() {
        if store.openThread != id { store.open(thread: id) }
    }

    /// Whether this screen should ask for its thread again: it is on top, and the store holds none (it let this one go) unless the
    /// server has no such thread, which asking again would only be refused.
    func wantsThread(onTop: Bool) -> Bool {
        onTop && store.openThread == nil && !store.gone(thread: id)
    }

    /// Whether this screen should ask for its channel: it is on top and has the store's open thread, and the thread says its channel,
    /// which the store is not on.
    func wantsChannel(onTop: Bool) -> Bool {
        guard onTop, store.openThread == id, let channel = held?.channelID else { return false }
        return store.openChannel != channel
    }

    /// The thread's channel open in the store, once the thread says which it is.
    func openChannel() {
        guard let channel = held?.channelID, store.openChannel != channel else { return }
        store.open(channel: channel)
    }

    /// The thread as the store holds it, whether or not it is the one open.
    var held: ChannelThread? {
        store.held(thread: id)
    }

    /// The screen of this thread, none while another is open in the store or it is not read.
    func screen() -> ThreadScreen? {
        guard store.openThread == id, let screen = store.threadScreen(now: now(), calendar: .current, ago: Ago.short), screen.head != nil else { return nil }
        return screen
    }

    /// Why there is no screen, once a screen is asked for: gone, failed (its read, the person's, or their sign-in), in need of a
    /// newer Sail, or still being read. A store that is stopped says nothing of its own (the Mac says none either).
    var lack: Lack {
        if store.gone(thread: id) { return .gone }
        if store.connection == .needsUpdate { return .needsUpdate }
        if let failure { return .failed(failure) }
        return .reading
    }

    /// The failure that holds the thread from being read: its read's, while it is the open one; the person's, while it is unread
    /// (the Mac's panel says the same); or the sign-in ended.
    var failure: SailError? {
        if store.openThread == id, let failed = store.failed[.thread(id)] { return failed }
        if store.connection == .signedOut { return .signIn(.ended) }
        return store.me == nil ? store.failed[.me] : nil
    }

    /// Asks again what failed: the thread's read, or the person's read it waits on.
    func tryAgain() {
        store.retry(store.openThread == id && store.failed[.thread(id)] != nil ? .thread(id) : store.me == nil ? .me : .thread(id))
    }

    var channel: Channel? {
        held.flatMap { held in store.me?.channels.first { $0.id == held.channelID } }
    }

    var members: [Member] {
        held.flatMap { store.members[$0.channelID] } ?? []
    }

    /// Who is in the thread, as its screen says it, read from the thread the store holds without laying out its screen.
    var people: ThreadMembers? {
        held.map { store.members(of: $0) }
    }

    var me: String? {
        store.me?.person.id
    }

    /// The parent a sub-thread was started from, by its id, and its title where the store holds it.
    var parent: (id: String, title: String?)? {
        guard let id = held?.parentThreadID else { return nil }
        return (id, store.held(thread: id).map { ThreadWords.title($0.title) })
    }

    /// What the bar says under the title: a sub-thread's parent, else its channel; the channel where the parent is not held, and
    /// the parent's word where neither is.
    var subtitle: String? {
        let channel = channel.map { "# " + $0.name }
        guard let parent else { return channel }
        return parent.title ?? channel ?? SubThreadWords.parent
    }

    /// Agent `id` as the person reads it in this thread.
    func name(of id: String) -> String {
        ThreadActivity.agentName(id, member: held.flatMap { store.name(of: id, in: $0.channelID) })
    }

    /// The line over the composer of `screen`, none while nothing is happening.
    func activity(for screen: ThreadScreen) -> ActivityLine? {
        guard let thread = held else { return nil }
        let sheet = sheet(for: screen)
        return ThreadActivity.line(of: ThreadActivity.Facts(
            turn: thread.turn?.agent, doing: thread.turn?.doing, queued: (thread.queue ?? []).map(\.agent), running: thread.childrenRunning ?? 0,
            parent: parent.map { ThreadActivity.Parent(title: $0.title) },
            more: sheet.map { !$0.next.isEmpty || !$0.children.isEmpty || $0.sandbox != nil } ?? false, asks: thread.ask != nil,
            desk: thread.routine.map { ThreadActivity.Desk(of: $0, now: now(), calendar: .current) }, name: name(of:)
        ))
    }

    /// The sheet of what is happening in the thread, from `screen` (the open one's) and the sub-threads the store holds of it, which
    /// the conversation's notes of their start read; none while the store holds no such thread.
    func sheet(for screen: ThreadScreen) -> ActivitySheetFacts? {
        guard let thread = held else { return nil }
        let statuses = Dictionary(store.childRows(of: id, now: now()).rows?.map { ($0.key.id, $0.row.status) } ?? [], uniquingKeysWith: { first, _ in first })
        let children = (store.children[id] ?? []).map { (thread: $0, status: statuses[$0.id] ?? nil) }
        return ThreadActivity.sheet(of: ThreadActivity.SheetFacts(
            thread: thread, stops: screen.composer.canInterrupt, stopping: screen.composer.stopping, refused: screen.composer.refused, queue: screen.queue, children: children, moreChildren: store.moreChildren(leftOf: id),
            childrenFailed: store.failed[.children(id)], name: name(of:),
            preview: { [store] words in TwoLineRow.oneLine(store.preview(words, in: thread.channelID)) }
        ))
    }

    /// What the sheet's presses do: the store's own calls.
    func sheetActions(open: @escaping @MainActor (String) -> Void) -> ActivitySheetActions {
        var actions = ActivitySheetActions()
        actions.stop = { [weak self] in self?.stop() }
        actions.queue = { [store] agent, offer in store.queue(offer, agent: agent) }
        actions.open = open
        actions.more = { [store, id] in store.moreChildren(of: id) }
        actions.retryChildren = { [store, id] in store.retry(.children(id)) }
        return actions
    }

    func composerSpec(for screen: ThreadScreen) -> ThreadComposerSpec {
        ThreadComposerSpec.of(screen: screen, thread: held, channel: channel, members: members, me: me)
    }

    /// What the `@` list finds to refer to in this thread: its artifacts, its channel's artifacts and threads, the company's skills, and
    /// its files, offered to its owner alone.
    private(set) lazy var finder = ReferenceFinder(session: session, thread: id, channel: { [weak self] in self?.held?.channelID }, files: filesJoin())

    private func filesJoin() -> ReferenceFilesJoin? {
        guard let files else { return nil }
        let id = id
        return ReferenceFilesJoin(thread: id, reach: files, facts: { [weak session] () -> ThreadComputerFacts? in session?.store.computerFacts(of: id) })
    }

    /// The `@` list for this thread: its channel's members, the agents it offers as the thread's owner and agents allow.
    func mentions() -> MentionSource {
        let reach = held.map { AgentReach(thread: AgentReach.Thread($0), me: me) }
        return MentionSource(members: members, me: me, agents: reach?.listed)
    }

    /// The ask on the line `key` answered with `answer`.
    func answer(_ key: ThreadLine.Key, with answer: ChatAnswer) {
        guard case let .message(ask) = key else { return }
        store.answer(ask: ask, with: answer)
    }

    /// Everything the conversation view is given for `screen`.
    /// `activity` opens the sheet of what is happening, `editFirst` the screen's Edit first over an ask's post, `parent` goes to the
    /// thread a sub-thread was started from, `push` opens a sub-thread.
    func chat(
        for screen: ThreadScreen?, shown: StillShown = StillShown(), atEnd: @escaping @MainActor (Bool) -> Void = { _ in }, activity: @escaping @MainActor () -> Void = {},
        editFirst: @escaping @MainActor (EditFirst) -> Void = { _ in }, parent: @escaping @MainActor () -> Void = {},
        opens: @escaping @MainActor (ThreadRef.Opens) -> Void = { _ in }, push: @escaping @MainActor (String) -> Void
    ) -> ThreadChat {
        let store = store
        var actions = ChatActions()
        actions.answer = { [weak self] key, answer in self?.answer(key, with: answer) }
        actions.editFirst = editFirst
        actions.tryAgain = { key in
            if case let .mine(client) = key { store.retry(client) }
        }
        actions.toggleSteps = { key in
            if case let .message(message) = key { store.toggle(steps: message) }
        }
        actions.inspect = push
        actions.takeOver = { child in
            store.interrupt(thread: child)
            push(child)
        }
        actions.activity = activity
        actions.parent = parent
        actions.openRef = opens
        actions.thread = id
        actions.shown = shown
        let working = screen?.members?.agents.first { $0.state == .working }?.name
        let queueing = screen?.composer.sendOrQueue ?? false
        let lines = screen?.lines.filter { $0.key != .speaking } ?? []
        let activity = screen.flatMap { self.activity(for: $0) }
        return ThreadChat(
            thread: id, lines: lines, quiet: screen?.quiet, speaking: { [session] in
                // All the line is made of, so the row that reads it is current whatever else is drawn again.
                session.watch([.spoken, .thread, .messages, .threads, .me, .agents])
                return session.store.speakingLine()
            }, working: working, older: screen?.older ?? false, olderFailed: Self.olderFailure(screen?.failed), activity: activity, composer: composerFacts(for: screen), mentions: mentions(),
            references: finder.source, drafts: ComposerDrafts(drafts), actions: actions,
            loadOlder: { [id] in if store.failed[.thread(id)] != nil { store.retry(.thread(id)) } else { store.older() } },
            send: { [weak self] (message: ComposerMessage) -> Void in self?.send(message.markdown, queueing: queueing, refs: message.refs) },
            stop: { store.interrupt() }, atEnd: atEnd, waiting: screen == nil
        )
    }

    /// The composer as `screen` offers it; while the thread is first read (none), the same one-line box, its words kept in the
    /// thread's draft as they are typed, and Send off: a post goes to a thread the store holds, and it holds none yet.
    func composerFacts(for screen: ThreadScreen?) -> ComposerFacts {
        guard let screen else { return ComposerFacts(placeholder: ThreadWords.compactMessage, canPost: false) }
        return ComposerFacts(composerSpec(for: screen))
    }

    /// What the conversation says at its top when the read of older messages failed: the Mac's words (a title, then why).
    static func olderFailure(_ error: SailError?) -> String? {
        error.map { ThreadWords.unread + "\n" + $0.description }
    }

    /// Posts `text` in the thread, queued behind the agent's step while its turn is open, naming whom its words mention and
    /// referring to `refs`. Its draft is let go once the store has taken the post (which shows at once, says if the server did not
    /// take it, and sends the same refs again on Try again).
    @discardableResult
    func send(_ text: String, queueing: Bool, refs: [MessageRef] = []) -> Bool {
        guard text.contains(where: { !$0.isWhitespace }) else { return false }
        guard store.post(text, when: queueing ? .afterThisStep : .now, mentions: ThreadComposerSpec.named(in: text), refs: refs) != nil else { return false }
        drafts.drop(id)
        return true
    }

    /// The person has read the thread up to its newest message, now in sight.
    func markRead(_ screen: ThreadScreen) {
        guard let newest = screen.newest else { return }
        store.read(thread: id, through: newest)
    }

    /// Whether the title in the bar offers its rename: the thread is held and is no company agent's desk (``SessionStore/renames(thread:)``).
    var renames: Bool {
        store.renames(thread: id)
    }

    /// The thread's own title, as its rename's field starts: empty where it is untitled, which the field's placeholder says.
    var title: String {
        held.flatMap { SessionStore.title(renaming: $0.title) } ?? ""
    }

    /// The title the rename's field follows until the person types: the one a rename of theirs on its way asks, else the thread's.
    var renameTitle: String {
        renaming == .underWay ? store.title(ofRename: id) ?? title : title
    }

    /// Save of `field`: nothing while a rename is on its way; the sheet goes where its words are not typed or change nothing; else
    /// they are sent (``rename(to:)``), and nothing more happens where the store did not send them.
    func save(_ field: RenameField) -> RenameField.Save {
        let save = field.save(title: renameTitle, underWay: renaming == .underWay)
        if case let .send(words) = save, held == nil || !rename(to: words) { return .wait }
        return save
    }

    /// Whether a sheet that waits on the person's rename goes: it waits, and the store no longer holds the rename (the server took it).
    func renameSettled(awaiting: Bool) -> Bool {
        awaiting && renaming == nil
    }

    /// Titles the thread with `words`, untitled where they are blank; whether it was sent.
    @discardableResult
    func rename(to words: String) -> Bool {
        store.rename(thread: id, to: words)
    }

    /// Where the rename stands: nil once the server took it, or while none was asked.
    var renaming: CommandOutcome? {
        store.outcome(ofRename: id)
    }

    /// The rename's sheet shows, and goes (``SessionStore/showRename(of:)``).
    func showRename() {
        store.showRename(of: id)
    }

    func letGoRename() {
        store.letGoRename(of: id)
    }

    /// Whether the thread is done for the person, as a mark of it on its way asks: what the thread says once the mark failed.
    var isDone: Bool {
        guard let held else { return false }
        let said = held.done == true
        guard let write = store.threadDoneWrites[id] else { return said }
        return write.failed == nil ? write.done : said
    }

    /// What the bar says under the title (``subtitle``), and "Done" after it once the thread is done: "# stead · Done".
    var headSubtitle: String? {
        guard isDone else { return subtitle }
        return subtitle.map { $0 + " · " + ThreadDoneWords.done } ?? ThreadDoneWords.done
    }

    /// What the thread's toast says of the person's marks of it done or open again (``DoneToast``).
    var doneToast = DoneToast()

    /// Marks the thread done for the person, or open again; whether the store sent it (it made a write, now on its way: none while
    /// another is, or while it does not ask the server).
    @discardableResult
    func mark(done: Bool) -> Bool {
        let before = store.threadDoneWrites[id]
        store.mark(thread: id, done: done)
        guard let after = store.threadDoneWrites[id], after.failed == nil else { return false }
        return before == nil || before?.failed != nil
    }

    func stop() {
        store.interrupt()
    }
}
