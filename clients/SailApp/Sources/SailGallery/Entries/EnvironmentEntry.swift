import AppKit
import SailAPI
import SailControls
import SailLook
import SailShell

/// V5's Environment, drawn by the app's own page (``EnvironmentView``) from Environments as the server tells them: the page in each
/// state, the template's card in each state for who may build it and anyone else, and the build card as today's and with the
/// proposed groups.
@MainActor
extension GalleryEntry {
    static let environment = GalleryEntry(name: "environment", title: "Environment", columns: 2, specimens: environments)
    static let templateCard = GalleryEntry(name: "template-card", title: "Template card", columns: 2, specimens: templateCards)
    static let buildCard = GalleryEntry(name: "build-card", title: "Build card", columns: 2, specimens: buildCards)

    /// The page across the channel's two columns on a wide window, and at the least they are laid in.
    static let environmentWide = 944.0, environmentTall = 560.0

    // MARK: The page

    static func environments(look: Look, mono: LabelFont) -> [Specimen] {
        guard let titleFont = try? TitleFont(directory: Gallery.fonts) else { return [] }
        let least = headerThreeLeast, sample = EnvironmentSample()
        func page(_ label: String, _ shows: EnvironmentShows, width: Double = environmentWide, rightToLeft: Bool = false) -> Specimen {
            let view = EnvironmentView(look: look, mono: mono, titleFont: titleFont)
            view.show(shows)
            view.frame = NSRect(x: 0, y: 0, width: width, height: environmentTall)
            view.layoutSubtreeIfNeeded()
            return Specimen(label: label, view: view, size: NSSize(width: width, height: max(view.height(width: width), environmentTall)), rightToLeft: rightToLeft) { _ in
                view.layoutSubtreeIfNeeded()
                shownSkeletons(view)
            }
        }
        let ready = sample.shows(.ready)
        return [
            page("a member who may change it, an admin: Change on what they may change", ready),
            page("a viewer, who may change nothing: the same facts, no actions", sample.shows(.ready, changes: false, builds: false)),
            page("no repositories; the template not built yet", sample.shows(.missing, repositories: [])),
            page("changed by Grace while you look: the new values, the template stale; no banner of its own", sample.shows(.stale, repositories: EnvironmentSample.repositories + [EnvironmentSample.web])),
            page("a new size on its way to the running workspaces; yours and two others kept their old size", sample.shows(.ready, computer: EnvironmentSample.applying)),
            page("first read", .reading),
            page("its read failed", .failed(.unreachable("The network connection was lost."))),
            page("not set up, for a member who may set it up", .notSetUp(setsUp: true)),
            page("not set up, for anyone else", .notSetUp(setsUp: false)),
            page("narrow: the least the channel’s columns are laid in (\(Int(least)) pt)", ready, width: least),
            page("right to left", ready, width: least, rightToLeft: true),
        ]
    }

    /// The skeleton bars in `view` drawn at once, as they show once their delay is over.
    static func shownSkeletons(_ view: NSView) {
        for child in view.subviews {
            if child is Skeleton { child.alphaValue = 1 }
            shownSkeletons(child)
        }
    }

    // MARK: The template's card

    static func templateCards(look: Look, mono: LabelFont) -> [Specimen] {
        guard let titleFont = try? TitleFont(directory: Gallery.fonts) else { return [] }
        let sample = EnvironmentSample()
        func card(_ label: String, _ state: EnvironmentSample.State, builds: Bool = true, rightToLeft: Bool = false) -> Specimen {
            let page = EnvironmentView(look: look, mono: mono, titleFont: titleFont)
            let view = page.templateSection(sample.template(state, builds: builds))
            let width = EnvironmentParts.column
            return Specimen(label: label, view: view, size: NSSize(width: width, height: view.height(width: width)), rightToLeft: rightToLeft) { _ in
                view.layoutSubtreeIfNeeded()
                shownSkeletons(view)
            }
        }
        return [
            card("ready: version, saved by, when, note", .ready),
            card("not read yet, a moment after Set Up", .unread),
            card("stale, for an admin", .stale),
            card("stale, for a member who may not build", .stale, builds: false),
            card("missing: no version yet, for an admin", .missing),
            card("missing, for a member who may not build", .missing, builds: false),
            card("building: the build card inside", .building),
            card("built: the build card says so until the page is left", .built),
            card("build failed, for an admin", .failed),
            card("build failed, for a member who may not build", .failed, builds: false),
            card("editing, by someone else", .editing),
            card("editing, by you", .editingByYou),
            card("unavailable: a server with no container engine", .unavailable),
            card("right to left, stale", .stale, rightToLeft: true),
            card("right to left, editing by someone else", .editing, rightToLeft: true),
        ]
    }

