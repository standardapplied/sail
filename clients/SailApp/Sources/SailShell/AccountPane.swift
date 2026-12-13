import AppKit
import SailAPI
import SailControls
import SailLook
import SailTerminalView
import SailWorkbench

/// The Account view (`first-impressions-mockup.html`, section 2): a header (the initial's 52 pt
/// disc, the name in Newsreader, the email under it, Sign Out at its trailing edge, where the
/// other pages put their action), then four groups, each a list frame. The control plane, headed as
/// every list is: its address and how long the session has left (its end in the tooltip); out
/// of reach, a banner in the group with Try Again, which reads Trying while a check is under way;
/// under three days left, the end in the warning ink and Sign In Again. Your
/// passkeys and your keys, each a list of the server's rows asked at once and drawn as its own
/// answer lands, the drawing mark in the frame until its first answer, the last answer dimmed while
/// the call that drew it fails, each refusal said where it happened. How you work (4l), after the
/// keys as in 4l: one row with Chat, Terminal and Both as segments, the server's choice chosen,
/// what failed said under it as under the other groups. No button here is primary. Signed out it shows nothing: the welcome is on Workspaces. Laid out whole by
/// arithmetic in a centred column (``column(width:)``), scrolling, mirrored right to left.
@MainActor
public final class AccountPane: NSView {
    static let groupGap = Look.Space.xxl, headGap = Look.Space.s, disc = 52.0, row = Look.Size.rowTwoLine, widest = 720.0
    static let refusalPadding = Look.Space.s, bannerFoot = Look.Space.m

    /// The harnesses the server lists and the person's logins: what the Keys group is drawn from.
    package struct KeyLists: Equatable, Sendable {
        package let agents: [KnownAgent]
        package let logins: [StoredLogin]
    }

    public let flow: AccountFlow
    public let signOut: SailButton

    /// The look it is drawn in; a new one repaints it.
    var look: Look {
        didSet { painter.changed(hidden: isHidden) }
    }

    private lazy var painter = PaintWhenShown { [unowned self] in self.paint() }

    /// How many times the pane was painted, wherever from: none while it is hidden at a change of
    /// look.
    package private(set) var lookPaints = 0

    /// What a group drew from its call.
    package private(set) var passkeys = AccountPage.Answered<[OwnPasskey]>()
    package private(set) var keys = AccountPage.Answered<KeyLists>()
    package private(set) var howYouWork = AccountPage.HowYouWork()
    /// Why a removal of a row was refused, by the row's id, said under it.
    package private(set) var refusals: [String: [String]] = [:]
    /// The groups' last load and a person's last action: what a test awaits.
    package private(set) var loading: Task<Void, Never>?
    package private(set) var acting: Task<Void, Never>?
    /// Told each time a group draws an answer: what a test awaits of one group alone.
    var onDrawn: @MainActor () -> Void = {}
    /// Told How you work as the server kept it after the person chose it here.
    var onPreference: @MainActor (FormPreference) -> Void = { _ in }
    /// Told who signed out with Sign Out here, gone for good rather than their sign-in ending.
    var onSignedOut: @MainActor (SignedIn) -> Void = { _ in }
    /// What runs before its Sign Out signs out, given the sign-out to go on with: the app's asks about unsaved text.
    var beforeSignOut: @MainActor (_ signOut: @escaping @MainActor () -> Void) -> Void = { $0() }
    /// The rows whose removal is under way, by id: each takes no second Remove meanwhile.
    package private(set) var removing: Set<String> = []
    /// Makes a key just stored the one new sessions take where the server did not, and New Session
    /// start with it: whether it is. The shell's is the New Session panel's own; none, nothing is.
    var useStored: (@MainActor (StoreLogin, SailClient) async -> Bool)?
    /// The question asked now, or the Store a Key sheet up.
    package private(set) var question: Sheet?
    package private(set) var loginSheet: LoginSheet?
    var now: @MainActor () -> Date = { Date() }
    var clock = AccountPage.Clock()
    var pasteboard = NSPasteboard.general

    private var signInLines: [String] = []
    private var signOutLines: [String] = []
    private var storedLine: String?
    /// Whose groups these are, the control plane and the handle: another's are cleared.
    private var whose: String?
    private var era = 0
    /// How many loads were started: only the latest one's answers are taken.
    private var loads = 0
    /// What the control plane's banner says now: it is made again only when that changes.
    private var bannerLines: [String]?
    /// The lists' width their rows were made for.
    private var listedAt = 0.0

    private let titleFont: TitleFont
    private let labels: LabelFont
    package let scroll: QuietScrollView
    private let page = AccountColumn()
    package let disc: Initial
    let heading = NSTextField(labelWithString: "")
    let email = NSTextField(labelWithString: "")
    let planeFrame = ListFrame(look: .light)
    /// Where the groups stand in the page: the control plane's frame, as wide as the column.
    package var groups: NSRect {
        planeFrame.frame
    }
    /// The control plane's list head, drawn as a list draws its own, and the hairline under it.
    private(set) var planeHead: HeadCell
    private let planeRule = NSView()
    private(set) var planeRow: AccountRowView
    let signInAgain: SailButton
    private(set) var banner: Banner?
    let workFrame = ListFrame(look: .light)
    private(set) var workRow: AccountRowView
    package let workChoice: Segments<FormPreference>
    package let workSaid = Words.wrapping()
    let passkeyFrame: ListFrame
    package let passkeyList: SailList
    let passkeyMark: BrandMark
    let passkeySaid = Words.wrapping()
    let keyFrame: ListFrame
    package let keyList: SailList
    let keyMark: BrandMark
    let keySaid = Words.wrapping()
    let outSaid = Words.wrapping()

