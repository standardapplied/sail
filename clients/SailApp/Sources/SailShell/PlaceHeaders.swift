import AppKit
import Observation
import SailAPI
import SailControls
import SailLook
import SailPanels
import SwiftUI

/// The open thread's controls at the trailing end of its header (DESIGN-SYSTEM.md section 4, item 6): its owner's Files and Terminal,
/// each opening or closing its drawer (``onOpen``), on while its drawer shows (``shown``), both off with why while Sail does not ask
/// the server (``off``) but one that shows, which closes; and, for a thread read, ⋯, whose menu is what the person may do with the
/// thread's task (``TaskOffer``) and then, its owner, with its computer (``ComputerItem``), a group of its own; ⋯ is off while that is
/// nothing, and while a write of the task is under way, its words saying so.
@Observable
@MainActor
package final class ThreadActions {
    /// A drawer's button as the header shows it: on while its drawer shows; off, why.
    package struct Control: Equatable, Identifiable {
        package let part: ThreadPart
        package let held: Bool
        package let why: String?

        package var id: String {
            part.said
        }
    }

    /// The drawers the person is offered, their owner's Files and Terminal; none for anyone else.
    package var drawers: [ThreadPart] = []
    /// Why Files and Terminal cannot be opened now; nil, they can.
    package var off: ThreadPartsOff?
    /// The drawers that show, whose buttons are on.
    package var shown: Set<ThreadPart> = []
    /// The thread's task as ⋯ offers it; nil, a thread not yet read: no ⋯.
    package var task: ThreadTask?
    /// What its owner may do with the thread's computer from ⋯; none for anyone else.
    package var computer: [ComputerItem] = []
    /// ⋯'s menu shows.
    package var menuOpen = false

    @ObservationIgnored package var onOpen: @MainActor (ThreadPart) -> Void = { _ in }
    @ObservationIgnored package var onTask: @MainActor (TaskOffer) -> Void = { _ in }
    @ObservationIgnored package var onComputer: @MainActor (ComputerOffer) -> Void = { _ in }

    package init() {}

    /// Files then Terminal, where the person is offered them.
    package var controls: [Control] {
        [ThreadPart.files, .terminal].filter(drawers.contains).map { part in
            let held = shown.contains(part)
            return Control(part: part, held: held, why: off == nil || held ? nil : off?.said(part))
        }
    }

    /// ⋯'s rows: what the person may do with the task, then the computer's items under a separator; none while a write of the task
    /// is under way.
    package var menu: [MenuItem] {
        guard let task, task.busy == nil else { return [] }
        return TaskOffer.items(task.offers) + ComputerItem.items(computer, after: !task.offers.isEmpty)
    }

    /// Why ⋯ is off: a write of the task under way, in its words, or nothing to offer.
    package var moreOff: String? {
        task?.busy ?? (menu.isEmpty ? PlaceWords.nothingToDo : nil)
    }

    /// The titles of ⋯'s rows, as the drive reads them.
    package var offered: [String] {
        menu.compactMap(\.choice?.title)
    }

    /// The row `id` of ⋯'s menu chosen.
    package func choose(_ id: String) {
        if let offer = task?.offers.first(where: { $0.id == id }) { return onTask(offer) }
        if let item = computer.first(where: { $0.id == id && $0.enabled }) { onComputer(item.offer) }
    }
}

