import Foundation
import SailAPI
import SailWorkbench

/// One chat pane's conversation as the person has it: its model, followed by one reader; a new
/// chat's first message or first attachment opening the chat; sending, stopping and ending, each once; its harness's
/// own sign-in asked of ``signIn`` as its person opens it or where a message would find none. Every call goes through the
/// client of whoever is signed in now, so a call never outlives the sign-in.
@MainActor
public final class ChatConversation {
    /// A quiet line above the composer: a refused open or send whose words are back in the draft,
    /// in the server's words; a send refused while the draft held other words, with its own; one
    /// that may have been taken after all; a read that failed. Each until it is no longer so.
    public enum Notice: Equatable, Sendable {
        case refused(String)
        case notSent(text: String, reason: String)
        case maybeSent(String)
        case reconnecting(String)
    }

    public private(set) var model = ChatModel()
    /// The chat it shows; nil for a new chat until its first message opens one.
    public private(set) var chat: String?
    public let place: Place
    public let agent: AgentStart
    /// The first message is opening the chat.
    public private(set) var opening = false
    /// The attachments dropped while the chat opens, which wait for it: a chat is opened once.
    private var afterOpening: [CheckedContinuation<Void, Never>] = []
    /// The unsent message whose words went back into the draft, and every one offered to it: put
    /// back, or passed over for words typed there, never one waiting behind the one put back.
    private var restored: Int?
    private var offered: Set<Int> = []
    /// The draft holds words put back, or the person's edit of them: the messages behind wait for
    /// it to empty, so each comes back in turn.
    private var holding = false
    private var following: Task<Void, Never>?
    /// The messages waiting for the one being posted, so the chat takes them in the order sent.
    private var outbox: [(id: Int, text: String, chips: [ChatAttachments.Chip], attachments: [String])] = []
    private var posting = false
    /// What is dropped or pasted on the chat, nil where the app attaches nothing.
    public var attachments: ChatAttachments?
    /// Send was pressed while a file was on its way: the message goes once it landed.
    public private(set) var waitingForUploads = false
    /// The end asked of the server, which a second close waits for rather than asking again.
    private var ending: Task<SailError?, Never>?
    /// Why the last change asked between turns was not taken (a mode, a model, or a new chat's
    /// workspace), or that the words its draft was given back were not sent, until the next is
    /// asked or a message sent; said in place of the harness's refusal of a model before it.
    private var refusal: String?
    /// Its screen is away (``rest()``) until it is followed again.
    private var away = false
    /// Try Again is sending: a second press before the message is on its way sends nothing.
    private var retrying = false
    /// The mode a new chat opens in, chosen before its first message.
    private var opensIn: String?
    /// The model a new chat opens on, chosen before its first message, and the one it opened on
    /// until its log says so.
    private var opensOn: String?
    /// The model this pane last asked for: the person's choice, remembered once the log says the
    /// chat is on it, which a model read back from a chat's log never is.
    private var asking: String?
    /// What the app remembers of this harness's models for the person: what a new chat lists and
    /// opens on before a process of its own listed any.
    public var remembered: @MainActor () -> ModelMemory = { ModelMemory() }
    /// What to remember now: the models as the chat's harness last listed them, and the person's
    /// choice once the chat is on it.
    public var remember: @MainActor (ModelMemory) -> Void = { _ in }
    /// The modes its workspace's agents read listed for its harness (``readModes()``): nil until
    /// the server answered, none included.
    private var listedModes: [AgentMode]?
    /// Whether the last read of its workspace's agents for its modes failed: the composer says so.
    public private(set) var modesUnread = false
    private let client: @MainActor () -> SailClient?
    /// The window's sign-ins, nil where none is asked; taken only by a chat whose agent signs in
    /// inside its workspace: a chat on the person's key never reads one or waits for one.
    public var signIn: SignInFlow? {
        get { signIns }
        set { signIns = agent.inside ? newValue : nil }
    }

