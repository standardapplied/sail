import Foundation
import SailAPI
import SailKitTestSupport
import Testing

private let channel = "00000000-0000-7000-8000-000000000038"
private let (grace, hedy, ada, bob) = ("grace", "hedy", "ada", "bob")
private let since = Date(timeIntervalSince1970: 1_800_000_000)

private func served(_ exchange: Exchange) -> SailClient {
    SailClient(transport: RecordedServer([exchange]), token: "tok")
}

/// The Environment a recorded `environment.changed` frame tells.
private func told(_ name: String) throws -> ChannelEnvironment {
    let data = try #require(try Goldens.object("wire/stream-environment-changed-\(name).json")["data"] as? [String: Any])
    return try SailJSON.decode(ChannelEnvironment.self, from: try JSONSerialization.data(withJSONObject: try #require(data["object"])), route: "GET /v1/stream")
}

private typealias Template = ChannelEnvironment.Template

/// A set-up channel's Environment with `template`, at a size unless `sized` says not, as one who builds and edits it or not reads it.
private func environment(_ template: Template?, builds: Bool, sized: Bool = true, setUp: Bool = true) -> ChannelEnvironment {
    ChannelEnvironment(
        channelID: channel, setUp: setUp, computer: sized ? .init(cpu: 4, memory: "8GB", disk: "50GB") : nil, template: template, tag: "t",
        may: .init(change: true, setUp: false, template: builds)
    )
}

private func editing(_ phase: EditPhase, by: String = grace, leftAt: Date? = nil, from: String? = nil) -> Template.Editing {
    .init(by: by, since: since, phase: .known(phase), leftAt: leftAt, from: from)
}

private func ready(stale: Bool = false, editing: Template.Editing? = nil, failed: Template.Failed? = nil, build: Template.Build? = nil) -> Template {
    Template(state: .known(.ready), version: "v5", stale: stale, savedBy: grace, savedAt: since, note: "Added the toolchain.", editing: editing, failed: failed, build: build)
}

private func build(reason: String? = nil) -> Template.Build {
    .init(by: grace, startedAt: since, step: 11, steps: 18, stepNames: [], endedAt: reason == nil ? nil : since, reason: reason)
}

/// What `offers` offers, by name, in the order the card and the edit bar draw them.
private func said(_ offers: TemplateOffers) -> String {
    [
        ("Build", offers.build), ("Edit", offers.edit), ("Continue", offers.continueEditing), ("Terminal", offers.terminal), ("Save", offers.save),
        ("Discard", offers.discard), ("TakeOver", offers.takeOver),
    ].filter(\.1).map(\.0).joined(separator: " ")
}

private let theirs = "Continue Terminal Save Discard"

/// Every state of the template card and the edit session (V5-ENVIRONMENT-SCREEN.md), with what an admin who is not its editor is
/// offered and what its editor, Grace, is: another admin is offered what the first is, and a member who does not build and edit
/// nothing, in every one.
private let states: [(name: String, template: Template?, sized: Bool, admin: String, editor: String)] = [
    ("ready", ready(), true, "Edit", "Edit"),
    ("stale", ready(stale: true), true, "Build Edit", "Build Edit"),
    ("missing", Template(state: .known(.missing)), true, "Build", "Build"),
    ("missing with no size", Template(state: .known(.missing)), false, "", ""),
    ("building a first version", Template(state: .known(.building), build: build()), true, "", ""),
    ("building over a version", Template(state: .known(.building), version: "v5", stale: true, build: build()), true, "", ""),
    ("built", ready(build: build()), true, "Edit", "Edit"),
    ("build failed with no version", Template(state: .known(.failed), build: build(reason: "The clone failed.")), true, "Build", "Build"),
    ("build failed with a stale version", ready(stale: true, build: build(reason: "The clone failed.")), true, "Build Edit", "Build Edit"),
    ("build failed with a version as built", ready(build: build(reason: "The clone failed.")), true, "Edit", "Edit"),
    ("opening", ready(editing: editing(.opening)), true, "", ""),
    ("editing", ready(editing: editing(.open)), true, "TakeOver", theirs),
    ("editing a stale version", ready(stale: true, editing: editing(.open)), true, "TakeOver", theirs),
    ("left alone", ready(editing: editing(.stopped, leftAt: since)), true, "TakeOver", theirs),
    ("stopped by something else", ready(editing: editing(.stopped)), true, "TakeOver", theirs),
    ("saving", ready(editing: editing(.saving)), true, "", ""),
    ("discarding", ready(editing: editing(.discarding)), true, "", ""),
    ("taken over by Grace", ready(editing: editing(.takingOver, from: hedy)), true, "", ""),
    ("save failed", ready(editing: editing(.open), failed: .init(verb: .known(.save), by: grace, at: since)), true, "TakeOver", theirs),
    ("edit failed", ready(failed: .init(verb: .known(.edit), by: grace, at: since)), true, "Edit", "Edit"),
    ("a phase this app does not know", ready(editing: .init(by: grace, since: since, phase: .unknown("frozen"))), true, "", ""),
    ("unavailable", Template(state: .known(.unavailable)), true, "", ""),
    ("unavailable with an edit open", Template(state: .known(.unavailable), version: "v5", editing: editing(.open)), true, "", ""),
    ("a state this app does not know", Template(state: .unknown("frozen"), version: "v5", stale: true), true, "", ""),
    ("not read yet", nil, true, "", ""),
]

/// A channel's template from the channel (WIRE.md section 4l): its edit, its failed verb and its build's groups as the server
/// tells them, a word this app does not know kept as it came; what each person is offered of it, decided once from the
/// Environment alone as the server would take it; a thread's computer beside its version; and a save's note.
@Suite struct EnvironmentTemplateTests {
    @Test func anEditIsReadWithItsEditorItsPhaseAndWhomATakeOverTakesItFrom() throws {
        let open = try #require(try told("editing").template?.editing)
        #expect(open.phase == .known(.open) && open.rests && open.from == nil && open.leftAt == nil)
        #expect(try told("saving").template?.editing?.phase == .known(.saving))
        let taken = try #require(try told("taken-over").template?.editing)
        #expect(taken.phase == .known(.takingOver) && !taken.rests && taken.from == open.by && taken.by != open.by)
    }

    @Test func aFailedVerbIsToldWithoutWhyAndReadWithIt() async throws {
        let event = try #require(try told("save-failed").template)
        let failed = try #require(event.failed)
        #expect(failed.verb == .known(.save) && failed.by == event.editing?.by && failed.reason == nil && failed.remedy == nil && event.editing?.phase == .known(.open))
        let read = try Exchange("environment", in: "wire").altered(
            at: ["template", "failed"],
            to: ["verb": "take_over", "by": "sail", "at": "2026-11-11T09:00:00.656Z", "reason": "The template did not stop.", "remedy": [["text": "Ask again."]]]
        )
        let mine = try await served(read).send(.environment(channel: channel)).template?.failed
        #expect(mine == .init(
            verb: .known(.takeOver), by: "sail", at: try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-11T09:00:00.656Z"),
            reason: "The template did not stop.",
            remedy: [.words("Ask again.")]
        ))
    }

    /// The seven groups, each with the step it begins at, in an answer and in an event alike; a build asked is at step 0.
    @Test func aBuildIsReadWithItsGroupsByTheirFirstStep() async throws {
        let groups: [Template.Build.Group] = zip(BuildGroupName.allCases, [1, 5, 10, 11, 13, 15, 17]).map { .init(name: .known($0), firstStep: $1) }
        #expect(try told("building").template?.build?.groups == groups)
        let asked = try await served(try Exchange("environment-template-build", in: "wire")).send(try .template(.build, channel: channel))
        #expect(asked.template?.state == .known(.building) && asked.template?.build?.step == 0 && asked.template?.build?.groups == groups && asked.may?.template == true)
    }

    @Test func aWordOfTheTemplateThisAppDoesNotKnowIsKeptAsItCame() async throws {
        let grown = try Exchange("environment-template-take-over", in: "wire").altered(at: ["template", "editing", "phase"], to: "handing_over")
            .altered(at: ["template", "editing", "left_at"], to: "2026-11-11T09:00:00.656Z")
            .altered(at: ["template", "failed"], to: ["verb": "rename", "by": "sail", "at": "2026-11-11T09:00:00.656Z"])
            .altered(at: ["template", "build"], to: [
                "by": "sail", "started_at": "2026-11-11T09:00:00.656Z", "step": 1, "steps": 2, "step_names": ["a", "b"],
                "groups": [["name": "images_pulled", "first_step": 1]],
            ])
        let read = try #require(try await served(grown).send(try .template(.takeOver(from: "x"), channel: channel)).template)
        #expect(read.editing?.phase == .unknown("handing_over") && read.editing?.rests == false && read.editing?.leftAt != nil)
        #expect(read.failed?.verb == .unknown("rename") && read.build?.groups == [.init(name: .unknown("images_pulled"), firstStep: 1)])
    }

    /// The ticket to a template's terminal is shaped as a thread's, in the template's own place, which no workspace is named.
    @Test func theTemplatesTerminalTicketIsShapedAsAThreads() async throws {
        let ticket = try await served(try Exchange("environment-template-terminal-ticket", in: "wire")).send(try .templateTerminalTicket(channel: channel))
        #expect(ticket.place.workspace == "-tmpl" && ticket.start == .open && ticket.terminal.ticket == ticket.ticket)
        let body = { (endpoint: Endpoint<ThreadTerminalTicket>) in String(decoding: endpoint.request.body ?? Data(), as: UTF8.self) }
        #expect(body(try .templateTerminalTicket(channel: channel, session: "tmpl-shell")) == #"{"session":"tmpl-shell"}"#)
        #expect(body(try .templateTerminalTicket(channel: channel, open: true)) == #"{"open":true}"#)
    }

    @Test(arguments: states.indices)
    func eachPersonIsOfferedWhatTheServerWouldTake(_ index: Int) {
        let state = states[index]
        let (admins, members) = (environment(state.template, builds: true, sized: state.sized), environment(state.template, builds: false, sized: state.sized))
        #expect(said(admins.templateOffers(me: hedy)) == state.admin, "\(state.name): an admin")
        #expect(said(admins.templateOffers(me: ada)) == state.admin, "\(state.name): another admin")
        #expect(said(admins.templateOffers(me: grace)) == state.editor, "\(state.name): Grace, its editor when it has one")
        #expect(members.templateOffers(me: bob) == .none && members.templateOffers(me: grace) == .none, "\(state.name): a member, and an editor who no longer builds")
    }

    /// Nothing is offered of a channel not set up, nor by an Environment an event told to one who never read what they may do.
    @Test func nothingIsOfferedWithoutASetUpChannelAndWhatTheReaderMayDo() throws {
        #expect(environment(ready(stale: true), builds: true, setUp: false).templateOffers(me: grace) == .none)
        let event = try told("editing"), editor = try #require(event.template?.editing?.by)
        #expect(event.may == nil && event.templateOffers(me: editor) == .none)
    }

    /// An event never says why a verb failed: the reason and remedy read before are kept while it tells the same failure, by its
    /// verb, who asked and when, and go when it tells another or none.
    @Test func anEventKeepsWhyTheFailureItTellsFailedAndNoOthers() {
        let failure = Template.Failed(verb: .known(.save), by: grace, at: since), why = Template.Failed(verb: .known(.save), by: grace, at: since, reason: "No room.", remedy: [.words("Free some.")])
        let held = environment(ready(editing: editing(.open), failed: why), builds: true)
        let event = { (failed: Template.Failed?) in ChannelEnvironment(channelID: channel, setUp: true, template: ready(failed: failed), tag: "later").keeping(held).template?.failed }
        #expect(event(failure) == why)
        #expect(event(.init(verb: .known(.discard), by: grace, at: since)) == .init(verb: .known(.discard), by: grace, at: since))
        #expect(event(.init(verb: .known(.save), by: hedy, at: since)) == .init(verb: .known(.save), by: hedy, at: since))
        #expect(event(.init(verb: .known(.save), by: grace, at: since + 1)) == .init(verb: .known(.save), by: grace, at: since + 1))
        #expect(event(nil) == nil && failure.isSame(as: why) && !failure.isSame(as: nil))
    }

    /// Rule 16: a thread's computer keeps the version it was made from, said beside the one new threads start from.
    @Test func aThreadsComputerIsOnTheCurrentVersionOrBehindIt() {
        let computer = { (version: String?) in ChannelThread.Computer(kind: .known(.workspace), state: .known(.running), templateVersion: version) }
        let held = environment(ready(), builds: false)
        #expect(computer("v5").standing(in: held) == .current("v5"))
        #expect(computer("v4").standing(in: held) == .behind(own: "v4", current: "v5"))
        #expect(computer(nil).standing(in: held) == nil && computer("v4").standing(in: nil) == nil)
        #expect(computer("v4").standing(in: environment(Template(state: .known(.missing)), builds: false)) == nil && computer("v4").standing(in: environment(nil, builds: false)) == nil)
    }

    /// Rule 16 from the thread alone: its computer says the version new threads start from (`template_current`), so a thread
    /// that holds no Environment says "v4 · v5 is current" all the same.
    @Test func aThreadsComputerSaysItsStandingWithNoEnvironment() {
        let computer = { (own: String?, current: String?) in
            ChannelThread.Computer(kind: .known(.workspace), state: .known(.running), templateVersion: own, templateCurrent: current)
        }
        #expect(computer("v5", "v5").standing == .current("v5"))
        #expect(computer("v4", "v5").standing == .behind(own: "v4", current: "v5"))
        #expect(computer(nil, "v5").standing == nil && computer("v4", nil).standing == nil)
    }

    /// A note as the server takes one: cut of the space around it, 1 to 200 characters as it counts them, no control character, at
    /// least one letter or digit.
    @Test func aNoteIsJudgedAsTheServerJudgesIt() {
        let judged = { (note: String) in TemplateNote.problem(of: note) }
        #expect(judged("Added the linters.") == nil && judged("  v2  ") == nil && judged("é") == nil && judged("٣") == nil)
        #expect(judged("") == .empty && judged("   ") == .empty && judged("\u{2003}") == .empty)
        #expect(judged("a\tb") == .control && judged("a\nb") == .control && judged("\u{85}") == .control)
        #expect(judged(String(repeating: "a", count: 200)) == nil && judged(String(repeating: "a", count: 201)) == .tooLong)
        #expect(judged(" " + String(repeating: "a", count: 200) + " ") == nil, "the space around it is not counted")
        #expect(judged(String(repeating: "😀", count: 100) + "a") == .tooLong, "counted as the server counts, two for a character past the first plane")
        #expect(judged("\u{A0}" + String(repeating: "a", count: 200)) == .tooLong, "a space that does not break is not cut")
        #expect(judged("— · —") == .noLetterOrDigit && judged("\u{A0}") == .noLetterOrDigit)
    }
}