/// A thread's header row over its conversation (DESIGN-SYSTEM.md section 4, item 6), the kit's: its state's glyph, its channel as a
/// quiet button to the channel's page and `›` (``channel``), for a sub-thread the thread it was started from as another, which
/// opens that thread (``parent``), its title, and in the small style what it is doing (``said``); a
/// restricted thread's lock after them; at its trailing end who is in it, a quiet button with their count whose menu lists its
/// people and its agents (``ThreadMembers``), then the thread's controls (``ThreadActions``). Hosted in the thread's pane,
/// which lays it at its top.
@MainActor
package final class ThreadHeader: NSView, GlidesItsLead {
    @Observable
    @MainActor
    fileprivate final class Model {
        var status: Status?
        var said = ""
        var channel: String?
        var parent: String?
        var members: ThreadMembers?
        var membersOpen = false
        var look: Look
        var rightToLeft = false
        /// Its leading group's glide as the side panel moves beside it.
        @ObservationIgnored let lead = LeadGlide()

        init(status: Status?, look: Look) {
            self.status = status
            self.look = look
        }
    }

    package let facts: ThreadHeaderFacts
    fileprivate let model: Model
    private let actions: ThreadActions?
    private let hosting: NSHostingView<ThreadHeaderView>

    /// The state its glyph says; nil, none.
    package var status: Status? {
        get { model.status }
        set { if model.status != newValue { model.status = newValue } }
    }

    /// What the thread is doing, in words; none, nothing said after the title.
    package var said: String {
        get { model.said }
        set { if model.said != newValue { model.said = newValue } }
    }

    /// Its channel as the row says it before the title, `# app`; nil, none. Pressed, ``onChannel``.
    package var channel: String? {
        get { model.channel }
        set { if model.channel != newValue { model.channel = newValue } }
    }

    package var onChannel: @MainActor () -> Void = {}

    /// The thread a sub-thread was started from, by its title, as the row says it between the channel and the title; nil, none.
    /// Pressed, ``onParent``.
    package var parent: String? {
        get { model.parent }
        set { if model.parent != newValue { model.parent = newValue } }
    }

    package var onParent: @MainActor () -> Void = {}

    /// Who is in the thread; nil, not read yet: no members button.
    package var members: ThreadMembers? {
        get { model.members }
        set { if model.members != newValue { model.members = newValue } }
    }

    /// The members' menu's rows: the people under their head, the person themself first and said to be them, each with what their
    /// replies are while an agent takes part; then the agents under theirs, the one working said to be.
    package static func items(_ members: ThreadMembers) -> [MenuItem] {
        let people = members.people.enumerated().map { index, person in
            MenuItem.row(MenuChoice("person.\(index)", person.you ? PlaceWords.you(person.name) : person.name, detail: person.said))
        }
        let agents = members.agents.enumerated().map { index, agent in MenuItem.row(MenuChoice("agent.\(index)", agent.name, detail: agent.said)) }
        return (people.isEmpty ? [] : [.head(ChannelWords.people)] + people) + (agents.isEmpty ? [] : [.head(ChannelWords.agents)] + agents)
    }

    package var look: Look {
        get { model.look }
        set { if model.look != newValue { model.look = newValue } }
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { model.rightToLeft = userInterfaceLayoutDirection == .rightToLeft }
    }

    /// `actions`, the thread's controls at its end; none, a header with no controls (a new thread written).
    package init(_ facts: ThreadHeaderFacts, status: Status? = nil, look: Look, mono: LabelFont, actions: ThreadActions? = nil) {
        self.facts = facts
        let model = Model(status: status, look: look)
        self.model = model
        self.actions = actions
        actions?.menuOpen = false
        hosting = NSHostingView(rootView: ThreadHeaderView(facts: facts, model: model, actions: actions, mono: MonoFaces(mono), onChannel: {}, onParent: {}))
        super.init(frame: .zero)
        hosting.sizingOptions = []
        hosting.rootView = ThreadHeaderView(
            facts: facts, model: model, actions: actions, mono: MonoFaces(mono), onChannel: { [weak self] in self?.onChannel() }, onParent: { [weak self] in self?.onParent() }
        )
        pin(hosting)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: HeaderMeasure.height)
    }


    /// Its menus float over the header: hidden, or out of its window, the header lets them go.
    override package func viewDidHide() {
        super.viewDidHide()
        actions?.menuOpen = false
        model.membersOpen = false
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil else { return }
        actions?.menuOpen = false
        model.membersOpen = false
    }
}