    private var signIns: SignInFlow?
    /// What it was last followed or sent with, which a message held for the sign-in is sent with.
    private var readers: ChatReaders?
    /// The message this pane sent last, whose turn coming back signed out opens the sign-in.
    private var awaiting: String?
    /// The draft's words a sign-in sent, which leave the draft at its next look.
    private var clearing: String?

    /// What the person chose on each question card held, by request.
    public var drafts: [String: QuestionDraft] = [:]
    /// The permissions whose words Always Allow keeps the person opened.
    public var disclosed: Set<String> = []
    /// The rows of the runs of steps the person opened (``ChatRuns``).
    public private(set) var opened: Set<ChatModel.Row.ID> = []
    /// The lines of the turns' work the person opened (``ChatRuns/Worked``).
    public private(set) var turnsOpened: Set<ChatModel.Row.ID> = []
    /// Who is signed in, whose answers given on another Mac are said so.
    public var person: @MainActor () -> String? = { nil }

    /// Something it draws changed.
    public var onChange: @MainActor () -> Void = {}
    /// The first message opened `chat`: the pane is bound to it, or false when the pane is gone,
    /// and the message is then kept unsent, its sign-in ended: only a pane a sign-out removed
    /// comes back to say so.
    public var onOpened: @MainActor (String) -> Bool = { _ in true }
    /// A send or a denial ended while its screen was away: every word not sent, oldest first, and
    /// why, for whoever keeps the chat's draft. No screen is there to take them back.
    public var onLeft: @MainActor (String, String?) -> Void = { _, _ in }

    public init(chat: String?, place: Place, agent: AgentStart, client: @escaping @MainActor () -> SailClient?) {
        precondition(place.onRunner, "a chat is in a workspace on the runner")
        self.chat = chat
        self.place = place
        self.agent = agent
        self.client = client
    }

    /// What the composer offers: a new chat's first message sends, nothing while it opens; Send
    /// while its words answer a request held.
    public var composer: Composer {
        guard chat != nil else { return Composer(verb: opening ? nil : .send, stop: nil, changes: !opening) }
        let composer = model.composer
        guard !waitingForUploads else { return Composer(verb: nil, stop: composer.stop, changes: composer.changes) }
        guard composer.verb != nil, redirect != nil else { return composer }
        return Composer(verb: .send, stop: composer.stop, changes: composer.changes)
    }

    /// What the composer's words answer instead of being sent: the oldest request held and not
    /// being answered that takes words, a permission's or a plan's denial, or a lone question's own
    /// words.
    public enum Redirect: Equatable, Sendable {
        case deny(String)
        case own(String, question: String)
    }

    public var redirect: Redirect? {
        for request in model.held.compactMap(model.request(at:)) where request.sending == nil {
            switch request.asked {
            case let .permission(permission): return .deny(permission.id)
            case let .plan(plan): return .deny(plan.id)
            case let .question(question) where question.questions.count == 1: return .own(question.id, question: QuestionDraft.key(question.questions[0]))
            default: continue
            }
        }
        return nil
    }

    public var placeholder: String {
        ChatWords.placeholder(redirect, harness: agent.display, project: place.names.project)
    }

    public var notices: [Notice] {
        let unsent = model.unsent.map { entry -> Notice in
            if entry.maybeSent { return .maybeSent(entry.reason.description) }
            return entry.id == restored ? .refused(entry.reason.description) : .notSent(text: entry.text, reason: entry.reason.description)
        }
        let refused = (refusal ?? model.modelRefused).map { [Notice.refused($0)] } ?? []
        return unsent + refused + (model.trouble.map { [.reconnecting($0.description)] } ?? [])
    }