    init(flow: AccountFlow, look: Look, title: TitleFont, labels: LabelFont) {
        self.flow = flow
        self.look = look
        titleFont = title
        self.labels = labels
        scroll = QuietScrollView(look: look)
        disc = Initial("", side: Self.disc, font: title.font(.title) as NSFont, mark: \.headerAvatar, look: look)
        signInAgain = SailButton("Sign In Again", kind: .secondary, size: .small, look: look, target: nil, action: nil)
        signOut = SailButton("Sign Out", kind: .secondary, icon: .out, look: look, target: nil, action: nil)
        passkeyList = SailList(rowStyle: .list, look: look, mono: labels)
        keyList = SailList(rowStyle: .list, look: look, mono: labels)
        passkeyFrame = ListFrame(scrolling: passkeyList, look: look)
        keyFrame = ListFrame(scrolling: keyList, look: look)
        passkeyMark = BrandMark(.drawing(label: nil), side: TilePaint.large, look: look, mono: labels)
        keyMark = BrandMark(.drawing(label: nil), side: TilePaint.large, look: look, mono: labels)
        planeRow = AccountRowView(.icon(.cloud), title: "", mono: true, direction: .leftToRight, look: look, labels: labels)
        planeHead = Self.head(AccountPage.controlPlane, look: look, labels: labels)
        workRow = AccountRowView(.icon(.layers), title: AccountPage.howYouWork, direction: .leftToRight, look: look, labels: labels)
        workChoice = Segments(FormPreference.allCases, chosen: nil, height: ButtonSize.small.height, look: look, said: AccountPage.form)
        super.init(frame: .zero)
        compose()
        show()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public func viewDidUnhide() {
        super.viewDidUnhide()
        painter.shown()
    }

    /// A new width makes the lists' rows again at the height their words wrap to there, the lists
    /// first given that width: a row is made as wide as its list is then.
    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        scroll.frame = bounds
        guard listWidth != listedAt else { return }
        for list in [passkeyList, keyList] { list.setFrameSize(NSSize(width: listWidth, height: Double(list.frame.height))) }
        relist()
    }

    /// Gone from view, the load under way is stopped and the refusals and what storing a key said
    /// are done with: shown again, the groups are asked again, and what came while it was hidden is
    /// said.
    override public func viewDidHide() {
        super.viewDidHide()
        loading?.cancel()
        refusals = [:]
        storedLine = nil
        howYouWork.forgetRefusal()
    }

    // MARK: What it says

    /// The control plane's address as the view names it, and as a key's sheet is told it.
    private var place: String {
        flow.standing?.controlPlane.named ?? ""
    }

    var ending: AccountPage.Ending? {
        flow.standing.map { AccountPage.ending($0.until, now: now(), clock: clock) }
    }

    var passkeyRows: [AccountPage.PasskeyRow] {
        AccountPage.passkeyRows(passkeys.value ?? [], now: now(), clock: clock, on: .mac)
    }

    var keyRows: [AccountPage.KeyRow] {
        keys.value.map { AccountPage.keyRows($0.agents, logins: $0.logins) } ?? []
    }

    /// What is said in the control plane's group under its row: why the check could not confirm the
    /// session (out of reach in the view's own words), else why Sign In Again was refused.
    var planeLines: [String] {
        guard case let .failure(refusal)? = flow.standing?.whoami else { return signInLines }
        return refusal.reason == .unreachable ? AccountPage.unreachable(at: place, on: .mac) : refusal.lines(on: .mac)
    }

