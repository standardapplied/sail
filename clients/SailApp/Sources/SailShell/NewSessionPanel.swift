import AppKit
import SailAPI
import SailControls
import SailLook
import SailWorkbench

/// A workspace row's New Session popover (`first-impressions-mockup.html`, 3A): what its agents
/// route answered, in a 388 pt box 4 pt under the row, its trailing edge on the row's ⋯ (from a row of
/// the left panel, 4 pt past the row's trailing edge, its top on the row's where it fits, over the
/// content), always within what shows of the page less 8 pt each side (spanning that where the page
/// is drawn narrow, as at the least window), and over the row when the window has no room under it, else covering the
/// row whole. It is placed once, by the tallest of its kinds in each of their modes, and its top
/// stays there while it is open; its rows scroll in what that leaves. Every kind is an equal row, the route's harnesses
/// in its order then the Shell: a tile, the name, and how it signs in as its Sign in is set, or
/// the server's few words for why it does not start. The chosen harness's options stand under its
/// own name: Mode, a pop-up of its modes (one mode said as a value), its words in one line under
/// it, in the warning tone where the server says the mode is risky; Sign in, a pop-up of its own
/// sign-in, the person's key and Store a Key, and its one line, with Learn more where a person
/// must do something first, which opens in place. No word in it can be selected. A harness that does
/// not start says why in place of its options. The one primary names the choice (Start Claude
/// Code, Open Shell, which opens a new shell and is remembered as the kind opened last); there is
/// none where the chosen harness does not start. Store a Key opens its sheet over the panel
/// (``LoginSheet``), which the panel stays open behind; once a key is stored the panel shows what
/// the route answers then with the key chosen, says so in the place of Sign in's words, and draws
/// the primary holding the keys.
/// Where no agent starts for the person it says why, with Open Shell or Close. The window keeps
/// the keys: ↑ ↓ choose, Home and End the first and the last, typing narrows the rows past seven,
/// ⌘M opens the mode's menu, ⇥ reaches Sign in, whose menu Space or ↑ ↓ open, Return presses the
/// primary and Escape closes; so do a click outside it, the window giving up the keys or being
/// resized, and the section going.
@MainActor
package final class NewSessionPanel: NSObject {
    package static let width = 388.0, gap = Look.Space.xs
    package static let inset = Look.Space.s

    /// What shows of `page` on screen: its bounds as far as its ancestors and the window show them.
    /// `visibleRect` alone is not cut to the page's own bounds: it reaches as far as the window shows
    /// the page's ancestors, so a card laid out wider than the page widened the box past it.
    package static func shows(_ page: NSView, in window: NSWindow) -> NSRect {
        window.convertToScreen(page.convert(page.visibleRect.intersection(page.bounds), to: nil))
    }

    /// The highest the top of a box over or covering its row reaches: inside `area` by the inset,
    /// and under the screen's top by the room its shadow takes. A box hanging under a control above
    /// the page (``open(_:workspace:memory:under:page:narrow:beside:hanging:anchor:)``) has its top
    /// under the control, which the window already holds under the screen's top.
    package static func ceiling(_ area: NSRect, in window: NSWindow) -> Double {
        min(Double(area.maxY) - inset, window.screen.map { Double($0.visibleFrame.maxY) - Popover.room } ?? .infinity)
    }

    /// The agents route's answer as the panel takes it: what can start, or why nothing was listed.
    enum Answer: Equatable {
        case agents(WorkspaceAgents)
        case failed(String, remedy: String?)
    }

    package var look: Look {
        didSet {
            view.look = look
            popover.look = look
            loginSheet?.look = look
            redraw()
        }
    }

    /// Told the start the primary made, nil for the Shell, and what the person's starts now remember.
    var onStart: @MainActor (AgentStart?, ModeMemory) -> Void = { _, _ in }
    /// Told when Open Shell is pressed where nothing starts for the person: a new shell in the
    /// workspace, nothing remembered.
    var onShell: @MainActor () -> Void = {}
    /// Told when it closes, however it closes.
    var onClose: @MainActor () -> Void = {}
    /// Told once it stands open, placed by what showed of the page then.
    package var onOpen: @MainActor () -> Void = {}
    /// Told Store a Key was chosen on the chosen harness.
    var onStoreKey: @MainActor (AgentOffer) -> Void = { _ in }
    package let view: NewSessionView
    package let popover: Popover
    private let keys = NewSessionKeys()
    /// What it shows.
    package private(set) var content: NewSessionView.Content?
    package private(set) var workspace = ""
    /// The quiet line in Sign in's place, a key stored or why none can be, while the kind and the way
    /// in it was said for stay chosen (over the foot where nothing starts for the person).
    package private(set) var line: NewSessionView.Line?
    /// Sign in holds the keys (⇥), so Space and ↑ ↓ open its menu.
    package private(set) var signInFocused = false
    /// What VoiceOver was last told of a key just stored: ready on it where it became the way in,
    /// or the line where it could not be made the one in use; nil when told nothing.
    package private(set) var announced: String?

    /// The line saying a key was stored.
    package var stored: String? {
        if case let .stored(words) = line { words } else { nil }
    }
    /// The Store a Key sheet over it, while it asks.
    package private(set) var loginSheet: LoginSheet?
    /// The box on screen; the top it was placed at, kept while it is open, and the lowest its foot
    /// may go, the page's less 8 pt.
    private var placed = NSRect.zero
    private var top = 0.0, lowest = 0.0
    private var resizeWatch: (any NSObjectProtocol)?

    init(look: Look, mono: LabelFont) {
        self.look = look
        view = NewSessionView(look: look, mono: mono)
        popover = Popover(view, keys: keys, look: look)
        super.init()
        keys.owner = self
        keys.onKeys = { [weak self] in self?.redraw() }
        popover.onDismiss = { [weak self] in self?.close() }
        view.on = { [weak self] act in self?.act(act) }
    }

    package var isOpen: Bool {
        popover.isOpen
    }

    /// Opens for `workspace` saying `answer`, under `row` (in `page`'s window, its frame there),
    /// its modes as `memory` remembers them; `anchor`, the row's +, toggles it. Its top is placed by
    /// the tallest of its kinds in each of their modes: hanging under the row where that fits, else
    /// over the row where that fits, else covering the row whole, its top at the row's top edge,
    /// where that stays in the page, else as high as it needs within the page; never so high that
    /// the room its shadow keeps reaches over the screen's menu bar, where AppKit would push the box
    /// down. `beside`, a row of the left panel: it stands past the row's trailing edge, its top on
    /// the row's where that stays in the page, else as high as it needs. `hanging`, a control above
    /// the page (the strip's +): it hangs ``gap`` under it, over what lies there, whatever the page.
    func open(_ answer: Answer, workspace: String, memory: ModeMemory, under row: NSRect, page: NSView, narrow: Bool, beside: Bool = false, hanging: Bool = false, anchor: NSView?) {
        guard let window = page.window, !isOpen else { return }
        self.workspace = workspace
        line = nil
        signInFocused = false
        content = Self.content(answer, memory: memory, preference: preference)
        view.direction = page.userInterfaceLayoutDirection
        let area = Self.shows(page, in: window), row = window.convertToScreen(row)
        let width = narrow ? Double(area.width) - 2 * Self.inset : min(Self.width, Double(area.width) - 2 * Self.inset)
        let rightToLeft = page.userInterfaceLayoutDirection == .rightToLeft, trailing = RowStyle.list.margin + RowStyle.list.trailing
        let wanted = switch (narrow, beside, rightToLeft) {
        case (true, _, _): Double(area.minX) + Self.inset
        case (false, true, true): Double(row.minX) - Self.gap - width
        case (false, true, false): Double(row.maxX) + Self.gap
        case (false, false, true): Double(row.minX) + trailing
        case (false, false, false): Double(row.maxX) - trailing - width
        }
        let x = min(max(wanted, Double(area.minX) + Self.inset), Double(area.maxX) - Self.inset - width)
        let tallest = tallest(width: width)
        let ceiling = Self.ceiling(area, in: window)
        let under = Double(row.minY) - Self.gap, over = Double(row.maxY) + Self.gap
        lowest = Double(area.minY) + Self.inset
        let covering = Double(row.maxY)
        let atRow = covering - tallest >= lowest && covering <= ceiling ? covering : lowest + tallest
        top = hanging ? under : min(beside ? atRow : under - tallest >= lowest ? under : over + tallest <= ceiling ? over + tallest : atRow, ceiling)
        draw(width: width)
        placed = NSRect(x: x, y: top - height, width: width, height: height)
        popover.open(over: window, anchor: anchor, at: placed, withKeys: false)
        view.pointed()
        keys.setAccessibilityElement(true)
        keys.setAccessibilityLabel(view.accessibilityLabel())
        resizeWatch = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        onOpen()
    }

    package func close() {
        guard isOpen else { return }
        view.picker.close()
        loginSheet?.withdraw()
        line = nil
        if let resizeWatch { NotificationCenter.default.removeObserver(resizeWatch) }
        resizeWatch = nil
        popover.close()
        keys.setAccessibilityElement(false)
        onClose()
    }

    /// Asks with `sheet` on the window, the panel staying open behind it: neither the sheet taking
    /// the keys nor a click in it closes the panel, and the panel closing ends the sheet.
    func present(_ sheet: LoginSheet) {
        guard isOpen, loginSheet == nil, let window = popover.panel.parent else { return }
        loginSheet = sheet
        popover.stays = true
        sheet.onEnd = { [weak self, weak sheet] in
            guard let self, loginSheet === sheet else { return }
            loginSheet = nil
            popover.stays = false
            redraw()
        }
        redraw()
        window.beginSheet(sheet)
    }

    /// `full`, the answer that read the workspace's sign-ins, after the panel opened on `quick`,
    /// which read none: it replaces the panel's whole model, since the workspace, its person, the
    /// refusals and the keys may all have changed between the two, the person's choices kept where
    /// they still stand, a refusal said in its place. Nothing where the panel no longer shows
    /// `quick`, a key stored since or another press's answer, which is newer.
    func read(_ full: WorkspaceAgents, over quick: WorkspaceAgents) {
        guard isOpen, case let .offered(panel)? = content, panel.agents == quick else { return }
        content = full.refusal == nil ? .offered(panel.reading(full)) : Self.content(.agents(full), memory: panel.memory, preference: preference)
        redraw()
    }

    /// What the route answers once a key of `harness` was stored, `harness` chosen with `memory`'s
    /// way in for it, `line` said in its Sign in's place, the primary holding the keys;
    /// VoiceOver hears it ready on the key where the key is its way in, and hears `line` where the
    /// key is not `inUse`, as a sighted person reads it.
    func show(_ answer: Answer, memory: ModeMemory, stored line: String, harness: String, inUse: Bool) {
        guard isOpen else { return }
        var shown = Self.content(answer, memory: memory, preference: preference)
        if case var .offered(panel) = shown {
            panel.choose(.harness(harness))
            shown = .offered(panel)
        }
        content = shown
        self.line = .stored(line)
        signInFocused = false
        announced = nil
        redraw()
        if !inUse { announce(line) }
        guard case let .offered(panel) = shown, let offer = panel.offer(harness), let start = view.primary else { return }
        if inUse, panel.way(of: harness) == .key, let ready = NewSessionWords.ready(offer) { announce(ready) }
        NSAccessibility.post(element: start, notification: .layoutChanged, userInfo: [.uiElements: [start]])
    }

    private func announce(_ words: String) {
        announced = words
        NSAccessibility.post(element: view, notification: .announcementRequested, userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// `said` in the chosen kind's Sign in place (over the foot where nothing starts for the
    /// person), while that kind and its way in stay chosen; nil, none.
    func say(_ said: NewSessionView.Line?) {
        guard isOpen else { return }
        line = said
        redraw()
    }

    /// How the person works, as the server keeps it: what the panel offers.
    var preference = FormPreference.terminal

    static func content(_ answer: Answer, memory: ModeMemory, preference: FormPreference = .terminal) -> NewSessionView.Content {
        switch answer {
        case let .failed(sentence, remedy): return .refused(sentence: sentence, remedy: remedy, shell: false)
        case let .agents(agents):
            guard let refusal = agents.refusal else { return .offered(NewSession(agents, memory: memory, preference: preference)) }
            return .refused(sentence: refusal.message, remedy: NewSessionWords.remedy(refusal), shell: refusal.code == .known(.notYourWorkspace))
        }
    }

    /// What of it holds the keys (``KeyHolder``): its rows, or Sign in after ⇥, while its keys view
    /// holds the window's; nothing while it does not.
    private var holder: NewSessionWords.Holder {
        KeyHolder.holds(keys) ? (signInFocused ? .signIn : .rows) : .none
    }

    /// Built `width` wide showing `shown`, what it shows by default, no taller than its top leaves.
    private func draw(width: Double, showing shown: NewSessionView.Content? = nil, cap: Double? = nil) {
        guard let content = shown ?? content else { return }
        let padding = 2 * Popover.padding
        view.show(content, workspace: workspace, line: line, veiled: loginSheet != nil, holder: holder, keys: keys, width: width - padding, cap: (cap ?? top - lowest) - padding)
    }

    /// The box's height: what it shows inside the popover's padding.
    private var height: Double {
        view.height + 2 * Popover.padding
    }

    /// The height of the tallest of its kinds whole, `width` wide, each harness in each of its modes.
    private func tallest(width: Double) -> Double {
        guard case let .offered(panel) = content else {
            draw(width: width, cap: .infinity)
            return height
        }
        return Self.everyLook(panel).map { each in
            draw(width: width, showing: .offered(each), cap: .infinity)
            return height
        }.max() ?? 0
    }

    /// `panel` with each of its kinds chosen, a harness in each of its modes, Learn more asked and not.
    private static func everyLook(_ panel: NewSession) -> [NewSession] {
        var opened = panel
        opened.openMore()
        return [panel, opened].flatMap { panel in
            panel.choices.flatMap { choice -> [NewSession] in
                var chosen = panel
                chosen.choose(choice)
                guard case let .harness(harness) = choice, let offer = panel.offer(harness) else { return [chosen] }
                return offer.modes.isEmpty ? [chosen] : offer.modes.map { mode in
                    var each = chosen
                    each.choose(mode: mode.mode)
                    return each
                }
            }
        }
    }

    /// Drawn again where it is, its top where it was placed, its foot following what it shows.
    private func redraw() {
        guard isOpen else { return }
        draw(width: Double(placed.width))
        placed = NSRect(x: placed.minX, y: top - height, width: placed.width, height: height)
        popover.place(placed)
    }

    /// What the panel's controls do; nothing while its sheet asks over the window, as the window's
    /// own controls do nothing then.
    private func act(_ act: NewSessionView.Act) {
        guard isOpen, loginSheet == nil, let content else { return }
        switch (act, content) {
        case let (.choose(choice), .offered(panel)):
            var chosen = panel
            chosen.choose(choice)
            showing(chosen)
            signInFocused = false
        case let (.mode(mode), .offered(panel)):
            var chosen = panel
            chosen.choose(mode: mode)
            showing(chosen)
        case let (.form(form), .offered(panel)):
            var chosen = panel
            chosen.choose(form: form)
            showing(chosen)
        case let (.way(way), .offered(panel)):
            var chosen = panel
            chosen.choose(way: way)
            showing(chosen)
        case let (.storeKey, .offered(panel)):
            guard case let .harness(harness) = panel.chosen, let offer = panel.offer(harness) else { return }
            return onStoreKey(offer)
        case let (.learnMore, .offered(panel)):
            var opened = panel
            opened.openMore()
            showing(opened)
        case (.start, _):
            return start()
        case (.shell, _):
            close()
            return onShell()
        case (.close, _):
            return close()
        default:
            return
        }
        redraw()
    }

    /// `panel` shown; the line said for one kind and way in goes once another is chosen, so each
    /// kind's own Sign in words show again.
    private func showing(_ panel: NewSession) {
        if case let .offered(shown) = content, Self.standing(shown) != Self.standing(panel) { line = nil }
        content = .offered(panel)
    }

    /// The kind chosen and, for a harness, its way in.
    private static func standing(_ panel: NewSession) -> (NewSession.Choice, Way?) {
        guard case let .harness(harness) = panel.chosen else { return (panel.chosen, nil) }
        return (panel.chosen, panel.way(of: harness))
    }

    /// The primary: the chosen harness started, or the Shell opened, the person's starts
    /// remembering it; nothing where the chosen harness does not start.
    private func start() {
        guard case var .offered(panel) = content else { return }
        let start = panel.start()
        guard start != nil || panel.readiness == .shell else { return }
        close()
        onStart(start, panel.memory)
    }

    /// The chosen harness's mode menu, ⌘M; none for a harness of one mode.
    private func openModes() {
        view.openModes(withKeys: true)
    }

    /// Escape closes the list a pop-up of its opened, then it.
    fileprivate func cancel() {
        view.picker.isOpen ? view.picker.close() : close()
    }

    /// ⇥: Sign in takes the keys, or gives them back to the rows; nothing where none shows.
    private func tab() {
        guard view.signIn != nil || signInFocused else { return }
        signInFocused.toggle()
        redraw()
    }

    /// Past seven rows, what is typed while the rows hold the keys narrows them, ⌫ widens them
    /// again; nothing typed is passed on there. Whether `event` was such a key.
    private func narrow(_ event: NSEvent, held: NSEvent.ModifierFlags) -> Bool {
        guard !signInFocused, held.isEmpty || held == .shift, case var .offered(panel) = content, panel.filters else { return false }
        let typed: String
        if event.keyCode == 51 {
            guard !panel.filter.isEmpty else { return true }
            typed = String(panel.filter.dropLast())
        } else {
            guard let words = event.characters, !words.isEmpty, words.unicodeScalars.allSatisfy({ ![.control, .privateUse].contains($0.properties.generalCategory) }) else { return false }
            typed = panel.filter + words
        }
        if panel.narrow(to: typed) {
            showing(panel)
            redraw()
        }
        return true
    }

    /// A key while open: ↑ ↓ choose, Home and End the first and the last, or ↑ ↓ open Sign in's
    /// menu while it holds the keys, as Space does; ⇥ moves between them; ⌘M the modes, Return
    /// presses the primary, Escape closes; past seven rows, typing narrows them. While a pop-up's
    /// list is open every key is the list's.
    fileprivate func key(_ event: NSEvent) -> Bool {
        guard isOpen else { return false }
        if view.picker.isOpen {
            view.picker.key(event)
            return true
        }
        let held = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if held == .command, event.charactersIgnoringModifiers?.lowercased() == "m" {
            openModes()
            return true
        }
        if event.keyCode == 48, held.isEmpty || held == .shift {
            tab()
            return true
        }
        if narrow(event, held: held) { return true }
        guard held.isEmpty else { return false }
        if signInFocused, [49, 125, 126].contains(event.keyCode), view.signIn != nil {
            view.openSignIn(withKeys: true)
            return true
        }
        switch event.keyCode {
        case 115, 119, 125, 126:
            guard case var .offered(panel) = content else { return true }
            let rows = panel.choices.count
            panel.move(by: [115: -rows, 119: rows, 125: 1, 126: -1][event.keyCode] ?? 0)
            showing(panel)
            signInFocused = false
            redraw()
        case 36, 76:
            start()
        case 53:
            cancel()
        default:
            return false
        }
        return true
    }
}

/// Takes the window's keys while the panel is open; VoiceOver reads it as the panel.
@MainActor
final class NewSessionKeys: NSView {
    weak var owner: NewSessionPanel?
    /// What holds the window's keys may have changed (a sheet over it, it taking them or giving them
    /// up): the panel names its keys only while it holds them.
    var onKeys: @MainActor () -> Void = {}
    private lazy var keysWatch = HolderWatch { [weak self] in self?.onKeys() }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        setAccessibilityRole(.popover)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func accessibilityChildren() -> [Any]? {
        guard owner?.isOpen == true else { return nil }
        return owner.map { [$0.view] }
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        keysWatch.watch(newWindow)
    }

    /// While its panel is closed it keeps any key it is still handed: passed on, a Return would
    /// press the list's Open.
    override func keyDown(with event: NSEvent) {
        guard owner?.isOpen == true else { return }
        if owner?.key(event) != true { super.keyDown(with: event) }
    }

    /// ⌘M is the panel's while it holds the keys, not the window's Minimize.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, owner?.key(event) == true else { return super.performKeyEquivalent(with: event) }
        return true
    }

    override func cancelOperation(_: Any?) {
        owner?.cancel()
    }
}

/// What the panel's popover holds: its
/// title, the stopped workspace's line, the kinds as equal rows, the chosen harness's options under
/// its name, a key just stored said in Sign in's place, and the foot with the keys and the primary; or,
/// where nothing starts for the person, why, and one button. The rows scroll where the box would
/// be taller than it may be, the chosen one kept in view; the options and the foot always show.
/// Built whole by ``show(_:workspace:line:veiled:holder:keys:width:cap:)``, every frame set there,
/// so no layout pass changes what it shows; mirrored right to left.
@MainActor
package final class NewSessionView: NSView {
    static let padding = MenuRow.leading, lettered = padding - NSTextField.labelPadding, row = MenuRow.twoLine, gap = NewSessionMeasure.part, about = TextStyle.small.lineHeight, labelWidth = 62.0

    /// A value a pop-up's list offers, and what choosing it does.
    private struct Choice {
        let item: Picker.Item
        let act: Act
    }

    /// What it shows: the route's harnesses and the Shell, or why no agent starts and whether the
    /// workspace still opens as a shell for the person.
    package enum Content: Equatable {
        case offered(NewSession)
        case refused(sentence: String, remedy: String?, shell: Bool)
    }

    enum Act: Equatable {
        case choose(NewSession.Choice), mode(String), form(SessionForm), way(Way), storeKey, learnMore, start, shell, close
    }

    var look: Look {
        didSet {
            kinds.look = look
            picker.look = look
            needsDisplay = true
        }
    }

    var on: @MainActor (Act) -> Void = { _ in }
    var direction: NSUserInterfaceLayoutDirection = .leftToRight

    private let mono: LabelFont
    package private(set) var height = 0.0
    /// The kinds as two-line menu rows, the chosen one checked, the one under the pointer
    /// highlighted; kept across builds so a scroll is kept as it is drawn again.
    package let kinds: PickerList
    /// The list a pop-up of its opens under it, the mode's or Sign in's: one at a time, the keys
    /// left with the panel, which hands it its own.
    package let picker: Picker
    private var choices: [NewSession.Choice] = []
    private var modeChoices: [Choice] = [], wayChoices: [Choice] = []
    /// The primary, which names the choice, nil where the chosen harness does not start; or Open
    /// Shell or Close where nothing starts for the person.
    package private(set) var primary: SailButton?
    package private(set) var secondary: SailButton?
    /// The chosen harness's mode pop-up, nil for a harness of one mode or none chosen.
    package private(set) var modes: SailButton?
    /// A harness of one mode's mode, said as a value; nil otherwise.
    package private(set) var modeValue: NSTextField?
    /// The chosen harness's Chat and Terminal, for a person who works in both.
    package private(set) var formSwitch: Segments<SessionForm>?
    /// Learn more under Sign in's line, while what a person must do first is not yet said.
    package private(set) var learnMore: LinkButton?
    /// The chosen harness's Sign in pop-up: its own sign-in, the person's key, Store a Key; nil
    /// where it does not start.
    package private(set) var signIn: SailButton?
    /// The mode's words said in the warning tone; nil where none warns.
    package private(set) var warned: String?
    /// Under its sheet's veil, its primary elsewhere: the sheet's.
    package private(set) var veiled = false
    /// What of the panel holds the keys (``KeyHolder``), as last shown: Sign in is drawn with the
    /// ring a control holding them has; the primary with Return's while the rows hold them.
    private var holder = NewSessionWords.Holder.none
    /// The veil drawn over it while its sheet asks.
    private var veil: NSView?
    /// Where the pointer is in its window while the app is active and its window key; nil, not
    /// known. The tests and the drive place it.
    package var pointer: (@MainActor () -> NSPoint?)?
    /// The hairlines across it, as last laid out.
    private var hairlines: [Double] = []

    /// The quiet line in Sign in's place: a key stored, or why none can be stored now.
    package enum Line: Equatable {
        case stored(String)
        case unread(String)

        /// Its words, and whether they say why no key can be stored.
        var said: (words: String, failed: Bool) {
            switch self {
            case let .stored(words): (words, false)
            case let .unread(words): (words, true)
            }
        }
    }
    /// The width it is being built at.
    private var boxWidth = 0.0

    init(look: Look, mono: LabelFont) {
        self.look = look
        self.mono = mono
        kinds = PickerList(look: look, mono: mono)
        picker = Picker(look: look, mono: mono)
        super.init(frame: .zero)
        picker.side = .under
        kinds.pointerOnly = true
        kinds.onChoose = { [weak self] index in
            guard let self, choices.indices.contains(index) else { return }
            on(.choose(choices[index]))
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// The rows, top to bottom, the chosen one checked.
    package var rows: [MenuRow] {
        kinds.rows
    }

    /// The rows' scroll view.
    package var list: QuietScrollView {
        kinds.scroll
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        nil
    }

    package override var isFlipped: Bool {
        true
    }

    /// Every word it shows, top to bottom, as the drive reads them.
    package var words: [String] {
        Self.texts(self)
    }

    private static func texts(_ view: NSView) -> [String] {
        let own = (view as? NSTextField).map { [$0.stringValue] } ?? (view as? NSButton).map { [$0.title] } ?? (view as? MenuRow).map { [$0.content.title, $0.content.about].compactMap(\.self) } ?? []
        return own + view.subviews.flatMap(texts)
    }

    /// Builds it for `content` in workspace `workspace`, `width` wide and no taller than `cap`, its
    /// rows scrolling in what the rest leaves, saying `line` in Sign in's place (over the foot where
    /// nothing starts for the person); `veiled` while its sheet
    /// asks: its primary outlined, as a row's Open is under the panel, the sheet's Store the one
    /// primary on screen, and the sheet's veil over it. The foot names the keys of `holder`, the
    /// primary wears Return's ring once a key is stored only while `holder` is the rows (nothing
    /// under a sheet), and names its ⏎ while `keys`, whose Return presses it, holds the keys. The
    /// rows keep their scroll, the chosen one scrolled into view, and the one under the pointer is
    /// hovered.
    func show(_ content: Content, workspace: String, line: Line?, veiled: Bool, holder: NewSessionWords.Holder, keys: NSView, width: Double, cap: Double) {
        picker.close()
        let scrolled = Double(list.contentView.bounds.minY)
        build(content, workspace: workspace, line: line, veiled: veiled, holder: holder, keys: keys, width: width, rows: .infinity)
        if height > cap, kinds.superview === self {
            build(content, workspace: workspace, line: line, veiled: veiled, holder: holder, keys: keys, width: width, rows: max(Double(kinds.frame.height) - (height - cap), Self.row))
        }
        reveal(scrolled: scrolled)
    }

    private func build(_ content: Content, workspace: String, line: Line?, veiled: Bool, holder: NewSessionWords.Holder, keys: NSView, width: Double, rows room: Double) {
        self.veiled = veiled
        self.holder = holder
        subviews.forEach { $0.removeFromSuperview() }
        primary = nil
        secondary = nil
        modes = nil
        modeValue = nil
        formSwitch = nil
        learnMore = nil
        signIn = nil
        warned = nil
        hairlines = []
        boxWidth = width
        let inner = width - 2 * Self.padding
        let title = NSMutableAttributedString(attributedString: Self.text(NewSessionWords.title(workspace).lead, .interface(.labelStrong), look.text, direction: direction))
        title.append(Self.text(" " + NewSessionWords.title(workspace).place, .interface(.label), look.textTertiary, direction: direction))
        setAccessibilityLabel(title.string)
        var y = Look.Space.s
        y = place(Self.label(title.cut(.byTruncatingTail)), x: Self.lettered, y: y, width: inner) + Self.gap
        switch content {
        case let .offered(panel):
            if !panel.agents.running {
                quietLine(NewSessionWords.stopped(workspace), y: &y, width: width)
            }
            if panel.choices.isEmpty, panel.filter.isEmpty {
                quietLine(NewSessionWords.noChat, y: &y, width: width)
            }
            hairlines.append(y)
            y = list(panel, workspace: workspace, y: y, width: width, room: room)
            y = options(panel, line: line, y: y, width: width)
            hairlines.append(y)
            let start = NewSessionWords.primary(panel.readiness).map { title in
                SailButton(title, kind: veiled ? .secondary : .primary, size: .small, look: look, target: self, action: #selector(pressedStart(_:)))
            }
            start?.hint("\r", through: keys, mono: mono)
            start?.holdsKeys = line.map { if case .stored = $0 { true } else { false } } == true && holder == .rows
            primary = start
            let hint = { (room: Double) in
                self.hint(NewSessionWords.hint(holder, modes: self.modes != nil, typed: panel.filter) { Double(self.hint($0).fittingSize.width) <= room })
            }
            y = foot(start, hint: hint, y: y, width: width)
        case let .refused(sentence, remedy, shell):
            hairlines.append(y)
            y += Look.Space.m
            y = place(Self.wrapping(sentence, .interface(.label), look.text, width: inner, direction: direction), x: Self.lettered, y: y, width: inner)
            if let remedy {
                y = place(Self.wrapping(remedy, .interface(.small), look.textTertiary, width: inner, direction: direction), x: Self.lettered, y: y + Self.gap, width: inner)
            }
            y += Look.Space.m
            said(line, y: &y, width: width)
            hairlines.append(y)
            let button = SailButton(shell ? NewSessionWords.openShell : "Close", kind: .secondary, size: .small, look: look, target: self, action: shell ? #selector(pressedShell(_:)) : #selector(pressedClose(_:)))
            secondary = button
            y = foot(button, hint: nil, y: y, width: width)
        }
        height = y
        veil = veiled ? addVeil() : nil
        needsDisplay = true
    }

    /// The sheet's veil laid over the whole box, above its controls. AppKit dims the window under a
    /// sheet inside the window itself, which a child panel floats over, so the panel lays the
    /// scrim over itself and falls back with its window; it takes no click.
    private func addVeil() -> NSView {
        let veil = Veil(frame: NSRect(x: 0, y: 0, width: boxWidth, height: height).insetBy(dx: -Popover.padding, dy: -Popover.padding))
        veil.wantsLayer = true
        veil.layer?.backgroundColor = NSColor(look.scrim).cgColor
        veil.layer?.cornerRadius = Look.Corner.panel
        addSubview(veil)
        return veil
    }

    /// The kinds from `y`, `room` tall at most and all of them where they fit; where they end.
    /// The chosen kind is the place, on the chosen fill, which ↑ ↓ take with them; the row under
    /// the pointer is on the hover fill (``MenuRow/standing``).
    private func list(_ panel: NewSession, workspace: String, y: Double, width: Double, room: Double) -> Double {
        choices = panel.choices
        kinds.userInterfaceLayoutDirection = direction
        kinds.show(panel.choices.map { choice in
            let offer: AgentOffer? = if case let .harness(harness) = choice { panel.offer(harness) } else { nil }
            let line = offer.map { NewSessionWords.line($0, way: panel.way(of: $0.harness) ?? .signIn) } ?? NewSessionWords.shellLine(workspace)
            var row = MenuRow.Content(panel.name(of: choice), lead: offer.map { .monogram(NewSessionWords.monogram($0.display)) } ?? .icon(.terminal), about: line, current: panel.chosen == choice)
            row.dimmed = offer?.refusal != nil
            return Picker.Item(row)
        }, highlightingOne: false)
        kinds.frame = NSRect(x: 0, y: y, width: width, height: min(kinds.contentHeight, room))
        addSubview(kinds)
        return y + Double(kinds.frame.height)
    }

    /// The rows scrolled back to `scrolled` as far as they still reach, the chosen one into view;
    /// the row under the pointer hovered. One scroll, to where the chosen row's own frame says:
    /// AppKit's `scrollToVisible` after it left the row a point short of whole on a screen of one
    /// pixel a point (a 98 pt box over a row ending at 104 stood at 5).
    private func reveal(scrolled: Double) {
        guard kinds.superview === self else { return }
        kinds.layoutSubtreeIfNeeded()
        let shown = Double(list.contentSize.height)
        var top = min(scrolled, max(kinds.contentHeight - shown, 0))
        if let chosen = rows.first(where: { $0.content.current == true })?.frame {
            top = min(max(top, Double(chosen.maxY) - shown), Double(chosen.minY))
        }
        list.contentView.scroll(to: NSPoint(x: 0, y: top))
        list.reflectScrolledClipView(list.contentView)
        pointed()
    }

    /// The row under the pointer highlighted, where the pointer is known.
    package func pointed() {
        guard let point = Hover.pointer(in: window, placed: pointer) else { return }
        kinds.point(at: point)
    }

    /// The chosen harness's options under its name, from `y`: its Mode and Sign in with their
    /// words, `line` in the place of Sign in's, or why it does not start; none for the Shell. Where
    /// they end.
    private func options(_ panel: NewSession, line: Line?, y top: Double, width: Double) -> Double {
        guard case let .harness(harness) = panel.chosen, let offer = panel.offer(harness) else { return top }
        hairlines.append(top)
        let x = Self.padding, inner = width - 2 * x
        let eyebrow = Self.label(Draw.eyebrow(offer.display, mono: mono, ink: look.textTertiary).cut(.byTruncatingTail))
        var y = place(eyebrow, x: Self.lettered, y: top + Look.Space.m, width: min(Double(eyebrow.fittingSize.width), inner)) + Self.gap
        if case let .refused(refusal) = panel.readiness {
            y = place(said(refusal.message, width: inner), x: Self.lettered, y: y, width: inner)
            if let remedy = NewSessionWords.remedy(refusal) { y = place(quiet(remedy, width: inner), x: Self.lettered, y: y + Look.Space.xs, width: inner) }
            return y + NewSessionMeasure.settingsFoot
        }
        let modes = panel.modes(of: harness)
        let mode = panel.mode(of: harness) ?? offer.modeDefault, way = panel.way(of: harness) ?? .signIn
        let after = x + Self.labelWidth + Self.gap, room = x + inner - after
        let forms = panel.forms(of: harness)
        if forms.count > 1, let form = panel.form(of: harness) {
            y = formLine(forms, form: form, x: x, after: after, y: y, room: room) + Self.gap
        }
        if !modes.isEmpty {
            let about = modes.first { $0.mode == mode }?.about ?? ""
            y = modeLine(modes, mode: mode, name: panel.risky ? NewSessionWords.modeWarning : NewSessionWords.mode, x: x, after: after, y: y, room: room)
            y = help(about, warns: panel.risky, x: after, y: y + Look.Space.xs, width: room) + Self.gap
        }
        y = signInLine(offer, way: way, x: x, after: after, y: y, room: room)
        let form = panel.form(of: harness) ?? .terminal
        return signInWords(offer, way: way, form: form, more: panel.more, line: line, x: after, y: y + Look.Space.xs, width: room) + NewSessionMeasure.settingsFoot
    }

    /// Under Sign in, a slot as tall as the taller of its two ways' words and one line at least, so
    /// neither choosing a way nor a key stored changes the box's height: the words of `way` and,
    /// where a person must do something first, Learn more or, once it was asked (`more`), what they
    /// must do; or, while `line` says a key was stored or why none can be, that line in their place,
    /// in crimson where none can be, whole, the slot growing where a server's refusal wraps; where the slot ends.
    private func signInWords(_ offer: AgentOffer, way: Way, form: SessionForm, more: Bool, line: Line?, x: Double, y: Double, width: Double) -> Double {
        let views = Dictionary(uniqueKeysWithValues: [Way.signIn, .key].map { ($0, signInViews(offer, way: $0, form: form, more: more, x: x, y: y, width: width)) })
        let slot = max(views.values.map(Self.height).max() ?? 0, Self.about)
        guard let line else {
            for view in views[way] ?? [] {
                addSubview(view)
                if let link = view as? LinkButton { learnMore = link }
            }
            return y + slot
        }
        let (words, failed) = line.said
        let label = said(words, failed: failed, width: width), height = Self.height(of: label, width: width)
        label.frame = mirrored(NSRect(x: x, y: y, width: width, height: height))
        addSubview(label)
        return y + max(slot, height)
    }

    /// Sign in's words for `way` laid out from `y`, `width` wide: its line, then Learn more, or what
    /// a person must do first once it was asked; none added yet.
    private func signInViews(_ offer: AgentOffer, way: Way, form: SessionForm, more: Bool, x: Double, y: Double, width: Double) -> [NSView] {
        guard let help = NewSessionWords.signInHelp(offer, way: way, form: form) else { return [] }
        let said = quiet(help, width: width)
        said.frame = mirrored(NSRect(x: x, y: y, width: width, height: Self.height(of: said, width: width)))
        guard let further = NewSessionWords.more(offer, way: way) else { return [said] }
        let below = y + Double(said.frame.height)
        guard !more else {
            let words = quiet(further, width: width)
            words.frame = mirrored(NSRect(x: x, y: below, width: width, height: Self.height(of: words, width: width)))
            return [said, words]
        }
        let link = LinkButton(NewSessionWords.learnMore, look: look, target: self, action: #selector(pressedLearnMore(_:)))
        link.userInterfaceLayoutDirection = direction
        let size = link.intrinsicContentSize
        link.frame = mirrored(NSRect(x: x, y: below + (Self.about - Double(size.height)) / 2, width: min(Double(size.width), width), height: Double(size.height)))
        return [said, link]
    }

    /// How far below their top `views`, laid out by ``signInViews(_:way:form:more:x:y:width:)``, reach.
    private static func height(_ views: [NSView]) -> Double {
        guard let top = views.map({ Double($0.frame.minY) }).min() else { return 0 }
        return (views.map { Double($0.frame.maxY) }.max() ?? top) - top
    }

    /// `words` under a pop-up at `x`, `width` wide: quiet, or in the warning tone where they warn;
    /// where they end.
    private func help(_ words: String, warns: Bool, x: Double, y: Double, width: Double) -> Double {
        guard warns else { return place(quiet(words, width: width), x: x, y: y, width: width) }
        warned = words
        let warn = Self.styled(words, .interface(.small), Tint(look.warning), width: width, direction: direction)
        return place(warn, x: x, y: y, width: width)
    }

    private func lineLabel(_ words: String) -> NSTextField {
        Self.label(Self.text(words, .interface(.small), look.textSecondary, direction: direction).cut(.byTruncatingTail))
    }

    /// `words` as a line's label at `x`, centred on a small button's height at `y`.
    private func placeLabel(_ words: String, x: Double, y: Double) {
        let label = lineLabel(words), size = label.fittingSize
        label.frame = mirrored(NSRect(x: x - NSTextField.labelPadding, y: y + (ButtonSize.small.height - Double(size.height)) / 2, width: min(Double(size.width), Self.labelWidth), height: Double(size.height)))
        addSubview(label)
    }

    /// A line's control, the Form segments or a pop-up, at `x` and `y`, spanning its column's `room`
    /// to the box's trailing padding whatever its words.
    static func spanning(x: Double, y: Double, room: Double) -> NSRect {
        NSRect(x: x, y: y, width: room, height: ButtonSize.small.height)
    }

    /// A small pop-up titled `title`, whose press does `action`, at `x` and `y` spanning `room`,
    /// named `name` to VoiceOver with its title as its value.
    private func popUp(_ title: String, action: Selector, name: String, x: Double, y: Double, room: Double) -> SailButton {
        let button = SailButton(title, kind: .secondary, size: .small, popUp: true, look: look, target: self, action: action)
        button.setAccessibilityLabel(name)
        button.setAccessibilityValue(title)
        button.userInterfaceLayoutDirection = direction
        button.frame = mirrored(Self.spanning(x: x, y: y, room: room).insetBy(dx: -Look.controlRoom, dy: -Look.controlRoom))
        addSubview(button)
        return button
    }

    /// "Mode" and the pop-up of the server's labels, named `name` to VoiceOver, or, for a harness of
    /// one mode, its label said as a value is, in ink, where a pop-up's title would stand; where the
    /// line ends.
    private func modeLine(_ offered: [AgentMode], mode: String, name: String, x: Double, after: Double, y: Double, room: Double) -> Double {
        placeLabel(NewSessionWords.mode, x: x, y: y)
        let title = offered.first { $0.mode == mode }?.label ?? mode
        guard offered.count > 1 else {
            let value = Self.label(Self.text(title, .interface(ButtonSize.small.label), look.text, direction: direction).cut(.byTruncatingTail)), size = value.fittingSize
            value.frame = mirrored(NSRect(x: after, y: y + (ButtonSize.small.height - Double(size.height)) / 2, width: min(Double(size.width), room), height: Double(size.height)))
            value.setAccessibilityLabel(name)
            value.setAccessibilityValue(title)
            addSubview(value)
            modeValue = value
            return y + ButtonSize.small.height
        }
        modeChoices = offered.map { Choice(item: Picker.Item(MenuRow.Content($0.label, current: $0.mode == mode)), act: .mode($0.mode)) }
        modes = popUp(title, action: #selector(pressedModes(_:)), name: name, x: after, y: y, room: room)
        return y + ButtonSize.small.height
    }

    /// "Form" and its segments, Chat and Terminal (4k), for a person who works in both; where the
    /// line ends.
    private func formLine(_ forms: [SessionForm], form: SessionForm, x: Double, after: Double, y: Double, room: Double) -> Double {
        placeLabel(NewSessionWords.form, x: x, y: y)
        let segments = Segments(NewSessionWords.formsShown(forms), chosen: form, height: ButtonSize.small.height, look: look) { NewSessionWords.formWord($0) }
        segments.userInterfaceLayoutDirection = direction
        segments.frame = mirrored(Self.spanning(x: after, y: y, room: room))
        segments.onChoose = { [weak self] form in self?.on(.form(form)) }
        addSubview(segments)
        formSwitch = segments
        return y + ButtonSize.small.height
    }

    /// "Sign in" and its pop-up, titled by how the harness starts now: its own sign-in, the person's
    /// key where they have one, and Store a Key apart; where the line ends.
    private func signInLine(_ offer: AgentOffer, way: Way, x: Double, after: Double, y: Double, room: Double) -> Double {
        placeLabel(NewSessionWords.signIn, x: x, y: y)
        let account = offer.signIn?.name, key = NewSessionWords.key(offer)
        let ways = [(account, Way.signIn), (key, Way.key)].compactMap { title, chose -> Choice? in
            guard let title, !title.isEmpty else { return nil }
            return Choice(item: Picker.Item(MenuRow.Content(title, current: chose == way)), act: .way(chose))
        }
        wayChoices = ways + [Choice(item: Picker.Item(MenuRow.Content(NewSessionWords.storeKey, current: false), divided: true), act: .storeKey)]
        let button = popUp(NewSessionWords.way(offer, way), action: #selector(pressedSignIn(_:)), name: NewSessionWords.signIn, x: after, y: y, room: room)
        button.holdsKeys = holder == .signIn
        signIn = button
        return y + ButtonSize.small.height
    }

    /// `line`, if any, said at `y`: in crimson where no key can be stored.
    private func said(_ line: Line?, y: inout Double, width: Double) {
        guard let said = line?.said else { return }
        quietLine(said.words, failed: said.failed, y: &y, width: width)
    }

    /// A quiet line across the box at `y`, under a hairline: a fact said, not a refusal, in crimson
    /// where it `failed`. `y` moves past it.
    private func quietLine(_ said: String, failed: Bool = false, y: inout Double, width: Double) {
        let start = Self.padding, room = width - 2 * start
        hairlines.append(y)
        let words = Self.wrapping(said, .interface(.small), failed ? Tint(look.error) : look.textSecondary, width: room, direction: direction)
        y = place(words, x: Self.lettered, y: y + NewSessionMeasure.quietTop, width: room) + Look.Space.s
    }

    /// The foot's keys, quiet mono, ordered in the box's own direction whatever was typed.
    private func hint(_ words: String) -> NSTextField {
        Self.label(Self.text(words, mono.font(.key) as NSFont, look.textTertiary, direction: direction, writing: direction == .rightToLeft ? .rightToLeft : .leftToRight).cut(.byTruncatingTail))
    }

    /// The foot at `y`: the keys, as `hint` words them for the room the button leaves, at its leading
    /// end, its button, if any, at the trailing; a small button tall either way; where it ends.
    private func foot(_ button: SailButton?, hint: ((Double) -> NSTextField)?, y: Double, width: Double) -> Double {
        let size = button?.intrinsicContentSize ?? .zero, room = Look.controlRoom
        let box = NSRect(x: width - Self.padding - Double(size.width), y: y + Self.gap, width: Double(size.width), height: ButtonSize.small.height)
        if let button {
            button.frame = mirrored(box.insetBy(dx: -room, dy: -room))
            button.userInterfaceLayoutDirection = direction
            addSubview(button)
        }
        if let worded = hint {
            let room = Double(box.minX) - 2 * Self.padding, hint = worded(room), hintSize = hint.fittingSize
            let hintWidth = min(Double(hintSize.width), room)
            hint.frame = mirrored(NSRect(x: Self.lettered, y: Double(box.midY) - Double(hintSize.height) / 2, width: max(hintWidth, 0), height: Double(hintSize.height)))
            addSubview(hint)
        }
        return Double(box.maxY) + NewSessionMeasure.footUnder
    }

    /// `view` added at `x`, `y`, `width` wide at its own height for that width; where it ends.
    private func place(_ view: NSTextField, x: Double, y: Double, width: Double) -> Double {
        let height = Self.height(of: view, width: width)
        view.frame = mirrored(NSRect(x: x, y: y, width: width, height: height))
        addSubview(view)
        return y + height
    }

    private func said(_ words: String, failed: Bool = false, width: Double) -> NSTextField {
        Self.styled(words, .interface(.small), failed ? Tint(look.error) : look.textSecondary, width: width, direction: direction)
    }

    private func quiet(_ words: String, width: Double) -> NSTextField {
        Self.styled(words, .interface(.small), look.textTertiary, width: width, direction: direction)
    }

    /// `rect`, laid out left to right in the box, turned about its middle right to left.
    private func mirrored(_ rect: NSRect) -> NSRect {
        guard direction == .rightToLeft else { return rect }
        return NSRect(x: boxWidth - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    static func text(_ words: String, _ font: NSFont, _ ink: Tint, direction: NSUserInterfaceLayoutDirection, writing: NSWritingDirection = .natural) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = direction == .rightToLeft ? .right : .left
        style.baseWritingDirection = writing
        return NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: NSColor(ink), .paragraphStyle: style])
    }

    static func label(_ words: NSAttributedString) -> NSTextField {
        let label = NSTextField(labelWithAttributedString: words)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        return label
    }

    /// Words wrapped at `width`, which a click leaves as they are.
    static func wrapping(_ words: String, _ font: NSFont, _ ink: Tint, width: Double, direction: NSUserInterfaceLayoutDirection) -> NSTextField {
        wrapping(text(words, font, ink, direction: direction), width: width)
    }

    /// Words wrapped at `width` on lines as tall as their style says: a kind's settings, whose
    /// lines stand level with the controls beside them.
    static func styled(_ words: String, _ text: TextSetting, _ ink: Tint, width: Double, direction: NSUserInterfaceLayoutDirection) -> NSTextField {
        wrapping(text.said(words, ink, alignment: direction == .rightToLeft ? .right : .left), width: width)
    }

    private static func wrapping(_ words: NSAttributedString, width: Double) -> NSTextField {
        let label = Words.wrapping()
        label.attributedStringValue = words
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.preferredMaxLayoutWidth = width
        return label
    }

    /// A label's height `width` wide: its words wrapped, whole points.
    static func height(of label: NSTextField, width: Double) -> Double {
        guard label.maximumNumberOfLines != 1, let cell = label.cell else { return ceil(Double(label.fittingSize.height)) }
        return ceil(Double(cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10000)).height))
    }

    @objc private func pressedStart(_: Any?) {
        on(.start)
    }

    @objc private func pressedShell(_: Any?) {
        on(.shell)
    }

    @objc private func pressedClose(_: Any?) {
        on(.close)
    }

    @objc private func pressedLearnMore(_: Any?) {
        on(.learnMore)
    }

    @objc private func pressedModes(_: Any?) {
        openModes(withKeys: false)
    }

    @objc private func pressedSignIn(_: Any?) {
        openSignIn(withKeys: false)
    }

    /// The modes listed under their pop-up, the one in force checked; `withKeys`, it highlighted.
    func openModes(withKeys: Bool) {
        if let modes { open(modeChoices, from: modes, withKeys: withKeys) }
    }

    /// The ways in listed under Sign in's pop-up, Store a Key apart.
    func openSignIn(withKeys: Bool) {
        if let signIn { open(wayChoices, from: signIn, withKeys: withKeys) }
    }

    /// `choices` listed under `button`, or the list closed where it is the one open: its opener's
    /// press toggles it.
    private func open(_ choices: [Choice], from button: SailButton, withKeys: Bool) {
        if picker.anchor === button { return picker.close() }
        picker.open(choices.map(\.item), from: button, withKeys: withKeys, takingKeys: false) { [weak self] index in self?.on(choices[index].act) }
    }

    /// The values the open list offers, top to bottom; none while none is open.
    package var listed: [String] {
        picker.isOpen ? picker.list.items.map(\.row.title) : []
    }

    package override func draw(_: NSRect) {
        NSColor(look.separator).setFill()
        for line in hairlines {
            NSRect(x: 0, y: line, width: Double(bounds.width), height: Look.hairline).fill()
        }
    }
}

extension ModeMemory {
    /// Where `person`'s starts are kept: one person on one control plane, so whoever signs in next
    /// on this Mac, or the same handle on another control plane, inherits nothing. The parts are
    /// joined by the unit separator, which neither an address nor a handle holds.
    static func key(for person: WorkspacesModel.Person) -> String {
        ["sail.agentStarts", person.controlPlane, person.handle].joined(separator: "\u{1F}")
    }

    /// What `defaults` remember of `person`'s starts; nothing, before any or past a reading.
    static func stored(in defaults: UserDefaults, for person: WorkspacesModel.Person) -> ModeMemory {
        defaults.data(forKey: key(for: person)).flatMap { try? JSONDecoder().decode(ModeMemory.self, from: $0) } ?? ModeMemory()
    }

    func store(in defaults: UserDefaults, for person: WorkspacesModel.Person) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key(for: person))
    }
}

/// A veil over the panel: drawn, never clicked.
@MainActor
final class Veil: NSView {
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}
