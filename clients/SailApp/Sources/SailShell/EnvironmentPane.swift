import AppKit
import SailAPI
import SailControls
import SailLook
import SailPanels
import SailSession

/// A channel's Environment in the Channels section (``EnvironmentView``), live from the app's ``SessionStore``: the Environment the
/// store holds open (``SessionStore/open(environment:)``), drawn again as its events keep it true, new values in place and no banner
/// of their own. Change, offered where the server says the person may change it, and Set Up on a channel not set up where it says
/// they may set it up, each while the store asks the server, open one Change Environment sheet over the window (``ChangeEnvironmentSheet``), which sends its change as the store
/// sends it and is told what came of it; a sheet left open while its channel is no longer shown is withdrawn. The template's card
/// says its state, what the person is offered of it as the kit says the server would take it (``ChannelEnvironment/templateOffers(me:)``,
/// nothing while the store no longer asks), its words for who builds and edits it (the server's `may.template`) and anyone else,
/// and a build that finished while the page was shown with a check until the page is left. Build, Edit, Continue Editing and Take
/// Over, and the edit session that stands in the page's place, are its ``TemplateEdit``'s. People are named as the channel's
/// members name them.
@MainActor
package final class EnvironmentPane: NSView {
    /// How many times the page was drawn from the store: what a test holds a change's reach to.
    package private(set) var draws = 0

    var store: SessionStore? {
        didSet {
            guard store !== oldValue else { return }
            sheet?.withdraw()
            edit.leave()
        }
    }

    /// The channel whose Environment it shows; nil, none. Another channel withdraws a Change sheet open for this one, and ends the
    /// template's edit session shown for it (the edit stays open at the server).
    var channel: String? {
        didSet {
            guard channel != oldValue else { return }
            sheet?.withdraw()
            edit.leave()
        }
    }

    /// What the template's terminal is made with; nil, none is.
    var machine: ThreadMachine?

    /// The time zone its times are said in, and the time they are said as of.
    var timeZone = TimeZone.current
    var now: @MainActor () -> Date = { Date() }

    var look: Look {
        didSet {
            page.look = look
            sheet?.look = look
            edit.relook()
        }
    }

    package let page: EnvironmentView
    /// The template's build and edit, as the person asks them here.
    package private(set) lazy var edit = TemplateEdit(pane: self, mono: mono, titleFont: titleFont)
    /// Change Environment, while it asks.
    package private(set) var sheet: ChangeEnvironmentSheet?
    /// The channel the sheet was opened for.
    private var sheetChannel: String?
    private let mono: LabelFont
    private let titleFont: TitleFont

    init(look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        page = EnvironmentView(look: look, mono: mono, titleFont: titleFont)
        super.init(frame: .zero)
        addSubview(page)
        page.onChange = { [weak self] in self?.askChange() }
        page.onSetUp = { [weak self] in self?.askChange() }
        page.onTemplate = { [weak self] in self?.edit.pressed($0) }
        page.onDefaultAgent = { [weak self] agent in
            guard let self, let channel else { return }
            store?.write(.defaultAgent(agent), channel: channel)
        }
        page.onTryAgain = { [weak self] in
            guard let self, let channel else { return }
            store?.retry(.environment(channel))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// Whether the person may change `environment`, or set it up where it is not, as the server said when they read it, while the
    /// store asks the server.
    private func changes(_ environment: ChannelEnvironment) -> Bool {
        store?.asks == true && (environment.setUp ? environment.may?.change : environment.may?.setUp) == true
    }

    /// The page drawn again from the store, its template's edit told first, and the sheet told what came of its change. The page
    /// is hidden while the edit session stands in its place.
    func show() {
        draws += 1
        edit.told()
        page.isHidden = edit.session != nil
        page.show(shows)
        guard let store, let write = store.environmentWrite, write.outcome != .underWay else { return }
        if write.channel == sheetChannel { sheet?.took(write.outcome) }
        store.settleEnvironmentWrite()
    }

    /// What the page shows of the store now.
    package var shows: EnvironmentShows {
        guard let store, let channel, let held = store.environment, held.channel == channel else { return .reading }
        guard let environment = held.environment else { return store.failed[.environment(channel)].map(EnvironmentShows.failed) ?? .reading }
        guard environment.setUp else { return .notSetUp(setsUp: changes(environment)) }
        let me = store.me?.person.id
        var saying = saying(me: me, builds: environment.may?.template == true)
        if store.asks, let me { saying.offers = environment.templateOffers(me: me) }
        (saying.asking, saying.refused, saying.ended) = (edit.asking, edit.refused, edit.ended)
        return .shown(EnvironmentFacts(environment, built: held.built, defaultAgent: defaultAgent(of: channel, offering: environment.agentsFound), changes: changes(environment), saying: saying))
    }

    /// `channel`'s default agent as its row offers it, of the agents its Environment offers (`offering`): shown as a write of it
    /// under way asks, and changed, as any of the channel's own writes is, while the store asks the server and none is on its way.
    /// Nil where the channel offers no agent and has no default.
    private func defaultAgent(of channel: String, offering: [String]) -> EnvironmentFacts.DefaultAgent? {
        guard let store, let held = store.me?.channels.first(where: { $0.id == channel }) else { return nil }
        let write = store.channelWrites[channel].flatMap { $0.underWay ? $0 : nil }
        let chosen = if case let .defaultAgent(asked)? = write?.kind { asked } else { held.defaultAgent }
        guard !offering.isEmpty || chosen != nil else { return nil }
        return EnvironmentFacts.DefaultAgent(
            offered: offering.map { .init(id: $0, name: EnvironmentWords.agent($0)) }, chosen: chosen,
            off: !store.asks ? PanelWords.notReached : write != nil ? PanelWords.writing : nil
        )
    }

    /// How people and times are said to person `me` here, who `builds` the template or does not.
    func saying(me: String?, builds: Bool = true) -> EnvironmentSaying {
        EnvironmentSaying(me: me, builds: builds, now: now(), timeZone: timeZone) { [weak self] id in self?.named(id) ?? SessionStore.someone }
    }

    /// What `id` is called in the channel shown.
    func named(_ id: String) -> String {
        channel.flatMap { store?.name(of: id, in: $0) } ?? SessionStore.someone
    }

    /// Change Environment over the window for the Environment shown, once at a time, for who may change it.
    private func askChange() {
        guard sheet == nil, let store, let channel, let environment = store.environment?.environment, store.environment?.channel == channel, changes(environment), let window
        else { return }
        let (width, room) = Self.sheetRoom(in: window)
        let made = ChangeEnvironmentSheet(
            ChangeEnvironment(environment), width: width, room: room, direction: userInterfaceLayoutDirection, address: "",
            named: { [weak self] changed in
                guard let self else { return (SessionStore.someone, "") }
                let who = changed.by == store.me?.person.id ? "You" : named(changed.by)
                return (who, TemplateBuild.clock(changed.at, timeZone))
            }, look: look, titleFont: titleFont, mono: mono
        )
        made.onSave = { [weak store] change, tag in store?.change(environment: channel, change, tag: tag) }
        made.onEnd = { [weak self] in
            self?.sheet = nil
            self?.sheetChannel = nil
        }
        (sheet, sheetChannel) = (made, channel)
        window.beginSheet(made) { _ in }
    }

    /// How wide Change Environment stands over `window`, and how tall it may grow, as the window is now.
    private static func sheetRoom(in window: NSWindow) -> (width: Double, room: Double) {
        let content = window.contentLayoutRect
        return (min(ChangeEnvironmentSheet.width, Double(content.width) - 2 * ChangeEnvironmentSheet.inset), Double(content.height) - ChangeEnvironmentSheet.inset)
    }

    /// Out of its window, or hidden with its section, the template's edit session ends as when another channel is shown: shown
    /// again, the page offers Continue Editing, and nothing asked before is taken up unasked.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { edit.leave() }
    }

    override package func viewDidHide() {
        super.viewDidHide()
        if !keptBehind { edit.leave() }
    }

    /// Hidden behind the thread a question about its unsaved file shows: it keeps its channel, its edit session, its terminal and
    /// its sheets, so shown again it stands as it was.
    var keptBehind = false

    /// The page and the edit session fill it, and Change Environment, a window of its own, is fitted again to what its window now
    /// leaves it.
    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        page.frame = bounds
        edit.session?.frame = bounds
        if let window, let sheet {
            let (width, room) = Self.sheetRoom(in: window)
            sheet.fit(width: width, room: room)
        }
    }
}