extension NSView {
    /// `hosted` filling this view by constraints, so the window's layout engine takes it in as it comes into the window, as its own
    /// views come and go, never in the middle of the engine taking in the window's other views.
    fileprivate func pin(_ hosted: NSView) {
        hosted.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosted)
        NSLayoutConstraint.activate([
            hosted.leadingAnchor.constraint(equalTo: leadingAnchor), hosted.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosted.topAnchor.constraint(equalTo: topAnchor), hosted.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

/// The accessibility identifiers the drive finds a place's header's controls by.
package enum HeaderIDs {
    package static let channel = "thread.channel", more = "thread.more", members = "channel.members", threadMembers = "thread.members"
    package static let parent = "thread.parent"
    package static let terminalChannel = "terminals.channel", terminalFiles = "terminals.files", openThread = "terminals.openThread"
    package static let terminalTitle = "terminals.title", terminalSplitRight = "terminals.splitRight", terminalSplitDown = "terminals.splitDown", terminalClose = "terminals.close"

    package static func drawer(_ part: ThreadPart) -> String {
        "thread.\(part.said.lowercased())"
    }

    package static func view(_ part: ChannelPart) -> String {
        "channel.view.\(part.said.lowercased())"
    }
}

private struct ThreadHeaderView: View {
    let facts: ThreadHeaderFacts
    @Bindable fileprivate var model: ThreadHeader.Model
    let actions: ThreadActions?
    let mono: MonoFaces
    let onChannel: () -> Void
    let onParent: () -> Void

    var body: some View {
        Kit.HeaderBar {
            Kit.PlaceLine(
                glyph: model.status.map { .status($0.glyph, said: $0.said) } ?? .none,
                crumb: model.channel.map { Kit.PlaceLine.Crumb($0, identifier: HeaderIDs.channel, press: onChannel) },
                parent: model.parent.map { Kit.PlaceLine.Crumb($0, identifier: HeaderIDs.parent, press: onParent) },
                title: facts.title, detail: model.said, mark: facts.restricted ? (.symbol(.lock), ThreadWords.restricted) : nil
            )
        } trail: {
            if let members = model.members, members.count > 0 {
                Kit.Button(String(members.count), kind: .quiet, size: .small, icon: .symbol(.people), on: model.membersOpen) { model.membersOpen.toggle() }
                    .tip(ThreadWords.members)
                    .kitMenu(isPresented: $model.membersOpen, from: .header, items: ThreadHeader.items(members)) { _ in }
                    .accessibilityIdentifier(HeaderIDs.threadMembers)
            }
            if let actions { ThreadControls(actions: actions) }
        }
        .environment(\.look, model.look)
        .environment(\.mono, mono)
        .environment(\.layoutDirection, model.rightToLeft ? .rightToLeft : .leftToRight)
        .environment(\.leadGlide, model.lead)
    }
}

/// Files and Terminal as the kit's IconButtons, their keys on their tooltips; then ⋯ and its menu, hung under it.
private struct ThreadControls: View {
    @Bindable var actions: ThreadActions

    var body: some View {
        ForEach(actions.controls) { control in
            Kit.IconButton(
                control.part.icon ?? .symbol(.more), tip: control.held ? PlaceWords.hide(control.part) : PlaceWords.show(control.part), shortcut: control.part.key.flatMap { Keys.said($0, in: [.thread]) },
                on: control.held, offBecause: control.why
            ) { actions.onOpen(control.part) }
                .accessibilityIdentifier(HeaderIDs.drawer(control.part))
                .accessibilityValue(control.held ? PlaceWords.on : PlaceWords.off)
        }
        if actions.task != nil {
            Kit.IconButton(.symbol(.more), tip: ThreadWords.more, on: actions.menuOpen, offBecause: actions.moreOff) { actions.menuOpen.toggle() }
                .kitMenu(isPresented: $actions.menuOpen, from: .header, items: actions.menu) { actions.choose($0) }
                .accessibilityIdentifier(HeaderIDs.more)
        }
    }
}

/// A channel's header over its views (DESIGN-SYSTEM.md section 4, item 6), the kit's: the channel's `#` and its name, cut at its end,
/// the connection's word after it while it is not live (the working mark after Reconnecting); at its trailing end the channel's
/// views as the kit's underline tabs on the header's hairline, then its members, a quiet button with their count whose menu lists
/// them and offers Add people. Hosted in the channel's place, which lays it at its top.
@MainActor
package final class ChannelHeader: NSView, GlidesItsLead {
    @Observable
    @MainActor
    package final class Model {
        package var members: ChannelMembers
        package var adds = false
        package var connection: ChannelConnection
        package var chosen: ChannelPart
        package var membersOpen = false
        var look: Look
        var rightToLeft = false
        /// Its leading group's glide as the side panel moves beside it.
        @ObservationIgnored let lead = LeadGlide()

        init(members: ChannelMembers, connection: ChannelConnection, chosen: ChannelPart, look: Look) {
            self.members = members
            self.connection = connection
            self.chosen = chosen
            self.look = look
        }
    }

    package let model: Model
    private let hosting: NSHostingView<ChannelHeaderView>

    package var connection: ChannelConnection {
        get { model.connection }
        set { if model.connection != newValue { model.connection = newValue } }
    }

    package var look: Look {
        get { model.look }
        set { if model.look != newValue { model.look = newValue } }
    }

    /// Add people chosen in the members' menu.
    package var onAddPeople: @MainActor () -> Void = {}

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { model.rightToLeft = userInterfaceLayoutDirection == .rightToLeft }
    }

    /// The header of channel `name`, switching between `parts` with `chosen` chosen, telling `onPart` of a part chosen.
    package init(
        name: String, members: ChannelMembers, connection: ChannelConnection = .live, parts: [ChannelPart] = [], chosen: ChannelPart = .threads, look: Look, mono: LabelFont,
        onPart: @escaping @MainActor (ChannelPart) -> Void = { _ in }
    ) {
        let model = Model(members: members, connection: connection, chosen: chosen, look: look)
        self.model = model
        hosting = NSHostingView(rootView: ChannelHeaderView(name: name, parts: parts, model: model, mono: MonoFaces(mono), onPart: onPart, onAddPeople: {}))
        super.init(frame: .zero)
        hosting.sizingOptions = []
        hosting.rootView = ChannelHeaderView(name: name, parts: parts, model: model, mono: MonoFaces(mono), onPart: onPart) { [weak self] in self?.onAddPeople() }
        pin(hosting)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: HeaderMeasure.height)
    }


    /// The members' menu floats over the header: hidden, or out of its window, the header lets it go.
    override package func viewDidHide() {
        super.viewDidHide()
        model.membersOpen = false
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { model.membersOpen = false }
    }

    /// The members' menu's rows: the people under their head, the person themself first and said to be them, then the agents under
    /// theirs, each for the person it acts for; then, while people can be added, Add people, apart.
    package static func items(_ members: ChannelMembers, adds: Bool) -> [MenuItem] {
        let people = members.people.enumerated().map { index, person in
            MenuItem.row(MenuChoice("person.\(index)", person.you ? PlaceWords.you(person.name) : person.name))
        }
        let agents = members.agents.enumerated().map { index, agent in MenuItem.row(MenuChoice("agent.\(index)", agent)) }
        return (people.isEmpty ? [] : [.head(ChannelWords.people)] + people) + (agents.isEmpty ? [] : [.head(ChannelWords.agents)] + agents)
            + (adds ? [.separator, .row(MenuChoice(addPeople, ChannelWords.addPeople, icon: .symbol(.addPerson)))] : [])
    }

    package static let addPeople = "addPeople"
}

private struct ChannelHeaderView: View {
    let name: String
    let parts: [ChannelPart]
    @Bindable var model: ChannelHeader.Model
    let mono: MonoFaces
    let onPart: (ChannelPart) -> Void
    let onAddPeople: () -> Void