    // MARK: The build card

    static func buildCards(look: Look, mono: LabelFont) -> [Specimen] {
        guard let titleFont = try? TitleFont(directory: Gallery.fonts) else { return [] }
        func card(_ label: String, _ shows: BuildCardShows?, width: Double = EnvironmentParts.column, rightToLeft: Bool = false) -> Specimen? {
            guard let shows else { return nil }
            let view = BuildCard(look: look, titleFont: titleFont, mono: mono)
            view.userInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
            view.show(shows)
            let holder = Holder(view, look: look)
            let height = view.height(width: width - 2 * Look.hairline) + 2 * Look.hairline
            return Specimen(label: label, view: holder, size: NSSize(width: width, height: height), rightToLeft: rightToLeft)
        }
        let today = TodayBuild(look: look), proposed = ProposedBuild()
        let cards: [Specimen?] = [
            card("today, building: Project saved, five groups; runtimes inside Tools installed", today.card(failed: false)),
            card("proposed, building: seven groups, who, when, step n of 18, You can close this", proposed.build(.building)),
            card("today, failed at a step, for an admin", today.card(failed: true)),
            card("proposed, failed at a step, for an admin: the server’s words, Build Again", proposed.build(.failed)),
            card("proposed, done: every group checked", proposed.build(.done)),
            card("proposed, failed, for a member who may not build", proposed.build(.failed, admin: false)),
            card("proposed, Build Again in flight", proposed.build(.failed, asking: true)),
            card("proposed, building, at the least column", proposed.build(.building), width: headerThreeLeast - 2 * EnvironmentParts.sides),
            card("proposed, failed, right to left", proposed.build(.failed), rightToLeft: true),
        ]
        return cards.compactMap(\.self)
    }
}

/// The Environments the gallery draws, as the server tells them, and the person they are said to: Grace saved the template and
/// changed the Environment; the person is Ada.
@MainActor
struct EnvironmentSample {
    /// The template's states the sheets draw.
    enum State {
        case ready, unread, stale, missing, building, built, failed, editing, editingByYou, unavailable
    }

    static let (ada, grace) = ("fde_ada", "fde_grace")
    static let channel = "00000000-0000-7000-8000-000000000040"
    static let repositories: [ChannelEnvironment.Repository] = [
        .init(url: "https://github.com/acme/app.git", path: "app"), .init(url: "https://github.com/acme/billing-and-invoicing-service.git", path: "billing"),
        .init(url: "https://github.com/acme/docs-site.git", path: "docs"),
    ]
    static let web = ChannelEnvironment.Repository(url: "https://github.com/acme/web.git", path: "web")
    static let computer = ChannelEnvironment.Computer(cpu: 4, memory: "8GB", disk: "50GB")
    static let applying = ChannelEnvironment.Computer(cpu: 8, memory: "16GB", disk: "100GB", pending: true, keptOldSize: 3, failed: [.init(workspace: "t-1a2b3c4d", reason: "The workspace is stopped; it takes the new size when it starts.")])
    /// 14:02 UTC on 18 Nov 2026, the day the page is read, in UTC.
    static let saved = (try? Date.ISO8601FormatStyle().parse("2026-11-18T14:02:00Z")) ?? .distantPast
    static let note = "Postgres 16, the seed data and the billing service’s fixtures"

    func saying(builds: Bool) -> EnvironmentSaying {
        EnvironmentSaying(me: Self.ada, builds: builds, now: Self.saved.addingTimeInterval(3600), timeZone: TimeZone(identifier: "UTC") ?? .current) { id in
            [Self.ada: "Ada", Self.grace: "Grace"][id] ?? "Someone"
        }
    }