/// An ask of the template's the server refused, or did not answer: its sentence, then what to do where it says.
package struct TemplateRefused: Equatable {
    package let ask: TemplateAsk
    package let words: [String]

    package init(_ ask: TemplateAsk, _ error: SailError) {
        self.ask = ask
        words = TemplateWords.refusal(error)
    }
}

/// How the page says people and times to the person: who they are, what each person is called, whether they build and edit the
/// template, and the time it is where they are; and what stands of the template for them now: what they are offered, what they
/// asked that is not answered yet, an ask refused, and what became of their own save or discard.
package struct EnvironmentSaying {
    let me: String?
    let builds: Bool
    let now: Date
    let timeZone: TimeZone
    let named: @MainActor (String) -> String
    package var offers = TemplateOffers.none
    package var asking: TemplateAsk?
    package var refused: TemplateRefused?
    package var ended: EnvironmentFacts.Notice?

    /// A take-over of theirs is asked and not answered yet.
    var takesOver: Bool {
        if case .takeOver = asking { true } else { false }
    }

    package init(me: String?, builds: Bool, now: Date, timeZone: TimeZone, named: @escaping @MainActor (String) -> String) {
        self.me = me
        self.builds = builds
        self.now = now
        self.timeZone = timeZone
        self.named = named
    }

    func clock(_ date: Date) -> String {
        TemplateBuild.clock(date, timeZone)
    }
}

