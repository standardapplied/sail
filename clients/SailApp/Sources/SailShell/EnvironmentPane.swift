import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// A channel's Environment in the Channels section (``EnvironmentView``), live from the app's ``SessionStore``: the Environment the
/// store holds open (``SessionStore/open(environment:)``), drawn again as its events keep it true, new values in place and no banner
/// of their own. Change, offered where the server says the person may change it, and Set Up on a channel not set up where it says
/// they may set it up, each while the store asks the server, open one Change Environment sheet over the window (``ChangeEnvironmentSheet``), which sends its change as the store
/// sends it and is told what came of it; a sheet left open while its channel is no longer shown is withdrawn. The template's card
/// says its state, its words for who may build it (`whoami`'s `build`) and anyone else, and a build that finished while the page
/// was shown with a check until the page is left. People are named as the channel's members name them.
@MainActor
package final class EnvironmentPane: NSView {
    /// How many times the page was drawn from the store: what a test holds a change's reach to.
    package private(set) var draws = 0

    var store: SessionStore? {
        didSet { sheet?.withdraw() }
    }

    /// The channel whose Environment it shows; nil, none. Another channel withdraws a Change sheet open for this one.
    var channel: String? {
        didSet { if channel != oldValue { sheet?.withdraw() } }
    }

    /// What the person signed in may do, as their `whoami` names it: whether they may build a template.
    var capabilities: [Open<Capability>] = [] {
        didSet { if capabilities != oldValue, channel != nil { show() } }
    }

    /// The time zone its times are said in, and the time they are said as of.
    var timeZone = TimeZone.current
    var now: @MainActor () -> Date = { Date() }

    var look: Look {
        didSet {
            page.look = look
            sheet?.look = look
        }
    }

    package let page: EnvironmentView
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

    private var builds: Bool {
        capabilities.contains(.known(.build))
    }

    /// The page drawn again from the store, and the sheet told what came of its change.
    func show() {
        draws += 1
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
        let saying = EnvironmentSaying(me: store.me?.person.id, builds: builds, now: now(), timeZone: timeZone) { [weak self] id in self?.named(id) ?? SessionStore.someone }
        return .shown(EnvironmentFacts(environment, built: held.built, changes: changes(environment), saying: saying))
    }

    /// What `id` is called in the channel shown.
    private func named(_ id: String) -> String {
        channel.flatMap { store?.name(of: id, in: $0) } ?? SessionStore.someone
    }

    /// Change Environment over the window for the Environment shown, once at a time, for who may change it.
    private func askChange() {
        guard sheet == nil, let store, let channel, let environment = store.environment?.environment, store.environment?.channel == channel, changes(environment), let window
        else { return }
        let content = window.contentLayoutRect
        let width = min(ChangeEnvironmentSheet.width, Double(content.width) - 2 * ChangeEnvironmentSheet.inset), room = Double(content.height) - ChangeEnvironmentSheet.inset
        let made = ChangeEnvironmentSheet(
            ChangeEnvironment(environment), width: width, room: room, direction: userInterfaceLayoutDirection, address: "",
            named: { [weak self] changed in
                guard let self else { return (SessionStore.someone, "") }
                let who = changed.by == store.me?.person.id ? "You" : named(changed.by)
                return (who, WorkspacesModel.BuildCard.clock(changed.at, timeZone))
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

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        page.frame = bounds
    }
}

/// How the page says people and times to the person: who they are, what each person is called, whether they may build a template,
/// and the time it is where they are.
package struct EnvironmentSaying {
    let me: String?
    let builds: Bool
    let now: Date
    let timeZone: TimeZone
    let named: @MainActor (String) -> String

    package init(me: String?, builds: Bool, now: Date, timeZone: TimeZone, named: @escaping @MainActor (String) -> String) {
        self.me = me
        self.builds = builds
        self.now = now
        self.timeZone = timeZone
        self.named = named
    }

    func clock(_ date: Date) -> String {
        WorkspacesModel.BuildCard.clock(date, timeZone)
    }
}

extension EnvironmentFacts {
    /// What is said in place of a size: what a new thread's computer is then, which turns on whether a template was ever built.
    static func unsized(templateBuilt: Bool) -> [String] {
        [templateBuilt ? EnvironmentWords.noSizeTakesTemplates : EnvironmentWords.noSizeMeans]
    }

    /// `environment`'s sections as `saying` says them to the person, `built` the build that finished while it was shown, Change
    /// offered where `changes`.
    @MainActor
    package init(_ environment: ChannelEnvironment, built: ChannelEnvironment.Template.Build?, changes: Bool, saying: EnvironmentSaying) {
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
    /// The Template section for `template`, as `saying` says it, `built` the build that finished while it was shown: the build
    /// card while it builds, failed, or built; a banner for a server with no container engine, a template whose repositories
    /// changed, or one someone is editing; the rows of what is known of it, and what a missing one means. Build, Build Again, Edit,
    /// Take Over and Continue Editing are the next slice's: none is offered, and an admin is told what anyone is.
    @MainActor
    package init(_ template: ChannelEnvironment.Template, built: ChannelEnvironment.Template.Build?, saying: EnvironmentSaying) {
        if let built, template.state == .known(.ready) {
            self.init(build: Self.card(built, .done, version: template.version, saying: saying))
            return
        }
        if let build = template.build, [.known(.building), .known(.failed)].contains(template.state) {
            self.init(build: Self.card(build, template.state == .known(.building) ? .building : .failed, version: nil, saying: saying))
            return
        }
        let rows = Self.rows(of: template, saying: saying)
        switch template.state {
        case .known(.unavailable): self.init(notice: .init(.info, EnvironmentWords.unavailable, line: EnvironmentWords.noComputer))
        case .known(.missing):
            self.init(rows: [.init(EnvironmentWords.version, EnvironmentWords.noneYet)], line: EnvironmentWords.missing + (saying.builds ? "" : " " + EnvironmentWords.askToBuild))
        case .known(.failed): self.init(notice: .init(.error, EnvironmentWords.buildFailed, line: saying.builds ? nil : WorkspacesModel.BuildCard.askABuilder), rows: rows)
        default:
            if template.stale {
                let line = saying.builds ? EnvironmentWords.startsFrom(template.version ?? EnvironmentWords.noneYet) : EnvironmentWords.askToBuild
                self.init(notice: .init(.warning, EnvironmentWords.stale, line: line), rows: rows)
            } else if let editing = template.editing {
                let you = editing.by == saying.me, name = saying.named(editing.by)
                self.init(notice: .init(.info, EnvironmentWords.editing(name, you: you, since: saying.clock(editing.since)), line: you ? nil : EnvironmentWords.onlyEditor(name)), rows: rows)
            } else {
                self.init(rows: rows)
            }
        }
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

    /// The build card for `build` at `stage`: the building one, the one done (saved as `version`), or the one that failed, with its
    /// words for who may build it and anyone else; none offers Build Again yet.
    @MainActor
    private static func card(_ build: ChannelEnvironment.Template.Build, _ stage: BuildCardShows.Stage, version: String?, saying: EnvironmentSaying) -> BuildCardShows {
        let steps = max(build.steps, 1), step = stage == .done ? steps : min(max(build.step, 1), steps)
        let started = EnvironmentWords.started(by: build.by == saying.me ? "you" : saying.named(build.by), at: saying.clock(build.startedAt))
        let groups = WorkspacesModel.BuildCard.marks(build.stepNames, at: stage == .done ? steps + 1 : step, failed: stage == .failed).map { BuildCardShows.Group($0.name, $0.mark) }
        return switch stage {
        case .building:
            BuildCardShows(
                stage: .building, title: EnvironmentWords.building, started: started, startedAt: build.startedAt, done: Double(step) / Double(steps), at: "step \(step) of \(steps)",
                groups: groups, foot: EnvironmentWords.keepsGoing
            )
        case .done:
            BuildCardShows(
                stage: .done, title: EnvironmentWords.built, started: started + (version.map { " · saved as \($0)" } ?? ""), startedAt: build.startedAt,
                endedAt: build.endedAt ?? build.startedAt, done: 1, at: "step \(steps) of \(steps)", groups: groups, foot: version.map(EnvironmentWords.newThreadsStart)
            )
        case .failed, .unstarted:
            BuildCardShows(
                stage: .failed, title: EnvironmentWords.buildFailed, started: started, startedAt: build.startedAt, endedAt: build.endedAt ?? build.startedAt,
                done: Double(step) / Double(steps), at: "stopped at step \(step) of \(steps)", groups: groups,
                reason: WorkspacesModel.BuildCard.reason(build.reason, remedy: build.remedy), foot: saying.builds ? nil : WorkspacesModel.BuildCard.askABuilder
            )
        }
    }
}