    /// The template in `state`, as the server tells it, and what of a build finished while it was shown.
    func told(_ state: State) -> (template: ChannelEnvironment.Template?, built: ChannelEnvironment.Template.Build?) {
        let names = ProposedBuild.steps, started = Self.saved.addingTimeInterval(-258)
        let running = ChannelEnvironment.Template.Build(by: Self.grace, startedAt: Date().addingTimeInterval(-258), step: 11, steps: names.count, stepNames: names)
        let ready = { (version: String) in ChannelEnvironment.Template(state: .known(.ready), version: version, savedBy: Self.grace, savedAt: Self.saved, note: Self.note) }
        switch state {
        case .ready: return (ready("v5"), nil)
        case .unread: return (nil, nil)
        case .stale: return (ChannelEnvironment.Template(state: .known(.ready), version: "v5", stale: true, savedBy: Self.grace, savedAt: Self.saved, note: Self.note), nil)
        case .missing: return (ChannelEnvironment.Template(state: .known(.missing)), nil)
        case .building: return (ChannelEnvironment.Template(state: .known(.building), version: "v5", build: running), nil)
        case .built:
            let done = ChannelEnvironment.Template.Build(by: Self.grace, startedAt: started, step: names.count, steps: names.count, stepNames: names, endedAt: Self.saved)
            return (ready("v6"), done)
        case .failed:
            let failed = ChannelEnvironment.Template.Build(
                by: Self.grace, startedAt: started, step: 11, steps: names.count, stepNames: names, endedAt: Self.saved,
                reason: "github.com did not give app’s repo billing to the token stored for it: the token may not read the repo, or the repo may not exist.",
                remedy: [.words("Store a token for github.com that reads it, then try again: "), .command(run: .known(.sail), verb: "git login", args: ["github.com"]), .words(".")]
            )
            return (ChannelEnvironment.Template(state: .known(.failed), version: "v5", build: failed), nil)
        case .editing, .editingByYou:
            let editing = ChannelEnvironment.Template.Editing(by: state == .editing ? Self.grace : Self.ada, since: Self.saved)
            return (ChannelEnvironment.Template(state: .known(.ready), version: "v5", savedBy: Self.grace, savedAt: Self.saved, note: Self.note, editing: editing), nil)
        case .unavailable: return (ChannelEnvironment.Template(state: .known(.unavailable)), nil)
        }
    }

    func template(_ state: State, builds: Bool) -> EnvironmentFacts.Template {
        let told = told(state)
        return told.template.map { EnvironmentFacts.Template($0, built: told.built, saying: saying(builds: builds)) } ?? EnvironmentFacts.Template(reading: true)
    }

    /// The page for an Environment of `repositories` and `computer` with its template in `state`.
    func shows(
        _ state: State, repositories: [ChannelEnvironment.Repository] = Self.repositories, computer: ChannelEnvironment.Computer = Self.computer, changes: Bool = true,
        builds: Bool = true
    ) -> EnvironmentShows {
        let told = told(state)
        let environment = ChannelEnvironment(
            channelID: Self.channel, setUp: true, repositories: repositories, computer: computer, template: told.template, agentsFound: ["claude-code", "codex"],
            changed: .init(by: Self.grace, at: Self.saved), tag: "3f2a9c01b4d7"
        )
        return .shown(EnvironmentFacts(environment, built: told.built, changes: changes, saying: saying(builds: builds)))
    }
}

/// The build card with rule 21's proposed groups, which the kit does not group by yet: the next slice's.
@MainActor
struct ProposedBuild {
    /// The template's 18 steps, by name, as the server answers them (`template-2*.json`).
    static let steps = [
        "container_launched", "disk_quota_set", "resource_limits_set", "network_ready", "packages_installed", "ssh_configured", "podman_installed", "testcontainers_configured",
        "git_configured", "runtimes_installed", "repos_cloned", "workspace_files_pushed", "services_provisioned", "prune_cron_configured", "agent_tools_installed", "skills_installed",
        "complete", "template_finished",
    ]
    /// Rule 21's groups, each by its first step.
    static let groups = [
        ("container_launched", "Container created"), ("packages_installed", "Tools installed"), ("runtimes_installed", "Runtimes installed"), ("repos_cloned", "Repositories cloned"),
        ("services_provisioned", "Services set up"), ("agent_tools_installed", "Agents installed"), ("complete", "Ready for workspaces"),
    ]