    /// The draft once the unsent messages are taken into account: the words of a refused send put
    /// back while the draft is empty, never over words typed since, the next only once the words
    /// put back or their edit have left; taken out again when that send turns out maybe sent while
    /// the draft still holds them; the message dismissed once its words leave the draft.
    public func draft(_ draft: String) -> String {
        var draft = draft
        if let sent = clearing {
            clearing = nil
            if draft == sent { draft = "" }
        }
        if let id = restored {
            if let entry = model.unsent.first(where: { $0.id == id }), entry.text == draft {
                if entry.maybeSent {
                    draft = ""
                    restored = nil
                }
            } else {
                model.dismiss(id)
                restored = nil
            }
        }
        if draft.isEmpty { holding = false }
        for entry in model.unsent where !offered.contains(entry.id) && !holding {
            offered.insert(entry.id)
            if !entry.maybeSent, draft.isEmpty {
                draft = entry.text
                restored = entry.id
                holding = true
            }
        }
        return draft
    }

    /// Whether ending it asks first: only while a turn is open.
    public var asksBeforeEnding: Bool {
        chat != nil && model.turnOpen && !model.ended
    }

    /// Reads the chat from its last seq taken, by its one reader among `readers`; a reader before
    /// it is cancelled. A new chat follows once it is opened.
    public func follow(_ readers: ChatReaders) {
        away = false
        self.readers = readers
        guard let chat else { return }
        following?.cancel()
        let reads = readers.follow(chat, after: model.last)
        following = Task { [weak self] in
            for await read in reads {
                guard let self else { return }
                take(read)
            }
        }
    }

    /// Reads and sends no more: the pane is gone. The messages waiting go back unsent, in order,
    /// and it asks no sign-in until a pane takes it back.
    public func stopFollowing() {
        following?.cancel()
        following = nil
        letQueueGo(Self.signInEnded)
        signIn?.leave(self)
        signIns = nil
        attachments?.end()
    }

    /// Reads no more while its screen is away; what it is sending still goes, in order, and
    /// ``follow(_:)`` reads on from the last item it took.
    public func rest() {
        away = true
        following?.cancel()
        following = nil
    }

    private static let signInEnded = SailError.unsendable(ChatWords.signInEnded)

    /// Every message waiting is unsent for `reason`: none goes out after one that did not.
    private func letQueueGo(_ reason: SailError) {
        notSent(outbox.map { ($0.id, $0.chips) }, reason)
        outbox = []
    }

    /// The sends `failed` did not go, for `reason`: their chips are the box's again in the order
    /// sent, but for a message the log said meanwhile, which may have been taken with them.
    private func notSent(_ failed: [(id: Int, chips: [ChatAttachments.Chip])], _ reason: SailError) {
        var back: [ChatAttachments.Chip] = []
        for entry in failed {
            if model.notSent(entry.id, reason)?.maybeSent == false { back += entry.chips }
        }
        attachments?.giveBack(back)
    }

    /// Takes `read`; a turn of the message this pane sent last coming back signed out asks for
    /// the sign-in, holding that message and those signed out before it.
    private func take(_ read: ChatRead) {
        let asked = model.signInAsked, before = model.rows.count
        model.take(read)
        forgetChoices(asked: before ..< model.rows.count)
        rememberModels()
        for entry in model.unsent where entry.maybeSent {
            attachments?.forget(entry.attachments)
        }
        if let row = model.signInAsked, row != asked, case let .signedOut(out) = model.rows[row].kind {
            signIn?.foundSignedOut(signInWorkspace)
            if let sent = awaiting, out.message == sent {
                awaiting = nil
                signIn?.ask(self, holding: held(at: row))
            }
        }
        onChange()
    }

    /// A request asked in `rows` may take the id of one asked before it, its harness's ids
    /// restarting with its process: what the person chose or opened on that one is not its own.
    private func forgetChoices(asked rows: Range<Int>) {
        for id in rows.compactMap({ model.request(at: $0)?.id }) {
            drafts[id] = nil
            disclosed.remove(id)
        }
    }