    var body: some View {
        Kit.HeaderBar {
            HStack(spacing: HeaderMeasure.glyphGap) {
                Kit.PlaceLine(glyph: .icon(.symbol(.hash)), title: name, detail: model.connection.said ?? "")
                if model.connection.working { Kit.BusyMark() }
            }
        } trail: {
            if parts.count > 1 {
                Kit.Tabs(parts.map { Kit.Tabs.Tab($0.said, $0.said, identifier: HeaderIDs.view($0)) }, chosen: chosen, height: TabsMeasure.header, stepKeys: Command.siblingKeys)
                    .padding(.trailing, HeaderMeasure.gap - HeaderMeasure.controlGap)
            }
            Kit.Button(model.members.said, kind: .quiet, size: .small, icon: .symbol(.people), on: model.membersOpen) { model.membersOpen.toggle() }
                .tip(ChannelWords.members)
                .kitMenu(isPresented: $model.membersOpen, from: .header, items: ChannelHeader.items(model.members, adds: model.adds)) { id in
                    if id == ChannelHeader.addPeople { onAddPeople() }
                }
                .accessibilityIdentifier(HeaderIDs.members)
        }
        .environment(\.look, model.look)
        .environment(\.mono, mono)
        .environment(\.layoutDirection, model.rightToLeft ? .rightToLeft : .leftToRight)
        .environment(\.leadGlide, model.lead)
    }

