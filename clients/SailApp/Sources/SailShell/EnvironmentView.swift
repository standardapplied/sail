import AppKit
import SailAPI
import SailControls
import SailDesign
import SailLook

/// What a channel's Environment page shows: skeleton rows while it is first read; why its first read failed; a channel not set
/// up, with Set Up for who may set it up; or its sections.
package enum EnvironmentShows: Equatable {
    case reading
    case failed(SailError)
    case notSetUp(setsUp: Bool)
    case shown(EnvironmentFacts)
}

/// An Environment's sections as the page draws them: each repository by its folder and address, the size (none when it names
/// none) and what is said of it being applied, the template's card, the agents by name, and whether Change is offered.
package struct EnvironmentFacts: Equatable {
    /// A label-and-value row: a fact on one line.
    package struct Row: Equatable {
        package let label: String?
        package let value: String

        package init(_ label: String?, _ value: String) {
            self.label = label
            self.value = value
        }
    }

    /// A banner's tone and words.
    package struct Notice: Equatable {
        package let tone: BannerTone
        package let title: String
        package let line: String?

        package init(_ tone: BannerTone, _ title: String, line: String? = nil) {
            self.tone = tone
            self.title = title
            self.line = line
        }
    }

    /// What the Template section's head offers: Build, Edit, Continue Editing or Take Over.
    package enum Action: Equatable, Sendable {
        case build, edit, continueEditing, takeOver

        package var title: String {
            switch self {
            case .build: TemplateWords.build
            case .edit: TemplateWords.edit
            case .continueEditing: TemplateWords.continueEditing
            case .takeOver: TemplateWords.takeOver
            }
        }

        /// What its button says while it is asked, or while the server does it.
        package var flying: String? {
            switch self {
            case .build: TemplateWords.building
            case .edit: TemplateWords.opening
            case .takeOver: TemplateWords.takingOver
            case .continueEditing: nil
            }
        }
    }

    /// The action at the Template section's head, in flight while it is asked or the server does it.
    package struct Offer: Equatable {
        package let action: Action
        package var flying = false

        package init(_ action: Action, flying: Bool = false) {
            self.action = action
            self.flying = flying
        }
    }

    /// The Template section: skeleton rows until it is read; else its action at its head, the build card, banners over its rows and
    /// a quiet line under them.
    package struct Template: Equatable {
        package var reading = false
        package var offer: Offer?
        package var notices: [Notice] = []
        package var rows: [Row] = []
        package var line: String?
        package var build: BuildCardShows?

        package init(reading: Bool = false, offer: Offer? = nil, notices: [Notice] = [], rows: [Row] = [], line: String? = nil, build: BuildCardShows? = nil) {
            self.reading = reading
            self.offer = offer
            self.notices = notices
            self.rows = rows
            self.line = line
            self.build = build
        }
    }

    package var repositories: [Row]
    package var computer: [Row]
    package var computerSaid: [String]
    package var template: Template
    package var agents: [String]
    package var changes: Bool

    package init(repositories: [Row], computer: [Row], computerSaid: [String] = [], template: Template, agents: [String], changes: Bool) {
        self.repositories = repositories
        self.computer = computer
        self.computerSaid = computerSaid
        self.template = template
        self.agents = agents
        self.changes = changes
    }
}

