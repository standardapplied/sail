import AppKit
import SailAPI
import SailControls
import SailLook
import SailWorkbench

/// A project's Workspaces view, drawn in the page skeleton (``PageColumn``) as the approved design
/// draws it: its name and the line under it, List Again and New Workspace at the top right, a banner
/// when something went wrong, then the list (yours, then other people's, the create row first among
/// yours), an empty state, a new project's
/// build card (with neither button), or skeleton rows; a foot with the count and the keys. It draws
/// what ``WorkspacesModel`` says and sends the person's actions back; it keeps nothing of its own.
/// Narrower than its wide rows' columns leave a name room for, as at the minimum window, it is drawn
/// as the design's narrow frame: the line under the name goes, New Workspace is an icon, and rows
/// drop the owner's column.
@MainActor
package final class ProjectView: NSView, NSTextFieldDelegate {
    enum Act: Equatable {
        case open(String), startAndOpen(String), newSession(String), startLast(String), copyName(String), start(String), stop(String), delete(String)
        case newWorkspace, listAgain, checkAgain, typed(String), create, cancelCreate, chose(String?), show(String), createProject, buildAgain
    }

    static let actionsColumn = 214.0
    /// The create row's and the creating row's ids: never a workspace's name, so neither shares an
    /// id with a listed row of the same name.
    static let createID = "\u{0}create", creatingID = "\u{0}creating"
    /// The least width drawn wide: the wide row's columns, insets and frame, and 150 pt for a name.
    static let wide = 2 * PageColumn.padding.sides + 2 * Look.hairline + RowStyle.list.leading + RowStyle.list.trailing + WorkspaceLine.stateColumn + WorkspaceLine.ownerColumn
        + actionsColumn + nameLeast
    /// The least a name is given in a wide row.
    static let nameLeast = 150.0
    /// What the loading bars stand short of the words they stand for: the list under them keeps
    /// its place when the words arrive.
    static let skeletonShort = 11.0

    var on: @MainActor (Act) -> Void = { _ in }
    /// Its look; a change repaints what it holds, and the next render draws its words in it.
    var look: Look {
        didSet { relook() }
    }
    package let list: SailList
    package let skeleton: PageColumn
    let listAgain: SailButton
    package let newWorkspace: SailButton
    let newWorkspaceIcon: SailButton
    package let field: SailTextField
    private(set) var narrow = false {
        didSet { if narrow != oldValue, let page { render(page) } }
    }

    private let mono: LabelFont
    private let titleFont: TitleFont
    private let frameView: ListFrame

    /// The narrow rows' actions column: the widest actions a narrow row shows (Start and Open with
    /// no keycap, which narrow rows drop; + and ⋯ beside it), measured with the gap before them, so
    /// every list's states stand at one x, clear of the actions, and a row's name keeps the rest; a
    /// note ("Only uday or an admin opens it") is cut within it.
    lazy var narrowActionsColumn = WorkspaceLine.actionsColumn([
        SailButton("Start and Open", kind: .primary, size: .small, look: look, target: nil, action: nil),
        SailButton(icon: .plus, label: NewSessionWords.newSession, size: .small, look: look, target: nil, action: nil),
        SailButton(icon: .more, label: "More", size: .small, look: look, target: nil, action: nil),
    ])
    /// The project whose rows the list last held: its rows drawn again keep the person's scroll;
    /// another project's, or anyone's after a change of person, start at the top.
    private var filled: String?

    /// Someone else signed in: whatever list comes next starts at its top.
    func forgetList() {
        filled = nil
    }

    /// The create row brought into view with the Yours head over it and its field given the keys, as
    /// it opens or comes back refused; not on every redraw while it is open. The list goes to its top
    /// first, so the row is in the window for the field to take the keys; the table, placing its rows
    /// again after the insert as it is scrolled there and laid out by `focusField`, leaves it there
    /// (``SailList``).
    func showCreateRow() {
        frameView.scroll?.scrollToTop()
        focusField()
    }
    /// The list's scroll view, for the drive.
    package var listScroll: NSScrollView? {
        frameView.scroll
    }
    /// The build card, made once: the mark drawing in it keeps drawing across the reads that redraw it.
    private(set) lazy var buildCard: BuildCard = {
        let card = BuildCard(look: look, titleFont: titleFont, mono: mono)
        card.onBuildAgain = { [weak self] in self?.on(.buildAgain) }
        return card
    }()

    /// The build card's frame, as tall as the card at its width, which scrolls it where the window is
    /// too short for it.
    private(set) lazy var buildFrame = ListFrame(scrolling: buildCard, look: look) { [card = self.buildCard] in card.height(width: $0) }
    private var page: WorkspacesModel.Page?
    /// The empty state drawn alone, centred, when no project is open.
    private var centred: NSView?

    package init(look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        list = SailList(rowStyle: .list, look: look, mono: mono)
        frameView = ListFrame(scrolling: list, look: look)
        listAgain = SailButton(icon: .refresh, label: "List Again", look: look, target: nil, action: nil)
        newWorkspace = SailButton("New Workspace", kind: .secondary, icon: .plus, look: look, target: nil, action: nil)
        newWorkspaceIcon = SailButton(icon: .plus, label: "New Workspace", kind: .secondary, look: look, target: nil, action: nil)
        field = SailTextField(label: nil, placeholder: "name of a new workspace", look: look, mono: mono)
        skeleton = PageColumn(buttons: [listAgain, newWorkspace, newWorkspaceIcon])
        super.init(frame: .zero)
        listAgain.shortcut("r", modifiers: .command, mono: mono)
        newWorkspace.keyEquivalent = "n"
        newWorkspace.keyEquivalentModifierMask = .command
        newWorkspaceIcon.shortcut("n", modifiers: .command, mono: mono)
        listAgain.target = self
        listAgain.action = #selector(askAgain(_:))
        for button in [newWorkspace, newWorkspaceIcon] {
            button.target = self
            button.action = #selector(beginCreate(_:))
        }
        list.onChoose = { [weak self] in
            self?.on(.chose($0))
            self?.showKeys()
        }
        list.onKey = { [weak self] event in self?.newSession(event) ?? false }
        list.onKeys = { [weak self] in self?.showKeys() }
        field.field.delegate = self
        field.boxWidth = CreateRow.box
        skeleton.fill(self)
        buildFoot()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// Drawn narrow or wide by its own width, redrawn only when that changes.
    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width > 0 { narrow = Double(newSize.width) < Self.wide }
    }

    /// Draws `page`. After rows changed in place (``fill(_:)``), the page, its views placed, is laid
    /// out at once, not at the window's next layout pass, so the list's frame, as tall as its rows up
    /// to the room it has, is their height, and a scroll before that pass reaches their end. Not after
    /// a fill afresh: a change of width fills inside `setFrameSize`, where a layout pass of its own
    /// would lay the page out at the width before.
    package func render(_ page: WorkspacesModel.Page) {
        self.page = page
        drawn = .page(page)
        ages = nil
        skeleton.name(page.name, lede: narrow ? "" : page.lede, narrow: narrow, look: look, titleFont: titleFont)
        let building = if case .build = page.body { true } else { false }
        listAgain.isHidden = building
        newWorkspace.isHidden = narrow || building
        newWorkspaceIcon.isHidden = !narrow || building
        for button in [newWorkspace, newWorkspaceIcon] {
            button.isEnabled = page.canCreate
            button.why = page.createWhy
        }
        centred?.removeFromSuperview()
        var views: [NSView] = [skeleton.head, PageColumn.spacer(PageColumn.listGap)], applied = false
        if let notice = page.banner { views += [banner(notice), PageColumn.spacer(Look.Space.m)] }
        switch page.body {
        case .loading: views.append(loadingList)
        case .unlisted: break
        case let .empty(empty): views.append(PageColumn.framed(emptyState(empty), look: look))
        case let .build(build):
            if buildCard.build != BuildCardShows(build) {
                buildCard.show(BuildCardShows(build))
                buildFrame.invalidateIntrinsicContentSize()
                buildFrame.needsLayout = true
            }
            views.append(buildFrame)
        case let .list(table):
            applied = fill(table)
            if filled != page.name { frameView.scroll?.scrollToTop() }
            filled = page.name
            frameView.alphaValue = page.stale ? Look.dim : 1
            skeleton.count.attributedStringValue = micro(page.stale ? Self.listed(page.listedAt) : "")
            ages = page.stale ? Timer.scheduledTimer(withTimeInterval: Look.Timing.ages, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.retellAge() }
            } : nil
            views += [frameView, PageColumn.spacer(PageColumn.footGap), skeleton.foot]
            showKeys()
        }
        skeleton.show(views)
        if applied { layoutSubtreeIfNeeded() }
    }

    private func relook() {
        list.look = look
        frameView.look = look
        field.look = look
        for button in [listAgain, newWorkspace, newWorkspaceIcon] {
            button.look = look
        }
        for skeleton in Self.found(Skeleton.self, in: loadingWords) {
            skeleton.look = look
        }
        loadingRows.look = look
        loadingList.look = look
        buildCard.look = look
        buildFrame.look = look
        buildFoot()
        switch drawn {
        case let .page(page)?: render(page)
        case .loading?: renderLoading()
        case let .empty(empty)?: renderEmpty(empty)
        case nil: break
        }
    }

    /// What it last drew, drawn again in a new look.
    private enum Drawn {
        case page(WorkspacesModel.Page), loading, empty(WorkspacesModel.Empty)
    }

    private var drawn: Drawn?

    /// The name field holds the keys now.
    package var fieldHasKeys: Bool {
        (window?.firstResponder as? NSTextView)?.delegate === field.field
    }

    /// Each listed row's name and the state words it draws, "" while it draws none (running): what
    /// the person sees, for the drive, beside the model's words the page's text says.
    package var statesDrawn: [String: String] {
        let rows = (0 ..< list.numberOfRows).compactMap { list.rowView(atRow: $0, makeIfNecessary: false) }
        let lines = rows.flatMap { Self.found(WorkspaceLine.self, in: $0) }
        return Dictionary(lines.map { ($0.title.stringValue, ($0.stated as? NSTextField)?.stringValue ?? "") }) { first, _ in first }
    }

    private static func found<Found: NSView>(_ kind: Found.Type, in view: NSView) -> [Found] {
        if let view = view as? Found { return [view] }
        return view.subviews.flatMap { found(kind, in: $0) }
    }

    /// The design's loading frame, before any project is listed: bars where the name and the line
    /// under it will be, and the list's skeleton.
    func renderLoading() {
        page = nil
        drawn = .loading
        ages = nil
        centred?.removeFromSuperview()
        skeleton.show([loadingWords, PageColumn.spacer(PageColumn.listGap + Self.skeletonShort), loadingList])
    }

    /// Bars for the name and the line under it, made once: a skeleton shows 150 ms after it enters
    /// the window, so one drawn anew at each redraw (a change of look) would never be seen.
    private lazy var loadingWords: NSStackView = {
        let bars = [Skeleton(width: 160, height: 22, look: look), Skeleton(width: 340, height: 8, look: look)]
        for bar in bars {
            bar.setContentCompressionResistancePriority(WorkspacesView.yields, for: .horizontal)
        }
        let words = NSStackView(views: bars)
        words.setClippingResistancePriority(WorkspacesView.yields, for: .horizontal)
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = Look.Space.m
        return words
    }()

    /// The list's skeleton, made once for the same reason.
    private lazy var loadingRows = SkeletonRows(look: look)
    private lazy var loadingList = PageColumn.framed(loadingRows, height: SkeletonRows.height, look: look)

    /// The name field given the keys with the caret after its name: as the create row opens or comes
    /// back refused, and when a redraw took the row, and the field in it, out of the window (a create
    /// row made for another taken name, a scroll).
    func focusField() {
        layoutSubtreeIfNeeded()
        guard window?.makeFirstResponder(field.field) == true, let editor = field.field.currentEditor() else { return }
        editor.selectedRange = NSRange(location: (field.field.stringValue as NSString).length, length: 0)
    }

    package func controlTextDidChange(_: Notification) {
        on(.typed(field.field.stringValue))
    }

    /// Return creates and Esc cancels, from the name field.
    package func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): on(.create)
        case #selector(NSResponder.cancelOperation(_:)): on(.cancelCreate)
        default: return false
        }
        return true
    }

    /// Draws only `empty`, centred in the view: no project to show.
    func renderEmpty(_ empty: WorkspacesModel.Empty) {
        page = nil
        drawn = .empty(empty)
        ages = nil
        skeleton.show([])
        centred?.removeFromSuperview()
        let state = emptyState(empty)
        state.translatesAutoresizingMaskIntoConstraints = false
        addSubview(state)
        let wide = state.widthAnchor.constraint(equalToConstant: WorkspacesView.cardWidth)
        wide.priority = WorkspacesView.yields
        NSLayoutConstraint.activate([
            state.centerXAnchor.constraint(equalTo: centerXAnchor), state.centerYAnchor.constraint(equalTo: centerYAnchor), wide,
            state.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -2 * PageColumn.padding.sides),
        ])
        centred = state
    }

    /// Says again how long ago the stale list was listed; stopped by the next redraw.
    private var ages: Timer? {
        didSet { oldValue?.invalidate() }
    }

    private func retellAge() {
        guard let page, page.stale else { return }
        skeleton.count.attributedStringValue = micro(Self.listed(page.listedAt))
    }

    private static func listed(_ at: Date?) -> String {
        "listed " + (at.map { Ago.said(Date().timeIntervalSince($0)) } ?? "earlier")
    }

    /// The table the list last drew, in the look and at the width it drew it.
    private var drawnTable: (table: WorkspacesModel.Table, look: Look, narrow: Bool)?
    /// The create row drawn, with the taken name it offers to show and the look it was made for: kept
    /// while they stay, the name typed or refused drawn by the field it shares, so a press on its
    /// Create or Cancel, and the field's keys and selection, outlive an answer.
    private var createRow: (existing: String?, look: Look, row: CreateRow)?

    /// The list's entries: Yours (the create row first), then Other people's. Filled afresh in
    /// another look or at another width; else only the rows that differ from the table drawn are made
    /// again (``SailList/apply(_:changed:)``), so an answer (a session count) never takes a row's ⋯
    /// or + from under a press. True when the rows were changed so, not filled afresh.
    private func fill(_ table: WorkspacesModel.Table) -> Bool {
        list.actionsColumn = narrow ? narrowActionsColumn : Self.actionsColumn
        list.returnKeyShown = !narrow
        let heads = Self.heads(table)
        var entries: [SailList.Entry] = [.head(heads.yours.title, count: heads.yours.count)]
        if let creating = table.creating {
            entries.append(.item(creatingItem(creating)))
        } else if let create = table.create {
            entries.append(.item(createItem(create)))
        }
        entries += table.yours.map { .item(item($0)) }
        if !table.others.isEmpty { entries += [.head(heads.others.title, count: heads.others.count)] + table.others.map { .item(item($0)) } }
        let before = drawnTable.flatMap { $0.look == look && $0.narrow == narrow ? $0.table : nil }
        if let before {
            list.apply(entries, changed: Self.changed(from: before, to: table))
        } else {
            list.entries = entries
        }
        drawnTable = (table, look, narrow)
        list.select((table.yours + table.others).first(where: \.chosen)?.name)
        let height = entries.indices.reduce(0.0) { $0 + Double(list.tableView(list, heightOfRow: $1)) }
        frameView.height = height
        return before != nil
    }

    /// The group heads `table` draws, each its title and count: Yours, the create under way among
    /// them; Other people's, drawn only when some are listed.
    private static func heads(_ table: WorkspacesModel.Table) -> (yours: (title: String, count: Int), others: (title: String, count: Int)) {
        (("Yours", table.yours.count + (table.creating == nil ? 0 : 1)), ("Other people's", table.others.count))
    }

    /// The ids of the rows `new` draws otherwise than `old`: a workspace whose line changed, a head
    /// whose count did, the create row whose line did and the create under way whose line did. An
    /// answer that changes neither leaves them alone: the creating row's spinner and progress line go
    /// on turning, and the field keeps its keys and selection. The create row's height follows its
    /// line alone: its field's lines are cut, never wrapped, at any width.
    private static func changed(from old: WorkspacesModel.Table, to new: WorkspacesModel.Table) -> Set<String> {
        let drawn = Dictionary((old.yours + old.others).map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let lines = (new.yours + new.others).filter { line in drawn[line.name].map { $0 != line } ?? false }.map(\.name)
        let (before, after) = (heads(old), heads(new))
        let counted = [(before.yours, after.yours), (before.others, after.others)].compactMap { was, now in
            was.count == now.count ? nil : SailList.id(.head(now.title, count: now.count))
        }
        let create = old.create == new.create ? [] : [createID], creating = old.creating == new.creating ? [] : [creatingID]
        return Set(lines + counted + create + creating)
    }

    /// ⌥⌘T on the chosen row, anyone's: the panel says what starts in it, or why nothing does.
    private func newSession(_ event: NSEvent) -> Bool {
        let held = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard held == [.command, .option], event.charactersIgnoringModifiers?.lowercased() == "t" else { return false }
        guard let name = list.chosen, ![Self.createID, Self.creatingID].contains(name) else { return true }
        if let line = drawnTable.flatMap({ ($0.table.yours + $0.table.others).first { $0.name == name } }), WorkspacesModel.startsElsewhere(line) { return true }
        on(.newSession(name))
        return true
    }

    /// Where row `name` is in the window, nil while it is not listed.
    func rowFrame(_ name: String) -> NSRect? {
        guard let row = list.entries.firstIndex(where: { if case let .item(item) = $0 { item.id == name } else { false } }) else { return nil }
        return list.convert(list.rect(ofRow: row), to: nil)
    }

    /// Row `name`'s + while it shows: what opened its panel, which a click on toggles.
    func plus(_ name: String) -> NSView? {
        guard let index = list.entries.firstIndex(where: { if case let .item(item) = $0 { item.id == name } else { false } }),
              let row = list.rowView(atRow: index, makeIfNecessary: false)
        else { return nil }
        return Self.found(SailButton.self, in: row).first { $0.title == NewSessionWords.newSession && !$0.isHiddenOrHasHiddenAncestor }
    }

    private func item(_ line: WorkspacesModel.Line) -> SailList.Item {
        let narrow = narrow, look = look, mono = mono
        let offered = WorkspacesModel.offered(line), startsElsewhere = offered.count < line.menu.count
        let actions: [SailList.Action] = offered.map { entry in
            switch entry {
            case .open: SailList.Action("Open") { [weak self] in self?.on(.open(line.name)) }
            case .startAndOpen: SailList.Action("Start and Open") { [weak self] in self?.on(.startAndOpen(line.name)) }
            case let .startLast(display): SailList.Action(NewSessionWords.quickStart(display), onRow: false) { [weak self] in self?.on(.startLast(line.name)) }
            case .newSession:
                SailList.Action(NewSessionWords.newSession, key: "t", modifiers: [.command, .option], icon: .plus, busy: line.askingAgents ? NewSessionWords.asking : nil) { [weak self] in
                    self?.on(.newSession(line.name))
                }
            case .copyName: SailList.Action("Copy Name", key: "c", modifiers: .command, onRow: false) { [weak self] in self?.on(.copyName(line.name)) }
            case .start: SailList.Action("Start", onRow: false, startsGroup: true) { [weak self] in self?.on(.start(line.name)) }
            case .stop: SailList.Action("Stop", onRow: false, startsGroup: true) { [weak self] in self?.on(.stop(line.name)) }
            case .delete:
                SailList.Action("Delete", key: "\u{8}", modifiers: .command, onRow: false, startsGroup: !offered.contains(.stop) && !offered.contains(.start), destructive: true) { [weak self] in
                    self?.on(.delete(line.name))
                }
            }
        }
        var said = [line.named, WorkspaceLine.state(line).label.lowercased()]
        if let owner = line.owner { said.append(WorkspaceLine.said(owner)) }
        if let sessions = line.sessionsSaid { said.append(sessions) }
        let note = line.why ?? (startsElsewhere ? ThreadWords.startFromItsThread : nil)
        if let note { said.append(note) }
        return SailList.Item(
            id: line.name, name: line.named, voice: said.joined(separator: ", "), content: WorkspaceLine(line, narrow: narrow, look: look, mono: mono), actions: actions, note: note
        )
    }

    /// The create under way as the row it will be, in the quiet chosen fill: its name and instance,
    /// Creating, "about 3 s" with a spinner, and the progress line along its foot.
    private func creatingItem(_ line: WorkspacesModel.Line) -> SailList.Item {
        let content = WorkspaceLine(line, narrow: narrow, look: look, mono: mono)
        let voice = [line.name, WorkspaceLine.state(line).label.lowercased(), line.why].compactMap { $0 }.joined(separator: ", ")
        return SailList.Item(
            id: Self.creatingID, name: line.name, voice: voice, content: content, note: line.why, paint: .creating, accessory: Spinner(look: look)
        )
    }

    /// The create row, taking the whole row: drawn chosen while open, in the error's tint once refused.
    private func createItem(_ create: WorkspacesModel.CreateLine) -> SailList.Item {
        let refused = !create.refusal.isEmpty
        field.error = refused ? create.refusal.joined(separator: " ") : nil
        field.help = WorkspacesModel.nameRule
        if field.field.stringValue != create.name { field.field.stringValue = create.name }
        let row = createRow.flatMap { $0.existing == create.existing && $0.look == look ? $0.row : nil }
            ?? CreateRow(field: field, existing: create.existing, look: look, mono: mono) { [weak self] act in self?.on(act) }
        createRow = (create.existing, look, row)
        let room = PageColumn.frame(width: Double(bounds.width)).width - 2 * Look.hairline - RowStyle.list.leading - RowStyle.list.trailing
        let height = row.height(room: bounds.width > 0 ? room : CreateRow.column + CreateRow.gap + Double(row.buttons.fittingSize.width))
        return SailList.Item(id: Self.createID, name: "", voice: "A new workspace's name", content: row, height: height, paint: .still, full: true)
    }

    /// The keys the foot shows now.
    private var footShows: [WorkspacesModel.Key] = []

    /// The keys the foot names now, for the row chosen and what holds the keys
    /// (``WorkspacesModel/Page/keys(chosen:held:)``, asked of ``KeyHolder``): the New Session panel
    /// or another list holding them, the list's own keys do nothing; a sheet over the window, or
    /// another window, holding them, none does.
    private var footKeys: [WorkspacesModel.Key] {
        page?.keys(chosen: list.chosen, held: list.holdsKeys ? .list : KeyHolder.isKey(window) ? .window : .none) ?? []
    }

    /// The foot drawn again when the keys it names changed: the row chosen, its state, the page, or
    /// what holds the keys (``SailList/onKeys``).
    func showKeys() {
        guard footKeys != footShows else { return }
        buildFoot()
    }

    /// A key as the foot names it.
    private static func said(_ key: WorkspacesModel.Key) -> (key: String, words: String) {
        switch key {
        case .open: ("⏎", "Open")
        case .newSession: ("⌥⌘T", NewSessionWords.newSession)
        case .newWorkspace: ("⌘N", "New")
        }
    }

    /// The count (or when the list was last listed) at the left, the keys at the right
    /// (``showKeys()``), as the approved list's foot says them (⌘R says itself on List Again). It
    /// is a keycap tall with or without keys (held once, from `init`), so keys coming and going never
    /// move the list: a row that moved closes its New Session panel.
    private func buildFoot() {
        footShows = footKeys
        skeleton.foot(footShows.map(Self.said), look: look, mono: mono)
    }

    private func banner(_ notice: WorkspacesModel.Notice) -> Banner {
        let again = notice.tryAgain ? SailButton("Try Again", kind: .secondary, size: .small, look: look, target: self, action: #selector(askAgain(_:))) : nil
        return Banner(notice.tone == .error ? .error : .warning, title: notice.title, line: notice.line.isEmpty ? nil : notice.line, action: again, look: look)
    }

    private func emptyState(_ empty: WorkspacesModel.Empty) -> NSView {
        let action: SailButton? = switch empty.action {
        case .newWorkspace?: SailButton("New Workspace", kind: .primary, icon: .plus, look: look, target: self, action: #selector(beginCreate(_:)))
        case .checkAgain?: SailButton("Check Again", kind: .secondary, look: look, target: self, action: #selector(askAgain(_:)))
        case .createProject?: SailButton("Create Project", kind: .primary, icon: .plus, look: look, target: self, action: #selector(createProject(_:)))
        case nil: nil
        }
        let createsProject = empty.action == .createProject
        if !createsProject { action?.shortcut(empty.action == .newWorkspace ? "n" : "r", modifiers: .command, mono: mono) }
        return EmptyState(
            icon: empty.missing ? .layers : .box, title: empty.title, body: empty.body, actions: action.map { [$0] } ?? [], line: empty.line, lineFirst: !createsProject, missing: empty.missing, look: look,
            titleFont: titleFont
        )
    }

    /// Create Project, in the empty state of a control plane with no project.
    @objc private func createProject(_: Any?) {
        on(.createProject)
    }

    private func micro(_ words: String) -> NSAttributedString {
        PageColumn.micro(words, look: look)
    }

    /// New Workspace, in the head or the empty state.
    @objc private func beginCreate(_: Any?) {
        on(.newWorkspace)
    }

    /// List Again, Check Again and Try Again: the projects and the list asked again.
    @objc private func askAgain(_: Any?) {
        on(.checkAgain)
    }
}
