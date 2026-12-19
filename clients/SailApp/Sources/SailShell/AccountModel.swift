import Foundation
import Observation
import SailAPI

/// The Account page's state (`first-impressions-mockup.html`, section 2), with no view in it: who is signed in, as the flow says
/// it, then three groups, each the server's answer to its own call. The control plane: its address and how long the session has
/// left; out of reach, why, with Try again, which reads Trying while a check is under way; under three days left, Sign in again.
/// The person's passkeys (`GET /v1/passkeys`) and their keys (`GET /v1/agents` and `GET /v1/logins`), asked at once while the
/// page shows and taken as each answer lands, only the latest load's, for this sign-in; a group keeps its last answer, dimmed,
/// while the call that drew it fails. A removal asks first (``asks``), is said under way on its row, which takes no second
/// meanwhile, and its refusal is said under the row; Add key and Replace hand the Store a Key sheet its ``StoreLogin``
/// (``storesKey``). Signed out it says nothing: the welcome is a page of its own.
@Observable
@MainActor
package final class AccountModel {
    /// The harnesses the server lists and the person's logins: what the Keys group is drawn from.
    package struct KeyLists: Equatable, Sendable {
        package let agents: [KnownAgent]
        package let logins: [StoredLogin]
    }

    /// A row of the Passkeys or the Keys: what it names, its detail (that its removal is under way, while it is), why its last
    /// removal was refused, and what it offers: Add key or Replace, and Remove, off while its removal is under way.
    package struct Row: Equatable, Identifiable, Sendable {
        package let id: String
        package let title: String
        package let detail: String
        package let refused: [String]?
        package let store: String?
        package let removes: Bool
        package let removing: Bool
    }

    /// The question up before a removal: what it asks, and of which row.
    package struct Asked: Equatable, Sendable {
        package let question: AccountPage.Question
        package let row: String
    }

    @ObservationIgnored package let flow: AccountFlow

    /// What the flow says now, taken at each of its changes (``update()``): who is signed in, the account's menu's words, and
    /// whether a check or a person's action is under way.
    package private(set) var standing: SignedIn?
    package private(set) var content = UserMenuContent.signedOut
    package private(set) var busy = false
    package private(set) var flowActing = false
    /// The page shows: only then are the groups asked.
    package private(set) var showing = false

    /// What a group drew from its call.
    package private(set) var passkeys = AccountPage.Answered<[OwnPasskey]>()
    package private(set) var keys = AccountPage.Answered<KeyLists>()
    /// Why a removal of a row was refused, by the row's id, said under it.
    package private(set) var refusals: [String: [String]] = [:]
    /// The rows whose removal is under way, by id: each takes no second Remove meanwhile.
    package private(set) var removing: Set<String> = []
    /// The question asked now, and the key the Store a Key sheet up stores.
    package private(set) var asked: Asked?
    package private(set) var storing: StoreLogin?
    /// Why Sign in again was refused, said in the control plane's group; why Sign out was refused, under the person.
    package private(set) var signInLines: [String] = []
    package private(set) var signOutLines: [String] = []
    /// What storing a key said, under the keys.
    package private(set) var storedLine: String?

    /// The groups' last load and a person's last action: what a test awaits.
    @ObservationIgnored package private(set) var loading: Task<Void, Never>?
    @ObservationIgnored package private(set) var acting: Task<Void, Never>?
    /// Told each time a group takes an answer: what a test awaits of one group alone.
    @ObservationIgnored var onDrawn: @MainActor () -> Void = {}
    /// What runs before Sign out signs out, given the sign-out to go on with: the app's asks about unsaved text.
    @ObservationIgnored var beforeSignOut: @MainActor (_ signOut: @escaping @MainActor () -> Void) -> Void = { $0() }
    /// Puts the question up, Cancel its default, telling `answer` whether it was confirmed; false where it cannot be asked now.
    @ObservationIgnored package var asks: @MainActor (_ question: AccountPage.Question, _ answer: @escaping @MainActor (Bool) -> Void) -> Bool = { _, _ in false }
    /// Puts the Store a Key sheet up for `store`, sending by `client`; false where it cannot be shown now. The sheet tells
    /// ``stored(_:by:)`` what it stored and ``storeEnded()`` when it goes.
    @ObservationIgnored package var storesKey: @MainActor (_ store: StoreLogin, _ client: SailClient) -> Bool = { _, _ in false }
    /// Clears the clipboard, where it still held the key stored.
    @ObservationIgnored package var clearClipboard: @MainActor () -> Void = {}
    /// A theme chosen on the page.
    @ObservationIgnored package var onTheme: @MainActor (Appearance) -> Void = { _ in }
    @ObservationIgnored package var now: @MainActor () -> Date = { Date() }
    @ObservationIgnored package var clock = AccountPage.Clock()

    /// Whose groups these are, the control plane and the handle: another's are cleared.
    @ObservationIgnored private var whose: String?
    @ObservationIgnored private var era = 0
    /// The era the last Store a Key sheet was asked in; nil before any was.
    @ObservationIgnored private var storingEra: Int?
    /// How many loads were started: only the latest one's answers are taken.
    @ObservationIgnored private var loads = 0

    package init(flow: AccountFlow) {
        self.flow = flow
    }

    // MARK: What it says

    /// The control plane's address as the page names it, and as a key's sheet is told it.
    package var place: String {
        standing?.controlPlane.named ?? ""
    }

    package var email: String {
        (try? standing?.whoami.get())?.email ?? ""
    }

    package var ending: AccountPage.Ending? {
        standing.map { AccountPage.ending($0.until, now: now(), clock: clock) }
    }

    /// Sign in again shows: under three days left.
    package var offersSignInAgain: Bool {
        ending?.soon == true
    }

    /// What is said in the control plane's group: why the check could not confirm the session (out of reach in the page's own
    /// words), else why Sign in again was refused.
    package var planeLines: [String] {
        guard case let .failure(refusal)? = standing?.whoami else { return signInLines }
        return refusal.reason == .unreachable ? AccountPage.unreachable(at: place, on: .mac) : refusal.lines(on: .mac)
    }

    /// Try again's words where the control plane is out of reach: Trying while a check is under way.
    package var tryAgain: String? {
        guard !planeLines.isEmpty, planeLines == AccountPage.unreachable(at: place, on: .mac) else { return nil }
        return trying ? AccountPage.trying : Said.tryAgain
    }

    package var trying: Bool {
        content.plane == .reconnecting
    }

    package var passkeyRows: [AccountPage.PasskeyRow] {
        AccountPage.passkeyRows(passkeys.value ?? [], now: now(), clock: clock, on: .mac)
    }

    package var keyRows: [AccountPage.KeyRow] {
        keys.value.map { AccountPage.keyRows($0.agents, logins: $0.logins) } ?? []
    }

    /// The Passkeys' rows: each offers Remove.
    package var passkeyList: [Row] {
        passkeyRows.map { row in
            Row(id: row.id, title: row.label, detail: detail(row.id, row.said), refused: refusals[row.id], store: nil, removes: true, removing: removing.contains(row.id))
        }
    }

    /// The Keys' rows: Add key on a harness with no key, Replace on the key in use, Remove on each key.
    package var keyList: [Row] {
        keyRows.map { row in
            let store = row.stores ? row.login == nil ? AccountWords.addKey : AccountWords.replace : nil
            return Row(
                id: row.id, title: row.display, detail: detail(row.id, row.detail), refused: refusals[row.id], store: store,
                removes: row.removing != nil && row.login != nil, removing: removing.contains(row.id)
            )
        }
    }

    /// How many rows a group's head counts, once it has an answer.
    package var passkeyCount: Int? {
        passkeys.value.map { _ in passkeyRows.count }
    }

    package var keyCount: Int? {
        keys.value.map { _ in keyRows.count }
    }

    /// Everything the page says now, a line each, as the drive reads it.
    package var text: String {
        guard standing != nil else { return "" }
        var lines = [content.name, email, place, ending?.said ?? ""] + planeLines + [tryAgain].compactMap(\.self)
        lines += passkeyList.flatMap { row in ["\(row.title) · \(row.detail)"] + (row.refused ?? []) }
        lines += passkeys.failure ?? []
        lines += keyList.flatMap { row in ["\(row.title) · \(row.detail)"] + (row.refused ?? []) }
        lines += (keys.failure ?? []) + [storedLine].compactMap(\.self)
        return (lines + signOutLines).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// A row's detail: what it says, or that its removal is under way.
    private func detail(_ id: String, _ said: String) -> String {
        removing.contains(id) ? AccountPage.removing : said
    }

    // MARK: Showing and asking

    /// The page shown, or gone from view: gone, the load under way is stopped, and the refusals and what storing a key said are
    /// done with; shown again, the groups are asked again (``shown()``), and what came while it was gone is said.
    package func shows(_ shown: Bool) {
        guard shown != showing else { return }
        showing = shown
        guard !shown else { return }
        loading?.cancel()
        refusals = [:]
        storedLine = nil
    }

    /// Shown (the rail's Account, the menu's Account): the groups asked again.
    package func shown() {
        load(keepingSaid: true)
    }

    /// Asks the server for the groups' answers while someone is signed in and the page shows, all at once, each group taken as
    /// its own answer lands. The load before is stopped, and only the latest one's answers are taken, for this sign-in. A refusal
    /// under a row, and what storing a key said, are said until the next load but the one the page's showing asks: what they speak
    /// of may have changed since (a key removed, another sign-in).
    package func load(keepingSaid: Bool = false) {
        guard showing, let client = flow.client() else { return }
        loading?.cancel()
        loads += 1
        if !keepingSaid {
            refusals = [:]
            storedLine = nil
        }
        let load = Load(number: loads, era: era)
        loading = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { [weak self] in await self?.takePasskeys(from: client, in: load) }
                group.addTask { [weak self] in await self?.takeKeys(from: client, in: load) }
            }
        }
    }

    private struct Load: Sendable {
        let number: Int
        let era: Int
    }

    private func isLatest(_ load: Load) -> Bool {
        !Task.isCancelled && load.number == loads && load.era == era
    }

    private func takePasskeys(from client: SailClient, in load: Load) async {
        let answer = await Self.result { () async throws(SailError) in try await client.send(.passkeys).passkeys }
        guard isLatest(load) else { return }
        passkeys.take(answer, at: place)
        onDrawn()
    }

    /// The harnesses' and the keys' answers, taken together.
    private func takeKeys(from client: SailClient, in load: Load) async {
        let answer = await Self.result { () async throws(SailError) in
            KeyLists(agents: try await client.send(.knownAgents).agents, logins: try await client.send(.logins).logins)
        }
        guard isLatest(load) else { return }
        keys.take(answer, at: place)
        onDrawn()
    }

    private static func result<Value>(_ work: () async throws(SailError) -> Value) async -> Result<Value, SailError> {
        do throws(SailError) {
            return .success(try await work())
        } catch {
            return .failure(error)
        }
    }

    /// What the flow says now taken. Another sign-in clears the groups and asks again.
    package func update() {
        let standing = flow.standing, who = standing.map(Self.whose)
        self.standing = standing
        content = flow.menuContent
        busy = flow.busy
        flowActing = flow.isActing
        guard who != whose else { return }
        whose = who
        era += 1
        passkeys = .init()
        keys = .init()
        refusals = [:]
        removing = []
        signInLines = []
        storedLine = nil
        guard who != nil else { return }
        signOutLines = []
        load()
    }

    private static func whose(_ standing: SignedIn) -> String {
        standing.controlPlane.named + "\u{1F}" + standing.fde
    }

    // MARK: Acting

    /// Sign out, once ``beforeSignOut`` lets it (an unsaved file asks first), asking nothing else: what the sign-in opened on the
    /// runner lives on there, for the same person's next sign-in.
    package func signOut() {
        beforeSignOut { [weak self] in _ = self?.signOutRefusal() }
    }

    /// Signs out as ``signOut()`` does; the lines the refusal says when the vault would not forget the session, none otherwise.
    @discardableResult
    package func signOutRefusal() -> [String] {
        let refused = flow.signOut()
        update()
        signOutLines = refused?.lines(on: .mac) ?? []
        return signOutLines
    }

    /// Try again: who is signed in asked again, then the groups.
    package func askAgain() {
        acting = Task { [weak self] in
            await self?.flow.refresh()
            self?.load()
        }
    }

    /// Sign in again: the sign-in ceremony at this control plane, the page kept, a refusal said in the control plane's group; then
    /// the groups asked again, as the passkey signed in with is now This Mac's, and as an ask that ended during the ceremony was
    /// not handed over.
    package func signInAgainNow() {
        signInLines = []
        guard flow.signInAgain(refused: { [weak self] refusal in
            self?.signInLines = refusal.lines(on: .mac)
            self?.update()
        }) else { return }
        let underWay = flow.underWay
        acting = Task { [weak self] in
            await underWay?.value
            self?.load()
        }
        update()
    }

    /// Remove on row `id` (its button, or ⌘⌫ while it holds the keys) asks first; confirmed, its removal is sent, the row said as
    /// being removed and taking no second Remove until it answers, and its refusal said under the row, the row kept. Either way the
    /// groups are asked again. Whether it asked.
    @discardableResult
    package func remove(_ id: String) -> Bool {
        if let row = passkeyRows.first(where: { $0.id == id }) {
            return ask(row.removing, row: id) { (client) async throws(SailError) in _ = try await client.send(.removePasskey(id)) }
        }
        guard let row = keyRows.first(where: { $0.id == id }), let question = row.removing, let login = row.login else { return false }
        let harness = row.agent.harness
        return ask(question, row: id) { (client) async throws(SailError) in _ = try await client.send(.removeLogin(harness: harness, name: login)) }
    }

    private func ask(_ question: AccountPage.Question, row id: String, remove: @escaping @Sendable (SailClient) async throws(SailError) -> Void) -> Bool {
        guard asked == nil, storing == nil, !removing.contains(id), flow.client() != nil else { return false }
        asked = Asked(question: question, row: id)
        let era = era
        let up = asks(question) { [weak self] confirmed in
            guard let self else { return }
            guard era == self.era else { return asked = nil }
            answered(confirmed, row: id, remove: remove)
        }
        if !up { asked = nil }
        return up
    }

    private func answered(_ confirmed: Bool, row id: String, remove: @escaping @Sendable (SailClient) async throws(SailError) -> Void) {
        asked = nil
        guard confirmed, let client = flow.client() else { return }
        refusals[id] = nil
        removing.insert(id)
        let era = era
        acting = Task { [weak self] in
            let answer = await Self.result { () async throws(SailError) in try await remove(client) }
            guard let self, era == self.era else { return }
            removing.remove(id)
            load()
            if case let .failure(error) = answer { refusals[id] = AccountPage.lines(error, at: place) }
        }
    }

    /// Add key and Replace on row `id`: the Store a Key sheet for the row's harness, storing under the key it replaces.
    package func store(_ id: String) {
        guard asked == nil, storing == nil, let client = flow.client(), let lists = keys.value, let row = keyRows.first(where: { $0.id == id }), row.stores,
              let asked = StoreLogin(row.agent, logins: lists.logins, address: place, naming: row.login)
        else { return }
        storing = asked
        storingEra = era
        if !storesKey(asked, client) { storing = nil }
    }

    /// The Store a Key sheet went.
    package func storeEnded() {
        storing = nil
    }

    /// A key the sheet stored, by `client`: the clipboard cleared where it still holds the key, the key made the one new sessions
    /// take where the server did not make it so, as the New Session panel makes it, and the keys asked again; said under the keys
    /// until the page is left or the groups are asked again after the ask it starts.
    /// A sheet asked before another person signed in here says nothing of the new person's keys and asks nothing more.
    package func stored(_ stored: StoreLogin, by client: SailClient) {
        if case .stored(_, clearsClipboard: true) = stored.stage { clearClipboard() }
        guard storingEra.map({ $0 == self.era }) ?? true else { return }
        storedLine = stored.stored
        let era = era
        acting = Task { [weak self] in
            let inUse = await Self.inUse(stored, client)
            guard let self, era == self.era else { return }
            load()
            storedLine = inUse ? stored.stored : stored.notUsed
        }
    }

    /// A theme chosen on the page: the app's from now.
    package func chooseTheme(_ appearance: Appearance) {
        onTheme(appearance)
    }

    /// Whether the key just stored is the one a harness takes: the server made it the default as it stored it, or made it so when
    /// asked now.
    static func inUse(_ stored: StoreLogin, _ client: SailClient) async -> Bool {
        guard let use = stored.use else { return true }
        return (try? await client.send(use)) != nil
    }
}

/// What the Account page says beyond the words of ``AccountPage``, each once.
package enum AccountWords {
    package static let account = "Account", addKey = "Add key", replace = "Replace", remove = "Remove"
    package static let thisMac = "This Mac", theme = "Theme"
    /// What a terminal that wants the person does on this Mac, each a setting, and its two values.
    package static let terminalSound = "Play a sound when a terminal wants you", terminalNotices = "Notify when a terminal wants you"
    package static let onOrOff = [(value: true, title: "On"), (value: false, title: "Off")]
}