    /// Everything the view says now, a line each, as the drive reads it.
    public var text: String {
        guard let standing = flow.standing else { return "" }
        let content = flow.menuContent
        var lines = [content.name, (try? standing.whoami.get())?.email ?? ""]
        let again: String? = banner?.action.map { $0.busyWord ?? $0.title }
        lines += [place, ending?.said ?? ""]
        lines += planeLines
        lines += again.map { [$0] } ?? []
        lines += passkeyRows.flatMap { row in ["\(row.label) · \(rowDetail(row.id, row.said))"] + (refusals[row.id] ?? []) }
        lines += passkeys.failure ?? []
        lines += keyRows.flatMap { row in ["\(row.display) · \(rowDetail(row.id, row.detail))"] + (refusals[row.id] ?? []) }
        lines += (keys.failure ?? []) + [storedLine].compactMap { $0 }
        lines += [howYouWork.chosen.map { "\(AccountPage.howYouWork) · \(AccountPage.form($0))" } ?? AccountPage.howYouWork] + howYouWork.said
        return (lines + signOutLines).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// A row's detail: what it says, or that its removal is under way.
    private func rowDetail(_ id: String, _ said: String) -> String {
        removing.contains(id) ? AccountPage.removing : said
    }

    // MARK: Asking

    /// Shown (the rail's Account, the menu's Account or Keys): the groups asked again.
    func shown() {
        load(keepingSaid: true)
    }

    /// Asks the server for the groups' answers while someone is signed in and the view is shown,
    /// all at once: their own passkeys, the harnesses it knows and their keys, each group drawn as
    /// its own answer lands. The load before is stopped, and only the latest one's answers are
    /// taken, for this sign-in; a group keeps its last answer until a call answers again. A refusal
    /// under a row, and what storing a key said, are said until the next load but the one the
    /// view's showing asks: what they speak of may have changed since (a key removed, another sign-in).
    func load(keepingSaid: Bool = false) {
        guard !isHiddenOrHasHiddenAncestor, let client = flow.client() else { return }
        loading?.cancel()
        loads += 1
        if !keepingSaid {
            refusals = [:]
            storedLine = nil
            howYouWork.forgetRefusal()
        }
        let load = (number: loads, era: era), saves = howYouWork.saves
        loading = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { [weak self] in await self?.takePasskeys(from: client, in: load) }
                group.addTask { [weak self] in await self?.takeKeys(from: client, in: load) }
                group.addTask { [weak self] in await self?.takeWork(from: client, in: load, asked: saves) }
            }
        }
    }

    private func isLatest(_ load: (number: Int, era: Int)) -> Bool {
        !Task.isCancelled && load.number == loads && load.era == era
    }

    private func takePasskeys(from client: SailClient, in load: (number: Int, era: Int)) async {
        await take(\.passkeys, in: load) { () async throws(SailError) in try await client.send(.passkeys).passkeys }
    }

    /// The harnesses' and the keys' answers, drawn together.
    private func takeKeys(from client: SailClient, in load: (number: Int, era: Int)) async {
        await take(\.keys, in: load) { () async throws(SailError) in
            KeyLists(agents: try await client.send(.knownAgents).agents, logins: try await client.send(.logins).logins)
        }
    }

    /// How you work's answer, dropped when a save was asked since the load began (`asked` saves then);
    /// taken, the way it names is how the app works from now on, as a choice here is.
    private func takeWork(from client: SailClient, in load: (number: Int, era: Int), asked: Int) async {
        await takeAnswer(in: load) { () async throws(SailError) in try await client.send(.preferences) } then: { answer in
            guard howYouWork.loaded(answer, asked: asked, at: place), case let .known(form)? = try? answer.get().sessionForm else { return }
            onPreference(form)
        }
    }

    /// A group's answer, drawn when it is the latest load's.
    private func take<Value>(
        _ group: ReferenceWritableKeyPath<AccountPane, AccountPage.Answered<Value>>, in load: (number: Int, era: Int), _ work: @Sendable () async throws(SailError) -> Value
    ) async {
        await takeAnswer(in: load, work) { self[keyPath: group].take($0, at: place) }
    }

    /// `work`'s answer, taken by `then` and drawn when it is the latest load's.
    private func takeAnswer<Value>(
        in load: (number: Int, era: Int), _ work: @Sendable () async throws(SailError) -> Value, then take: (Result<Value, SailError>) -> Void
    ) async {
        let answer = await Self.result(work)
        guard isLatest(load) else { return }
        take(answer)
        show()
        onDrawn()
    }

    private static func result<Value>(_ work: () async throws(SailError) -> Value) async -> Result<Value, SailError> {
        do throws(SailError) {
            return .success(try await work())
        } catch {
            return .failure(error)
        }
    }

    // MARK: Acting

    /// Signs out once ``beforeSignOut`` lets it (an unsaved file asks first), asking nothing else:
    /// what the sign-in opened on the runner lives on there, for the same person's next sign-in.
    @objc public func signOutHere(_: Any?) {
        beforeSignOut { [weak self] in _ = self?.signOutRefusal() }
    }

    /// Signs out as ``signOutHere(_:)`` does; the lines the refusal says when the vault would not
    /// forget the session, none otherwise.
    @discardableResult
    func signOutRefusal() -> [String] {
        let leaving = flow.standing, refused = flow.signOut()
        if let leaving, flow.standing == nil { onSignedOut(leaving) }
        signOutLines = refused?.lines(on: .mac) ?? []
        whose = flow.standing.map(Self.whose)
        show()
        return signOutLines
    }

    /// Try Again: who is signed in asked again, then the groups.
    @objc func tryAgain(_: Any?) {
        acting = Task { [weak self] in
            await self?.flow.refresh()
            self?.load()
        }
    }

    /// Sign In Again: the sign-in ceremony at this control plane, the view kept, a refusal said in
    /// the control plane's group; then the groups asked again, as the passkey signed in with is now
    /// This Mac's, and as an ask that ended during the ceremony was not handed over.
    @objc func signInAgainNow(_: Any?) {
        signInLines = []
        guard flow.signInAgain(refused: { [weak self] refusal in
            self?.signInLines = refusal.lines(on: .mac)
            self?.show()
        }) else { return }
        let underWay = flow.underWay
        acting = Task { [weak self] in
            await underWay?.value
            self?.load()
        }
        show()
    }

    /// Remove on a row asks first, Cancel the default; confirmed, `remove` is sent, the row said as
    /// being removed and taking no second Remove until it answers, and its refusal said under the
    /// row, the row kept. Either way the groups are asked again.
    private func ask(_ asked: AccountPage.Question, row id: String, remove: @escaping @Sendable (SailClient) async throws(SailError) -> Void) {
        guard let window, question == nil, loginSheet == nil, !removing.contains(id), flow.client() != nil else { return }
        let sheet = Sheet(title: asked.title, body: asked.body, confirm: "Remove", kind: .destructive, look: look, titleFont: titleFont)
        question = sheet
        sheet.ask(on: window) { [weak self] confirmed in
            guard let self else { return }
            question = nil
            guard confirmed, let client = flow.client() else { return }
            refusals[id] = nil
            removing.insert(id)
            show()
            let era = self.era
            acting = Task { [weak self] in
                let answer = await Self.result { () async throws(SailError) in try await remove(client) }
                guard let self, era == self.era else { return }
                removing.remove(id)
                load()
                if case let .failure(error) = answer { refusals[id] = AccountPage.lines(error, at: place) }
                show()
            }
        }
    }

    /// Add Key and Replace: the Store a Key sheet for the row's harness, storing under the key it
    /// replaces. Once stored, the clipboard is cleared where it still holds the key, the key is made
    /// the one new sessions take where the server did not make it so, as the New Session panel makes
    /// it, and the keys asked again.
    private func storeKey(_ row: AccountPage.KeyRow) {
        guard let window, question == nil, loginSheet == nil, let client = flow.client(), let lists = keys.value,
              let asked = StoreLogin(row.agent, logins: lists.logins, address: place, naming: row.login)
        else { return }
        let width = min(LoginSheet.width, Double(window.contentLayoutRect.width) - 2 * LoginSheet.inset)
        let sheet = LoginSheet(asked, width: width, direction: userInterfaceLayoutDirection, look: look, titleFont: titleFont, mono: labels, pasteboard: pasteboard)
        sheet.send = { endpoint in await Self.result { () async throws(SailError) in try await client.send(endpoint) } }
        sheet.onStored = { [weak self] stored in self?.stored(stored, by: client) }
        sheet.onEnd = { [weak self, weak sheet] in
            guard let self, loginSheet === sheet else { return }
            loginSheet = nil
        }
        loginSheet = sheet
        window.beginSheet(sheet)
    }

    /// A key the sheet stored, by `client`: said under the keys until the view is left or the groups
    /// are asked again after the ask it starts.
    package func stored(_ stored: StoreLogin, by client: SailClient) {
        if case .stored(_, clearsClipboard: true) = stored.stage { pasteboard.clearContents() }
        storedLine = stored.stored
        let era = self.era
        acting = Task { [weak self] in
            let inUse = await self?.useStored?(stored, client)
            guard let self, era == self.era else { return }
            load()
            storedLine = inUse == false ? stored.notUsed : stored.stored
            show()
        }
    }

    /// The person chose `form` in How you work: kept by the server, the row drawn from its answer,
    /// the server's choice put back when it fails.
    private func choose(_ form: FormPreference) {
        guard let client = flow.client(), let kept = howYouWork.choose(form) else { return show() }
        let era = self.era
        show()
        acting = Task { [weak self] in
            let answer = await Self.result { () async throws(SailError) in try await client.send(try .setPreferences(kept)) }
            guard let self, era == self.era else { return }
            howYouWork.saved(answer, at: place)
            if case let .known(form)? = try? answer.get().sessionForm { onPreference(form) }
            show()
        }
    }

    // MARK: Drawing

    private static func whose(_ standing: SignedIn) -> String {
        standing.controlPlane.named + "\u{1F}" + standing.fde
    }

    /// Draws what the flow and the groups know now. Another sign-in clears the groups and asks again.
    package func show() {
        let standing = flow.standing, who = standing.map(Self.whose)
        if who != whose {
            whose = who
            era += 1
            passkeys = .init()
            keys = .init()
            howYouWork = .init()
            refusals = [:]
            removing = []
            signInLines = []
            storedLine = nil
            if who != nil { signOutLines = [] }
            if who != nil { load() }
        }
        let content = flow.menuContent
        heading.attributedStringValue = words(content.name, titleFont.font(.pageTitle) as NSFont, look.text, cut: true)
        disc.name = content.name
        email.attributedStringValue = words((try? standing?.whoami.get())?.email ?? "", .interface(.small), look.textTertiary, cut: true)
        showPlane(content.plane)
        showWork()
        relist()
        showGroup(passkeys, frame: passkeyFrame, list: passkeyList, mark: passkeyMark, said: passkeySaid, extra: nil)
        showGroup(keys, frame: keyFrame, list: keyList, mark: keyMark, said: keySaid, extra: storedLine)
        outSaid.attributedStringValue = refusalWords(signOutLines, look: look)
        outSaid.isHidden = signOutLines.isEmpty
        signOut.isEnabled = !flow.isActing
        needsLayout = true
        page.needsLayout = true
    }

    /// The control plane's row, Sign In Again, and its banner: the banner made again only when what
    /// it says, or the look, changes, so a check keeps Try Again, and its focus; Try Again reads
    /// Trying while a check is under way.
    private func showPlane(_ plane: UserMenuContent.Plane?) {
        let ending = self.ending, lines = planeLines
        planeRow.removeFromSuperview()
        planeRow = AccountRowView(.icon(.cloud), title: place, mono: true, detail: ending?.said ?? "", warns: ending?.soon == true, direction: userInterfaceLayoutDirection, look: look, labels: labels)
        planeRow.detail.tip = ending?.until
        planeFrame.addSubview(planeRow, positioned: .below, relativeTo: nil)
        if lines != bannerLines {
            bannerLines = lines
            banner?.removeFromSuperview()
            banner = lines.first.map { first in
                let again = lines == AccountPage.unreachable(at: place, on: .mac) ? SailButton("Try Again", kind: .secondary, size: .small, look: look, target: self, action: #selector(tryAgain(_:))) : nil
                let rest = lines.dropFirst().joined(separator: " ")
                let made = Banner(.error, title: first, line: rest.isEmpty ? nil : rest, action: again, look: look)
                planeFrame.addSubview(made)
                return made
            }
        }
        let trying = plane == .reconnecting ? AccountPage.trying : nil
        if let again = banner?.action, again.busyWord != trying { again.fly(trying) }
        banner?.action?.isEnabled = !flow.busy
        signInAgain.isHidden = ending?.soon != true
        signInAgain.isEnabled = !flow.isActing
        planeRow.controls = planeControls.map(\.intrinsicContentSize)
    }

    /// How you work's row: its segments the server's choice, or the one being saved, taking no click
    /// until a choice can be made; its frame dimmed as a group's is, and why a load or a save failed
    /// said under it.
    private func showWork() {
        workRow.removeFromSuperview()
        workRow = AccountRowView(.icon(.layers), title: AccountPage.howYouWork, direction: userInterfaceLayoutDirection, look: look, labels: labels)
        workFrame.addSubview(workRow, positioned: .below, relativeTo: nil)
        workFrame.alphaValue = howYouWork.answered.dimmed ? Look.dim : 1
        workSaid.attributedStringValue = refusalWords(howYouWork.said, look: look)
        workSaid.isHidden = howYouWork.said.isEmpty
        workChoice.chosen = howYouWork.chosen
        workChoice.isEnabled = howYouWork.choosable
        workChoice.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        workRow.controls = [workChoice.fittingSize]
    }

    /// The control plane row's controls: Sign In Again, while shown.
    private var planeControls: [NSView] {
        signInAgain.isHidden ? [] : [signInAgain]
    }

    /// Remove in a row's ⋯ and on ⌘⌫: off while that row's removal is under way.
    private func removal(of id: String, asking ask: @escaping @MainActor () -> Void) -> SailList.Action {
        SailList.Action("Remove", key: "\u{8}", modifiers: .command, onRow: false, destructive: true, enabled: { [weak self] in self?.removing.contains(id) == false }, run: ask)
    }

    /// The lists' rows made again for the column's width, which their words wrap to.
    private func relist() {
        listedAt = listWidth
        passkeyList.entries = passkeyEntries
        keyList.entries = keyEntries
    }

    private var passkeyEntries: [SailList.Entry] {
        [.head(AccountPage.passkeysHead, count: passkeys.value.map { _ in passkeyRows.count })] + passkeyRows.flatMap { row -> [SailList.Entry] in
            let remove = removal(of: row.id) { [weak self] in
                self?.ask(row.removing, row: row.id) { (client) async throws(SailError) in _ = try await client.send(.removePasskey(row.id)) }
            }
            let detail = rowDetail(row.id, row.said), width = rowWidth(in: listWidth, actions: passkeyList.actionsColumn ?? 0)
            let voice = "\(row.label), \(detail)"
            let made = { self.rowView(.icon(.fingerprint), title: row.label, detail: detail, width: width) }
            let item = SailList.Item(id: row.id, name: row.label, voice: voice, content: made(), actions: [remove], height: made().height)
            return [.item(item)] + refused(row.id)
        }
    }

    private var keyEntries: [SailList.Entry] {
        [.head(AccountPage.keysHead, count: keys.value.map { _ in keyRows.count })] + keyRows.flatMap { row -> [SailList.Entry] in
            let store = row.stores ? SailList.Action(row.login == nil ? "Add Key" : "Replace", run: { [weak self] in self?.storeKey(row) }) : nil
            var actions = [store].compactMap(\.self)
            if let asked = row.removing, let login = row.login {
                actions.append(removal(of: row.id) { [weak self] in
                    self?.ask(asked, row: row.id) { (client) async throws(SailError) in _ = try await client.send(.removeLogin(harness: row.agent.harness, name: login)) }
                })
            }
            let offered = row.login == nil ? store : nil, detail = rowDetail(row.id, row.detail)
            let width = rowWidth(in: listWidth, actions: offered == nil ? keyList.actionsColumn ?? 0 : 0)
            let made = { self.rowView(.letters(row.monogram), title: row.display, detail: detail, offer: offered, width: width) }
            let item = SailList.Item(
                id: row.id, name: row.display, voice: "\(row.display), \(detail)", content: made(), actions: actions, height: made().height, full: offered != nil
            )
            return [.item(item)] + refused(row.id)
        }
    }

    /// A row of a list, made each time its list asks, `width` wide and as tall as that makes it: an
    /// always-shown button of its own runs `offer`.
    private func rowView(_ mark: AccountRowView.Mark, title: String, detail: String, offer: SailList.Action? = nil, width: Double) -> AccountRowView {
        let row = AccountRowView(mark, title: title, detail: detail, direction: userInterfaceLayoutDirection, look: look, labels: labels)
        if let offer {
            let run = Run(offer)
            let button = SailButton(offer.title, kind: .secondary, size: .small, icon: .plus, look: look, target: run, action: #selector(Run.go(_:)))
            button.setAccessibilityLabel("\(offer.title), \(title)")
            row.offer(button, keeping: run)
        }
        row.height = Self.height(of: row.fit(width: width))
        return row
    }

    /// The room a list keeps for its rows' own buttons, so its rows' words wrap at one width: the
    /// widest row's (`titles`, then ⋯), as Workspaces measures its own.
    private func actionsColumn(_ titles: [String]) -> Double {
        let more = SailButton(icon: .more, label: "More", size: .small, look: look, target: nil, action: nil)
        return WorkspaceLine.actionsColumn(titles.map { SailButton($0, kind: .secondary, size: .small, look: look, target: nil, action: nil) } + [more])
    }

    /// The refusal of row `id`'s removal, as words under its words, wrapped to the row, that the
    /// keys pass.
    private func refused(_ id: String) -> [SailList.Entry] {
        guard let lines = refusals[id] else { return [] }
        let width = rowWidth(in: listWidth, actions: 0), said = underTheWords(refusalWords(lines, look: look))
        let height = Double(ceil(said.boundingRect(with: NSSize(width: width - 2 * NSTextField.labelPadding, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height))
        let item = SailList.Item(
            id: id + "\u{1F}refused", name: "", voice: lines.joined(separator: " "), content: Self.wrapped(said, width: width), height: height + 2 * Self.refusalPadding, full: true, inert: true
        )
        return [.item(item)]
    }

    /// `said` from where the rows' words start, as the control plane's banner stands, in the view's
    /// direction: a label's own 2 pt inside its frame less.
    private func underTheWords(_ said: NSAttributedString) -> NSAttributedString {
        let under = NSMutableAttributedString(attributedString: said), start = AccountRowView.tile + AccountRowView.gap - NSTextField.labelPadding, style = NSMutableParagraphStyle()
        if userInterfaceLayoutDirection == .rightToLeft {
            style.alignment = .right
            style.tailIndent = -start
        } else {
            style.firstLineHeadIndent = start
            style.headIndent = start
        }
        under.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: under.length))
        return under
    }

    private static func wrapped(_ said: NSAttributedString, width: Double) -> NSTextField {
        let field = Words.wrapping()
        field.attributedStringValue = said
        field.preferredMaxLayoutWidth = width
        return field
    }

    private func showGroup<Value>(_ answered: AccountPage.Answered<Value>, frame: ListFrame, list: SailList, mark: BrandMark, said: NSTextField, extra: String?) {
        mark.isHidden = !answered.waiting
        frame.alphaValue = answered.dimmed ? Look.dim : 1
        let failure = answered.failure ?? []
        let told = NSMutableAttributedString(attributedString: refusalWords(failure, look: look))
        if let extra { told.append(words((failure.isEmpty ? "" : "\n") + extra, .interface(.small), look.textSecondary)) }
        said.attributedStringValue = told
        said.isHidden = told.length == 0
    }

    private func words(_ text: String, _ font: NSFont, _ ink: Tint, cut: Bool = false) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = cut ? .byTruncatingTail : .byWordWrapping
        style.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor(ink), .paragraphStyle: style])
    }

    private func paint() {
        lookPaints += 1
        layer?.backgroundColor = NSColor(look.canvas).cgColor
        scroll.look = look
        disc.look = look
        planeRule.layer?.backgroundColor = NSColor(look.gridLine).cgColor
        let head = Self.head(AccountPage.controlPlane, look: look, labels: labels)
        head.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        planeFrame.replaceSubview(planeHead, with: head)
        planeHead = head
        for button in [signInAgain, signOut] { button.look = look }
        for frame in [planeFrame, workFrame, passkeyFrame, keyFrame] { frame.look = look }
        workChoice.look = look
        for list in [passkeyList, keyList] { list.look = look }
        for mark in [passkeyMark, keyMark] { mark.look = look }
        question?.look = look
        loginSheet?.look = look
        bannerLines = nil
        show()
    }

    private func compose() {
        wantsLayer = true
        scroll.documentView = page
        addSubview(scroll)
        planeFrame.height = nil
        workFrame.height = nil
        workFrame.addSubview(workChoice)
        workChoice.onChoose = { [weak self] form in self?.choose(form) }
        planeRule.wantsLayer = true
        for view in [planeHead, planeRule, signInAgain] as [NSView] { planeFrame.addSubview(view) }
        passkeyFrame.addSubview(passkeyMark)
        keyFrame.addSubview(keyMark)
        for list in [passkeyList, keyList] {
            list.primaryElsewhere = true
            list.returnKeyShown = false
        }
        passkeyList.actionsColumn = actionsColumn([])
        keyList.actionsColumn = actionsColumn(["Replace"])
        for label in [heading, email] {
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
        }
        let views: [NSView] = [disc, heading, email, signOut, outSaid, planeFrame, passkeyFrame, passkeySaid, keyFrame, keySaid, workFrame, workSaid]
        views.forEach(page.addSubview)
        signInAgain.target = self
        signInAgain.action = #selector(signInAgainNow(_:))
        signOut.target = self
        signOut.action = #selector(signOutHere(_:))
        paint()
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        scroll.frame = bounds
        let width = Double(scroll.contentSize.width)
        if Double(page.frame.width) != width { page.setFrameSize(NSSize(width: width, height: page.frame.height)) }
        let height = max(lay(), Double(scroll.contentSize.height))
        if Double(page.frame.height) != height { page.setFrameSize(NSSize(width: width, height: height)) }
    }

    /// The width of a list's rows: the column's, less the frame's hairlines.
    private var listWidth: Double {
        columnWidth - 2 * Look.hairline
    }

    private var columnWidth: Double {
        Self.column(width: Double(scroll.contentSize.width)).width
    }

    /// The column of a page `width` wide: at most ``widest``, centred, the page's padding beside it
    /// at least. Account alone is a centred column; the Workspaces pages take their width.
    package static func column(width: Double) -> (x: Double, width: Double) {
        let column = min(widest, max(width - 2 * PageColumn.padding.sides, 1))
        return ((width - column) / 2, column)
    }

    /// Every frame of the column, top to bottom, left to right then turned about the page's middle
    /// right to left; the column's height.
    private func lay() -> Double {
        let (x, width) = Self.column(width: Double(scroll.contentSize.width))
        var y = PageColumn.padding.top
        let pageWidth = Double(page.bounds.width)
        func put(_ view: NSView, _ rect: NSRect) {
            let frame = mirrored(rect, inWidth: pageWidth)
            if view.frame != frame { view.frame = frame }
        }
        func line(_ label: NSTextField, width: Double) -> Double {
            Double(ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10000)).height ?? 0))
        }
        let button = signOut.intrinsicContentSize
        put(disc, NSRect(x: x, y: y, width: Self.disc, height: Self.disc))
        put(signOut, signOut.frame(forAlignmentRect: NSRect(
            x: x + width - Double(button.width), y: y + (Self.disc - Double(button.height)) / 2, width: Double(button.width), height: Double(button.height)
        )))
        let text = x + Self.disc + Look.Space.l, textWidth = max(width - Self.disc - Look.Space.l - Double(button.width) - PageColumn.headGap, 1)
        let headingHeight = line(heading, width: textWidth)
        let (sub, subHeight) = email.stringValue.isEmpty ? (0.0, 0.0) : (5.0, line(email, width: textWidth))
        let top = y + (Self.disc - headingHeight - sub - subHeight) / 2
        put(heading, NSRect(x: text, y: top, width: textWidth, height: headingHeight))
        put(email, NSRect(x: text, y: top + headingHeight + sub, width: textWidth, height: subHeight))
        y += Self.disc
        y = said(outSaid, y: y, x: x, width: width, put: put, line: line) + Self.groupGap
        y = group(planeFrame, y: y, x: x, width: width, put: put) { inner in self.layPlane(width: inner) } + Self.groupGap
        y = group(passkeyFrame, y: y, x: x, width: width, put: put) { inner in self.layList(passkeyList, in: passkeyFrame, mark: passkeyMark, width: inner) }
        y = said(passkeySaid, y: y, x: x, width: width, put: put, line: line) + Self.groupGap
        y = group(keyFrame, y: y, x: x, width: width, put: put) { inner in self.layList(keyList, in: keyFrame, mark: keyMark, width: inner) }
        y = said(keySaid, y: y, x: x, width: width, put: put, line: line) + Self.groupGap
        y = group(workFrame, y: y, x: x, width: width, put: put) { inner in self.lay(self.workRow, controls: [self.workChoice], width: inner, y: 1) }
        y = said(workSaid, y: y, x: x, width: width, put: put, line: line)
        return y + PageColumn.padding.bottom
    }

    /// A group's frame holding what `inner` lays out at its width; where it ends.
    private func group(_ frame: ListFrame, y: Double, x: Double, width: Double, put: (NSView, NSRect) -> Void, inner: (Double) -> Double) -> Double {
        let height = inner(width - 2 * Look.hairline)
        put(frame, NSRect(x: x, y: y, width: width, height: height + 2 * Look.hairline))
        return y + height + 2 * Look.hairline
    }

    /// A list head as every list draws its own, for a group that is no list.
    private static func head(_ title: String, look: Look, labels: LabelFont) -> HeadCell {
        HeadCell(title, count: nil, icon: nil, at: (RowStyle.list.leading, nil), look: look, mono: labels, hairline: false)
    }

    /// What a group's answers said under its frame, wrapped to the column, while it says anything; where it ends.
    private func said(_ label: NSTextField, y: Double, x: Double, width: Double, put: (NSView, NSRect) -> Void, line: (NSTextField, Double) -> Double) -> Double {
        guard !label.isHidden else { return y }
        let height = line(label, min(width, 560))
        put(label, NSRect(x: x, y: y + Self.headGap, width: min(width, 560), height: height))
        return y + Self.headGap + height
    }

    /// The control plane's row inside its frame, `width` wide, its controls where the row's
    /// ``AccountRowView/fit(width:)`` puts them, and the banner under it; its height.
    private func layPlane(width: Double) -> Double {
        func at(_ rect: NSRect) -> NSRect {
            mirrored(rect, inWidth: width + 2 * Look.hairline)
        }
        let headed = RowStyle.list.head + 1
        planeHead.frame = at(NSRect(x: 1, y: 1, width: width, height: RowStyle.list.head))
        planeRule.frame = at(NSRect(x: 1, y: 1 + RowStyle.list.head, width: width, height: 1))
        let height = lay(planeRow, controls: planeControls, width: width, y: 1 + headed)
        guard let banner else { return headed + height }
        let start = RowStyle.list.leading + AccountRowView.tile + AccountRowView.gap, bannerWidth = max(width - start - RowStyle.list.trailing, 1)
        banner.frame = NSRect(x: 0, y: 0, width: bannerWidth, height: 10)
        let bannerHeight = Double(banner.intrinsicContentSize.height)
        banner.frame = at(NSRect(x: 1 + start, y: 1 + headed + height, width: bannerWidth, height: bannerHeight))
        return headed + height + bannerHeight + Self.bannerFoot
    }

    /// `row` from `y` in a frame `width` wide inside its hairlines, `controls` where its
    /// ``AccountRowView/fit(width:)`` puts them; its height.
    private func lay(_ row: AccountRowView, controls: [NSView], width: Double, y: Double) -> Double {
        let lead = 1 + RowStyle.list.leading, rowWidth = rowWidth(in: width, actions: 0), fit = row.fit(width: rowWidth)
        let height = Self.height(of: fit), top = y + (height - fit.height) / 2
        row.frame = mirrored(NSRect(x: lead, y: top, width: rowWidth, height: fit.height), inWidth: width + 2 * Look.hairline)
        for (control, box) in zip(controls, fit.controls) {
            control.frame = mirrored(control.frame(forAlignmentRect: box.offsetBy(dx: lead, dy: top)), inWidth: width + 2 * Look.hairline)
        }
        return height
    }

    /// A row's height in its list: its words and controls between the page's 9 pt padding, at least
    /// the page's 56 pt.
    private static func height(of fit: AccountRowView.Fit) -> Double {
        max(Self.row, fit.height + 2 * AccountRowView.padding)
    }

    /// The width a row's words and controls are given in a list `width` wide, past `actions` kept
    /// for the list's own.
    private func rowWidth(in width: Double, actions: Double) -> Double {
        max(width - 2 * RowStyle.list.margin - RowStyle.list.leading - RowStyle.list.trailing - actions, 1)
    }

    /// A list's head and rows in its frame, which holds them at their height, and the drawing mark
    /// under its head while its first answer is awaited; their height.
    private func layList(_ list: SailList, in frame: ListFrame, mark: BrandMark, width: Double) -> Double {
        let rows = list.entries.indices.reduce(0.0) { $0 + Double(list.tableView(list, heightOfRow: $1)) }
        let height = rows + (mark.isHidden ? 0 : Self.row)
        if frame.height != height { frame.height = height }
        mark.frame = NSRect(x: Look.hairline + (width - TilePaint.large) / 2, y: Look.hairline + rows + (Self.row - TilePaint.large) / 2, width: TilePaint.large, height: TilePaint.large)
        return height
    }
}