    /// What a sign-in sends again for the signed-out line at `row`.
    private func held(at row: Int) -> [SignInFlow.Held] {
        model.heldBySignIn(at: row).map { SignInFlow.Held(text: $0.message ?? "", attachments: $0.attachments, inDraft: false) }
    }

    /// The workspace and harness whose sign-in it asks for.
    var signInWorkspace: SignInFlow.Workspace {
        SignInFlow.Workspace(place: place, harness: agent.harness)
    }

    /// What its workspace says of its harness's sign-in, read now.
    public func readSignIn() async {
        await signIn?.read(signInWorkspace)
    }

    /// A chat its person just opened: its workspace's sign-in read, and asked for at once where the
    /// workspace holds none of its harness's, nothing held, so the first message runs on it; nothing
    /// while a sheet is up, where a message asked first, or once its pane went meanwhile.
    public func signInFirst() async {
        await readSignIn()
        guard let signIn, signIn.sheet == nil, signIn.signedOut(signInWorkspace) else { return }
        signIn.ask(self, holding: [])
    }

    /// The signed-out line's Sign In: its workspace read again; signed in by now, elsewhere
    /// perhaps, the messages its turn and those signed out before it were sent for are sent again
    /// at once, and otherwise the sign-in is asked for them.
    public func signInAgain() async {
        guard let signIn, signIn.word(of: signInWorkspace) != nil else { return }
        await signIn.read(signInWorkspace)
        guard let row = model.signInAsked else { return }
        if signIn.signedIn(signInWorkspace) { return signedIn(held(at: row)) }
        signIn.ask(self, holding: held(at: row))
    }

    /// The workspace is signed in: each of `held` is sent, in order, words from the draft leaving
    /// it with what the box holds, a message logged already with the files it carried, which are
    /// in the chat's folder still; the signed-out lines before are a sign-in's no more.
    func signedIn(_ held: [SignInFlow.Held]) {
        guard !held.isEmpty else { return }
        model.sentAgain()
        if let draft = held.first(where: \.inDraft) { clearing = draft.text }
        guard let readers else { return }
        Task {
            for one in held {
                _ = left(one.inDraft ? await post(one.text, following: readers) : await post(one.text, again: one.attachments, following: readers))
            }
        }
    }

    /// Whether `text` is the harness's sign-in word, which a chat never sends: its first word that
    /// word in any case, alone or with more after it, as the harness reads it.
    private func isSignInWord(_ text: String) -> Bool {
        guard let word = signIn?.word(of: signInWorkspace), let first = text.split(whereSeparator: \.isWhitespace).first else { return false }
        return first.lowercased() == word.lowercased()
    }

    /// Whether `text` waits in the draft for the sign-in its workspace does not hold, read again
    /// first where it was last read signed out.
    private func waitsForSignIn(_ text: String) -> Bool {
        guard let signIn, signIn.signedOut(signInWorkspace) else { return false }
        return signIn.ask(self, holding: [SignInFlow.Held(text: text, attachments: [], inDraft: true)])
    }

    /// The model's drawn rows are the view's.
    public func drawn() {
        model.drawn()
    }

    /// Says `text` with the files its box holds, the draft emptied of it, opening the chat first for
    /// a new chat, then following it with `readers`; while a file is on its way the message waits
    /// for it and nothing else is sent, and one not uploaded gives the text back with nothing sent; the unsent messages offered to the draft and not in it now are let go. A
    /// message sent while another is being posted waits for it, its send returning at once, so the
    /// chat logs them in the order they were sent; one that fails takes those behind it with it,
    /// each posted as whoever is signed in by then. The text the draft gets back for blank words
    /// and while the chat opens; a refused open or send, a lost one, or one with no one signed in
    /// is in ``ChatModel/unsent``, for ``draft(_:)``, so a pane a sign-out removed loses nothing.
    /// The harness's sign-in word is never sent and nothing comes back for it; a message waiting
    /// for the sign-in comes back to wait in the draft.
    public func send(_ text: String, following readers: ChatReaders) async -> String? {
        left(await post(text, following: readers))
    }