extension EnvironmentFacts {
    /// What is said in place of a size: what a new thread's computer is then, which turns on whether a template was ever built.
    static func unsized(templateBuilt: Bool) -> [String] {
        [templateBuilt ? EnvironmentWords.noSizeTakesTemplates : EnvironmentWords.noSizeMeans]
    }

    /// `environment`'s sections as `saying` says them to the person, `built` the build that finished while it was shown, its
    /// channel's `defaultAgent`, Change offered where `changes`.
    @MainActor
    package init(
        _ environment: ChannelEnvironment, built: ChannelEnvironment.Template.Build?, defaultAgent: DefaultAgent? = nil, changes: Bool, saying: EnvironmentSaying
    ) {
        let computer = environment.computer
        self.init(
            repositories: environment.repositories.map { .init($0.path, EnvironmentWords.address($0.url)) },
            computer: computer.map { computer in
                [.init(EnvironmentWords.cpu, EnvironmentWords.cores(computer.cpu)), .init(EnvironmentWords.memory, EnvironmentWords.size(computer.memory)),
                 .init(EnvironmentWords.disk, EnvironmentWords.size(computer.disk))]
            } ?? [],
            computerSaid: computer.map(Self.said) ?? Self.unsized(templateBuilt: environment.template?.version != nil),
            template: environment.template.map { Template($0, built: built, saying: saying) } ?? Template(reading: true),
            agents: environment.agentsFound.map(EnvironmentWords.agent),
            defaultAgent: defaultAgent,
            changes: changes
        )
    }
}

extension EnvironmentFacts {
    /// What is said under the size: a new size being applied, each of the person's own workspaces that kept its old size, and how
    /// many others did.
    static func said(_ computer: ChannelEnvironment.Computer) -> [String] {
        let others = computer.keptCount - computer.kept.count
        return (computer.applying ? [EnvironmentWords.applying] : []) + computer.kept.map(EnvironmentWords.kept)
            + (others > 0 ? [EnvironmentWords.kept(count: others, others: !computer.kept.isEmpty)] : [])
    }
}