/// The column the Account view scrolls: flipped, its views laid out by the view.
@MainActor
final class AccountColumn: NSView {
    override var isFlipped: Bool {
        true
    }
}

/// A row of the Account view, as the page's `.li` draws it: a 28 pt tile in 6 pt corners holding an
/// icon or a harness's monogram, the title (mono for an address), the detail
/// under it in the tertiary ink (the warning's when it warns), and controls at its trailing edge
/// whatever the pointer does: a button of its own (Add Key), or those its view lays out by
/// ``fit(width:)`` (the control plane's state and Sign In Again). Its words are read whole: the
/// controls stand beside them while the title fits beside them, else on a line under them, and the
/// detail wraps to the words' width. Mirrored right to left.
@MainActor
final class AccountRowView: NSView {
    enum Mark: Equatable {
        case icon(LineIcon), letters(String)
    }

    /// Where a row's words and controls stand in it, left to right: the words' width and top, each
    /// control's box, and the row's height less its padding.
    struct Fit {
        let words: Double
        let top: Double
        let controls: [NSRect]
        let height: Double
    }

    static let tile = TilePaint.large, gap = Look.Space.m, lineGap = Look.Space.xs, padding = Look.Space.s

    let mark: Mark
    let title = NSTextField(labelWithString: "")
    let detail = Words.wrapping()
    /// Its controls by size, at its trailing edge or under its words: its own button's, or those its
    /// view lays out.
    var controls: [NSSize] = [] {
        didSet { needsLayout = true }
    }