    /// `back`, the words a send or a denial gives back to the screen that shows the chat. While
    /// that screen is away they go to ``onLeft`` with every message not sent, and nothing comes
    /// back: the model owns what was not sent, so leaving the chat loses none of it.
    func left(_ back: String?) -> String? {
        guard away else { return back }
        let unsent = model.unsent.filter { !$0.maybeSent }
        let words = [back].compactMap(\.self) + unsent.map(\.text)
        if !words.isEmpty { onLeft(words.joined(separator: "\n"), unsent.first?.reason.description) }
        return nil
    }

    /// The chat is shown again with words its draft was given back while it was away: it says
    /// they were not sent, and why where a reason was kept.
    public func notSent(because reason: String?) {
        refusal = ChatWords.notSent(reason)
        onChange()
    }

    /// Attaches the items at `sources` on this device to the next message, a new chat opened for
    /// them first and followed with `readers`: each is a chip of ``attachments``, uploaded at once.
    /// What comes back is why none was attached, for the tab's status strip: the chat ended, the
    /// open was refused, or they are more than a message takes.
    public func attach(_ sources: [String], following readers: ChatReaders) async -> String? {
        guard let attachments, !sources.isEmpty else { return nil }
        guard !model.ended, model.gone == nil else { return ChatWords.attachEnded }
        while opening {
            await withCheckedContinuation { afterOpening.append($0) }
        }
        self.readers = readers
        do throws(SailError) {
            guard let client = client() else { throw Self.signInEnded }
            let chat = try await opened(on: client, following: readers)
            return await attachments.add(sources, to: chat, workspace: place.names.name, project: place.names.project, logged: model.attachedMost)
        } catch {
            return ChatWords.refusal(error)
        }
    }

    /// The chips `text` is sent with, once every one of the box's is in its workspace; nil, with
    /// nothing to send, while one was not uploaded or the pane went while Send waited. A box whose
    /// pane went before holds nothing, and the words go as they would with no box: a send that a
    /// sign-in's end meets is kept unsent, never dropped.
    private func landed(for text: String) async -> [ChatAttachments.Chip]? {
        guard let attachments else { return [] }
        if attachments.uploading {
            waitingForUploads = true
            onChange()
            await attachments.settled()
            waitingForUploads = false
            onChange()
            guard !attachments.gone else { return nil }
        }
        guard !attachments.refused, ComposerBox.hasWords(text) || !attachments.chips.isEmpty else { return nil }
        return attachments.take()
    }

    private func post(_ text: String, again resent: [String]? = nil, following readers: ChatReaders) async -> String? {
        let carries = resent.map { !$0.isEmpty } ?? (attachments?.chips.isEmpty == false)
        guard ComposerBox.hasWords(text) || carries, chat != nil || !opening, !waitingForUploads else { return text }
        refusal = nil
        switch ComposerBox.hasWords(text) ? redirect : nil {
        case let .deny(id)?: return await answer(id, with: .deny(text)) ? nil : text
        case let .own(id, question)?: return await answer(id, with: .answer([question: ChatAnswer.Given(own: text)])) ? nil : text
        case nil: break
        }
        self.readers = readers
        await signIn?.reread(signInWorkspace)
        guard chat != nil || !opening else { return text }
        if isSignInWord(text) {
            signIn?.ask(self, holding: [])
            return nil
        }
        if let command = commandNamed(text) {
            refusal = ChatWords.notInAChat(command)
            onChange()
            return text
        }
        if waitsForSignIn(text) { return text }
        for entry in model.unsent where offered.contains(entry.id) && entry.id != restored {
            model.dismiss(entry.id)
        }
        let chips: [ChatAttachments.Chip]
        if resent == nil {
            guard let landed = await landed(for: text) else { return text }
            chips = landed
        } else {
            chips = []
        }
        let paths = resent ?? chips.compactMap(\.path)
        let chat: String
        do throws(SailError) {
            guard let client = client() else { throw Self.signInEnded }
            chat = try await opened(on: client, following: readers)
        } catch {
            notSent([(model.send(text, attachments: paths), chips)], error)
            onChange()
            return nil
        }
        outbox.append((model.send(text, attachments: paths), text, chips, paths))
        awaiting = text
        onChange()
        guard !posting else { return nil }
        posting = true
        defer { posting = false }
        while !outbox.isEmpty {
            let entry = outbox.removeFirst()
            do throws(SailError) {
                guard let client = self.client() else { throw Self.signInEnded }
                model.sent(entry.id, try await client.send(.send(entry.text, attachments: entry.attachments, chat: chat)))
            } catch {
                notSent([(entry.id, entry.chips)] + outbox.map { ($0.id, $0.chips) }, error)
                outbox = []
            }
            onChange()
        }
        return nil
    }

