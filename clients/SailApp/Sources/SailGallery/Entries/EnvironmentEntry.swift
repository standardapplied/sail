import AppKit
import SailAPI
import SailControls
import SailLook
import SailShell

/// V5's Environment, drawn by the app's own page (``EnvironmentView``) from Environments as the server tells them: the page in each
/// state, the template's card in each state for who builds and edits it and anyone else, with what each is offered, and the build
/// card of a channel's template beside a new project's.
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
        func card(_ label: String, _ state: EnvironmentSample.State, builds: Bool = true, said: EnvironmentSample.Said = .init(), rightToLeft: Bool = false) -> Specimen {
            let page = EnvironmentView(look: look, mono: mono, titleFont: titleFont)
            let view = page.templateSection(sample.template(state, builds: builds, said: said))
            let width = EnvironmentParts.column
            return Specimen(label: label, view: view, size: NSSize(width: width, height: view.height(width: width)), rightToLeft: rightToLeft) { _ in
                view.layoutSubtreeIfNeeded()
                shownSkeletons(view)
            }
        }
        let someoneElse = SailError.refused(Refusal(code: .known(.conflict), message: "Someone else is editing this channel's template: take it over to edit it."))
        return [
            card("ready, for an admin: Edit", .ready),
            card("ready, for a member who may not edit", .ready, builds: false),
            card("not read yet, a moment after Set Up", .unread),
            card("Edit asked: in flight", .ready, said: .init(asking: .edit)),
            card("opening: the server starts the template", .opening),
            card("Edit refused: the server’s words", .editing, said: .init(refused: TemplateRefused(.edit, someoneElse))),
            card("could not be opened: the server’s reason", .editFailed),
            card("stale, for an admin: Build", .stale),
            card("stale, for a member who may not build", .stale, builds: false),
            card("Build asked: in flight", .stale, said: .init(asking: .build)),
            card("missing: no version yet, for an admin", .missing),
            card("missing, for a member who may not build", .missing, builds: false),
            card("building: the build card inside", .building),
            card("built: the build card says so until the page is left", .built),
            card("build failed, for an admin: Build Again", .failed),
            card("build failed, for a member who may not build", .failed, builds: false),
            card("build failed with v5 still current", .failedCurrent),
            card("a build that could not begin", .unstarted),
            card("editing, by you: Continue Editing", .editingByYou),
            card("editing, by someone else, for an admin: Take Over", .editing),
            card("editing, by someone else, for a member", .editing, builds: false),
            card("Take Over asked: in flight", .editing, said: .init(asking: .takeOver(from: EnvironmentSample.grace))),
            card("taking over: the server ends Grace’s session", .takingOver),
            card("left alone 2 hours, by you", .stoppedByYou),
            card("left alone 2 hours, by someone else, for an admin", .stopped),
            card("left alone 2 hours, for a member", .stopped, builds: false),
            card("saving", .saving),
            card("saved: the version the server reports", .ready6, said: .init(ended: .init(.info, TemplateWords.savedAs("v6"), line: EnvironmentWords.newThreadsStart("v6")))),
            card("save failed: the server’s sentence", .saveFailed),
            card("someone else’s save failed, for a member: no reason is theirs", .saveFailedOther, builds: false),
            card("discarding", .discarding),
            card("discarded", .ready, said: .init(ended: .init(.info, TemplateWords.discarded, line: TemplateWords.staysAt("v5")))),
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
        let project = TodayBuild(look: look), sample = EnvironmentSample()
        func template(_ state: EnvironmentSample.State, builds: Bool = true, said: EnvironmentSample.Said = .init()) -> BuildCardShows? {
            sample.template(state, builds: builds, said: said).build
        }
        let cards: [Specimen?] = [
            card("a new project’s, building: Project saved, five groups", project.card(failed: false)),
            card("a channel’s template, building: the server’s seven groups, who, when, step n of 18", template(.building)),
            card("a new project’s, failed at a step", project.card(failed: true)),
            card("a channel’s template, failed at a step, for an admin: the server’s words, Build Again", template(.failed)),
            card("done: every group checked", template(.built)),
            card("failed, for a member who may not build", template(.failed, builds: false)),
            card("Build Again in flight", template(.failed, said: .init(asking: .build))),
            card("Build Again refused: the server’s words", template(.failed, said: .init(refused: TemplateRefused(.build, .refused(Refusal(code: .known(.conflict), message: "This channel's template is being edited: it is built once the edit is saved or discarded.")))))),
            card("a build that could not begin", template(.unstarted)),
            card("building, at the least column", template(.building), width: headerThreeLeast - 2 * EnvironmentParts.sides),
            card("failed, right to left", template(.failed), rightToLeft: true),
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
        case ready, ready6, unread, stale, missing, building, built, failed, failedCurrent, unstarted, unavailable
        case opening, editFailed, editing, editingByYou, takingOver, stoppedByYou, stopped, saving, saveFailed, saveFailedOther, discarding
    }

    /// What stands of the person's own asks: one not answered yet, one refused, and what became of their save or discard.
    struct Said {
        var asking: TemplateAsk?
        var refused: TemplateRefused?
        var ended: EnvironmentFacts.Notice?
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
    /// When the server stopped a template left alone: two hours after its edit was opened.
    static let stoppedAt = saved.addingTimeInterval(2 * 3600)
    /// The template's 18 steps, by name, and the groups the server tells of them (rule 21).
    static let steps = [
        "container_launched", "disk_quota_set", "resource_limits_set", "network_ready", "packages_installed", "ssh_configured", "podman_installed", "testcontainers_configured",
        "git_configured", "runtimes_installed", "repos_cloned", "workspace_files_pushed", "services_provisioned", "prune_cron_configured", "agent_tools_installed", "skills_installed",
        "complete", "template_finished",
    ]
    static let groups: [ChannelEnvironment.Template.Build.Group] = [
        .init(name: .known(.containerCreated), firstStep: 1), .init(name: .known(.toolsInstalled), firstStep: 5), .init(name: .known(.runtimesInstalled), firstStep: 10),
        .init(name: .known(.repositoriesCloned), firstStep: 11), .init(name: .known(.servicesSetUp), firstStep: 13), .init(name: .known(.agentsInstalled), firstStep: 15),
        .init(name: .known(.ready), firstStep: 17),
    ]
    static let tokenRefused = "github.com did not give app’s repo billing to the token stored for it: the token may not read the repo, or the repo may not exist."

    func saying(builds: Bool) -> EnvironmentSaying {
        EnvironmentSaying(me: Self.ada, builds: builds, now: Self.saved.addingTimeInterval(3600), timeZone: TimeZone(identifier: "UTC") ?? .current) { id in
            [Self.ada: "Ada", Self.grace: "Grace"][id] ?? "Someone"
        }
    }

    /// The template in `state`, as the server tells it, and what of a build finished while it was shown.
    func told(_ state: State) -> (template: ChannelEnvironment.Template?, built: ChannelEnvironment.Template.Build?) {
        typealias Template = ChannelEnvironment.Template
        let started = Self.saved.addingTimeInterval(-258)
        func build(at step: Int, started: Date = started, ended: Date? = Self.saved, reason: String? = nil) -> Template.Build {
            let remedy: [RemedyPart]? = reason.map { _ in [.words("Store a token for github.com that reads it, then try again: "), .command(run: .known(.sail), verb: "git login", args: ["github.com"]), .words(".")] }
            return Template.Build(by: Self.grace, startedAt: started, step: step, steps: Self.steps.count, stepNames: Self.steps, groups: Self.groups, endedAt: ended, reason: reason, remedy: remedy)
        }
        func ready(_ version: String = "v5", stale: Bool = false, editing: Template.Editing? = nil, failed: Template.Failed? = nil, build: Template.Build? = nil) -> Template {
            Template(state: .known(.ready), version: version, stale: stale, savedBy: Self.grace, savedAt: Self.saved, note: Self.note, editing: editing, failed: failed, build: build)
        }
        func editing(_ by: String, _ phase: EditPhase = .open, alone: Bool = false, from: String? = nil) -> Template.Editing {
            Template.Editing(by: by, since: Self.saved, phase: .known(phase), leftAt: alone ? Self.stoppedAt : nil, from: from)
        }
        let diskFull = "The template could not be saved: its disk is full."
        switch state {
        case .ready: return (ready(), nil)
        case .ready6: return (ready("v6"), nil)
        case .unread: return (nil, nil)
        case .stale: return (ready(stale: true), nil)
        case .missing: return (Template(state: .known(.missing)), nil)
        case .building: return (Template(state: .known(.building), version: "v5", build: build(at: 11, started: Date().addingTimeInterval(-258), ended: nil)), nil)
        case .built: return (ready("v6"), build(at: Self.steps.count))
        case .failed: return (Template(state: .known(.failed), version: "v5", build: build(at: 11, reason: Self.tokenRefused)), nil)
        case .failedCurrent: return (ready(stale: true, build: build(at: 11, reason: Self.tokenRefused)), nil)
        case .unstarted: return (Template(state: .known(.failed), build: build(at: 0, reason: Self.tokenRefused)), nil)
        case .unavailable: return (Template(state: .known(.unavailable)), nil)
        case .opening: return (ready(editing: editing(Self.ada, .opening)), nil)
        case .editFailed:
            return (ready(failed: .init(verb: .known(.edit), by: Self.ada, at: Self.saved, reason: "The template could not be started: the runner has no room for it.")), nil)
        case .editing: return (ready(editing: editing(Self.grace)), nil)
        case .editingByYou: return (ready(editing: editing(Self.ada)), nil)
        case .takingOver: return (ready(editing: editing(Self.ada, .takingOver, from: Self.grace)), nil)
        case .stoppedByYou: return (ready(editing: editing(Self.ada, .stopped, alone: true)), nil)
        case .stopped: return (ready(editing: editing(Self.grace, .stopped, alone: true)), nil)
        case .saving: return (ready(editing: editing(Self.ada, .saving)), nil)
        case .saveFailed: return (ready(editing: editing(Self.ada), failed: .init(verb: .known(.save), by: Self.ada, at: Self.saved, reason: diskFull)), nil)
        case .saveFailedOther: return (ready(editing: editing(Self.grace), failed: .init(verb: .known(.save), by: Self.grace, at: Self.saved)), nil)
        case .discarding: return (ready(editing: editing(Self.ada, .discarding)), nil)
        }
    }

    /// The Environment of `repositories` and `computer` with its template in `state`, as one who `builds` it or does not reads it.
    func environment(
        _ state: State, repositories: [ChannelEnvironment.Repository] = Self.repositories, computer: ChannelEnvironment.Computer = Self.computer, changes: Bool = true, builds: Bool = true
    ) -> ChannelEnvironment {
        ChannelEnvironment(
            channelID: Self.channel, setUp: true, repositories: repositories, computer: computer, template: told(state).template, agentsFound: ["claude-code", "codex"],
            changed: .init(by: Self.grace, at: Self.saved), tag: "3f2a9c01b4d7", may: .init(change: changes, setUp: false, template: builds)
        )
    }

    /// How `environment` is said to Ada, with what the kit offers her of its template and what stands of her own asks.
    func saying(_ environment: ChannelEnvironment, said: Said = .init()) -> EnvironmentSaying {
        var saying = saying(builds: environment.may?.template == true)
        saying.offers = environment.templateOffers(me: Self.ada)
        (saying.asking, saying.refused, saying.ended) = (said.asking, said.refused, said.ended)
        return saying
    }

    func template(_ state: State, builds: Bool, said: Said = .init()) -> EnvironmentFacts.Template {
        let environment = environment(state, builds: builds)
        return environment.template.map { EnvironmentFacts.Template($0, built: told(state).built, saying: saying(environment, said: said)) } ?? EnvironmentFacts.Template(reading: true)
    }

    /// The page for an Environment of `repositories` and `computer` with its template in `state`.
    func shows(
        _ state: State, repositories: [ChannelEnvironment.Repository] = Self.repositories, computer: ChannelEnvironment.Computer = Self.computer, changes: Bool = true,
        builds: Bool = true
    ) -> EnvironmentShows {
        let environment = environment(state, repositories: repositories, computer: computer, changes: changes, builds: builds)
        return .shown(EnvironmentFacts(environment, built: told(state).built, changes: changes, saying: saying(environment)))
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
        let names = EnvironmentSample.steps.map { "\"\($0)\"" }.joined(separator: ",")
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