    /// The height its list's row gives it, all of which it takes.
    var height = 0.0
    private(set) var offered: SailButton?
    private var keep: AnyObject?
    private let look: Look
    private let labels: LabelFont
    private let mono: Bool

    init(
        _ mark: Mark, title words: String, mono: Bool = false, detail said: String = "", warns: Bool = false, direction: NSUserInterfaceLayoutDirection,
        look: Look, labels: LabelFont
    ) {
        self.mark = mark
        self.look = look
        self.labels = labels
        self.mono = mono
        super.init(frame: .zero)
        userInterfaceLayoutDirection = direction
        let titleFont = mono ? labels.font(.code) as NSFont : NSFont.interface(.label.weighted(.medium))
        title.attributedStringValue = Draw.text(words, titleFont, look.text).cut(.byTruncatingTail)
        title.maximumNumberOfLines = 1
        title.lineBreakMode = .byTruncatingTail
        let style = NSMutableParagraphStyle()
        style.alignment = direction == .rightToLeft ? .right : .left
        let ink = warns ? Tint(look.warning) : look.textTertiary
        detail.attributedStringValue = NSAttributedString(string: said, attributes: [.font: NSFont.interface(.small), .foregroundColor: NSColor(ink), .paragraphStyle: style])
        [title, detail].forEach(addSubview)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// `button` its one control, in its direction, `keeping` what it runs.
    func offer(_ button: SailButton, keeping run: AnyObject) {
        offered = button
        keep = run
        button.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        addSubview(button)
        controls = [button.intrinsicContentSize]
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    private var titleLine: Double {
        Double(ceil(title.attributedStringValue.size().height))
    }

    private var titleWidth: Double {
        Double(ceil(title.attributedStringValue.size().width))
    }

    /// The detail's height, `width` wide: none when it says nothing, so the title stands alone.
    private func detailHeight(_ width: Double) -> Double {
        guard !detail.stringValue.isEmpty else { return 0 }
        return Double(ceil(detail.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width + 2 * NSTextField.labelPadding, height: 10000)).height ?? 0))
    }