    /// The chat to send in: this one, or for a new chat the one its first message opens now.
    private func opened(on client: SailClient, following readers: ChatReaders) async throws(SailError) -> String {
        if let chat { return chat }
        guard case let .workspace(project, name) = place else { throw .unsendable("a chat is in a workspace on the runner") }
        opening = true
        onChange()
        defer {
            opening = false
            afterOpening.forEach { $0.resume() }
            afterOpening = []
        }
        opensOn = modelInForce
        let opened = try await client.send(.openChat(ChatAgent(harness: agent.harness, mode: mode, model: opensOn, inside: agent.inside), workspace: name, project: project))
        guard onOpened(opened.session) else {
            _ = try? await client.send(.endChat(opened.session))
            throw Self.signInEnded
        }
        chat = opened.session
        follow(readers)
        return opened.session
    }

    /// Stops the open turn: stopping until it closes, or at once not when the server says it is not.
    public func stop() async {
        guard let chat, model.composer.stop == .stop, let client = client() else { return }
        model.stop()
        onChange()
        do throws(SailError) {
            if try await !client.send(.interrupt(chat: chat)).stopping { model.notStopping() }
        } catch {
            model.notStopping()
        }
        onChange()
    }

    /// Ends the chat on the server, its process and the chat for good: nil once it confirms (or the
    /// chat is already gone there), else why not. A new chat ends with no call; a close while the
    /// end is asked waits for that answer, and only one not confirmed is asked again.
    public func end() async -> SailError? {
        guard let chat else { return nil }
        let asked = ending ?? Task { await ended(chat) }
        ending = asked
        let refused = await asked.value
        if refused != nil, ending == asked { ending = nil }
        return refused
    }

    private func ended(_ chat: String) async -> SailError? {
        guard let client = client() else { return .signIn(.signedOut) }
        do throws(SailError) {
            _ = try await client.send(.endChat(chat))
            return nil
        } catch let .refused(refusal) where refusal.code == .known(.notFound) {
            return nil
        } catch {
            return error
        }
    }

    /// Answers request `id`, the one held, with `answer`, as the person pressed it: sending until
    /// the log says it was answered; false, the server's words on its card, when it was not taken;
    /// false at once for one closed or being answered, which a second press reaches before its
    /// card is drawn. Its row is found once: by the time the server answers, another request may
    /// be asked by the same id.
    @discardableResult
    public func answer(_ id: String, with answer: ChatAnswer) async -> Bool {
        guard let chat, let row = model.row(of: id), let request = model.request(at: row), request.closed == nil, request.sending == nil, let client = client() else { return false }
        model.answer(at: row, with: answer)
        onChange()
        do throws(SailError) {
            _ = try await client.send(.answer(id, chat: chat, with: answer))
            return true
        } catch {
            model.notAnswered(at: row, error)
            onChange()
            return false
        }
    }