    private var chosen: Binding<String> {
        Binding(get: { model.chosen.said }, set: { said in
            guard let part = parts.first(where: { $0.said == said }), part != model.chosen else { return }
            onPart(part)
        })
    }
}

/// What a place's header says beyond its places' own words, each once.
package enum PlaceWords {
    package static let nothingToDo = "Nothing to do with this thread now", on = "On", off = "Off"

    package static func show(_ part: ThreadPart) -> String {
        "Show \(part.said.lowercased())"
    }

    package static func hide(_ part: ThreadPart) -> String {
        "Hide \(part.said.lowercased())"
    }

    /// A member who is the person reading: "Ada (you)".
    package static func you(_ name: String) -> String {
        "\(name) (\(ChannelWords.you.lowercased()))"
    }
}

/// The Terminals place's header row (DESIGN-SYSTEM.md section 6, Terminals), the kit's: the terminal shown, this Mac's (its state's
/// glyph, its title, its folder) or a Cloud session's (`# channel` as a quiet button to the channel's page, `›`, its thread, its
/// title); at its end, for this Mac's terminal, Split Right and Split Down (⌘D, ⇧⌘D), then Files beside the terminal shown, this
/// Mac's or a Cloud session's (on while they show, ⌥⌘F), and for this Mac's terminal Close (⌘W), set apart at the far end; for a
/// Cloud session Files and Open thread only. A double-click on its title begins its rename. Hosted at the place's top.
@MainActor
package final class TerminalsHeader: NSView, GlidesItsLead {
    /// What it says of the terminal shown.
    package struct Words: Equatable {
        package let glyph: Kit.RowGlyph
        package let channel: String?
        package let title: String
        package let detail: String

        package init(glyph: Kit.RowGlyph, channel: String? = nil, title: String, detail: String = "") {
            self.glyph = glyph
            self.channel = channel
            self.title = title
            self.detail = detail
        }
    }

    @Observable
    @MainActor
    fileprivate final class Model {
        var words: Words?
        var files: Bool?
        var opensThread = false
        /// One of this Mac's terminals shows: it splits and closes from here.
        var splits = false
        var renames = false
        var look: Look
        var rightToLeft = false
        /// Its leading group's glide as the side panel moves beside it.
        @ObservationIgnored let lead = LeadGlide()

        init(look: Look) {
            self.look = look
        }
    }

    fileprivate let model: Model
    private let hosting: NSHostingView<TerminalsHeaderView>

    /// What it says; nil, nothing: it hides.
    package var words: Words? {
        get { model.words }
        set {
            if model.words != newValue { model.words = newValue }
            isHidden = newValue == nil
        }
    }

    /// Whether the Files show beside the terminal shown; nil, no Files offered (no terminal shows).
    package var files: Bool? {
        get { model.files }
        set { if model.files != newValue { model.files = newValue } }
    }

    /// Whether it offers Open thread: a Cloud session shows.
    package var opensThread: Bool {
        get { model.opensThread }
        set { if model.opensThread != newValue { model.opensThread = newValue } }
    }

    /// Whether it offers Split Right, Split Down and Close: one of this Mac's terminals shows (Cloud sessions are not split, and
    /// ⌘W only puts one away).
    package var splits: Bool {
        get { model.splits }
        set { if model.splits != newValue { model.splits = newValue } }
    }

    /// Whether a double-click on its title begins a rename: the terminal shown has a row that can be renamed.
    package var renames: Bool {
        get { model.renames }
        set { if model.renames != newValue { model.renames = newValue } }
    }

    package var look: Look {
        get { model.look }
        set { if model.look != newValue { model.look = newValue } }
    }

    package var onFiles: @MainActor () -> Void = {}
    package var onOpenThread: @MainActor () -> Void = {}
    package var onChannel: @MainActor () -> Void = {}
    package var onSplitRight: @MainActor () -> Void = {}
    package var onSplitDown: @MainActor () -> Void = {}
    package var onClose: @MainActor () -> Void = {}
    package var onRename: @MainActor () -> Void = {}

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { model.rightToLeft = userInterfaceLayoutDirection == .rightToLeft }
    }