extension EnvironmentFacts.Template {
    /// The Template section for `template`, as `saying` says it, `built` the build that finished while it was shown. Its build
    /// card while it builds, once it failed (a build that could not begin too, and one that failed with a version still current,
    /// over that version's rows), or built, Build Again on a failed one where the person is offered a build. Banners, in this
    /// order: an ask of theirs the server refused, in its words; the last verb of an edit that did not succeed; what became of
    /// their own save or discard; a server with no container engine; repositories changed since it was built; and the open edit,
    /// who and since, what the server is doing with it, and that it stopped. Then the rows of what is known of it, and what a
    /// missing one means. At its head, the one action the person is offered (``EnvironmentSaying/offers``): Build, where no card
    /// offers it again; else Edit, Continue Editing or Take Over; in flight while it is asked or the server does it.
    @MainActor
    package init(_ template: ChannelEnvironment.Template, built: ChannelEnvironment.Template.Build?, saying: EnvironmentSaying) {
        let state = template.state
        var card: BuildCardShows?
        if let built, state == .known(.ready) {
            card = Self.card(built, .done, version: template.version, saying: saying)
        } else if let build = template.build, state == .known(.building) || state == .known(.failed) || build.reason != nil {
            card = Self.card(build, state == .known(.building) ? .building : .failed, version: nil, saying: saying)
        }
        let builtNow = card?.stage == .done
        var notices: [EnvironmentFacts.Notice] = []
        if let refused = saying.refused, card?.buildsAgain != true || refused.ask != .build {
            notices.append(.init(.error, refused.words[0], line: refused.words.dropFirst().first))
        } else if let refused = saying.refused {
            card?.refusal = refused.words
        }
        if let failed = template.failed { notices.append(Self.notice(of: failed, editing: template.editing, saying: saying)) }
        if let ended = saying.ended { notices.append(ended) }
        var rows = Self.rows(of: template, saying: saying), line: String?
        switch state {
        case .known(.unavailable):
            notices.append(.init(.info, EnvironmentWords.unavailable, line: EnvironmentWords.noComputer))
            rows = []
        case .known(.missing):
            rows = [.init(EnvironmentWords.version, EnvironmentWords.noneYet)]
            line = EnvironmentWords.missing + (saying.builds ? "" : " " + EnvironmentWords.askToBuild)
        case .known(.building): if card != nil { rows = [] }
        case .known(.failed):
            if card == nil { notices.append(.init(.error, EnvironmentWords.buildFailed, line: saying.builds ? nil : TemplateBuild.askABuilder)) } else { rows = [] }
        default:
            if builtNow { rows = [] }
            if template.stale, !builtNow {
                notices.append(.init(.warning, EnvironmentWords.stale, line: saying.builds ? EnvironmentWords.startsFrom(template.version ?? EnvironmentWords.noneYet) : EnvironmentWords.askToBuild))
            }
        }
        if let editing = template.editing { notices.append(Self.notice(of: editing, version: template.version, saying: saying)) }
        self.init(offer: Self.offer(template.editing, card: card, saying: saying), notices: notices, rows: rows, line: line, build: card)
    }

    /// The action at the section's head: the person's own edit being opened or taken over, in flight; else what they are offered,
    /// in flight while it is asked: Build, but where the card offers it as Build Again, when the head offers Edit where they are
    /// offered that too (a build that keeps failing may need the template edited); else Edit, Continue Editing or Take Over.
    @MainActor
    private static func offer(_ editing: ChannelEnvironment.Template.Editing?, card: BuildCardShows?, saying: EnvironmentSaying) -> EnvironmentFacts.Offer? {
        let offers = saying.offers
        if let editing, editing.by == saying.me {
            if editing.phase == .known(.opening) { return .init(.edit, flying: true) }
            if editing.phase == .known(.takingOver) { return .init(.takeOver, flying: true) }
        }
        if offers.build, card?.buildsAgain != true { return .init(.build, flying: saying.asking == .build) }
        if offers.edit { return .init(.edit, flying: saying.asking == .edit) }
        if offers.continueEditing { return .init(.continueEditing) }
        if offers.takeOver { return .init(.takeOver, flying: saying.takesOver) }
        return nil
    }

    /// The open edit, as its editor and anyone else are told it.
    @MainActor
    private static func notice(of editing: ChannelEnvironment.Template.Editing, version: String?, saying: EnvironmentSaying) -> EnvironmentFacts.Notice {
        let you = editing.by == saying.me, name = saying.named(editing.by), since = saying.clock(editing.since)
        let said = EnvironmentWords.editing(name, you: you, since: since)
        let stopped = editing.leftAt == nil ? TemplateWords.notRunning : TemplateWords.leftAlone
        guard you else {
            switch editing.phase {
            case .known(.stopped): return .init(.info, said + " " + stopped, line: TemplateWords.othersKept(name))
            case let .known(phase):
                let from = editing.from.map { $0 == saying.me ? TemplateWords.you : saying.named($0) }
                return .init(.info, TemplateWords.other(name, phase, from: from) ?? said, line: saying.builds ? nil : EnvironmentWords.onlyEditor(name))
            case .unknown: return .init(.info, said, line: saying.builds ? nil : EnvironmentWords.onlyEditor(name))
            }
        }
        switch editing.phase {
        case .known(.opening): return .init(.info, TemplateWords.openingForYou)
        case .known(.stopped): return .init(.info, said + " " + stopped, line: TemplateWords.yoursKept)
        case .known(.saving): return .init(.info, TemplateWords.savingYours, line: TemplateWords.untilSaved(version))
        case .known(.discarding): return .init(.info, TemplateWords.discardingYours, line: TemplateWords.staysAt(version))
        case .known(.takingOver): return .init(.info, TemplateWords.takingOverFrom(editing.from.map(saying.named)))
        case .known(.open), .unknown: return .init(.info, said)
        }
    }