    /// The chat's modes, as New session offered them; for a chat New session did not open here
    /// (adopted, opened elsewhere), as its workspace's agents read lists them (``readModes()``).
    public var modes: [AgentMode] {
        agent.chatModes ?? listedModes ?? []
    }

    /// A chat New session did not open here reads its workspace's agents, as New session does, for
    /// the modes its harness chats in, until the server answered; a read that fails leaves it none
    /// and ``modesUnread``.
    public func readModes() async {
        guard agent.chatModes == nil, listedModes == nil, case let .workspace(project, name) = place, let client = client() else { return }
        do throws(SailError) {
            let agents = try await client.send(.agents(workspace: name, project: project))
            listedModes = agents.offered.first { $0.harness == agent.harness }?.chat?.modes ?? []
            modesUnread = false
        } catch {
            modesUnread = true
        }
        onChange()
    }

    /// The mode in force: the log's, else the one it opens or opened in.
    public var mode: String {
        model.mode ?? opensIn ?? agent.mode
    }

    /// A new chat's move to another workspace was not taken, for the reason `words` say: said above
    /// the composer until the next change is asked or a message sent.
    public func moveRefused(_ words: String) {
        refusal = words
        onChange()
    }

    /// Puts the chat in `mode` between turns; the log says once it is so. Why not, when the server
    /// refuses, above the composer. A new chat opens in it.
    public func setMode(_ mode: String) async {
        guard chat != nil || opening else {
            opensIn = mode
            return onChange()
        }
        _ = await change { chat throws(SailError) in try .setMode(mode, chat: chat) }
    }

    /// The models to choose from: those the chat's harness last listed for it, and until it listed
    /// any those the app remembers it listing for this person.
    public var models: [ChatItem.Model] {
        model.models.isEmpty ? remembered().listed : model.models
    }

    /// The model in force, by the name its harness lists it as or the one a turn said it ran on:
    /// the log's, else the one a new chat opens or opened on, the person's last choice unless
    /// they chose another; nil where nothing says.
    public var modelInForce: String? {
        model.model ?? opensOn ?? (chat == nil ? remembered().choice : nil)
    }

    /// Puts the chat on the model its harness lists as `name`, between turns, from its next
    /// message; the log says once it is so, and the choice is then remembered. Why not, when the
    /// server refuses, above the composer; when the harness does, there too, the model before
    /// staying. A new chat opens on it.
    public func setModel(_ name: String) async {
        guard chat != nil || opening else {
            (opensOn, asking) = (name, name)
            return onChange()
        }
        if await change({ chat throws(SailError) in try .setModel(name, chat: chat) }) { asking = name }
    }

    /// Asks the change `ask` makes of the chat, between turns; whether the server took it.
    private func change(_ ask: (String) throws(SailError) -> Endpoint<ChatLogged>) async -> Bool {
        guard let chat, model.composer.changes, let client = client() else { return false }
        refusal = nil
        defer { onChange() }
        do throws(SailError) {
            _ = try await client.send(ask(chat))
            return true
        } catch {
            refusal = ChatWords.refusal(error)
            return false
        }
    }

    /// Remembers what the log now says of the models: the harness's list, and the model this pane
    /// asked for once the chat is on it; one the harness refused is no choice.
    private func rememberModels() {
        var memory = remembered()
        if !model.models.isEmpty { memory.list(model.models) }
        if model.modelRefused != nil { asking = nil }
        if let asked = asking, model.modelChosen == asked {
            memory.choose(asked)
            asking = nil
        }
        if memory != remembered() { remember(memory) }
    }

    /// What Try Again on failed turn `row` sends: the last message before it, while the chat's last
    /// turn failed, on that failure, a message of the person's began it, and none is being sent: a
    /// second press while the first is sent would run the turn twice.
    public func retry(_ row: ChatModel.Row) -> String? {
        again(row)?.text
    }

