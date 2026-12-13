import Foundation
import SailAPI
import SailKitTestSupport
import Synchronization
import Testing

/// A new project's page shows its template building (`buildCard` of the first-impressions page,
/// section 6): the card drawn from the server's answer, its groups found by step name and its bar by
/// the server's step of its steps; the page reads the template every 2 s while it builds and stops
/// when the page is left, the project changes or the build ends, one read at a time; a failure says
/// why in words with Build Again for those who may build, which asks once however often it is
/// pressed; a refused build is said on the card.
@Suite(.timeLimit(.minutes(1))) struct BuildCardTests {
    static let dana = WorkspacesModel.Person(handle: "dana", admin: true, confirmed: true, controlPlane: "https://sail.example.com", creates: true, builds: true)
    static let ana = WorkspacesModel.Person(handle: "ana", admin: false, confirmed: true, controlPlane: "https://sail.example.com")

    /// The golden `name`'s template answer with its build's `step`, and `changes` made to it.
    static func status(_ name: String, step: Int? = nil, _ changes: [([any JSONPathStep], Any?)] = []) throws -> TemplateStatus {
        var exchange = try Exchange(name)
        if let step { exchange = try exchange.altered(at: ["build", "step"], to: step) }
        for (path, value) in changes {
            exchange = try exchange.altered(at: path, to: value)
        }
        return try Endpoint.template(project: "lighthouse").decode(response(exchange))
    }

    /// `person`'s model with lighthouse listed as `state` and chosen, its workspaces none.
    static func model(_ person: WorkspacesModel.Person = Self.dana, _ state: TemplateState = .building) throws -> WorkspacesModel {
        var model = WorkspacesModel(person: person, on: .mac)
        model.timeZone = try #require(TimeZone(identifier: "Asia/Kolkata"))
        let listed = ProjectList(projects: ["harbor", "lighthouse"].map { ProjectSummary(name: $0, containerStatus: .known(.notCreated), template: .known($0 == "harbor" ? .ready : state)) }, total: 2)
        model.projectsListed(.success(listed))
        model.listed(.success(WorkspaceList(project: "lighthouse", workspaces: [])), request: model.choose("lighthouse"), at: WorkspacesModelTests.at)
        return model
    }

    /// Lighthouse's row's mark in the panel.
    static func mark(_ model: WorkspacesModel) -> WorkspacesModel.Mark? {
        model.panel.projects.first { $0.name == "lighthouse" }?.mark
    }

    static func card(_ model: WorkspacesModel) -> WorkspacesModel.BuildCard? {
        guard case let .build(card)? = WorkspacesModelTests.page(model)?.body else { return nil }
        return card
    }

    /// The template route answers its state, its steps by name and its build, which the card is
    /// drawn from; a template with no build answers none.
    @Test func theTemplateIsReadAsTheServerSaysIt() throws {
        let building = try Self.status("template-2e-building")
        #expect(building.project == "lighthouse" && building.state == .known(.building) && building.steps == 18 && building.stepNames.count == 18)
        let build = try #require(building.build)
        #expect(build.by == "dana" && build.step == 9 && build.startedAt.milliseconds == 1_794_387_350_656 && build.endedAt == nil && build.reason == nil)
        let failed = try #require(try Self.status("template-2h-failed").build)
        #expect(failed.step == 11 && failed.endedAt != nil && failed.reason?.hasPrefix("github.com did not give lighthouse's repo lamp") == true && failed.remedy?.count == 3)
        #expect(try Self.status("template-2c-missing").build == nil)
    }

    /// The card's lines over the server's steps: "Project saved", then each group found by the name
    /// of its first step, done, running or to come by the step the build is on.
    @Test(arguments: [(1, 1), (4, 1), (5, 2), (10, 2), (11, 3), (12, 3), (13, 4), (16, 4), (17, 5), (18, 5)])
    func theGroupsAreFoundByStepName(_ step: Int, _ running: Int) throws {
        let card = try #require(Self.card(Self.read(try Self.status("template-2e-building", step: step))))
        let names = ["Project saved", "Container created", "Tools installed", "Repositories cloned", "Agents installed", "Ready for workspaces"]
        #expect(card.groups.map(\.name) == names)
        let marks: [WorkspacesModel.BuildCard.Mark] = (0 ..< 6).map { $0 < running ? .done : $0 == running ? .running : .coming }
        #expect(card.groups.map(\.mark) == marks, "step \(step)")
        #expect(card.lines.contains("\(names[running]) · running"))
    }

    /// A step the app does not know joins the group before it, so the groups stay five and no group
    /// is found by a step's position: with one more step among the tools, the build's step 12 is still
    /// among the tools, and the repositories still come; one before the first known step joins the first
    /// group.
    @Test func aStepTheAppDoesNotKnowJoinsTheGroupBeforeIt() throws {
        var names = try Self.status("template-2e-building").stepNames
        names.insert("gpu_drivers_installed", at: try #require(names.firstIndex(of: "runtimes_installed")) + 1)
        names.insert("image_pulled", at: 0)
        let card = try #require(Self.card(Self.read(try Self.status("template-2e-building", step: 12, [(["step_names"], names), (["steps"], 20), (["build", "steps"], 20)]))))
        #expect(card.groups.map(\.name) == ["Project saved", "Container created", "Tools installed", "Repositories cloned", "Agents installed", "Ready for workspaces"])
        #expect(card.groups.map(\.mark) == [.done, .done, .running, .coming, .coming, .coming], "\(card.groups)")
        let first = try #require(Self.card(Self.read(try Self.status("template-2e-building", step: 1, [(["step_names"], names), (["steps"], 20)]))))
        #expect(first.groups.map(\.mark) == [.done, .running, .coming, .coming, .coming, .coming], "\(first.groups)")
    }

    /// The seven groups of a channel's template's build, each beginning at the step the server says.
    static let told: [ChannelEnvironment.Template.Build.Group] = zip(BuildGroupName.allCases, [1, 5, 10, 11, 13, 15, 17]).map { .init(name: .known($0), firstStep: $1) }

    /// A channel's template's build is drawn by the groups the server tells, in the kit's words, each from its first step to the
    /// step before the next one's and the last to the build's last: done, running or to come by the step the build is on, every
    /// one done once the build is past its last step, and the one it stopped in failed.
    @Test(arguments: [(1, 0), (4, 0), (5, 1), (9, 1), (10, 2), (11, 3), (12, 3), (13, 4), (14, 4), (15, 5), (16, 5), (17, 6), (18, 6), (19, 7)])
    func theServersGroupsAreMarkedByTheStepTheBuildIsOn(_ step: Int, _ running: Int) {
        let groups = WorkspacesModel.BuildCard.marks(groups: Self.told, of: 18, at: step, failed: false)
        let names = ["Container created", "Tools installed", "Runtimes installed", "Repositories cloned", "Services set up", "Agents installed", "Ready for workspaces"]
        #expect(groups.map(\.name) == names)
        #expect(groups.map(\.mark) == (0 ..< 7).map { $0 < running ? .done : $0 == running ? .running : .coming }, "step \(step)")
        let stopped = WorkspacesModel.BuildCard.marks(groups: Self.told, of: 18, at: step, failed: true)
        #expect(stopped.map(\.mark) == (0 ..< 7).map { $0 < running ? .done : $0 == running ? .failed : .coming }, "stopped at step \(step)")
    }

    /// A group this app does not know is part of the one before it, and one before the first it knows part of that first: the
    /// groups it draws stay the ones it has words for, and none is found by its position.
    @Test func aGroupTheAppDoesNotKnowIsPartOfTheOneBeforeIt() {
        var groups = Self.told.map { ChannelEnvironment.Template.Build.Group(name: $0.name, firstStep: $0.firstStep + 2) }
        groups.insert(.init(name: .unknown("images_pulled"), firstStep: 1), at: 0)
        groups.insert(.init(name: .unknown("drivers_installed"), firstStep: 9), at: 3)
        let marks = { (step: Int) in WorkspacesModel.BuildCard.marks(groups: groups, of: 20, at: step, failed: false).map(\.mark) }
        #expect(marks(1) == [.running, .coming, .coming, .coming, .coming, .coming, .coming], "a step before the first group known is the first's")
        #expect(marks(9) == [.done, .running, .coming, .coming, .coming, .coming, .coming], "step 9 is still among the tools")
        #expect(marks(12) == [.done, .done, .running, .coming, .coming, .coming, .coming])
        #expect(WorkspacesModel.BuildCard.marks(groups: [], of: 18, at: 3, failed: false).isEmpty)
    }

    /// The bar is filled by the server's step of the server's steps, and says so: never a count of
    /// the app's own.
    @Test func theBarIsTheServersStepOfItsSteps() throws {
        let card = try #require(Self.card(Self.read(try Self.status("template-2e-building", step: 10))))
        #expect(card.at == "step 10 of 18" && card.done == 10.0 / 18.0 && card.stage == .building)
        var names = try Self.status("template-2e-building").stepNames
        names += ["cache_warmed", "smoke_tested", "image_published"]
        let more = try #require(Self.card(Self.read(try Self.status("template-2e-building", step: 10, [(["step_names"], names), (["steps"], 21)]))))
        #expect(more.at == "step 10 of 21" && more.done == 10.0 / 21.0)
        let early = try #require(Self.card(Self.read(try Self.status("template-2e-building", step: 0))))
        #expect(early.at == "step 1 of 18", "a build before its first step said \(early.at ?? "")")
        let named = try #require(Self.card(Self.read(try Self.status("template-2e-building", step: 10, [(["step_names"], names)]))))
        #expect(named.at == "step 10 of 18" && named.done == 10.0 / 18.0, "N taken from the \(names.count) names, not the server's steps: \(named.at ?? "")")
        let past = try #require(Self.card(Self.read(try Self.status("template-2e-building", step: 25))))
        #expect(past.at == "step 18 of 18" && past.done == 1, "a step past the server's steps said \(past.at ?? "")")
    }

    /// Who started it and when, at the person's clock (India's, 5:30 ahead of the server's UTC, where
    /// this machine's own zone may be UTC too): "you" for the person, else their handle; the elapsed
    /// time from its start, past an hour with the hours.
    @Test func theCardSaysWhoStartedItAndWhen() throws {
        let mine = try #require(Self.card(Self.read(try Self.status("template-2e-building"))))
        #expect(mine.title == "Creating lighthouse" && mine.started == "Started by you at 14:25")
        #expect(mine.foot == "You can close this; the build keeps going on the runner." && !mine.buildsAgain && mine.reason.isEmpty)
        let theirs = try #require(Self.card(Self.read(try Self.status("template-2e-building"), as: Self.ana)))
        #expect(theirs.started == "Started by dana at 14:25" && theirs.title == "Creating lighthouse")
        let start = try #require(mine.startedAt)
        #expect(mine.endedAt == nil)
        #expect(WorkspacesModel.BuildCard.elapsed(from: start, to: start.addingTimeInterval(258)) == "4:18")
        #expect(WorkspacesModel.BuildCard.elapsed(from: start, to: start.addingTimeInterval(3858)) == "1:04:18")
        #expect(WorkspacesModel.BuildCard.elapsed(from: start, to: start.addingTimeInterval(-5)) == "0:00")
    }

    /// A failure: which step stopped it, the failed group's cross, the server's reason and its remedy
    /// in words (never a command), Build Again for those who may build with what it keeps; others are
    /// told who can. An interrupted build's remedy is the server's own words.
    @Test func aFailureSaysWhyInWords() throws {
        let failed = try #require(Self.card(Self.read(try Self.status("template-2h-failed"), state: .failed)))
        #expect(failed.stage == .failed && failed.title == "lighthouse’s template did not finish" && failed.at == "stopped at step 11 of 18")
        #expect(failed.groups.map(\.mark) == [.done, .done, .done, .failed, .coming, .coming])
        #expect(failed.reason == [
            "github.com did not give lighthouse's repo lamp to the token stored for it: the token may not read the repo, or the repo may not exist.", "An admin stores it on the runner for now.",
        ])
        #expect(failed.buildsAgain && failed.foot == "Build Again picks up at step 11; the 10 before it are kept." && failed.endedAt != nil)
        let theirs = try #require(Self.card(Self.read(try Self.status("template-2h-failed"), state: .failed, as: Self.ana)))
        #expect(!theirs.buildsAgain && theirs.foot == "Ask an admin to build it again." && theirs.started == "Started by dana at 14:25")
        let cut = try #require(Self.card(Self.read(try Self.status("template-2h-interrupted"), state: .failed)))
        #expect(cut.reason == ["The build stopped before it finished: the runner restarted, or its process ended.", "Build it again: it picks up at the step that did not finish."])
        #expect(cut.foot == "Build Again picks up at step 9; the 8 before it are kept.")
        let second = try #require(Self.card(Self.read(try Self.status("template-2h-failed", step: 2), state: .failed)))
        #expect(second.foot == "Build Again picks up at step 2; the step before it is kept.")
        for step in [1, 18] {
            let all = try #require(Self.card(Self.read(try Self.status("template-2h-failed", step: step), state: .failed)))
            #expect(all.foot == "Build Again runs every step again.", "stopped at step \(step): \(all.foot ?? "")")
        }
    }

    /// What Build Again keeps of a build stopped at a step, as any card of a build says it (``WorkspacesModel/BuildCard/picksUp(at:of:)``):
    /// every step again from the first or the last, the one step before the second, the count before any other.
    @Test func whatBuildAgainKeepsIsSaidByTheStepItStoppedAt() {
        let said = [1, 2, 3, 17, 18].map { WorkspacesModel.BuildCard.picksUp(at: $0, of: 18) }
        #expect(said == [
            "Build Again runs every step again.", "Build Again picks up at step 2; the step before it is kept.",
            "Build Again picks up at step 3; the 2 before it are kept.", "Build Again picks up at step 17; the 16 before it are kept.",
            "Build Again runs every step again.",
        ])
        #expect(WorkspacesModel.BuildCard.picksUp(at: 2, of: 2) == "Build Again runs every step again.")
    }

    /// The card follows each read: a read with no answer keeps it as it was, saying so quietly; built,
    /// it gives way to the page of a project with a template, New Workspace offered with no refresh;
    /// the project's row in the panel says each state as read, with no list of the projects asked.
    @Test func theCardFollowsEachRead() throws {
        var model = try Self.model()
        #expect(Self.mark(model) == .building)
        #expect(WorkspacesModelTests.page(model)?.body == .loading, "a card drawn before the template was read")
        #expect(WorkspacesModelTests.page(model)?.lede == "Workspaces open once the template is ready.")
        model.templateRead("lighthouse", .success(try Self.status("template-2e-building", step: 10)))
        let card = try #require(Self.card(model))
        model.templateRead("lighthouse", .failure(.unreachable("lost")))
        let kept = try #require(Self.card(model))
        #expect(kept.missed == "No answer just now; asking again" && kept.at == card.at && kept.groups == card.groups)
        #expect(kept.lines.contains("step 10 of 18 · No answer just now; asking again"))
        model.templateRead("lighthouse", .success(try Self.status("template-2e-building", step: 11)))
        #expect(Self.card(model)?.missed == nil && Self.card(model)?.at == "step 11 of 18")
        model.templateRead("lighthouse", .success(try Self.status("template-2g-built", [(["project"], "lighthouse")])))
        let page = try #require(WorkspacesModelTests.page(model))
        guard case let .empty(empty) = page.body else { Issue.record("still \(page.body)"); return }
        #expect(empty.title == "No workspaces in lighthouse yet" && page.canCreate && page.createWhy == nil)
        guard case let .shown(panel, _) = model.screen else { return }
        #expect(panel.projects.first { $0.name == "lighthouse" }?.mark == nil, "the row still says the template is not current")
        model.templateRead("lighthouse", .success(try Self.status("template-2h-failed")))
        #expect(Self.card(model)?.stage == .failed && Self.mark(model) == .buildFailed)
        model.templateRead("lighthouse", .success(try Self.status("template-2e-building")))
        #expect(Self.mark(model) == .building)
        model.templateRead("lighthouse", .success(try Self.status("template-2h-failed")))
        model.projectsListed(.success(ProjectList(projects: [ProjectSummary(name: "lighthouse", containerStatus: .known(.notCreated), template: .known(.building))], total: 1)))
        #expect(WorkspacesModelTests.page(model)?.body == .loading, "a failed build drawn while the projects listed say it builds")
    }

    /// The template is read while its page shows a build under way, and stops being read when the page
    /// is left for This Mac or another project, or the build ends; a failed build is read once each
    /// time its page is shown.
    @Test func theReadsStopWhenThePageIsLeftOrTheBuildEnds() throws {
        var model = try Self.model()
        #expect(model.templateShown == "lighthouse" && model.readsAgain("lighthouse"))
        model.chooseLocal("/Users/ud")
        #expect(model.templateShown == nil && !model.readsAgain("lighthouse"))
        _ = model.choose("lighthouse")
        #expect(model.readsAgain("lighthouse"))
        _ = model.choose("harbor")
        #expect(model.templateShown == nil && !model.readsAgain("lighthouse"))
        _ = model.choose("lighthouse")
        model.templateRead("lighthouse", .success(try Self.status("template-2h-failed")))
        #expect(model.templateShown == "lighthouse" && !model.readsAgain("lighthouse"))
        model.templateRead("lighthouse", .success(try Self.status("template-2e-building")))
        model.templateRead("lighthouse", .success(try Self.status("template-2g-built", [(["project"], "lighthouse")])))
        #expect(model.templateShown == nil && !model.readsAgain("lighthouse"))
    }

    /// Reads one at a time, `SailClient.templateReadsEvery` after each answer, through the injected
    /// sleep, until the model says the build ended; a read with no answer keeps reading.
    @MainActor @Test func theTemplateIsReadEveryTwoSecondsUntilTheBuildEnds() async throws {
        let reads = Reads([
            .success(try Exchange("template-2e-building")), .failure(.unreachable("lost")), .success(try Exchange("template-2e-building").altered(at: ["build", "step"], to: 12)),
            .success(try Exchange("template-2g-built").altered(at: ["project"], to: "lighthouse")),
        ])
        var model = try Self.model()
        let slept = Mutex<[Duration]>([])
        var seen: [String] = []
        await SailClient(transport: reads, token: "tok").readTemplate("lighthouse", sleep: { duration in slept.withLock { $0.append(duration) } }) { answer in
            model.templateRead("lighthouse", answer)
            seen.append(Self.card(model)?.at ?? "no card")
            return model.readsAgain("lighthouse")
        }
        #expect(seen == ["step 9 of 18", "step 9 of 18", "step 12 of 18", "no card"])
        #expect(slept.withLock { $0 } == [.seconds(2), .seconds(2), .seconds(2)])
        let asked = await reads.asked, most = await reads.most
        #expect(asked == 4 && most == 1)
    }

    /// The reads stop once the page is left between two of them, once the task is cancelled while it
    /// waits, and once a pause fails: nothing more is read or handed on.
    @MainActor @Test func theReadsStopWhenLeftOrCancelled() async throws {
        let building = try Exchange("template-2e-building")
        let left = Reads([.success(building), .success(building), .success(building)])
        var model = try Self.model()
        var answers = 0
        await SailClient(transport: left, token: "tok").readTemplate("lighthouse", sleep: { _ in }) { answer in
            answers += 1
            model.templateRead("lighthouse", answer)
            _ = model.choose("harbor")
            return model.readsAgain("lighthouse")
        }
        let leftAsked = await left.asked
        #expect(answers == 1 && leftAsked == 1)
        let cancelled = Reads([.success(building), .success(building), .success(building)])
        var handed = 0
        let reading = Task {
            await SailClient(transport: cancelled, token: "tok").readTemplate("lighthouse", sleep: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                try Task.checkCancellation()
            }) { _ in
                handed += 1
                return true
            }
        }
        await reading.value
        let cancelledAsked = await cancelled.asked
        #expect(handed == 1 && cancelledAsked == 1)
        let failing = Reads([.success(building), .success(building), .success(building)])
        var told = 0
        await SailClient(transport: failing, token: "tok").readTemplate("lighthouse", sleep: { _ in throw CancellationError() }) { _ in
            told += 1
            return told < 3
        }
        let failingAsked = await failing.asked
        #expect(told == 1 && failingAsked == 1, "a pause that failed was taken as passed")
        let answeredAsCancelled = Reads([.success(building), .success(building)], cancelling: true)
        var late = 0
        await Task {
            await SailClient(transport: answeredAsCancelled, token: "tok").readTemplate("lighthouse", sleep: { _ in }) { _ in
                late += 1
                return true
            }
        }.value
        #expect(late == 0, "an answer that came as the reads were cancelled was handed on")
    }

    /// A read the server refused is no missed answer: its words stand on the card and the reads stop
    /// there, with no pause after it. A project gone (404) asks for the projects again; an ended
    /// session (401) says nothing on the card: the welcome says it.
    @MainActor @Test(arguments: [
        ("refusal-forbidden", ["Enrollment ticket is invalid or expired."], false),
        ("refusal-project-not-in-catalog-sessions", ["Project 'harbor' is not in the catalog."], true),
        ("refusal-missing-bearer-token", [], false),
    ] as [(String, [String], Bool)])
    func aRefusedReadIsSaidAndStopsTheReads(_ golden: String, _ said: [String], _ listsProjects: Bool) async throws {
        let reads = Reads([.success(try Exchange("template-2e-building")), .success(try Exchange(golden)), .success(try Exchange("template-2e-building"))])
        var model = try Self.model()
        let slept = Mutex<[Duration]>([])
        var followed: [Bool] = []
        await SailClient(transport: reads, token: "tok").readTemplate("lighthouse", sleep: { duration in slept.withLock { $0.append(duration) } }) { answer in
            followed.append(model.templateRead("lighthouse", answer))
            return model.readsAgain("lighthouse")
        }
        let asked = await reads.asked
        #expect(asked == 2 && slept.withLock { $0 } == [.seconds(2)] && followed == [false, listsProjects], "\(followed)")
        let card = try #require(Self.card(model))
        #expect(card.missed == nil && card.stage == .building, "a refusal said as no answer")
        #expect(Array(card.refusal.prefix(said.count)) == said && card.refusal.isEmpty == said.isEmpty, "\(card.refusal)")
        _ = model.choose("harbor")
        _ = model.choose("lighthouse")
        #expect(model.templateShown == "lighthouse" && !model.readsAgain("lighthouse"), "a refused read read again before its page was shown again")
        model.templateRead("lighthouse", .success(try Self.status("template-2e-building", step: 11)))
        #expect(Self.card(model)?.refusal.isEmpty == true && model.readsAgain("lighthouse"), "a read answered kept the refusal")
    }

    /// A read with no answer is read again whatever the build's state, so "asking again" is true of a
    /// failed card too; one before any card says so over the page with Try Again in place of the
    /// skeleton, and a refused one in the server's words.
    @Test func aFirstReadWithNoAnswerSaysSo() throws {
        var model = try Self.model()
        model.templateRead("lighthouse", .failure(.unreachable("lost")))
        var page = try #require(WorkspacesModelTests.page(model))
        #expect(page.body == .unlisted && model.readsAgain("lighthouse"), "\(page.body)")
        #expect(page.banner == WorkspacesModel.Notice(tone: .error, title: "Couldn’t read lighthouse’s template", line: "Sail cannot reach the control plane at https://sail.example.com.", tryAgain: true))
        model.templateRead("lighthouse", WorkspacesModelTests.answer(.template(project: "lighthouse"), "refusal-forbidden"))
        page = try #require(WorkspacesModelTests.page(model))
        #expect(page.body == .unlisted && !model.readsAgain("lighthouse") && page.banner?.title == "Enrollment ticket is invalid or expired." && page.banner?.tryAgain == false)
        model.templateRead("lighthouse", .success(try Self.status("template-2e-building")))
        #expect(WorkspacesModelTests.page(model)?.banner == nil && Self.card(model) != nil)
        var failed = try Self.read(try Self.status("template-2h-failed"), state: .failed)
        #expect(!failed.readsAgain("lighthouse"))
        failed.templateRead("lighthouse", .failure(.unreachable("lost")))
        #expect(Self.card(failed)?.missed == "No answer just now; asking again" && failed.readsAgain("lighthouse"), "a failed card said it asks again and did not")
    }

    /// A project listed away forgets its template as read: listed again (its grant back, or one of
    /// that name made again), its page waits for its first read with nothing of the old build on it,
    /// and a read with no answer there is asked again.
    @Test func aProjectListedAwayForgetsItsTemplate() throws {
        var model = try Self.read(try Self.status("template-2e-building", step: 9))
        let listsProjects = model.templateRead("lighthouse", WorkspacesModelTests.answer(.template(project: "lighthouse"), "refusal-project-not-in-catalog-sessions"))
        #expect(listsProjects)
        let harbor = ProjectSummary(name: "harbor", containerStatus: .known(.notCreated), template: .known(.ready))
        _ = model.projectsListed(.success(ProjectList(projects: [harbor], total: 1)), request: model.askingProjects())
        let back = ProjectList(projects: [harbor, ProjectSummary(name: "lighthouse", containerStatus: .known(.notCreated), template: .known(.building))], total: 2)
        _ = model.projectsListed(.success(back), request: model.askingProjects())
        model.listed(.success(WorkspaceList(project: "lighthouse", workspaces: [])), request: model.choose("lighthouse"), at: WorkspacesModelTests.at)
        #expect(WorkspacesModelTests.page(model)?.body == .loading && model.readsAgain("lighthouse"), "the old build drawn before its first read")
        model.templateRead("lighthouse", .failure(.unreachable("lost")))
        #expect(model.readsAgain("lighthouse"), "a read with no answer said it asks again and did not")
        var unanswered = try Self.model(Self.dana, .missing)
        _ = unanswered.asksBuild("lighthouse")
        unanswered.built("lighthouse", .failure(.unreachable("The request timed out.")))
        _ = unanswered.projectsListed(.success(ProjectList(projects: [harbor], total: 1)), request: unanswered.askingProjects())
        let missing = ProjectList(projects: [harbor, ProjectSummary(name: "lighthouse", containerStatus: .known(.notCreated), template: .known(.missing))], total: 2)
        _ = unanswered.projectsListed(.success(missing), request: unanswered.askingProjects())
        unanswered.listed(.success(WorkspaceList(project: "lighthouse", workspaces: [])), request: unanswered.choose("lighthouse"), at: WorkspacesModelTests.at)
        #expect(unanswered.templateShown == nil, "a build asked before it was listed away was read for when it came back")
    }

    /// A read with no answer after a refused one is asked again, as the card says: the card says the
    /// last read, not the refusal before it.
    @Test func aMissedReadAfterARefusalIsAskedAgain() throws {
        var model = try Self.read(try Self.status("template-2e-building"))
        model.templateRead("lighthouse", WorkspacesModelTests.answer(.template(project: "lighthouse"), "refusal-forbidden"))
        _ = model.choose("harbor")
        _ = model.choose("lighthouse")
        model.templateRead("lighthouse", .failure(.unreachable("lost")))
        let card = try #require(Self.card(model))
        #expect(card.missed == "No answer just now; asking again" && card.refusal.isEmpty && model.readsAgain("lighthouse"), "\(card.refusal)")
    }

    /// A build asked with a session that has ended, by Build Again or the first one after Create, says
    /// nothing on the card: the welcome says it, as for a read, and what an earlier build was told
    /// goes with the build asked again.
    @Test(arguments: [TemplateState.failed, .missing])
    func aBuildAskedWithAnEndedSessionIsHandedOver(_ state: TemplateState) throws {
        var model = try Self.model(Self.dana, state)
        if state == .failed {
            model.templateRead("lighthouse", .success(try Self.status("template-2h-failed")))
            _ = model.asksBuild("lighthouse")
            model.built("lighthouse", WorkspacesModelTests.answer(.buildTemplate(project: "lighthouse"), "refusal-template-read-only"))
        }
        _ = model.asksBuild("lighthouse")
        model.built("lighthouse", .failure(.signIn(.ended)))
        let page = try #require(WorkspacesModelTests.page(model))
        #expect(page.banner == nil && model.templateShown == (state == .failed ? "lighthouse" : nil))
        if state == .failed {
            let card = try #require(Self.card(model))
            #expect(card.stage == .failed && card.refusal.isEmpty && !card.asking, "\(card.refusal)")
        } else {
            #expect(Self.card(model) == nil, "\(page.body)")
        }
    }

    /// A build that got no answer may have started: the template is read once, and the card shows
    /// what the server holds, building or failed; only when none started does it say so, with Build
    /// Again. While the build is asked, or its read under way, the page waits on the loading frame.
    @Test(arguments: ["template-2e-building", "template-2h-failed", "template-2c-missing"])
    func aBuildWithNoAnswerIsReadOnce(_ golden: String) throws {
        var model = try Self.model(Self.dana, .missing)
        #expect(model.templateShown == nil)
        _ = model.asksBuild("lighthouse")
        #expect(WorkspacesModelTests.page(model)?.body == .loading, "the page said lighthouse is not ready while its build was asked")
        model.built("lighthouse", .failure(.unreachable("The request timed out.")))
        #expect(WorkspacesModelTests.page(model)?.body == .loading && model.templateShown == "lighthouse" && model.readsAgain("lighthouse"))
        model.templateRead("lighthouse", .success(try Self.status(golden)))
        let card = try #require(Self.card(model))
        switch golden {
        case "template-2e-building": #expect(card.stage == .building && card.refusal.isEmpty && model.readsAgain("lighthouse"))
        case "template-2h-failed": #expect(card.stage == .failed && !model.readsAgain("lighthouse"))
        default:
            #expect(card.stage == .unstarted && card.title == "lighthouse’s template did not start" && card.buildsAgain)
            #expect(card.refusal == ["Sail cannot reach the control plane at https://sail.example.com."] && model.templateShown == nil)
        }
    }

    /// A projects list asked before a read was answered is older than it: the read's state stands, so
    /// the card does not blink to the loading frame; a list asked after it is newer and wins.
    @Test func anOlderListKeepsTheReadsState() throws {
        var model = try Self.model()
        let older = model.askingProjects()
        model.templateRead("lighthouse", .success(try Self.status("template-2h-failed")))
        let building = ProjectList(projects: [ProjectSummary(name: "lighthouse", containerStatus: .known(.notCreated), template: .known(.building))], total: 1)
        _ = model.projectsListed(.success(building), request: older)
        #expect(Self.card(model)?.stage == .failed && Self.mark(model) == .buildFailed, "an older list put back the state before the read")
        _ = model.projectsListed(.success(building), request: model.askingProjects())
        #expect(Self.mark(model) == .building, "a newer list did not win")
    }

    /// Build Again asks the build once however often it is pressed while it is asked; its answer
    /// lets it be asked again.
    @Test func buildAgainAsksOnce() throws {
        var model = try Self.model(Self.dana, .failed)
        model.templateRead("lighthouse", .success(try Self.status("template-2h-failed")))
        let presses = (0 ..< 3).map { _ in model.asksBuild("lighthouse") }
        #expect(presses == [true, false, false])
        #expect(Self.card(model)?.asking == true)
        model.built("lighthouse", WorkspacesModelTests.answer(.buildTemplate(project: "lighthouse"), "refusal-template-read-only"))
        let refused = try #require(Self.card(model))
        #expect(!refused.asking && refused.stage == .failed && refused.refusal == ["Your credential is read-only and cannot build templates.", "Ask an admin for a member or admin credential."])
        model.projectsListed(.success(ProjectList(projects: [ProjectSummary(name: "lighthouse", containerStatus: .known(.notCreated), template: .known(.failed))], total: 1)))
        #expect(Self.card(model)?.refusal == refused.refusal, "a list showing it failed took the refusal away")
        let again = model.asksBuild("lighthouse")
        #expect(again, "Build Again could not be asked once answered")
        model.built("lighthouse", WorkspacesModelTests.answer(.buildTemplate(project: "lighthouse"), "template-2f-joined"))
        let building = try #require(Self.card(model))
        #expect(building.stage == .building && building.refusal.isEmpty && model.readsAgain("lighthouse"))
    }

    /// A build of a project with no template asked and refused, or not answered and read as none
    /// started, stands on its card in the server's words and what to do (never a command), with Build
    /// Again; until a build is asked again, or the template is listed or read as being built.
    @Test func aRefusedBuildIsSaidOnTheCard() throws {
        var model = try Self.model(Self.dana, .missing)
        guard case .empty = WorkspacesModelTests.page(model)?.body else { Issue.record("\(String(describing: WorkspacesModelTests.page(model)?.body))"); return }
        _ = model.asksBuild("lighthouse")
        model.built("lighthouse", WorkspacesModelTests.answer(.buildTemplate(project: "lighthouse"), "refusal-template-2d-login-not-stored"))
        let refused = try #require(Self.card(model))
        #expect(refused.stage == .unstarted && refused.title == "lighthouse’s template did not start" && refused.buildsAgain && refused.groups.isEmpty)
        #expect(refused.refusal == ["github.com asks for credentials to fetch lighthouse's repo lamp, and dana keeps no token for it.", "An admin stores it on the runner for now."])
        #expect(WorkspacesModelTests.page(model)?.banner == nil, "the refusal stands over the page too")
        model.built("lighthouse", .failure(.unreachable("The request timed out.")))
        model.templateRead("lighthouse", .success(try Self.status("template-2c-missing")))
        #expect(Self.card(model)?.refusal == ["Sail cannot reach the control plane at https://sail.example.com."])
        model.projectsListed(.success(ProjectList(projects: [ProjectSummary(name: "lighthouse", containerStatus: .known(.notCreated), template: .known(.missing))], total: 1)))
        #expect(Self.card(model)?.refusal.isEmpty == false, "a list showing no build took the refusal away")
        model.templateRead("lighthouse", .success(try Self.status("template-2e-building")))
        #expect(Self.card(model)?.stage == .building && Self.card(model)?.refusal.isEmpty == true)
    }

    /// `status` read on `person`'s model with lighthouse listed as `state`.
    static func read(_ status: TemplateStatus, state: TemplateState = .building, as person: WorkspacesModel.Person = Self.dana) throws -> WorkspacesModel {
        var model = try Self.model(person, state)
        model.templateRead("lighthouse", .success(status))
        return model
    }
}

/// A server answering the template's reads in turn, one at a time as asked, counting how many were
/// asked and the most under way at once.
actor Reads: Transport {
    private var answers: [Result<Exchange, SailError>]
    private(set) var asked = 0, most = 0
    private var underWay = 0
    /// Each answer comes as the task reading it is cancelled.
    private let cancelling: Bool

    init(_ answers: [Result<Exchange, SailError>], cancelling: Bool = false) {
        self.answers = answers
        self.cancelling = cancelling
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        if cancelling { withUnsafeCurrentTask { $0?.cancel() } }
        asked += 1
        underWay += 1
        most = max(most, underWay)
        await Task.yield()
        underWay -= 1
        guard !answers.isEmpty else { throw .unreachable("no read left for \(request.route)") }
        let exchange = try answers.removeFirst().get()
        return HTTPResponse(status: exchange.status, headers: exchange.headers, body: exchange.body)
    }

    func open(_ request: HTTPRequest) throws(SailError) -> HTTPStream {
        throw .unreachable("no stream \(request.route)")
    }
}