    /// The last verb of an edit that did not succeed: the server's reason and what to do where it gives them to this reader, else
    /// that it did not; and, of their own save or discard, that the edit stays open with their changes.
    @MainActor
    static func notice(of failed: ChannelEnvironment.Template.Failed, editing: ChannelEnvironment.Template.Editing?, saying: EnvironmentSaying) -> EnvironmentFacts.Notice {
        let you = failed.by == saying.me
        var verb: TemplateVerb?
        if case let .known(known) = failed.verb { verb = known }
        let kept = you && editing?.by == saying.me && (verb == .save || verb == .discard) ? TemplateWords.keptAndOpen : nil
        let fix = Said.fix(failed.remedy ?? [], otherwise: nil)
        let line = [fix, kept].compactMap(\.self).joined(separator: " ")
        return .init(.error, failed.reason ?? TemplateWords.failed(verb, by: saying.named(failed.by), you: you), line: line.isEmpty ? nil : line)
    }

    /// A template's version, who saved it, when, and its note, each where it is known.
    @MainActor
    private static func rows(of template: ChannelEnvironment.Template, saying: EnvironmentSaying) -> [EnvironmentFacts.Row] {
        [
            .init(EnvironmentWords.version, template.version ?? EnvironmentWords.noneYet), template.savedBy.map { .init(EnvironmentWords.savedBy, saying.named($0)) },
            template.savedAt.map { .init(EnvironmentWords.saved, EnvironmentWords.day($0, now: saying.now, timeZone: saying.timeZone)) },
            template.note.map { .init(EnvironmentWords.note, $0) },
        ].compactMap(\.self)
    }

    /// The build card for `build` at `stage`: the building one, the one done (saved as `version`), or the one that failed, its
    /// groups the server's (rule 21), with Build Again and what it keeps where the person is offered a build, in flight while it is
    /// asked, and its words for anyone else. A build that could not begin (it ended at no step) says so with no bar and no groups.
    @MainActor
    private static func card(_ build: ChannelEnvironment.Template.Build, _ stage: BuildCardShows.Stage, version: String?, saying: EnvironmentSaying) -> BuildCardShows {
        let steps = max(build.steps, 1), step = stage == .done ? steps : min(max(build.step, 1), steps)
        let started = EnvironmentWords.started(by: build.by == saying.me ? "you" : saying.named(build.by), at: saying.clock(build.startedAt))
        let groups = TemplateBuild.marks(groups: build.groups, of: steps, at: stage == .done ? steps + 1 : step, failed: stage == .failed).map { BuildCardShows.Group($0.name, $0.mark) }
        switch stage {
        case .building:
            return BuildCardShows(
                stage: .building, title: EnvironmentWords.building, started: started, startedAt: build.startedAt, done: Double(min(max(build.step, 0), steps)) / Double(steps),
                at: "step \(step) of \(steps)", groups: groups, foot: EnvironmentWords.keepsGoing
            )
        case .done:
            return BuildCardShows(
                stage: .done, title: EnvironmentWords.built, started: started + (version.map { " · saved as \($0)" } ?? ""), startedAt: build.startedAt,
                endedAt: build.endedAt ?? build.startedAt, done: 1, at: "step \(steps) of \(steps)", groups: groups, foot: version.map(EnvironmentWords.newThreadsStart)
            )
        case .failed, .unstarted:
            let again = saying.offers.build, began = build.step > 0
            return BuildCardShows(
                stage: .failed, title: began ? EnvironmentWords.buildFailed : TemplateWords.didNotStart, started: started, startedAt: build.startedAt,
                endedAt: build.endedAt ?? build.startedAt, done: began ? Double(step) / Double(steps) : 0, at: began ? "stopped at step \(step) of \(steps)" : nil,
                groups: began ? groups : [], reason: TemplateBuild.reason(build.reason, remedy: build.remedy), buildsAgain: again, asking: saying.asking == .build,
                foot: again ? (began ? TemplateBuild.picksUp(at: step, of: steps) : nil) : saying.builds ? nil : TemplateBuild.askABuilder
            )
        }
    }
}