    private func again(_ row: ChatModel.Row) -> (text: String, attachments: [String])? {
        let rows = model.rows
        guard !retrying, model.state == .error, !model.selfStarted, model.sending.isEmpty, let last = rows.lastIndex(where: { if case .failed = $0.kind { true } else { false } }), rows[last].id == row.id else { return nil }
        return rows[..<last].lazy.reversed().compactMap { if case let .said(text, attachments) = $0.kind { (text, attachments) } else { nil } }.first
    }

    /// Try Again on failed turn `row`: the message that began it sent again with the files it
    /// carried, which are in the chat's folder still, once however often it is pressed; what the
    /// box holds stays there.
    public func tryAgain(_ row: ChatModel.Row, following readers: ChatReaders) async {
        guard let said = again(row) else { return }
        retrying = true
        defer { retrying = false }
        _ = left(await post(said.text, again: said.attachments, following: readers))
    }

    /// What "/" lists for `typed`: the session's skills whose name holds `typed`; nothing before
    /// the session item came.
    public func named(_ typed: String) -> [String] {
        (model.session?.skills ?? []).filter { typed.isEmpty || $0.localizedCaseInsensitiveContains(typed) }
    }

    /// The command `text` names that a chat does not take: "/" and a name the session lists that
    /// is no skill. The harness runs such a name itself, with no turn and at times no word (one
    /// was recorded dropping the conversation), so it is never sent. Any other "/" is words.
    private func commandNamed(_ text: String) -> String? {
        guard text.hasPrefix("/"), let session = model.session, let name = text.dropFirst().split(whereSeparator: \.isWhitespace).first.map(String.init),
            text.dropFirst().hasPrefix(name), session.commands.contains(name), !session.skills.contains(name)
        else { return nil }
        return name
    }

    /// The state's word, for the header: nil for a new chat, and for one waiting on the person,
    /// idle or its turn ended, which the header in front of them has nothing to say about.
    public var stateWord: String? {
        guard chat != nil else { return nil }
        return switch model.state {
        case .working: "Working"
        case .needsYou: ChatWords.needsYou
        case .error: "Error"
        case .ended: Said.ended(nil)
        case .yourTurn, .idle: nil
        }
    }

    /// What the working line says: the open step's words and what it acts on, and since when; the
    /// open call's row, which the line speaks for while it runs (1a), so the row waits until it
    /// closes.
    public struct Working: Equatable, Sendable {
        public let words: String
        public let target: String
        public let since: Date
        public let row: Int?
    }

    /// How each row is drawn once its runs of steps and its ended turns' work are folded, the open
    /// step the working line speaks for in none of them.
    public var places: [ChatRuns.Place] {
        ChatRuns.places(model, holding: working?.row, open: opened, turnsOpen: turnsOpened)
    }

    /// Opens the line of a turn's work, or shuts it while it is open.
    public func toggle(_ worked: ChatRuns.Worked) {
        turnsOpened.formSymmetricDifference([worked.id])
    }

    /// Opens `run`, or shuts it while it is open.
    public func toggle(_ run: ChatRuns.Run) {
        let ids = run.rows.filter(model.rows.indices.contains).map { model.rows[$0].id }
        if run.open { opened.subtract(ids) } else { opened.formUnion(ids.prefix(1)) }
    }

    /// The working line while a turn is open and not waiting on the person: the open step, else
    /// "Working" since the person's message.
    public var working: Working? {
        guard model.turnOpen, !model.ended, model.state != .needsYou else { return nil }
        for (index, row) in model.rows.enumerated().reversed() {
            if case let .tool(tool) = row.kind, tool.state == .running {
                return Working(words: ChatWords.oneLine(tool.call.words ?? ""), target: ChatWords.oneLine(ChatWords.target(of: tool.call)), since: row.at, row: index)
            }
            if case .said = row.kind { return Working(words: ChatWords.working, target: "", since: row.at, row: nil) }
        }
        return Working(words: ChatWords.working, target: "", since: model.rows.last?.at ?? Date(), row: nil)
    }
}