    /// The proposed groups, each done, running (failed) or to come at `step` of the 18.
    static func marked(at step: Int, failed: Bool) -> [BuildCardShows.Group] {
        let firsts = groups.compactMap { group in steps.firstIndex(of: group.0).map { ($0 + 1, group.1) } }
        return firsts.enumerated().map { at, group in
            let last = at + 1 < firsts.count ? firsts[at + 1].0 - 1 : steps.count
            let mark: WorkspacesModel.BuildCard.Mark = last < step ? .done : group.0 > step ? .coming : failed ? .failed : .running
            return BuildCardShows.Group(group.1, mark)
        }
    }

    /// The proposed card in `stage`, as `admin` or a member who may not build sees it.
    func build(_ stage: BuildCardShows.Stage, admin: Bool = true, asking: Bool = false) -> BuildCardShows {
        let now = Date(), step = 11, steps = Self.steps.count
        switch stage {
        case .building:
            return BuildCardShows(
                stage: .building, title: "Building the template", started: "Started by Grace at 14:02", startedAt: now.addingTimeInterval(-258), done: Double(step) / Double(steps),
                at: "step \(step) of \(steps)", groups: Self.marked(at: step, failed: false), foot: "You can close this; the build keeps going on the server."
            )
        case .done:
            return BuildCardShows(
                stage: .done, title: "The template is built", started: "Started by Grace at 14:02 · saved as v6", startedAt: now.addingTimeInterval(-412), endedAt: now, done: 1,
                at: "step \(steps) of \(steps)", groups: Self.marked(at: steps + 1, failed: false), foot: "New threads start from v6."
            )
        case .failed, .unstarted:
            return BuildCardShows(
                stage: .failed, title: "The template did not finish", started: "Started by Grace at 14:02", startedAt: now.addingTimeInterval(-190), endedAt: now,
                done: Double(step) / Double(steps), at: "stopped at step \(step) of \(steps)", groups: Self.marked(at: step, failed: true),
                reason: [
                    "github.com did not give app’s repo billing to the token stored for it: the token may not read the repo, or the repo may not exist.",
                    "Store a token for github.com that reads it, then try again: sail git login github.com.",
                ],
                buildsAgain: admin, asking: asking, foot: admin ? "Build Again picks up at step \(step); the \(step - 1) before it are kept." : "Ask an admin to build it again."
            )
        }
    }
}

/// Today's card, as a new project's page draws it from the server's template answer: the kit's own groups.
@MainActor
struct TodayBuild {
    let look: Look

    func card(failed: Bool) -> BuildCardShows? {
        let started = Date().addingTimeInterval(failed ? -190 : -258), stamp = ISO8601DateFormatter()
        let build = failed
            ? #""by":"dana","started_at":"\#(stamp.string(from: started))","ended_at":"\#(stamp.string(from: Date()))","step":11,"steps":18,"joined":false,"kept":0,"outcome":"failed","reason":"github.com did not give app’s repo billing to the token stored for it: the token may not read the repo, or the repo may not exist.","remedy":[{"text":"Store a token for github.com that reads it, then try again: "},{"run":"sail","verb":"git login","args":["github.com"]},{"text":"."}]"#
            : #""by":"dana","started_at":"\#(stamp.string(from: started))","step":11,"steps":18,"joined":false,"kept":0"#
        let names = ProposedBuild.steps.map { "\"\($0)\"" }.joined(separator: ",")
        let body = #"{"schema_version":1,"project":"app","state":"\#(failed ? "failed" : "building")","stale":false,"steps":18,"step_names":[\#(names)],"build":{\#(build)}}"#
        let person = WorkspacesModel.Person(handle: "dana", admin: true, confirmed: true, controlPlane: "127.0.0.1", creates: true, builds: true)
        guard let status = try? Endpoint.template(project: "app").decode(HTTPResponse(status: 200, body: Data(body.utf8))) else { return nil }
        var model = WorkspacesModel(person: person, on: .mac)
        _ = model.projectsListed(.success(ProjectList(projects: [ProjectSummary(name: "app", containerStatus: .known(.notCreated), template: status.state)], total: 1)))
        model.listed(.success(WorkspaceList(project: "app", workspaces: [])), request: model.choose("app"), at: Date(timeIntervalSince1970: 0))
        _ = model.templateRead("app", .success(status))
        guard case let .shown(_, .project(page)) = model.screen, case let .build(card) = page.body else { return nil }
        return BuildCardShows(card)
    }
}