    /// Its words and ``controls`` `width` wide: the controls `Look.Space.s` apart at the trailing
    /// edge while the title fits whole beside them, else from the words' start on a line under them.
    func fit(width: Double) -> Fit {
        let start = Self.tile + Self.gap, sizes = controls
        let row = sizes.reduce(0.0) { $0 + Double($1.width) } + Double(max(sizes.count - 1, 0)) * Look.Space.s
        let beside = sizes.isEmpty || titleWidth + Self.gap + row <= width - start
        let words = max(width - start - (sizes.isEmpty || !beside ? 0 : row + Self.gap), 1)
        let said = detailHeight(words), block = titleLine + (said > 0 ? Self.lineGap + said : 0), tallest = sizes.map { Double($0.height) }.max() ?? 0
        let whole = beside ? block : block + Look.Space.s + tallest, height = max(Self.tile, whole, tallest)
        let top = (height - whole) / 2
        var x = beside ? width - row : start
        let boxes = sizes.map { size -> NSRect in
            let y = beside ? (height - Double(size.height)) / 2 : top + block + Look.Space.s
            defer { x += Double(size.width) + Look.Space.s }
            return NSRect(x: x, y: y, width: Double(size.width), height: Double(size.height))
        }
        return Fit(words: words, top: beside ? (height - block) / 2 : top, controls: boxes, height: height)
    }

