import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailRenderer
import SailSession
@testable import SailShell
import SailTerminal
import Testing

/// A channel's template built and edited from its Environment, over the store and a runner's door a test plays, in a window never
/// ordered in: what the card offers and how an event flips it, each verb's one request and what its answer and its events show,
/// the edit session's terminal asked only for a person's press, what it says when the edit is no longer theirs, and what holds the
/// keys.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TemplateEditTests {
    typealias Bench = ChannelsViewTests.Bench
    static let ada = ThreadPaneTests.ada, bob = ThreadPaneTests.bob
    static let base = "/v1/channels/\(Wire.channel)/environment"
    static let read = "GET \(base)", ticket = "POST \(base)/template/terminal:ticket"
    static let nine = "2026-11-11T09:00:00.000Z", eleven = "2026-11-11T11:00:00.000Z"

    static func verb(_ name: String) -> String {
        "POST \(base)/template:\(name)"
    }

    /// An open edit as the wire tells it.
    static func editing(_ by: String = bob, _ phase: String = "open", since: String = nine, left: String? = nil, from: String? = nil) -> [String: Any] {
        var editing: [String: Any] = ["by": by, "since": since, "phase": phase]
        editing["left_at"] = left
        editing["from"] = from
        return editing
    }

    /// The recorded Environment of the recorded channel, its template as `change` leaves it, as an answer at `seq` to one who
    /// builds and edits it, or does not.
    static func answer(seq: Int, admin: Bool = true, status: Int = 200, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> HTTPResponse {
        let made = try Wire.answer("environment", seq: seq) { body in
            body["channel_id"] = Wire.channel
            body["may"] = ["change": true, "set_up": false, "template": admin]
            var template = body["template"] as? [String: Any] ?? [:]
            change(&template)
            body["template"] = template
        }
        return HTTPResponse(status: status, headers: made.headers, body: made.body)
    }

    /// The same Environment told by `environment.changed` at `id`, which says nothing of its reader.
    static func frame(id: Int, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> [UInt8] {
        let recorded = try Goldens.object("wire/environment.json")
        var object = try #require((recorded["response"] as? [String: Any])?["body"] as? [String: Any])
        (object["may"], object["schema_version"], object["channel_id"]) = (nil, nil, Wire.channel)
        var template = object["template"] as? [String: Any] ?? [:]
        change(&template)
        object["template"] = template
        return try Wire.frame("environment-changed", id: id) { data in
            data["channel_id"] = Wire.channel
            data["object"] = object
        }
    }

    /// The section launched as Bob with the Environment shown, its template as `change` leaves it, and a terminal machine whose
    /// requests are the desk's to count.
    static func opened(admin: Bool = true, _ change: @escaping (inout [String: Any]) -> Void = { _ in }) async throws -> (bench: Bench, door: FakeRunnerDoor, stream: StreamDesk.Opened) {
        let bench = try Bench(), door = try FakeRunnerDoor(person: "ada")
        bench.view.environment.timeZone = TimeZone(identifier: "UTC") ?? .current
        let client = SailClient(transport: bench.desk, token: "tok")
        bench.view.environment.machine = ThreadMachine(
            signedIn: { ("ada", client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts), reconnectWait: Support.unending
        )
        let stream = try await ThreadPaneTests.launch(bench, as: bob)
        #expect(bench.view.pick(.environment))
        try await bench.asked(read).answer(try answer(seq: 5, admin: admin, change))
        await bench.until { bench.view.environment.shows != .reading }
        bench.view.layoutSubtreeIfNeeded()
        return (bench, door, stream)
    }

    static func template(_ bench: Bench) throws -> EnvironmentFacts.Template {
        try EnvironmentPaneTests.facts(bench).template
    }

    /// The action at the Template section's head pressed, which must be `title`.
    static func press(_ bench: Bench, _ title: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let button = try #require(bench.view.environment.page.templateAction, sourceLocation: sourceLocation)
        try #require(button.title == title && button.busyWord == nil, "the head offers \(button.busyWord ?? button.title)", sourceLocation: sourceLocation)
        Support.press(button)
    }

    /// `asked`, the template's terminal ticket, answered with a ticket of `door`'s to a new shell in the template's place, or to
    /// the session it holds where it reattaches (`attach`).
    static func answer(_ asked: StreamDesk.Asked, at door: FakeRunnerDoor, attach: Bool = false) {
        let issued = door.issue(for: attach ? .attach(session: "tmpl-new") : .open(project: "app", workspace: "-tmpl"))
        let body: [String: Any] = [
            "ticket": issued.ticket, "address": issued.address, "expires_at": "2030-01-01T00:00:00.000Z", "session": "tmpl-new", "start": attach ? "attach" : "open",
            "place": ["project": "app", "workspace": "-tmpl"], "schema_version": 1,
        ]
        asked.answer(HTTPResponse(status: 201, headers: ["Seq": "9"], body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data()))
    }

    static func requests(_ bench: Bench) -> [String] {
        bench.desk.requests.withLock { $0 }
    }

    /// Bob's own edit open and running, Continue Editing pressed, its terminal asked once and attached at the door.
    static func inTheSession() async throws -> (bench: Bench, door: FakeRunnerDoor, stream: StreamDesk.Opened, terminal: TemplateTerminal) {
        let (bench, door, stream) = try await opened { $0["editing"] = editing() }
        try press(bench, "Continue editing")
        answer(try await bench.asked(ticket), at: door)
        let terminal = try #require(bench.view.environment.edit.terminal)
        try #require(await Support.until { terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
        return (bench, door, stream, terminal)
    }

    static func session(_ bench: Bench) throws -> TemplateSessionShows {
        try #require(bench.view.environment.edit.session?.shows)
    }

    // MARK: The card

    /// An admin is offered Edit on a ready template; an event telling someone else's edit flips it to Take Over, and one telling
    /// it left alone says so; a member who does not build and edit it is offered nothing, and told who can save it.
    @Test func anEventFlipsWhatTheCardOffers() async throws {
        let (bench, _, stream) = try await Self.opened()
        #expect(try Self.template(bench).offer == .init(.edit) && bench.view.environment.page.templateAction?.title == "Edit")
        stream.write(try Self.frame(id: 6) { $0["editing"] = Self.editing(Self.ada) })
        await bench.until { (try? Self.template(bench))?.offer == .init(.takeOver) }
        #expect(try Self.template(bench).notices == [.init(.info, "Ada Lovelace has been editing this template since 09:00.")])
        stream.write(try Self.frame(id: 7) { $0["editing"] = Self.editing(Self.ada, "stopped", left: Self.eleven) })
        await bench.until { (try? Self.template(bench))?.notices.first?.line != nil }
        #expect(try Self.template(bench).notices == [.init(
            .info, "Ada Lovelace has been editing this template since 09:00. It stopped after 2 hours with no terminal open.", line: "Ada Lovelace’s changes are kept until they are saved or discarded."
        )])
        stream.write(try Self.frame(id: 8) { $0["editing"] = Self.editing(Self.ada, "saving") })
        await bench.until { (try? Self.template(bench))?.offer == nil }
        #expect(try Self.template(bench).notices == [.init(.info, "Ada Lovelace is saving the template’s changes.")])
        stream.write(try Self.frame(id: 9) { $0["editing"] = Self.editing(Self.ada, "taking_over", from: Self.bob) })
        await bench.until { (try? Self.template(bench))?.notices.first?.title.contains("taking over") == true }
        #expect(try Self.template(bench).notices == [.init(.info, "Ada Lovelace is taking over the edit from you.")], "the reader is not named to themselves")
        #expect(Self.requests(bench).filter { $0.contains("/environment") } == [Self.read], "an edit that moves asks nothing")
        let (member, _, _) = try await Self.opened(admin: false) { $0["editing"] = Self.editing(Self.ada) }
        let seen = try Self.template(member)
        #expect(seen.offer == nil && member.view.environment.page.templateAction == nil)
        #expect(seen.notices == [.init(.info, "Ada Lovelace has been editing this template since 09:00.", line: "Only Ada Lovelace can save or discard it.")])
    }

    /// The card's words for each phase of the person's own edit, a verb of it that failed, and a build: the offer the kit gives,
    /// never one it withholds.
    @Test func theCardSaysEachStateOfThePersonsOwnEdit() throws {
        typealias Template = ChannelEnvironment.Template
        let since = try #require(try? Date.ISO8601FormatStyle().parse("2026-11-11T09:00:00Z"))
        func facts(_ template: Template, admin: Bool = true, asking: TemplateAsk? = nil) -> EnvironmentFacts.Template {
            let environment = ChannelEnvironment(channelID: Wire.channel, setUp: true, computer: .init(cpu: 4, memory: "8GB", disk: "50GB"), template: template, tag: "t", may: .init(change: true, setUp: false, template: admin))
            var saying = EnvironmentSaying(me: Self.bob, builds: admin, now: since, timeZone: TimeZone(identifier: "UTC") ?? .current) { $0 == Self.ada ? "Ada" : "Bob" }
            saying.offers = environment.templateOffers(me: Self.bob)
            saying.asking = asking
            return EnvironmentFacts.Template(template, built: nil, saying: saying)
        }
        func mine(_ phase: EditPhase, left: Bool = false, failed: Template.Failed? = nil) -> Template {
            Template(state: .known(.ready), version: "v5", editing: .init(by: Self.bob, since: since, phase: .known(phase), leftAt: left ? since : nil, from: phase == .takingOver ? Self.ada : nil), failed: failed)
        }
        #expect(facts(mine(.opening)).offer == .init(.edit, flying: true) && facts(mine(.opening)).notices == [.init(.info, "Opening the template for you to edit.")])
        #expect(facts(mine(.open)).offer == .init(.continueEditing) && facts(mine(.open)).notices == [.init(.info, "You have been editing this template since 09:00.")])
        #expect(facts(mine(.stopped, left: true)).notices == [.init(.info, "You have been editing this template since 09:00. It stopped after 2 hours with no terminal open.", line: "Your changes are kept.")])
        #expect(facts(mine(.stopped)).notices == [.init(.info, "You have been editing this template since 09:00. It is not running.", line: "Your changes are kept.")])
        #expect(facts(mine(.stopped)).offer == .init(.continueEditing))
        #expect(facts(mine(.saving)).offer == nil && facts(mine(.saving)).notices == [.init(.info, "Saving your changes.", line: "New threads start from v5 until the save ends.")])
        #expect(facts(mine(.discarding)).offer == nil && facts(mine(.discarding)).notices == [.init(.info, "Discarding your changes.", line: "The template stays at v5.")])
        #expect(facts(mine(.takingOver)).offer == .init(.takeOver, flying: true) && facts(mine(.takingOver)).notices == [.init(.info, "Taking over the edit from Ada.")])
        let failed = facts(mine(.open, failed: .init(verb: .known(.save), by: Self.bob, at: since, reason: "The template could not be saved: its disk is full.")))
        #expect(failed.offer == .init(.continueEditing))
        #expect(failed.notices.first == .init(.error, "The template could not be saved: its disk is full.", line: "Your changes are kept and the edit stays open."))
        let others = facts(Template(state: .known(.ready), version: "v5", failed: .init(verb: .known(.save), by: Self.ada, at: since)), admin: false)
        #expect(others.offer == nil && others.notices == [.init(.error, "Ada could not save the template.")], "a member is given no reason, so none is said")
        let stale = Template(state: .known(.ready), version: "v5", stale: true)
        #expect(facts(stale).offer == .init(.build) && facts(stale, asking: .build).offer == .init(.build, flying: true) && facts(stale, admin: false).offer == nil)
        let groups: [Template.Build.Group] = [.init(name: .known(.containerCreated), firstStep: 1), .init(name: .known(.runtimesInstalled), firstStep: 3), .init(name: .unknown("later"), firstStep: 4), .init(name: .known(.ready), firstStep: 5)]
        func build(_ step: Int, reason: String? = nil) -> Template.Build {
            .init(by: Self.ada, startedAt: since, step: step, steps: 5, stepNames: ["a", "b", "c", "d", "e"], groups: groups, endedAt: reason.map { _ in since }, reason: reason)
        }
        let card = try #require(facts(Template(state: .known(.failed), version: "v5", build: build(3, reason: "No token."))).build)
        #expect(card.groups == [.init("Container created", .done), .init("Runtimes installed", .failed), .init("Ready for sandboxes", .coming)], "the server's groups, one it does not know part of the one before")
        #expect(card.buildsAgain && card.foot == "Build again picks up at step 3; the 2 before it are kept." && card.reason == ["No token."])
        #expect(facts(Template(state: .known(.failed), version: "v5", build: build(3, reason: "No token."))).offer == .init(.edit), "the card builds again, so the head edits")
        let members = try #require(facts(Template(state: .known(.failed), version: "v5", build: build(3, reason: "No token.")), admin: false).build)
        #expect(!members.buildsAgain && members.foot == "Ask an admin to build it again.")
        let unstarted = try #require(facts(Template(state: .known(.failed), build: build(0, reason: "No token."))).build)
        #expect(unstarted.title == "The template did not start" && unstarted.at == nil && unstarted.groups.isEmpty && unstarted.buildsAgain && unstarted.foot == nil)
        let current = facts(Template(state: .known(.ready), version: "v5", build: build(3, reason: "No token.")))
        #expect(current.build?.stage == .failed && current.build?.buildsAgain == false && current.rows.first == .init("Version", "v5") && current.offer == .init(.edit), "a build is offered only where the kit offers it")
    }

    /// Build is one request; its answer shows the build card at the server's seven groups, fed by events from then on; one that
    /// fails offers Build Again, which asks once more, and a refusal of it is said on the card in the server's words.
    @Test func buildIsAskedOnceAndItsCardIsFedByEvents() async throws {
        let (bench, _, stream) = try await Self.opened { $0["stale"] = true }
        try Self.press(bench, "Build")
        let asked = try await bench.asked(Self.verb("build"))
        #expect(asked.request.body == nil && bench.view.environment.page.templateAction?.busyWord == "Building")
        asked.answer(try Wire.answer("environment-template-build", seq: 9) { $0["channel_id"] = Wire.channel })
        await bench.until { (try? Self.template(bench))?.build != nil }
        let building = try #require(try Self.template(bench).build)
        #expect(building.stage == .building && building.groups.map(\.name) == ["Container created", "Tools installed", "Runtimes installed", "Repositories cloned", "Services set up", "Agents installed", "Ready for sandboxes"])
        #expect(bench.store.templateWrite == nil && bench.view.environment.page.templateAction == nil)
        stream.write(try Wire.frame("environment-changed-building", id: 10) { data in
            data["channel_id"] = Wire.channel
            var object = data["object"] as? [String: Any] ?? [:], template = object["template"] as? [String: Any] ?? [:], build = template["build"] as? [String: Any] ?? [:]
            (build["ended_at"], build["reason"], template["state"]) = (Self.eleven, "github.com did not give the repo to the token stored for it.", "failed")
            template["build"] = build
            (object["template"], object["channel_id"]) = (template, Wire.channel)
            data["object"] = object
        })
        await bench.until { (try? Self.template(bench))?.build?.stage == .failed }
        let failed = try #require(try Self.template(bench).build)
        #expect(failed.buildsAgain && !failed.asking && failed.at == "stopped at step 11 of 18")
        #expect(failed.reason == ["github.com did not give the repo to the token stored for it."])
        #expect(failed.groups.first { $0.mark == .failed }?.name == "Repositories cloned")
        Support.press(bench.view.environment.page.buildCard.again)
        let again = try await bench.asked(Self.verb("build"))
        #expect(try Self.template(bench).build?.asking == true)
        again.answer(try Wire.answer("refusal-template-not-admin", seq: 0))
        await bench.until { (try? Self.template(bench))?.build?.refusal.isEmpty == false }
        #expect(try Self.template(bench).build?.refusal == ["Only an admin who is a member of this channel builds and edits its template."])
        #expect(Self.requests(bench).filter { $0.contains("/environment") } == [Self.read, Self.verb("build"), Self.verb("build")], "nothing is polled")
    }

    // MARK: Edit

    /// Edit is one request, in flight until the server says the edit open; then the session stands in the page's place and its
    /// terminal is asked once, for that press, and takes the keys, even from a field that held them. Leaving the Environment ends the session and asks nothing; back, the card offers Continue Editing and no ticket is
    /// asked until it is pressed.
    @Test func editOpensTheSessionAndItsTerminalOnce() async throws {
        let (bench, door, stream) = try await Self.opened()
        let pane = bench.view.environment
        let elsewhere = NSTextField()
        bench.window.contentView?.addSubview(elsewhere)
        #expect(bench.window.makeFirstResponder(elsewhere))
        try Self.press(bench, "Edit")
        let asked = try await bench.asked(Self.verb("edit"))
        #expect(pane.page.templateAction?.busyWord == "Opening" && pane.edit.session == nil)
        asked.answer(try Self.answer(seq: 9, status: 202) { $0["editing"] = Self.editing(Self.bob, "opening") })
        await bench.until { bench.store.templateWrite == nil }
        #expect(try Self.template(bench).offer == .init(.edit, flying: true) && pane.edit.session == nil, "it waits for the server to say the edit open")
        stream.write(try Self.frame(id: 10) { $0["editing"] = Self.editing() })
        Self.answer(try await bench.asked(Self.ticket), at: door)
        let session = try #require(pane.edit.session), terminal = try #require(pane.edit.terminal)
        #expect(pane.page.isHidden && session.shows == TemplateSessionShows(since: "Editing since 09:00"))
        try #require(await Support.until { terminal.pane?.attachedOnce == true })
        #expect(bench.window.firstResponder === terminal.pane?.terminal, "the person asked for it, so it takes the keys")
        #expect(session.save.keyEquivalent.isEmpty && session.discard.keyEquivalent.isEmpty, "Save is pressed, never typed")
        let before = Self.requests(bench)
        #expect(bench.view.pick(.threads) && pane.edit.session == nil && pane.edit.terminal == nil)
        #expect(bench.view.pick(.environment))
        try await bench.asked(Self.read).answer(try Self.answer(seq: 11) { $0["editing"] = Self.editing() })
        await bench.until { (try? Self.template(bench))?.offer == .init(.continueEditing) }
        #expect(pane.edit.session == nil && Self.requests(bench) == before + [Self.read], "the page comes back, and no ticket is asked for it")
        #expect(bench.view.place == .channel(Wire.channel, part: .environment, thread: nil), "an open edit is no part of the place")
    }

    /// Off screen, a build's card no longer says its time and the Environment is let go; back, the Environment is read again and
    /// the card says its time again.
    @Test func offScreenTheBuildCardStopsTickingUntilBack() async throws {
        let (bench, _, _) = try await Self.opened { $0["stale"] = true }
        try Self.press(bench, "Build")
        try await bench.asked(Self.verb("build")).answer(try Wire.answer("environment-template-build", seq: 9) { $0["channel_id"] = Wire.channel })
        await bench.until { (try? Self.template(bench))?.build?.stage == .building }
        let card = bench.view.environment.page.buildCard
        bench.view.layoutSubtreeIfNeeded()
        try #require(card.ticks != nil, "a building card in its window does not tick")
        bench.view.away(true)
        #expect(card.ticks == nil && bench.store.environment == nil)
        bench.view.away(false)
        try await bench.asked(Self.read).answer(try Wire.answer("environment-template-build", seq: 10) { $0["channel_id"] = Wire.channel })
        await bench.until { (try? Self.template(bench))?.build?.stage == .building }
        bench.view.layoutSubtreeIfNeeded()
        #expect(card.ticks != nil, "back on screen, the building card does not tick")
    }

    /// Off screen with the template's edit session open, the Environment stays held, so the session and its terminal stand on the
    /// return as they were, nothing asked again.
    @Test func offScreenTheEditSessionStandsAsItWas() async throws {
        let (bench, _, _, terminal) = try await Self.inTheSession()
        let edit = bench.view.environment.edit, session = try #require(edit.session), shows = session.shows, before = Self.requests(bench)
        bench.view.away(true)
        bench.view.changed([.me])
        #expect(bench.store.environment?.channel == Wire.channel && edit.session === session, "off screen let the edit's Environment go")
        bench.view.away(false)
        #expect(edit.session === session && edit.terminal === terminal && session.shows == shows && bench.view.environment.page.isHidden)
        #expect(Self.requests(bench) == before, "back on screen asked \(Self.requests(bench).dropFirst(before.count))")
    }

    /// The asking thread's README unsaved in the agents channel, its Environment then shown with Ada's own edit open and its session
    /// standing, its terminal asked at `door`.
    static func sessionOverAnUnsavedFile(view: ChannelsView? = nil) async throws -> (bench: Bench, files: ThreadFiles, pane: FilePane, session: TemplateSession) {
        let (bench, door, _, files, pane) = try await ThreadFilesTests.unsaved(view: view)
        bench.view.environment.machine = bench.view.pane.machine
        try #require(bench.view.pick(.environment))
        let made = try Wire.answer("environment", seq: 30) { body in
            body["channel_id"] = ThreadPaneTests.agents
            body["may"] = ["change": true, "set_up": false, "template": true]
            var template = body["template"] as? [String: Any] ?? [:]
            template["editing"] = Self.editing(Self.ada)
            body["template"] = template
        }
        try await bench.asked("GET /v1/channels/\(ThreadPaneTests.agents)/environment").answer(made)
        await bench.until { bench.view.environment.shows != .reading }
        bench.view.layoutSubtreeIfNeeded()
        try Self.press(bench, "Continue editing")
        Self.answer(try await bench.asked("POST /v1/channels/\(ThreadPaneTests.agents)/environment/template/terminal:ticket"), at: door)
        let session = try #require(bench.view.environment.edit.session)
        return (bench, files, pane, session)
    }

    /// The thread's unsaved file asked about from the Environment shows the file over it and keeps the Environment behind: Cancel
    /// shows it again with the same edit session and terminal, nothing read again.
    @Test func askedFromTheEnvironmentItStandsAsItWasOnCancel() async throws {
        let (bench, files, pane, session) = try await Self.sessionOverAnUnsavedFile()
        let terminal = bench.view.environment.edit.terminal, before = Self.requests(bench)
        bench.view.askToLeave(then: {}, otherwise: {})
        #expect(bench.view.part == .threads && !files.isHiddenOrHasHiddenAncestor && bench.window.attachedSheet != nil, "the file asked about is hidden")
        try ThreadFilesTests.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil })
        let edit = bench.view.environment.edit
        #expect(bench.view.part == .environment && edit.session === session && edit.terminal === terminal && terminal != nil, "Cancel came back without the session")
        #expect(pane.unsaved && Self.requests(bench) == before, "Cancel asked \(Self.requests(bench).dropFirst(before.count))")
    }

    /// Quitting while the template's Save asks for its note, a thread's file unsaved, asks nothing and quits nothing: the sheet and
    /// the note typed stay.
    @Test func quittingUnderTheSaveSheetKeepsItsNote() async throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountModelTests.someone)
        shell.showWork()
        let (bench, _, pane, session) = try await Self.sessionOverAnUnsavedFile(view: shell.channels)
        var replies: [Bool] = []
        shell.answerTerminate = { replies.append($0) }
        Support.press(session.save)
        let edit = bench.view.environment.edit, sheet = try #require(edit.saveSheet), field = try #require(sheet.field)
        field.field.stringValue = "Added the toolchain."
        #expect(shell.applicationShouldTerminate(NSApp) == .terminateCancel && replies.isEmpty, "the quit was answered \(replies)")
        #expect(edit.saveSheet === sheet && bench.window.attachedSheet === sheet.window && field.field.stringValue == "Added the toolchain." && edit.session === session)
        #expect(bench.view.part == .environment && pane.unsaved)
        sheet.withdraw()
    }

    /// An Edit the server refuses says its words on the card, where it was pressed, and opens nothing.
    @Test func anEditRefusedIsSaidOnTheCard() async throws {
        let (bench, _, _) = try await Self.opened()
        try Self.press(bench, "Edit")
        try await bench.asked(Self.verb("edit")).answer(try Wire.answer("refusal-template-someone-else", seq: 0))
        await bench.until { bench.store.templateWrite == nil }
        #expect(try Self.template(bench).notices == [.init(.error, "Someone else is editing this channel's template: take it over to edit it.")])
        #expect(try Self.template(bench).offer == .init(.edit) && bench.view.environment.edit.session == nil)
    }

    /// An edit the server could not open is told by an event; the reason is the reader's own, read once, and said on the card.
    @Test func anEditThatCouldNotOpenSaysTheServersReason() async throws {
        let (bench, _, stream) = try await Self.opened()
        try Self.press(bench, "Edit")
        try await bench.asked(Self.verb("edit")).answer(try Self.answer(seq: 9, status: 202) { $0["editing"] = Self.editing(Self.bob, "opening") })
        await bench.until { bench.store.templateWrite == nil }
        let failed: [String: Any] = ["verb": "edit", "by": Self.bob, "at": Self.nine]
        stream.write(try Self.frame(id: 10) { $0["failed"] = failed })
        try await bench.asked(Self.read).answer(try Self.answer(seq: 10) { $0["failed"] = failed.merging(["reason": "The runner has no room to start the template."]) { $1 } })
        await bench.until { (try? Self.template(bench))?.notices.first?.title == "The runner has no room to start the template." }
        #expect(try Self.template(bench).offer == .init(.edit) && bench.view.environment.edit.session == nil)
    }

    // MARK: The terminal

    /// Continue Editing on an edit left alone opens the session and asks no ticket, which would start the template: it says it
    /// stopped, and a store change asks none either. Only Start asks it, once; and the press stands for that stopped edit, so a
    /// reconnect after a wake, while the edit is still read stopped, asks its ticket again, the Environment read first.
    @Test func aStoppedTemplateIsStartedOnlyByStart() async throws {
        let (bench, door, stream) = try await Self.opened { $0["editing"] = Self.editing(Self.bob, "stopped", left: Self.eleven) }
        let edit = bench.view.environment.edit
        try Self.press(bench, "Continue editing")
        #expect(try Self.session(bench) == TemplateSessionShows(
            since: "Editing since 09:00 · stopped", notice: .init(.info, "The template stopped after 2 hours with no terminal open.", line: "Your changes are kept. Start it to go on editing."), starts: true
        ))
        #expect(edit.terminal == nil)
        stream.write(try Self.frame(id: 6) { template in
            template["editing"] = Self.editing(Self.bob, "stopped", left: Self.eleven)
            template["note"] = "Told again."
        })
        await bench.until { bench.store.environment?.environment?.template?.note == "Told again." }
        #expect(edit.terminal == nil && !Self.requests(bench).contains(Self.ticket), "a store change starts nothing")
        Support.press(try #require(edit.session?.banner?.action))
        Self.answer(try await bench.asked(Self.ticket), at: door)
        let terminal = try #require(edit.terminal)
        try #require(await Support.until { terminal.pane?.attachedOnce == true })
        let started = try Self.session(bench)
        #expect(started.notice == nil && !started.starts && bench.window.firstResponder === terminal.pane?.terminal)
        #expect(Self.requests(bench).filter { $0 == Self.ticket }.count == 1)
        door.cut("tmpl-new")
        try #require(await Support.until { terminal.pane?.status.offers == ["Reconnect now"] }, "the pane says \(terminal.pane?.status.says ?? "nothing")")
        let before = Self.requests(bench)
        edit.reached()
        try await bench.asked(Self.read).answer(try Self.answer(seq: 7) { $0["editing"] = Self.editing(Self.bob, "stopped", left: Self.eleven) })
        Self.answer(try await bench.asked(Self.ticket), at: door, attach: true)
        #expect(await Support.until { terminal.pane?.attaches == 2 }, "attached \(terminal.pane?.attaches ?? 0) times")
        #expect(Array(Self.requests(bench).dropFirst(before.count)) == [Self.read, Self.ticket])
    }

    /// The template told stopped while its terminal stands ends the terminal and says so with Start: its reconnect would start
    /// the template, so none is asked; and told running again by no press, nothing is asked either.
    @Test func aTemplateToldStoppedEndsItsTerminalAndAsksNothing() async throws {
        let (bench, door, stream, terminal) = try await Self.inTheSession()
        let edit = bench.view.environment.edit, before = Self.requests(bench)
        stream.write(try Self.frame(id: 6) { $0["editing"] = Self.editing(Self.bob, "stopped", left: Self.eleven) })
        await bench.until { edit.terminal == nil }
        let stopped = try Self.session(bench)
        #expect(terminal.pane?.session?.state.phase != .attached && stopped.starts)
        #expect(bench.window.firstResponder !== terminal.pane?.terminal, "no view out of the window holds the keys")
        stream.write(try Self.frame(id: 7) { $0["editing"] = Self.editing() })
        await bench.until { (try? Self.session(bench))?.starts == false }
        #expect(edit.terminal == nil && Self.requests(bench) == before, "it runs again by someone's start elsewhere: this terminal waits for a press")
        #expect(try Self.session(bench).said == .init("The template is running", action: "Open terminal"))
        try #require(edit.session?.state?.action).press()
        Self.answer(try await bench.asked(Self.ticket), at: door)
        try #require(await Support.until { edit.terminal?.pane?.attachedOnce == true })
    }

    /// The first ask is handed the ticket the person's press got, whatever the stream. A reconnect after it asks a ticket only
    /// once the app's word of the edit is the server's as it stands: until the Environment is told while current, it waits in the
    /// terminal's watch and asks nothing.
    @Test func aReconnectAsksNothingUntilTheEnvironmentIsCurrent() async throws {
        let (bench, door, stream, terminal) = try await Self.inTheSession()
        let pane = try #require(terminal.pane)
        door.cut("tmpl-new")
        try #require(await Support.until { pane.status.offers == ["Reconnect now"] }, "the pane says \(pane.status.says)")
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        let before = Self.requests(bench)
        #expect(!bench.store.liveWithoutGap && pane.press("Reconnect now"))
        let watch = try #require(terminal.watch)
        #expect(await Support.until { watch.waits }, "the reconnect asked \(Self.requests(bench).dropFirst(before.count))")
        #expect(!Self.requests(bench).dropFirst(before.count).contains(Self.ticket))
        terminal.end()
        #expect(await Support.until { !watch.waits }, "the wait outlived the terminal")
    }

    /// A take-over arriving while the person types ends the terminal, asks nothing, and says who took it and since when in its
    /// place; Show Environment brings the page back.
    @Test func aTakeOverWhileTypingEndsTheTerminalAndSaysWho() async throws {
        let (bench, _, stream, terminal) = try await Self.inTheSession()
        let edit = bench.view.environment.edit, before = Self.requests(bench)
        #expect(bench.window.firstResponder === terminal.pane?.terminal)
        stream.write(try Wire.frame("environment-changed-taken-over", id: 6) { data in
            data["channel_id"] = Wire.channel
            var object = data["object"] as? [String: Any] ?? [:], template = object["template"] as? [String: Any] ?? [:]
            template["editing"] = Self.editing(Self.ada, "taking_over", since: Self.eleven, from: Self.bob)
            (object["template"], object["channel_id"]) = (template, Wire.channel)
            data["object"] = object
        })
        await bench.until { edit.terminal == nil }
        let shows = try Self.session(bench)
        #expect(shows.said == .init(
            "Ada Lovelace took over this edit", body: "Ada Lovelace has been editing this template since 11:00. What you changed stays in it, for Ada Lovelace to save or discard.",
            action: "Show Environment"
        ))
        #expect(shows.save == .off && shows.discard == .off && Self.requests(bench) == before)
        #expect((bench.window.firstResponder as? NSView)?.isDescendant(of: terminal) != true, "the keys are in no terminal that ended")
        try #require(edit.session?.state?.action).press()
        #expect(edit.session == nil && !bench.view.environment.page.isHidden)
    }

    /// A template opening is Sail's mark in the terminal's place with one line saying so, never words and a title alone; what the
    /// session says of an edit that ended is words with what to do, and the mark is gone.
    @Test func aTemplateOpeningIsTheMarkAndWhatItSaysIsWords() throws {
        let session = TemplateSession(look: .light, titleFont: try TitleFont(directory: LookTests.fonts))
        session.show(TemplateSessionShows(since: "", save: .off, discard: .off, said: .init(TemplateWords.openingTitle, starting: true)))
        #expect(session.starting?.starting == "Opening the template" && session.state == nil && session.said.contains("Opening the template"))
        session.show(TemplateSessionShows(since: "", save: .off, discard: .off, said: .init(TemplateWords.endedElsewhere, action: TemplateWords.showEnvironment)))
        #expect(session.starting == nil && session.state?.title == TemplateWords.endedElsewhere)
        session.show(TemplateSessionShows(since: ""))
        #expect(session.starting == nil && session.state == nil)
    }

    /// The keys stay where the person gave them while the terminal they asked for was on its way.
    @Test func aTerminalThatComesLateTakesNoKeysGivenElsewhere() async throws {
        let (bench, door, _) = try await Self.opened { $0["editing"] = Self.editing() }
        try Self.press(bench, "Continue editing")
        let asked = try await bench.asked(Self.ticket)
        #expect(bench.view.environment.edit.terminal?.saidTitle == "Connecting to the template" && bench.view.environment.edit.terminal?.said == nil)
        #expect(bench.view.environment.edit.terminal?.waiting?.accessibilityLabel() == "connecting to the template", "the template's ticket is not asked under the terminal's loader")
        let elsewhere = NSTextField()
        bench.window.contentView?.addSubview(elsewhere)
        #expect(bench.window.makeFirstResponder(elsewhere))
        Self.answer(asked, at: door)
        let terminal = try #require(bench.view.environment.edit.terminal)
        try #require(await Support.until { terminal.pane?.attachedOnce == true })
        #expect(KeyHolder.of(bench.window.firstResponder) === elsewhere)
    }

    /// A ticket the server refuses is said in its words in the terminal's place, with Try Again, which asks once more.
    @Test func aTicketRefusedIsSaidWithTryAgain() async throws {
        let (bench, door, _) = try await Self.opened { $0["editing"] = Self.editing() }
        try Self.press(bench, "Continue editing")
        try await bench.asked(Self.ticket).answer(try Wire.answer("refusal-template-no-edit", seq: 0))
        let terminal = try #require(bench.view.environment.edit.terminal)
        try #require(await Support.until { terminal.said?.action != nil })
        #expect(terminal.saidTitle == "Sail can’t open the template’s terminal" && terminal.said?.body == "This channel's template has no edit open: Edit opens one.")
        try #require(terminal.said?.action).press()
        Self.answer(try await bench.asked(Self.ticket), at: door)
        try #require(await Support.until { terminal.pane?.attachedOnce == true })
    }

    // MARK: Save

    /// Save asks for a note, Save off until it keeps the kit's rule; a refusal stands under the note in the server's words with the
    /// sheet kept; taken, the sheet ends, the bar says Saving and the terminal ends with the template; and the edit gone, the page
    /// is back with the version the server reports.
    @Test func saveAsksForANoteAndSaysTheVersionTheServerReports() async throws {
        let (bench, _, stream, _) = try await Self.inTheSession()
        let edit = bench.view.environment.edit
        Support.press(try #require(edit.session?.save))
        let sheet = try #require(edit.saveSheet), field = try #require(sheet.field)
        let rule = "1 to 200 characters, with at least one letter or digit."
        #expect(bench.window.attachedSheet === sheet.window && !sheet.confirm.isEnabled && field.help == rule)
        #expect(sheet.said == Sheet.Said(help: rule), "the rule is said under the note from the moment the sheet opens")
        sheet.look = .dark
        #expect(sheet.said == Sheet.Said(help: rule) && field.help == rule, "a new look keeps it")
        Support.type("— · —", into: field)
        #expect(!sheet.confirm.isEnabled && field.error == "A note needs at least one letter or digit.")
        Support.type(String(repeating: "a", count: 201), into: field)
        #expect(!sheet.confirm.isEnabled && field.error == "A note is at most 200 characters.")
        Support.type("Added the linters.", into: field)
        #expect(sheet.confirm.isEnabled && field.error == nil)
        Support.press(sheet.confirm)
        let refused = try await bench.asked(Self.verb("save"))
        #expect(refused.request.body == Data(#"{"note":"Added the linters."}"#.utf8) && sheet.confirm.busyWord == "Saving" && !sheet.cancel.isEnabled && !field.isEnabled)
        #expect(try Self.session(bench).save == .flying)
        refused.answer(try Wire.answer("refusal-template-invalid-note", seq: 0))
        await bench.until { bench.store.templateWrite == nil }
        #expect(edit.saveSheet === sheet && field.error == "The note must include at least one letter or digit." && sheet.confirm.busyWord == nil && field.isEnabled && sheet.cancel.isEnabled)
        #expect(try Self.session(bench).save == .on && edit.terminal != nil, "nothing was saved: the terminal stays")
        Support.press(sheet.confirm)
        try await bench.asked(Self.verb("save")).answer(try Self.answer(seq: 12, status: 202) { $0["editing"] = Self.editing(Self.bob, "saving") })
        await bench.until { edit.saveSheet == nil }
        let saving = try Self.session(bench)
        #expect(saving.save == .flying && saving.discard == .off && saving.said?.title == "Saving your changes." && edit.terminal == nil)
        stream.write(try Self.frame(id: 13) { template in
            (template["version"], template["saved_by"], template["note"]) = ("v4", Self.bob, "Added the linters.")
        })
        await bench.until { edit.session == nil }
        let after = try Self.template(bench)
        #expect(!bench.view.environment.page.isHidden && after.notices == [.init(.info, "Your changes are saved as v4.", line: "New threads start from v4.")])
        #expect(after.rows.first == .init("Version", "v4") && after.offer == .init(.edit))
        #expect(Self.requests(bench).filter { $0 == Self.verb("save") }.count == 2 && Self.requests(bench).filter { $0 == Self.ticket }.count == 1)
    }

    /// A save that fails leaves the edit open: the reason is read once, said under the bar with what is kept, and the terminal the
    /// person had is asked again as the edit runs again.
    @Test func aSaveThatFailsKeepsTheEditAndSaysWhy() async throws {
        let (bench, door, stream, _) = try await Self.inTheSession()
        let edit = bench.view.environment.edit
        Support.press(try #require(edit.session?.save))
        let sheet = try #require(edit.saveSheet)
        Support.type("Added the linters.", into: try #require(sheet.field))
        Support.press(sheet.confirm)
        try await bench.asked(Self.verb("save")).answer(try Self.answer(seq: 12, status: 202) { $0["editing"] = Self.editing(Self.bob, "saving") })
        await bench.until { edit.saveSheet == nil && edit.terminal == nil }
        let failed: [String: Any] = ["verb": "save", "by": Self.bob, "at": Self.eleven]
        stream.write(try Self.frame(id: 13) { template in
            (template["editing"], template["failed"]) = (Self.editing(), failed)
        })
        let asked = try await bench.asked(together: [Self.read, Self.ticket])
        try #require(asked[Self.read]).answer(try Self.answer(seq: 13) { template in
            (template["editing"], template["failed"]) = (Self.editing(), failed.merging(["reason": "The template could not be saved: its disk is full."]) { $1 })
        })
        Self.answer(try #require(asked[Self.ticket]), at: door)
        await bench.until { (try? Self.session(bench))?.notice?.title.hasSuffix("its disk is full.") == true }
        let shows = try Self.session(bench)
        #expect(shows.notice == .init(.error, "The template could not be saved: its disk is full.", line: "Your changes are kept and the edit stays open."))
        #expect(shows.save == .on && shows.discard == .on && shows.said == nil)
        let terminal = try #require(edit.terminal)
        try #require(await Support.until { terminal.pane?.attachedOnce == true })
    }

    /// The sign-in ended while a save is asked: the store asks no more and answers nothing, so the sheet is withdrawn, not left
    /// in flight, and nothing in the session acts.
    @Test func aSaveCutByTheSignInEndingLeavesNoSheetInFlight() async throws {
        let (bench, _, _, _) = try await Self.inTheSession()
        let edit = bench.view.environment.edit
        Support.press(try #require(edit.session?.save))
        let sheet = try #require(edit.saveSheet)
        Support.type("Added the linters.", into: try #require(sheet.field))
        Support.press(sheet.confirm)
        try await bench.asked(Self.verb("save")).answer(try Wire.answer("refusal-invalid-bearer-token", in: "http", seq: 0))
        await bench.until { edit.saveSheet == nil }
        #expect(bench.window.attachedSheet == nil && !bench.store.asks)
        let shows = try Self.session(bench)
        #expect(shows.save == .off && shows.discard == .off)
    }

    /// A discard refused on a template that stopped is still said under the bar, with Start beside it.
    @Test func aRefusalIsSaidOnAStoppedTemplateToo() async throws {
        let (bench, _, _) = try await Self.opened { $0["editing"] = Self.editing(Self.bob, "stopped", left: Self.eleven) }
        let edit = bench.view.environment.edit
        try Self.press(bench, "Continue editing")
        Support.press(try #require(edit.session?.discard))
        Support.press(try #require(edit.discardSheet).confirm)
        try await bench.asked(Self.verb("discard")).answer(try Wire.answer("refusal-template-not-editor", seq: 0))
        await bench.until { edit.discardSheet == nil }
        let shows = try Self.session(bench)
        #expect(shows.notice == .init(.error, "Only the person who opened this edit saves or discards it: take it over first.") && shows.starts)
        #expect(!Self.requests(bench).contains(Self.ticket))
    }

    /// A build that finished while the page was shown is no longer said once an edit was told since: the version a save makes
    /// is the save's, with its rows.
    @Test func aBuildDoneIsNotSaidAfterAnEdit() async throws {
        let (bench, _, stream) = try await Self.opened { template in
            template["state"] = "building"
            template["build"] = ["by": Self.ada, "started_at": Self.nine, "step": 2, "steps": 5, "step_names": ["a", "b", "c", "d", "e"], "groups": [["name": "container_created", "first_step": 1]]] as [String: Any]
        }
        stream.write(try Self.frame(id: 6))
        await bench.until { (try? Self.template(bench))?.build?.stage == .done }
        stream.write(try Self.frame(id: 7) { $0["editing"] = Self.editing(Self.ada) })
        await bench.until { (try? Self.template(bench))?.build == nil }
        stream.write(try Self.frame(id: 8) { $0["version"] = "v4" })
        await bench.until { (try? Self.template(bench))?.rows.first == .init("Version", "v4") }
        #expect(try Self.template(bench).build == nil)
    }

    // MARK: Discard

    /// Discard asks first, Cancel holding Return: cancelled, nothing is asked; confirmed, it is one request, and the edit gone,
    /// the page is back saying so. One the server refuses is said under the bar, the edit as it was.
    @Test func discardAsksFirst() async throws {
        let (bench, _, stream, _) = try await Self.inTheSession()
        let edit = bench.view.environment.edit, before = Self.requests(bench)
        Support.press(try #require(edit.session?.discard))
        let asking = try #require(edit.discardSheet)
        #expect(asking.cancel.isDefault && !asking.confirm.isDefault && asking.confirm.title == "Discard changes")
        #expect(asking.body.stringValue == "Everything done in the template since 09:00 is thrown away: what was installed, the files changed and the settings. The template stays at v3.")
        Support.press(asking.cancel)
        #expect(edit.discardSheet == nil && Self.requests(bench) == before && edit.terminal != nil)
        Support.press(try #require(edit.session?.discard))
        Support.press(try #require(edit.discardSheet).confirm)
        let refused = try await bench.asked(Self.verb("discard"))
        #expect(refused.request.body == nil && edit.discardSheet?.confirm.busyWord == "Discarding" && edit.discardSheet?.cancel.isEnabled == false)
        refused.answer(try Wire.answer("refusal-template-not-editor", seq: 0))
        await bench.until { edit.discardSheet == nil }
        #expect(try Self.session(bench).notice == .init(.error, "Only the person who opened this edit saves or discards it: take it over first."))
        #expect(try Self.session(bench).discard == .on && edit.terminal != nil)
        Support.press(try #require(edit.session?.discard))
        #expect(try Self.session(bench).notice == nil, "asked again, the refusal is let go")
        Support.press(try #require(edit.discardSheet).confirm)
        try await bench.asked(Self.verb("discard")).answer(try Self.answer(seq: 12, status: 202) { $0["editing"] = Self.editing(Self.bob, "discarding") })
        await bench.until { edit.discardSheet == nil && edit.terminal == nil }
        let discarding = try Self.session(bench)
        #expect(discarding.discard == .flying && discarding.save == .off)
        stream.write(try Self.frame(id: 13))
        await bench.until { edit.session == nil }
        #expect(try Self.template(bench).notices == [.init(.info, "Your changes are discarded.", line: "The template stays at v3.")])
    }

    // MARK: Take Over

    /// Take Over asks first, naming who edits it and since when, and takes it from exactly them; taken, it is in flight until the
    /// edit is the person's, when the session stands. The template a take-over stopped is started only by Start.
    @Test func takeOverAsksFirstAndNamesWhomItTakesFrom() async throws {
        let (bench, _, stream) = try await Self.opened { $0["editing"] = Self.editing(Self.ada) }
        let edit = bench.view.environment.edit
        try Self.press(bench, "Take over")
        let asking = try #require(edit.takeOverSheet)
        #expect(asking.body.stringValue == "Ada Lovelace has been editing it since 09:00. Taking over ends their session; what they changed stays in the template, for you to save or discard.")
        #expect(Self.requests(bench).filter { $0.contains("template:") }.isEmpty)
        Support.press(asking.confirm)
        let asked = try await bench.asked(Self.verb("take-over"))
        #expect(asked.request.body == Data(#"{"from":"\#(Self.ada)"}"#.utf8) && bench.view.environment.page.templateAction?.busyWord == "Taking over")
        asked.answer(try Self.answer(seq: 9, status: 202) { $0["editing"] = Self.editing(Self.bob, "taking_over", since: Self.eleven, from: Self.ada) })
        await bench.until { bench.store.templateWrite == nil }
        #expect(try Self.template(bench).offer == .init(.takeOver, flying: true) && edit.session == nil)
        stream.write(try Self.frame(id: 10) { $0["editing"] = Self.editing(Self.bob, "stopped", since: Self.eleven) })
        await bench.until { edit.session != nil }
        #expect(try Self.session(bench) == TemplateSessionShows(
            since: "Editing since 11:00 · stopped", notice: .init(.info, "The template is not running.", line: "The changes in it are kept. Start it to go on editing."), starts: true
        ))
        #expect(edit.terminal == nil && !Self.requests(bench).contains(Self.ticket))
    }

    /// The edit changing hands while Take Over asks withdraws the question: it would name someone who no longer holds it.
    @Test func takeOverIsWithdrawnWhenTheEditChangesHands() async throws {
        let (bench, _, stream) = try await Self.opened { $0["editing"] = Self.editing(Self.ada) }
        try Self.press(bench, "Take over")
        #expect(bench.view.environment.edit.takeOverSheet != nil)
        stream.write(try Self.frame(id: 6))
        await bench.until { bench.view.environment.edit.takeOverSheet == nil }
        #expect(try Self.template(bench).offer == .init(.edit) && !Self.requests(bench).contains(Self.verb("take-over")))
    }
}