/// A channel's Environment page (`environment` of the V5 sheets), standing where its threads and thread stand, with no title of its
/// own: a reading column at most 640 pt wide inside the page's padding, scrolling where the pane is shorter. Four sections, each an
/// eyebrow head with its action at its end: Repositories and Computer, with Change where the person may change them; Template, its
/// card; Agents. The rows are label-and-value rows in a list's frame, the sections of words sharing one label column so their values
/// line up down the page. First read, each head stands over skeleton rows; a read that failed says why, with Try Again (the board's
/// empty state); a channel not set up says so, with Set Up for who may set it up. Drawn again only when what it shows changes, the
/// build card kept across, so its mark keeps drawing; mirrored right to left.
@MainActor
package final class EnvironmentView: NSView {
    /// Change pressed, on Repositories or on Computer.
    var onChange: @MainActor () -> Void = {}
    /// Set Up pressed on a channel not set up.
    var onSetUp: @MainActor () -> Void = {}
    /// Try Again pressed where the read failed.
    var onTryAgain: @MainActor () -> Void = {}
    /// The Template section's action pressed, at its head or, Build Again, on its build card.
    var onTemplate: @MainActor (EnvironmentFacts.Action) -> Void = { _ in }
    /// The Template section's action at its head, while one shows.
    package private(set) var templateAction: SailButton?

    var look: Look {
        didSet {
            guard look != oldValue else { return }
            buildCard.look = look
            scroll.look = look
            let shown = shows
            shows = nil
            shown.map(show)
        }
    }

    package private(set) var shows: EnvironmentShows?
    /// The template's build card, kept while the page lives.
    package let buildCard: BuildCard
    /// The sections, while they show.
    package private(set) var column: BlockColumn?
    /// What the page says in place of its sections.
    package private(set) var state: EmptyState?
    private let scroll: QuietScrollView
    private let document = Flipped()
    private let mono: LabelFont
    private let titleFont: TitleFont

    package init(look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        buildCard = BuildCard(look: look, titleFont: titleFont, mono: mono)
        scroll = QuietScrollView(look: look)
        super.init(frame: .zero)
        scroll.documentView = document
        addSubview(scroll)
        buildCard.onBuildAgain = { [weak self] in self?.onTemplate(.build) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// The page as `shows` says, made again only when that changes.
    package func show(_ shows: EnvironmentShows) {
        guard shows != self.shows else { return }
        self.shows = shows
        column?.removeFromSuperview()
        state?.removeFromSuperview()
        (column, state, templateAction) = (nil, nil, nil)
        switch shows {
        case .reading: column = BlockColumn(reading())
        case let .failed(error):
            let again = error.mayTryAgain ? [button(Said.tryAgain, .regular, #selector(tryAgain(_:)))] : []
            state = EmptyState(icon: .cloudOff, title: EnvironmentWords.failed, body: error.description, actions: again, look: look, titleFont: titleFont)
        case let .notSetUp(setsUp):
            let setUp = setsUp ? [button(EnvironmentWords.setUp, .regular, #selector(setUp(_:)), kind: .primary)] : []
            state = EmptyState(
                icon: .layers, title: EnvironmentWords.notSetUp, body: setsUp ? EnvironmentWords.setsUp : EnvironmentWords.othersSetUp, actions: setUp, look: look, titleFont: titleFont
            )
        case let .shown(facts): column = BlockColumn(sections(facts))
        }
        if let column { document.addSubview(column) }
        if let state { addSubview(state) }
        direct(self)
        needsLayout = true
    }

    /// Each section's head over skeleton rows.
    private func reading() -> [EnvironmentParts.Block] {
        let sections: [(String, [Double])] = [
            (EnvironmentWords.repositories, [220, 260, 180]), (EnvironmentWords.computer, [120, 100, 110]), (EnvironmentWords.template, [90, 140, 160, 280]),
            (EnvironmentWords.agents, [110, 70]),
        ]
        return sections.enumerated().flatMap { at, section in
            [head(section.0, gap: at == 0 ? 0 : EnvironmentParts.sectionGap), EnvironmentParts.skeletons(section.1, look: look)]
        }
    }

    /// Repositories, Computer, Template and Agents, each headed, Change where the person may change them.
    private func sections(_ facts: EnvironmentFacts) -> [EnvironmentParts.Block] {
        let labels = (facts.computer + facts.template.rows).compactMap(\.label) + [EnvironmentWords.cpu, EnvironmentWords.memory, EnvironmentWords.disk]
        let change = { [self] in facts.changes ? [button(EnvironmentWords.change, .small, #selector(change(_:)))] : [] }
        var blocks = [head(EnvironmentWords.repositories, actions: change(), gap: 0)]
        blocks.append(facts.repositories.isEmpty
            ? EnvironmentParts.none(EnvironmentWords.noRepositories, look: look)
            : EnvironmentParts.rows(facts.repositories.map { ($0.label, $0.value) }, mono: mono, look: look))
        blocks.append(head(EnvironmentWords.computer, actions: change()))
        blocks.append(facts.computer.isEmpty
            ? EnvironmentParts.none(EnvironmentWords.noSize, look: look)
            : EnvironmentParts.rows(facts.computer.map { ($0.label, $0.value) }, labels: labels, look: look))
        blocks += facts.computerSaid.map { EnvironmentParts.line($0, ink: look.textTertiary) }
        blocks += template(facts.template, labels: labels)
        blocks.append(head(EnvironmentWords.agents))
        blocks.append(EnvironmentParts.rows(facts.agents.map { (nil, $0) }, look: look))
        return blocks
    }

    /// The Template section: its head with its action, then skeleton rows, or the build card, its banners, its rows and a line
    /// under them.
    private func template(_ template: EnvironmentFacts.Template, labels: [String]) -> [EnvironmentParts.Block] {
        templateAction = template.offer.map { offer in
            let made = button(offer.action.title, .small, #selector(templateAction(_:)))
            made.fly(offer.flying ? offer.action.flying : nil)
            return made
        }
        var blocks = [head(EnvironmentWords.template, actions: [templateAction].compactMap(\.self))]
        if template.reading { return blocks + [EnvironmentParts.skeletons([90, 140, 160, 280], look: look)] }
        if let build = template.build {
            if buildCard.build != build { buildCard.show(build) }
            blocks.append(EnvironmentParts.card(buildCard, look: look) { [buildCard] in buildCard.height(width: $0) })
        }
        blocks += template.notices.map { EnvironmentParts.banner(Banner($0.tone, title: $0.title, line: $0.line, bold: false, look: look)) }
        if !template.rows.isEmpty { blocks.append(EnvironmentParts.rows(template.rows.map { ($0.label, $0.value) }, labels: labels, look: look)) }
        if let line = template.line { blocks.append(EnvironmentParts.line(line, ink: look.textTertiary)) }
        return blocks
    }

    private func head(_ name: String, actions: [SailButton] = [], gap: Double = EnvironmentParts.sectionGap) -> EnvironmentParts.Block {
        EnvironmentParts.head(name, actions: actions, mono: mono, look: look, gap: gap)
    }

    private func button(_ title: String, _ size: ButtonSize, _ action: Selector, kind: ButtonKind = .secondary) -> SailButton {
        SailButton(title, kind: kind, size: size, look: look, target: self, action: action)
    }

    /// `view` and everything in it laid out in the page's direction.
    private func direct(_ view: NSView) {
        for child in view.subviews where child !== buildCard {
            child.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            direct(child)
        }
        buildCard.userInterfaceLayoutDirection = userInterfaceLayoutDirection
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            direct(self)
            needsLayout = true
        }
    }

    @objc private func change(_: Any?) {
        onChange()
    }

    @objc private func setUp(_: Any?) {
        onSetUp()
    }

    @objc private func tryAgain(_: Any?) {
        onTryAgain()
    }

    @objc private func templateAction(_: Any?) {
        guard case let .shown(facts) = shows, let offer = facts.template.offer else { return }
        onTemplate(offer.action)
    }

    /// How tall the page's column and its padding are at `width`: what the page scrolls through.
    package func height(width: Double) -> Double {
        (column?.height(width: Self.columnWidth(width)) ?? 0) + 2 * EnvironmentParts.top
    }

    /// The Template section alone as the page draws it, its head flush with its top: what the gallery shows of each of its states.
    package func templateSection(_ template: EnvironmentFacts.Template) -> BlockColumn {
        var blocks = self.template(template, labels: template.rows.compactMap(\.label) + [EnvironmentWords.cpu, EnvironmentWords.memory, EnvironmentWords.disk])
        blocks[0].gap = 0
        return BlockColumn(blocks)
    }

    /// What the page says, a line each, as the drive reads it: "reading"; a section's name and its action ("Repositories ·
    /// Change", "Template · Edit", or "Template · Opening" while it is in flight), then each row ("app · github.com/acme/app"), what
    /// a frame says when it holds nothing, a line under it, a banner by its tone ("warning · title · line") and a build card by its
    /// lines (``BuildCardShows/lines``); or the words in place of the sections and their action.
    package var said: [String] {
        switch shows {
        case nil, .reading?: return ["reading"]
        case let .failed(error)?: return [EnvironmentWords.failed, error.description] + (error.mayTryAgain ? [Said.tryAgain] : [])
        case let .notSetUp(setsUp)?: return [EnvironmentWords.notSetUp, setsUp ? EnvironmentWords.setsUp : EnvironmentWords.othersSetUp] + (setsUp ? [EnvironmentWords.setUp] : [])
        case let .shown(facts)?:
            let head = { (name: String, acts: Bool) in acts && facts.changes ? "\(name) · \(EnvironmentWords.change)" : name }
            let rows = { (rows: [EnvironmentFacts.Row]) in rows.map { [$0.label, $0.value].compactMap(\.self).joined(separator: " · ") } }
            let template = facts.template
            let notices = template.notices.map { ["\($0.tone)", $0.title, $0.line].compactMap(\.self).joined(separator: " · ") }
            var said: [String] = [head(EnvironmentWords.repositories, true)]
            said += facts.repositories.isEmpty ? [EnvironmentWords.noRepositories] : rows(facts.repositories)
            said.append(head(EnvironmentWords.computer, true))
            said += (facts.computer.isEmpty ? [EnvironmentWords.noSize] : rows(facts.computer)) + facts.computerSaid
            said.append([EnvironmentWords.template, template.offer.map { $0.flying ? $0.action.flying ?? $0.action.title : $0.action.title }].compactMap(\.self).joined(separator: " · "))
            said += (template.reading ? ["reading"] : []) + (template.build?.lines ?? []) + notices + rows(template.rows)
            said += [template.line].compactMap(\.self)
            return said + [EnvironmentWords.agents] + facts.agents
        }
    }

    /// The reading column's width in a page `width` wide.
    package static func columnWidth(_ width: Double) -> Double {
        max(min(width - 2 * EnvironmentParts.sides, EnvironmentParts.column), 0)
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), columnWidth = Self.columnWidth(width)
        scroll.frame = bounds
        let tall = height(width: width)
        document.frame = NSRect(x: 0, y: 0, width: Double(scroll.contentSize.width), height: max(tall, Double(scroll.contentSize.height)))
        let x = userInterfaceLayoutDirection == .rightToLeft ? Double(document.frame.width) - EnvironmentParts.sides - columnWidth : EnvironmentParts.sides
        column?.frame = NSRect(x: x, y: EnvironmentParts.top, width: columnWidth, height: tall - 2 * EnvironmentParts.top)
        state?.centre(in: bounds, widest: width - 2 * EnvironmentParts.sides)
    }
}

/// A view whose origin is its top left: what the page's column scrolls in.
@MainActor
private final class Flipped: NSView {
    override var isFlipped: Bool {
        true
    }
}