    private func mirrored(_ rect: NSRect) -> NSRect {
        mirrored(rect, inWidth: Double(bounds.width))
    }

    /// Its words and controls as ``fit(width:)`` places them, the whole centred in its height.
    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let fit = fit(width: Double(bounds.width)), start = Self.tile + Self.gap
        let below = (Double(bounds.height) - fit.height) / 2, top = below + fit.top
        if let offered, let box = fit.controls.first {
            offered.frame = offered.frame(forAlignmentRect: mirrored(box.offsetBy(dx: 0, dy: below)))
        }
        title.frame = mirrored(NSRect(x: start - NSTextField.labelPadding, y: top, width: min(fit.words, titleWidth) + 2 * NSTextField.labelPadding, height: titleLine))
        detail.frame = mirrored(NSRect(x: start - NSTextField.labelPadding, y: top + titleLine + Self.lineGap, width: fit.words + 2 * NSTextField.labelPadding, height: detailHeight(fit.words)))
        needsDisplay = true
    }

    var tileBox: NSRect {
        mirrored(NSRect(x: 0, y: (Double(bounds.height) - Self.tile) / 2, width: Self.tile, height: Self.tile))
    }

    override func draw(_: NSRect) {
        let box = tileBox, shape = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: Look.Corner.control - 0.5, yRadius: Look.Corner.control - 0.5)
        NSColor(look.canvas).setFill()
        shape.fill()
        NSColor(look.separatorStrong).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        switch mark {
        case let .icon(icon):
            Draw.icon(icon, in: box.insetBy(dx: (Self.tile - ButtonSize.icon) / 2, dy: (Self.tile - ButtonSize.icon) / 2), ink: look.textSecondary)
        case let .letters(letters):
            let words = NSAttributedString(string: letters, attributes: [.font: labels.font(TilePaint.letter) as NSFont, .foregroundColor: NSColor(look.textSecondary)])
            let size = words.size()
            words.draw(at: NSPoint(x: Double(box.midX) - Double(size.width) / 2, y: Double(box.midY) - Double(size.height) / 2))
        }
    }
}

extension NSView {
    /// `rect` in a `width` wide box of this view's, turned about its middle right to left.
    fileprivate func mirrored(_ rect: NSRect, inWidth width: Double) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: width - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }
}