    package init(look: Look, mono: LabelFont) {
        let model = Model(look: look)
        self.model = model
        hosting = NSHostingView(rootView: TerminalsHeaderView(model: model, mono: MonoFaces(mono), act: { _ in }))
        super.init(frame: .zero)
        hosting.sizingOptions = []
        hosting.rootView = TerminalsHeaderView(model: model, mono: MonoFaces(mono)) { [weak self] pressed in
            switch pressed {
            case .files: self?.onFiles()
            case .openThread: self?.onOpenThread()
            case .channel: self?.onChannel()
            case .splitRight: self?.onSplitRight()
            case .splitDown: self?.onSplitDown()
            case .close: self?.onClose()
            case .rename: self?.onRename()
            }
        }
        pin(hosting)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }
}

private struct TerminalsHeaderView: View {
    enum Pressed {
        case files, openThread, channel, splitRight, splitDown, close, rename
    }

    fileprivate let model: TerminalsHeader.Model
    let mono: MonoFaces
    let act: (Pressed) -> Void

    var body: some View {
        Kit.HeaderBar {
            if let words = model.words {
                Kit.PlaceLine(
                    glyph: words.glyph, crumb: words.channel.map { Kit.PlaceLine.Crumb($0, identifier: HeaderIDs.terminalChannel) { act(.channel) } },
                    title: words.title, detail: words.detail, renames: model.renames ? (TerminalsWords.renameHint, HeaderIDs.terminalTitle, { act(.rename) }) : nil
                )
            }
        } trail: {
            if model.splits {
                Kit.IconButton(.symbol(.splitRight), tip: TerminalsWords.splitRight, shortcut: Keys.said(.splitRight, in: [.terminals])) { act(.splitRight) }
                    .accessibilityIdentifier(HeaderIDs.terminalSplitRight)
                Kit.IconButton(.symbol(.splitDown), tip: TerminalsWords.splitDown, shortcut: Keys.said(.splitDown, in: [.terminals])) { act(.splitDown) }
                    .accessibilityIdentifier(HeaderIDs.terminalSplitDown)
            }
            if let shown = model.files {
                Kit.IconButton(.symbol(.folder), tip: shown ? PlaceWords.hide(.files) : PlaceWords.show(.files), shortcut: Keys.said(.files, in: [.terminals]), on: shown) { act(.files) }
                    .accessibilityIdentifier(HeaderIDs.terminalFiles)
            }
            if model.opensThread {
                Kit.Button(TerminalsWords.openThread, kind: .quiet, size: .small) { act(.openThread) }
                    .accessibilityIdentifier(HeaderIDs.openThread)
            }
            if model.splits {
                Kit.IconButton(.symbol(.close), tip: TerminalsWords.closeTip, shortcut: Keys.said(.closeTab)) { act(.close) }
                    .padding(.leading, HeaderMeasure.endGap)
                    .accessibilityIdentifier(HeaderIDs.terminalClose)
            }
        }
        .environment(\.look, model.look)
        .environment(\.mono, mono)
        .environment(\.layoutDirection, model.rightToLeft ? .rightToLeft : .leftToRight)
        .environment(\.leadGlide, model.lead)
    }
}

/// A place's header in the main surface: its leading group glides as the side panel moves beside it, while its trailing controls
/// stand (``HostedPanes``).
@MainActor
protocol GlidesItsLead: NSView {
    var leadGlide: LeadGlide { get }
}

extension ThreadHeader {
    var leadGlide: LeadGlide {
        model.lead
    }
}

extension ChannelHeader {
    var leadGlide: LeadGlide {
        model.lead
    }
}

extension TerminalsHeader {
    var leadGlide: LeadGlide {
        model.lead
    }
}
