import Foundation
import SailAPI
import SailKitTestSupport
import SailTerminalWire
@testable import SailWorkbench
import Testing

/// The New Session panel's model, read from the agents route's goldens: it lists exactly what the
/// route offers, in order, then the Shell; the first mode is the harness's own default, the first
/// way in its own sign-in, and the last choice of each is remembered per harness; Start sends
/// exactly the chosen harness and mode, `inside` for the sign-in and not for the key, and names the
/// choice; the sign-in's help says whether the workspace holds it; what stops a start is the
/// server's sentence, never a command; every word of a sign-in is the server's; a mode warns by the
/// server's `risky` alone; and past seven rows typing narrows them.
@Suite(.timeLimit(.minutes(1))) struct NewSessionTests {
    static func agents(_ name: String) throws -> WorkspaceAgents {
        try agents(try Exchange(name))
    }

    static func agents(_ exchange: Exchange) throws -> WorkspaceAgents {
        try Endpoint.agents(workspace: "any", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: exchange.body))
    }

    /// Dock's agents with Codex and Antigravity opening only as a terminal: harnesses with no chat form.
    static func dockWithATerminalOnlyHarness() throws -> WorkspaceAgents {
        try agents(try Exchange("workspace-agents-dock").terminalOnly("codex").terminalOnly("antigravity"))
    }

    @Test func itListsExactlyWhatTheRouteOffersInItsOrderThenTheShell() throws {
        let agents = try Self.agents("workspace-agents")
        let panel = NewSession(agents, memory: ModeMemory())
        #expect(panel.choices == agents.offered.map { .harness($0.harness) } + [.shell])
        #expect(panel.chosen == .harness(agents.offered[0].harness))
        #expect(panel.refusal == nil)
    }

    @Test func theFirstModeIsTheHarnessesOwnDefaultThenTheLastChoiceIsRememberedPerHarness() throws {
        let agents = try Self.agents("workspace-agents")
        let claude = agents.offered[0]
        var panel = NewSession(agents, memory: ModeMemory())
        #expect(panel.mode(of: claude.harness) == claude.modeDefault)
        let other = try #require(claude.modes.last?.mode)
        panel.choose(mode: other)
        let made = panel.start()
        let started = try #require(made)
        #expect(started == AgentStart(harness: claude.harness, display: claude.display, mode: other, inside: true))
        let again = NewSession(agents, memory: panel.memory)
        #expect(again.mode(of: claude.harness) == other)
        #expect(again.memory.last == started)
    }

    @Test func aModeTheHarnessDoesNotOfferIsNeitherChosenNorRemembered() throws {
        let agents = try Self.agents("workspace-agents")
        let claude = agents.offered[0]
        var panel = NewSession(agents, memory: ModeMemory(modes: [claude.harness: "never-offered"]))
        #expect(panel.mode(of: claude.harness) == claude.modeDefault)
        panel.choose(mode: "never-offered")
        #expect(panel.mode(of: claude.harness) == claude.modeDefault)
    }

    /// A chat's sign-in sheet runs the harness's own sign-in: in no mode, handed nothing, its
    /// command the host's; and it is never kept with a start, so nothing restores it as a harness.
    @Test func aSignInStartRunsTheHarnessesOwnSignInAndIsNeverKept() throws {
        let start = AgentStart.signIn("claude-code", display: "Claude Code")
        let create = Place.workspace(project: "harbor", name: "dock").sessionCreate(session: "app-1", size: TerminalSize(columns: 80, rows: 12), agent: start)
        #expect(create.agent == .signIn("claude-code") && create.command.isEmpty)
        #expect(start.signIn && start.display == "Claude Code")
        let kept = try JSONDecoder().decode(AgentStart.self, from: JSONEncoder().encode(start))
        #expect(!kept.signIn && kept.wire == SessionAgent(harness: "claude-code", mode: "", inside: true))
        let pane = Pane.signIn(start, in: .workspace(project: "harbor", name: "dock"))
        #expect(pane.agent == start && pane.form == .terminal && pane.session.hasPrefix(Place.runnerSessions))
        #expect(NewSessionWords.starting(start, in: "harbor · dock") == "Starting Claude Code's sign-in in harbor · dock")
    }

    @Test func startSendsExactlyTheChosenHarnessAndModeAndNoCommand() throws {
        let agents = try Self.agents("workspace-agents")
        var panel = NewSession(agents, memory: ModeMemory())
        let made = panel.start()
        let start = try #require(made)
        let create = Place.workspace(project: "harbor", name: "berth").sessionCreate(session: "app-1", size: TerminalSize(columns: 80, rows: 24), agent: start)
        #expect(create.command.isEmpty && create.workspace == "berth" && create.project == "harbor")
        #expect(create.agent == SessionAgent(harness: start.harness, mode: start.mode, inside: true))
        #expect(Place.workspace(project: "harbor", name: "berth").sessionCreate(session: "app-2", size: TerminalSize(columns: 80, rows: 24)).agent.isNone)
    }

    @Test func aHarnessNotInstalledIsSaidInPlaceAndStartsNothing() throws {
        let agents = try Self.agents("workspace-agents")
        let codex = agents.offered[1]
        var panel = NewSession(agents, memory: ModeMemory())
        panel.choose(.harness(codex.harness))
        guard case let .refused(refusal) = panel.readiness else { Issue.record("not refused: \(panel.readiness)"); return }
        #expect(refusal.message.hasPrefix("Codex CLI is not installed in harbor's workspaces"))
        #expect(NewSessionWords.line(codex, way: .signIn) == "Not installed in harbor" && NewSessionWords.line(codex, way: .key) == "Not installed in harbor")
        #expect(NewSessionWords.remedy(refusal) == "An admin adds codex to harbor's agent install list and builds its template again.")
        #expect(NewSessionWords.primary(panel.readiness) == nil, "a harness that does not start offers a Start")
        let made = panel.start()
        #expect(made == nil && panel.memory == ModeMemory())
    }

    /// With a key stored and nothing chosen, the harness's own sign-in is chosen: the row says it,
    /// as Sign in does, the help says the agent will ask where the workspace does not
    /// hold the sign-in, Start names the harness, and the start is `inside`.
    @Test func withNothingChosenTheSignInIsChosenEvenWithAKeyStored() throws {
        let agents = try Self.agents("workspace-agents-dock")
        let claude = agents.offered[0]
        var panel = NewSession(agents, memory: ModeMemory())
        #expect(claude.login?.name == "default" && panel.way(of: claude.harness) == .signIn)
        #expect(NewSessionWords.line(claude, way: .signIn) == "Your Claude account", "the row says other than Sign in")
        #expect(NewSessionWords.signInHelp(claude, way: .signIn) == "Sign in with Claude when it starts.")
        #expect(NewSessionWords.primary(panel.readiness) == "Start Claude Code")
        let made = panel.start()
        #expect(made?.wire == SessionAgent(harness: claude.harness, mode: claude.modeDefault, inside: true))
        #expect(panel.memory.ways == [claude.harness: .signIn])
    }

    /// The key chosen: the row says it, nothing is said under Sign in (its menu holds the sign-in),
    /// Start names the harness, the start
    /// passes the key (`inside` false), and the choice is remembered for that harness alone.
    @Test func theKeyChosenStartsWithItAndIsRememberedPerHarness() throws {
        let agents = try Self.agents("workspace-agents-dock")
        let claude = agents.offered[0], codex = agents.offered[1]
        var panel = NewSession(agents, memory: ModeMemory())
        panel.choose(way: .key)
        #expect(panel.way(of: claude.harness) == .key && NewSessionWords.line(claude, way: .key) == "API key “default”")
        #expect(NewSessionWords.signInHelp(claude, way: .key) == nil && NewSessionWords.signInHelp(codex, way: .key) == nil, "the menu's other item is said again under it")
        #expect(NewSessionWords.signInHelp(claude, way: .key, form: .chat) == nil, "a chat on the key was told it signs in")
        #expect(NewSessionWords.primary(panel.readiness) == "Start Claude Code")
        let made = panel.start()
        #expect(made?.wire == SessionAgent(harness: claude.harness, mode: claude.modeDefault, inside: false))
        let again = NewSession(agents, memory: panel.memory)
        #expect(again.way(of: claude.harness) == .key && again.way(of: codex.harness) == .signIn)
    }

    /// The panel opens on the quick answer, which says nothing of the workspace's sign-ins, so the
    /// help says the sign-in's own sentence; the answer with them, landing after, says what the
    /// workspace holds, every choice the person made meanwhile kept.
    @Test func theSignInsReadAfterTheQuickAnswerKeepEveryChoice() throws {
        var quick = NewSession(try Self.agents("workspace-agents-dock-quick"), memory: ModeMemory())
        #expect(quick.agents.offered.allSatisfy { $0.signIn?.signedIn == nil }, "the quick answer said a sign-in")
        quick.choose(.harness("codex"))
        let codex = try #require(quick.offer("codex"))
        #expect(NewSessionWords.signInHelp(codex, way: .signIn) == "Choose “Sign in with Device Code” when it starts.")
        let read = quick.reading(try Self.agents("workspace-agents-dock"))
        #expect(read.chosen == .harness("codex") && read.memory == quick.memory)
        #expect(NewSessionWords.signInHelp(try #require(read.offer("codex")), way: .signIn) == "Already signed in.")
    }

    /// The answer with the sign-ins, should it no longer offer the harness chosen on the quick one,
    /// leaves the first row chosen, never a row that is gone.
    @Test func aHarnessGoneByTheSignInsReadIsNoLongerChosen() throws {
        var quick = NewSession(try Self.agents("workspace-agents-dock-quick"), memory: ModeMemory())
        quick.choose(.harness("codex"))
        #expect(quick.chosen == .harness("codex"))
        var body = try #require(JSONSerialization.jsonObject(with: try Exchange("workspace-agents-dock").body) as? [String: Any])
        body["offered"] = (body["offered"] as? [[String: Any]])?.filter { $0["harness"] as? String != "codex" }
        let full = try Endpoint.agents(workspace: "any", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: try JSONSerialization.data(withJSONObject: body)))
        let read = quick.reading(full)
        #expect(read.choices == [.harness("claude-code"), .harness("antigravity"), .shell] && read.chosen == .harness("claude-code"))
    }

    /// The sign-in chosen, its help says the workspace holds it already where it does; the
    /// sign-in's own sentence, that the agent will ask, where it does not or is not known to (a
    /// stopped workspace, not read). Start names the harness either way.
    @Test func theSignInsHelpSaysWhetherTheWorkspaceHoldsIt() throws {
        let held = NewSession(try Self.agents("workspace-agents-dock-signed-in"), memory: ModeMemory())
        let claude = held.agents.offered[0]
        #expect(held.way(of: "claude-code") == .signIn && NewSessionWords.signInHelp(claude, way: .signIn) == "Already signed in.")
        #expect(NewSessionWords.primary(held.readiness) == "Start Claude Code")
        let stopped = try Self.agents("workspace-agents-stopped-no-login")
        #expect(stopped.offered[0].signIn?.signedIn == nil)
        #expect(NewSessionWords.signInHelp(stopped.offered[0], way: .signIn) == "Sign in with Claude when it starts.")
        #expect(NewSessionWords.signInHelp(stopped.offered[1], way: .signIn) == nil, "a harness with no sign-in of its own says one")
    }

    /// With no key stored the key cannot be chosen, nor a remembered key taken: the sign-in starts.
    @Test func withNoKeyTheSignInIsTheWayIn() throws {
        let agents = try Self.agents("workspace-agents-dock-no-login")
        let claude = agents.offered[0]
        var remembered = ModeMemory()
        remembered.choose(.key, for: claude.harness)
        var panel = NewSession(agents, memory: remembered)
        #expect(claude.login == nil && panel.way(of: claude.harness) == .signIn && NewSessionWords.key(claude) == nil)
        panel.choose(way: .key)
        #expect(panel.way(of: claude.harness) == .signIn)
        #expect(claude.declaration.storable?.kind == "api-key" && claude.declaration.storable?.said == "Create an API key in the Claude Console.", "Store a Key offers the API key and says how to make it")
        #expect(claude.kinds.map(\.said) == ["Create an API key in the Claude Console."], "its one kind is a key whose how is words alone")
        let made = panel.start()
        #expect(made?.wire == SessionAgent(harness: claude.harness, mode: claude.modeDefault, inside: true))
    }

    /// Storing a key chooses it: the person's starts take it for that harness without a start.
    @Test func storingAKeyChoosesIt() throws {
        let agents = try Self.agents("workspace-agents-dock")
        var memory = ModeMemory()
        memory.choose(.key, for: "claude-code")
        let panel = NewSession(agents, memory: memory)
        #expect(panel.way(of: "claude-code") == .key && memory.last == nil)
        #expect(NewSessionWords.ready(agents.offered[0]) == "Claude Code ready, API key default.")
    }

    /// The sign-in's name and sentence are the server's alone: a harness the app has never heard of
    /// is drawn from its declaration, and changed words are said as they are.
    @Test func everyWordOfASignInIsTheServers() throws {
        let made = try Exchange("workspace-agents-dock")
            .altered(at: ["offered", 0, "harness"], to: "made-up")
            .altered(at: ["offered", 0, "display"], to: "Made Up")
            .altered(at: ["offered", 0, "sign_in", "name"], to: "GitHub account")
            .altered(at: ["offered", 0, "sign_in", "how"], to: [["text": "Made Up asks you once"]])
            .altered(at: ["offered", 0, "sign_in", "more"], to: [["text": "Turn it on first"]])
            .altered(at: ["offered", 0, "kinds", 0, "label"], to: "Made-up token")
        let agents = try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: made.body))
        let offer = agents.offered[0]
        var panel = NewSession(agents, memory: ModeMemory())
        #expect(NewSessionWords.line(offer, way: .key) == "Made-up token “default”" && offer.signIn?.said == "Made Up asks you once.")
        #expect(NewSessionWords.line(offer, way: .signIn) == "GitHub account" && NewSessionWords.way(offer, .signIn) == "GitHub account")
        #expect(NewSessionWords.signInHelp(offer, way: .signIn) == "Made Up asks you once.")
        #expect(NewSessionWords.signInHelp(offer, way: .key) == nil && NewSessionWords.signInLines(offer, way: .signIn).last == "Turn it on first.")
        #expect(NewSessionWords.primary(panel.readiness) == "Start Made Up" && NewSessionWords.monogram(offer.display) == "Ma")
        #expect(panel.start()?.wire == SessionAgent(harness: "made-up", mode: offer.modeDefault, inside: true))
    }

    @Test func aStoppedWorkspaceIsAFactNotARefusal() throws {
        let agents = try Self.agents("workspace-agents-stopped-no-login")
        #expect(!agents.running && agents.refusal == nil)
        #expect(NewSessionWords.stopped("quay") == "quay is stopped. Starting a session starts it.")
    }

    @Test func anotherPersonsWorkspaceListsNothingAndSaysWhyWithItsWords() throws {
        let agents = try Self.agents("workspace-agents-not-yours")
        var panel = NewSession(agents, memory: ModeMemory())
        #expect(panel.choices == [.shell] && panel.chosen == .shell)
        let refusal = try #require(panel.refusal)
        #expect(refusal.message == "dock is uday's workspace, so an agent starts in it only as uday, with uday's login.")
        #expect(NewSessionWords.remedy(refusal) == "Open a shell in it, or start the agent in a workspace of your own.")
        let made = panel.start()
        #expect(made == nil)
    }

    @Test func aGoneOwnersRemedyNamesACommandSoNoneOfItIsShown() throws {
        let refusal = try #require(try Self.agents("workspace-agents-owner-gone").refusal)
        #expect(NewSessionWords.remedy(refusal) == nil)
    }

    /// A harness with a key is heard ready with its kind's label and name, as its row says them; one
    /// with none is not.
    @Test func aHarnessWithAKeyIsHeardReady() throws {
        let dock = try Self.agents("workspace-agents-dock"), noLogin = try Self.agents("workspace-agents-dock-no-login")
        #expect(NewSessionWords.ready(dock.offered[0]) == "Claude Code ready, API key default.")
        #expect(NewSessionWords.line(dock.offered[0], way: .key) == "API key “default”")
        #expect(NewSessionWords.ready(noLogin.offered[0]) == nil)
    }

    @Test func theHarnessUsedLastIsChosenFirstWhileItIsOffered() throws {
        let agents = try Self.agents("workspace-agents")
        let codex = agents.offered[1]
        let remembered = ModeMemory(modes: [:], last: AgentStart(harness: codex.harness, display: codex.display, mode: codex.modeDefault))
        #expect(NewSession(agents, memory: remembered).chosen == .harness(codex.harness))
        let gone = ModeMemory(modes: [:], last: AgentStart(harness: "not-offered", display: "Gone", mode: "x"))
        #expect(NewSession(agents, memory: gone).chosen == .harness(agents.offered[0].harness))
        #expect(NewSessionWords.quickStart(codex.display) == "New Codex CLI Session")
    }

    /// The row's quick item starts the last start's harness again at once, in its remembered mode
    /// and way in, while the route still offers both: on the key where the key was chosen and is
    /// still stored, on the sign-in where it was chosen; otherwise the panel opens at that harness.
    @Test func theQuickItemStartsAgainInTheRememberedWayWhileTheHarnessStillStarts() throws {
        let stored = try Self.agents("workspace-agents-dock"), noLogin = try Self.agents("workspace-agents-dock-no-login"), notInstalled = try Self.agents("workspace-agents-dock-not-installed")
        let plan = AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan"), inside = AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan", inside: true)
        func memory(_ last: AgentStart) -> ModeMemory {
            var memory = ModeMemory()
            memory.remember(last)
            return memory
        }
        var onTheKey = NewSession(stored, memory: memory(plan))
        #expect(onTheKey.startsAgain && onTheKey.start() == plan, "the key's last start does not start again on the key")
        var insideAgain = NewSession(stored, memory: memory(inside))
        #expect(insideAgain.startsAgain && insideAgain.start() == inside, "a start that signed in does not start again signing in")
        #expect(!NewSession(noLogin, memory: memory(plan)).startsAgain, "the key chosen and gone, the harness starts another way unasked")
        let ghost = AgentStart(harness: "claude-code", display: "Claude Code", mode: "ghost")
        let stale = NewSession(stored, memory: memory(ghost))
        #expect(!stale.startsAgain && stale.chosen == .harness("claude-code"), "a mode no longer offered starts")
        let codex = AgentStart(harness: "codex", display: "Codex CLI", mode: "full-access")
        let missing = NewSession(notInstalled, memory: memory(codex))
        #expect(!missing.startsAgain && missing.chosen == .harness("codex"), "a harness not installed starts, or the panel is not at it")
        let gone = AgentStart(harness: "gone", display: "Gone", mode: "x")
        #expect(!NewSession(stored, memory: memory(gone)).startsAgain, "a harness not offered starts")
        #expect(!NewSession(try Self.agents("workspace-agents-not-yours"), memory: memory(plan)).startsAgain, "someone else's workspace starts")
    }

    /// The last start is remembered whole, its way in included.
    @Test func theLastStartIsRememberedWhole() {
        var memory = ModeMemory()
        let inside = AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan", inside: true)
        memory.remember(inside)
        #expect(memory.last == inside && memory.modes == ["claude-code": "plan"] && memory.ways == ["claude-code": .signIn])
    }

    @Test func upAndDownMoveThroughTheRowsAndStopAtEitherEnd() throws {
        var panel = NewSession(try Self.agents("workspace-agents"), memory: ModeMemory())
        panel.move(by: -1)
        #expect(panel.chosen == panel.choices[0])
        panel.move(by: 1)
        panel.move(by: 1)
        panel.move(by: 1)
        #expect(panel.chosen == .shell)
        #expect(panel.readiness == .shell && NewSessionWords.primary(panel.readiness) == "Open Shell")
    }

    /// The foot names a key only while it does what it says for what holds the panel's keys: ↑↓
    /// while the rows do, ⌘M while a mode menu shows and the panel holds them, nothing while it does not.
    @Test func theFootNamesTheKeysOfWhatHoldsThem() {
        #expect(NewSessionWords.hint(.rows, modes: true) == "↑↓ choose · ⌘M mode")
        #expect(NewSessionWords.hint(.rows, modes: false) == "↑↓ choose")
        #expect(NewSessionWords.hint(.signIn, modes: true) == "⌘M mode", "↑↓ named while they open Sign in's menu")
        #expect(NewSessionWords.hint(.signIn, modes: false) == "")
        #expect(NewSessionWords.hint(.none, modes: true) == "", "keys named while nothing of the panel holds them")
    }

    /// While typing narrows the rows the foot says what was typed and, while the rows hold the keys
    /// and so ⌫ widens them, how to widen them; nothing typed, nothing said of it.
    @Test func theFootSaysWhatWasTypedAndHowToWiden() {
        #expect(NewSessionWords.hint(.rows, modes: true, typed: "op") == "“\u{2068}op\u{2069}” · ⌫ widen", "a key besides ⌫ named while something is typed")
        #expect(NewSessionWords.hint(.signIn, modes: true, typed: "op") == "“\u{2068}op\u{2069}”", "⌫ named while it widens nothing")
        #expect(NewSessionWords.hint(.none, modes: false, typed: "op") == "")
        #expect(NewSessionWords.hint(.rows, modes: true, typed: "") == NewSessionWords.hint(.rows, modes: true))
        #expect(NewSessionWords.hint(.rows, modes: false, typed: "שלום") == "“\u{2068}שלום\u{2069}” · ⌫ widen", "right-to-left letters typed are not isolated from the keys")
    }

    /// Where the foot is short, what was typed is cut at its end, then left out, and ⌫ is still
    /// named whole.
    @Test func theFootCutsWhatWasTypedNeverAKey() {
        let room = { (room: Int) in { (said: String) in said.unicodeScalars.filter { $0.properties.generalCategory != .format }.count <= room } }
        let said = { (width: Int) in NewSessionWords.hint(.rows, modes: true, typed: "gemini", fits: room(width)) }
        #expect(said(100) == "“\u{2068}gemini\u{2069}” · ⌫ widen")
        #expect(said(16) == "“\u{2068}gem…\u{2069}” · ⌫ widen")
        #expect(said(14) == "“\u{2068}g…\u{2069}” · ⌫ widen")
        #expect(said(13) == "⌫ widen", "⌫ was cut, or what was typed kept, where not one letter of it fits")
        #expect(said(3) == "⌫ widen")
        #expect(NewSessionWords.hint(.signIn, modes: false, typed: "op", fits: room(2)) == "")
    }

    /// With nothing typed, a key that does not fit the foot goes whole from the end, never cut.
    @Test func withNothingTypedAKeyThatDoesNotFitGoesWhole() {
        let room = { (room: Int) in { (said: String) in said.count <= room } }
        #expect(NewSessionWords.hint(.rows, modes: true, fits: room(100)) == "↑↓ choose · ⌘M mode")
        #expect(NewSessionWords.hint(.rows, modes: true, fits: room(18)) == "↑↓ choose", "⌘M mode kept where it does not fit")
        #expect(NewSessionWords.hint(.signIn, modes: true, fits: room(6)) == "", "⌘M mode kept where it does not fit")
        #expect(NewSessionWords.hint(.rows, modes: false, fits: room(8)) == "")
    }

    /// The Shell is a kind like any other: opened last, it is what the panel opens on; a harness
    /// started after it takes that back. The row's quick item, which names the last harness, opens
    /// at that harness all the same.
    @Test func theShellOpenedLastIsChosenFirst() throws {
        let agents = try Self.agents("workspace-agents-dock")
        var first = NewSession(agents, memory: ModeMemory())
        let started = first.start()
        let claude = try #require(started)
        var panel = NewSession(agents, memory: first.memory)
        panel.move(by: 3)
        let shell = panel.start()
        #expect(panel.readiness == .shell && shell == nil && panel.memory.shellLast && panel.memory.last == claude)
        let reopened = NewSession(agents, memory: panel.memory)
        #expect(reopened.chosen == .shell, "the Shell opened last is not chosen first")
        let quick = NewSession(agents, memory: panel.memory.atLastHarness)
        #expect(quick.chosen == .harness("claude-code") && quick.startsAgain, "the quick item does not start its harness again")
        var after = reopened
        after.choose(.harness("codex"))
        let codex = after.start()
        #expect(codex != nil && !after.memory.shellLast && NewSession(agents, memory: after.memory).chosen == .harness("codex"))
        #expect(NewSessionWords.openShell == "Open Shell" && NewSessionWords.primary(.shell) == NewSessionWords.openShell)
    }

    @Test func aStartTheHostRefusedIsSaidInItsSentenceAndNeverItsCommand() {
        let noLogin = HostRefusal(
            message: "No Codex CLI login stored for ana, so a Codex CLI session cannot start in dock.",
            remedy: [.words("Create an API key at platform.openai.com/api-keys, then "), .command(run: .known(.sail), verb: "agent login", args: ["codex"]), .words(".")],
            code: ErrorCode.loginNotStored.rawValue
        )
        #expect(NewSessionWords.refused(noLogin) == noLogin.message)
        let notInstalled = HostRefusal(message: "Codex CLI is not installed in harbor's workspaces.", remedy: [.words("An admin adds codex to harbor's agent install list.")])
        #expect(NewSessionWords.refused(notInstalled) == "Codex CLI is not installed in harbor's workspaces. An admin adds codex to harbor's agent install list.")
    }

    /// The chosen mode says its own words, a harness of one mode as one of many: nothing else.
    @Test func theChosenModeSaysItsOwnWords() throws {
        let agents = try Self.agents("workspace-agents-dock")
        let claude = agents.offered[0], codex = agents.offered[1]
        #expect(NewSessionWords.about(claude, mode: "plan") == "Edits nothing until you approve its plan.")
        #expect(codex.modes.count == 1 && NewSessionWords.about(codex, mode: codex.modeDefault) == "Runs everything without asking.")
    }

    /// What a person must do beyond Sign in's line is the server's `more`, a line of its own under
    /// it at once: said only on the harness's own sign-in where the workspace may not hold it,
    /// never on the key, and by no harness whose server says nothing.
    @Test func whatAPersonMustDoFirstIsSaidAtOnce() throws {
        let out = try Self.agents("workspace-agents-dock-signed-out"), held = try Self.agents("workspace-agents-dock-signed-in")
        let codex = out.offered[1], claude = out.offered[0]
        #expect(NewSessionWords.signInLines(codex, way: .signIn) == ["Choose “Sign in with Device Code” when it starts.", "First turn it on in ChatGPT's security settings."])
        #expect(NewSessionWords.signInLines(codex, way: .key).isEmpty, "said on the key")
        #expect(NewSessionWords.signInLines(claude, way: .signIn) == ["Sign in with Claude when it starts."], "said where the server says nothing")
        #expect(NewSessionWords.signInLines(held.offered[1], way: .signIn) == [NewSessionWords.signedIn], "said where the workspace holds the sign-in")
    }

    @Test func aRowOnItsKeyNamesTheKindsLabelAndTheKey() throws {
        let claude = try Self.agents("workspace-agents").offered[0]
        #expect(NewSessionWords.line(claude, way: .key) == "API key “work”")
    }

    /// A row says how its kind signs in as its Sign in is set, in Sign in's own words: the sign-in's
    /// name, the stored default key once that is chosen; with no key, the sign-in; the Shell that it
    /// is a terminal in the workspace.
    @Test func aRowSaysHowItsSignInIsSet() throws {
        let dock = try Self.agents("workspace-agents-dock"), noLogin = try Self.agents("workspace-agents-dock-no-login")
        #expect(NewSessionWords.line(dock.offered[0], way: .signIn) == "Your Claude account" && NewSessionWords.line(dock.offered[1], way: .signIn) == "Your ChatGPT account")
        #expect(NewSessionWords.line(dock.offered[0], way: .key) == "API key “default”" && NewSessionWords.line(dock.offered[1], way: .key) == "API key “work”")
        #expect(NewSessionWords.line(noLogin.offered[0], way: .key) == "Your Claude account")
        for offer in dock.offered + noLogin.offered where offer.refusal == nil {
            for way in [Way.signIn, .key] { #expect(NewSessionWords.line(offer, way: way) == NewSessionWords.way(offer, way), "\(offer.display)'s row is not what Sign in says") }
        }
        #expect(NewSessionWords.shell == "Shell" && NewSessionWords.shellLine("dock") == "A terminal in dock, no agent")
    }

    /// The primary names the choice in every state: the harness by its display name, the Shell
    /// opened, and nothing where the chosen harness does not start.
    @Test func thePrimaryNamesTheChoice() throws {
        var panel = NewSession(try Self.agents("workspace-agents-dock-signed-out"), memory: ModeMemory())
        #expect(NewSessionWords.primary(panel.readiness) == "Start Claude Code")
        panel.move(by: 1)
        #expect(NewSessionWords.primary(panel.readiness) == "Start Codex CLI")
        panel.move(by: 2)
        #expect(NewSessionWords.primary(panel.readiness) == "Open Shell")
    }

    /// A tile's monogram: the first two letters of the display name, the first upper case.
    @Test func aMonogramIsTheFirstTwoLettersOfTheName() {
        #expect(["Claude Code", "Codex CLI", "Pi", "OpenCode", "gemini", "OPENAI", "X", "  4o mini", ""].map(NewSessionWords.monogram) == ["Cl", "Co", "Pi", "Op", "Ge", "Op", "X", "4o", ""])
    }

    /// A mode warns by the server's flag alone: Claude Code's Bypass permissions while the server
    /// says it is risky and not once it says otherwise, and a made-up harness's risky mode under a
    /// name the app has never seen.
    @Test func aModeWarnsByTheServersFlagAlone() throws {
        let dock = try Exchange("workspace-agents-dock")
        var claude = NewSession(try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: dock.body)), memory: ModeMemory())
        #expect(!claude.risky)
        claude.choose(mode: "bypassPermissions")
        #expect(claude.risky)
        let calm = try dock.altered(at: ["offered", 0, "modes", 6, "risky"], to: false)
        var unflagged = NewSession(try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: calm.body)), memory: ModeMemory())
        unflagged.choose(mode: "bypassPermissions")
        #expect(!unflagged.risky, "a mode warned by its name")
        let tide = try dock.offering([Exchange.madeUpOffer("Tide", risky: true)])
        var made = NewSession(try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: tide.body)), memory: ModeMemory())
        made.choose(.harness("tide"))
        #expect(!made.risky)
        made.choose(mode: "reckless")
        #expect(made.risky)
        made.choose(.shell)
        #expect(!made.risky)
        #expect(NewSessionWords.modeWarning == "Mode, warning", "VoiceOver hears the mode's words twice")
    }

    /// Nine offers and the Shell are past seven rows: typing narrows them to those whose name
    /// starts with what was typed, whatever its case or accents, and chooses the first; what no row
    /// matches is not taken; erasing widens them again, back to the row chosen before typing. Seven
    /// rows are never narrowed.
    @Test func pastSevenRowsTypingNarrowsThemAndChoosesTheFirst() throws {
        let names = ["Pi", "OpenCode", "Gemini CLI", "Aider", "Écho", "Opal"]
        let eight = try Exchange("workspace-agents-dock").offering(names.map { Exchange.madeUpOffer($0) })
        var panel = NewSession(try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: eight.body)), memory: ModeMemory())
        #expect(panel.filters && panel.choices.count == 10)
        let o = panel.narrow(to: "o")
        #expect(o && panel.choices == [.harness("opencode"), .harness("opal")] && panel.chosen == .harness("opencode") && panel.filter == "o")
        let opa = panel.narrow(to: "OpA")
        #expect(opa && panel.choices == [.harness("opal")] && panel.chosen == .harness("opal"))
        let opaz = panel.narrow(to: "opaz")
        #expect(!opaz && panel.filter == "OpA" && panel.choices == [.harness("opal")], "what matches nothing was taken")
        let shell = panel.narrow(to: "s")
        #expect(shell && panel.choices == [.shell] && panel.readiness == .shell)
        let erased = panel.narrow(to: "")
        #expect(erased && panel.choices.count == 10 && panel.chosen == .harness("claude-code") && panel.filter.isEmpty)
        panel.move(by: 3)
        let echo = panel.narrow(to: "ec")
        #expect(echo && panel.choices == [.harness("écho")], "an unaccented letter did not match an accented name")
        let back = panel.narrow(to: "")
        #expect(back && panel.chosen == .harness("pi"), "erasing chose \(panel.chosen), not the row chosen before typing")
        let six = try Exchange("workspace-agents-dock").offering(names.prefix(3).map { Exchange.madeUpOffer($0) })
        var seven = NewSession(try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: six.body)), memory: ModeMemory())
        let typed = seven.narrow(to: "o")
        #expect(!seven.filters && !typed && seven.choices.count == 7 && seven.chosen == .harness("claude-code"), "seven rows were narrowed")
    }

    @Test func aListedAgentSessionIsTheStartItWasSoItsTabIsTitledByItsHarness() {
        let listed = RunnerAgent(harness: "codex", display: "Codex CLI", mode: "full-access", login: "inside")
        #expect(listed.start == AgentStart(harness: "codex", display: "Codex CLI", mode: "full-access", inside: true))
    }

    @Test func anAgentTabIsTitledByItsHarnessAndWorkspaceAndKeepsItAcrossALaunch() throws {
        var bench = Workbench()
        let start = AgentStart(harness: "claude-code", display: "Claude Code", mode: "default")
        bench.newTab(session: "app-a", place: .workspace(project: "harbor", name: "dock"), agent: start)
        bench.newTab(session: "app-b", place: .workspace(project: "harbor", name: "dock"))
        #expect(bench.tabs.map { bench.title(of: $0.id) } == ["Claude Code · dock", "harbor · dock"])
        let kept = try JSONDecoder().decode(Arrangement.self, from: try JSONEncoder().encode(bench.arrangement(runner: "uday", holding: [])))
        let back = Workbench.restore(kept, live: ["app-a", "app-b"], home: "/")
        #expect(back.tabs.map { back.title(of: $0.id) } == ["Claude Code · dock", "harbor · dock"])
        #expect(back.panes.values.first { $0.session == "app-a" }?.agent == start)
    }

    /// A Chat person is offered only what chats, in its chat modes, with no Shell; the key always
    /// where one is stored and the sign-in inside only where the harness chats so.
    @Test func aChatPersonIsOfferedOnlyWhatChatsInItsChatModesAndNoShell() throws {
        let agents = try Self.dockWithATerminalOnlyHarness()
        let claude = try #require(agents.offered.first)
        var panel = NewSession(agents, memory: ModeMemory(shellLast: true), preference: .chat)
        #expect(panel.choices == [.harness(claude.harness)] && panel.chosen == .harness(claude.harness))
        #expect(panel.modes(of: claude.harness).map(\.label) == ["Asks first", "Edits freely", "Plans first"])
        #expect(panel.forms(of: claude.harness) == [.chat] && panel.mode(of: claude.harness) == "default")
        panel.choose(mode: "bypassPermissions")
        #expect(panel.mode(of: claude.harness) == "default", "a mode the harness does not chat in was chosen")
        panel.choose(mode: "plan")
        #expect(panel.readiness == .start(AgentStart(harness: claude.harness, display: claude.display, mode: "plan", inside: true, form: .chat, chatModes: claude.chat?.modes)))
        panel.choose(way: .key)
        let made = panel.start()
        let started = try #require(made)
        #expect(started == AgentStart(harness: claude.harness, display: claude.display, mode: "plan", inside: false, form: .chat, chatModes: claude.chat?.modes))
        #expect(started.chat == ChatAgent(harness: claude.harness, mode: "plan", inside: false) && panel.memory.forms.isEmpty)
    }

    @Test func aChatThatDoesNotSignInInsideStartsOnTheKey() throws {
        let outside = try Exchange("workspace-agents-dock").altered(at: ["offered", 0, "chat", "inside"], to: false)
        let agents = try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, body: outside.body))
        var panel = NewSession(agents, memory: ModeMemory(ways: ["claude-code": .signIn]), preference: .chat)
        #expect(panel.way(of: "claude-code") == .key)
        panel.choose(way: .signIn)
        #expect(panel.way(of: "claude-code") == .key, "a chat signed in inside where the harness says it does not")
        let made = panel.start()
        #expect(made?.inside == false)
    }

    /// A chat on the harness's own sign-in is promised only what it gives: signed in, "Already
    /// signed in."; signed out where a chat can sign the person in, the server's line for a chat,
    /// never the terminal's; where none can (a runner with no terminal door says no `sign_in`), the
    /// sign-in is not offered to a chat at all, so it starts on the key, or with none is refused.
    @Test func aChatOnItsOwnSignInIsPromisedOnlyWhatItGives() throws {
        let out = try Self.agents("workspace-agents-dock-signed-out")
        let claude = try #require(out.offered.first)
        #expect(claude.chat?.signIn?.word == "/login" && claude.chat?.signIn?.how == [.words("You sign in when you send your first message.")])
        var panel = NewSession(out, memory: ModeMemory(ways: ["claude-code": .signIn]), preference: .chat)
        #expect(panel.way(of: "claude-code") == .signIn)
        #expect(NewSessionWords.signInHelp(claude, way: .signIn, form: .chat) == "You sign in when you send your first message.")
        #expect(NewSessionWords.signInHelp(claude, way: .signIn, form: .terminal) == "Sign in with Claude when it starts.")
        #expect(panel.start()?.inside == true)
        let held = try Self.agents("workspace-agents-dock-signed-in")
        #expect(NewSessionWords.signInHelp(held.offered[0], way: .signIn, form: .chat) == NewSessionWords.signedIn)

        let doorless = try Exchange("workspace-agents-dock-signed-out").altered(at: ["offered", 0, "chat", "sign_in"], to: nil)
        let unreached = try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, body: doorless.body))
        var keyed = NewSession(unreached, memory: ModeMemory(ways: ["claude-code": .signIn]), preference: .chat)
        #expect(keyed.way(of: "claude-code") == .key, "a chat promised a sign-in no sheet can give here")
        #expect(keyed.start()?.inside == false)
        let keyless = try Exchange("workspace-agents-dock-signed-out").altered(at: ["offered", 0, "chat", "sign_in"], to: nil)
            .altered(at: ["offered", 0, "login"], to: nil)
        let nothing = try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, body: keyless.body))
        let refused = NewSession(nothing, memory: ModeMemory(), preference: .chat)
        #expect(refused.readiness == .refused(Refusal(code: .known(.loginNotStored), message: "Create an API key in the Claude Console.")))
        let signedInDoorless = try Exchange("workspace-agents-dock-signed-in").altered(at: ["offered", 0, "chat", "sign_in"], to: nil)
            .altered(at: ["offered", 0, "login"], to: nil)
        let chats = try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, body: signedInDoorless.body))
        var signedIn = NewSession(chats, memory: ModeMemory(), preference: .chat)
        #expect(signedIn.start()?.inside == true, "a workspace signed in already needs no sheet")
    }

    /// A chat that signs in only with a key, where none is stored, has no Start: it is refused in
    /// the server's code, with the server's words for making the key.
    @Test func aChatWithNoWayInIsRefusedAndHasNoStart() throws {
        let keyless = try Exchange("workspace-agents-dock-no-login").altered(at: ["offered", 0, "chat", "inside"], to: false)
        let agents = try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, body: keyless.body))
        let claude = try #require(agents.offered.first)
        #expect(claude.login == nil && claude.chat?.inside == false)
        var panel = NewSession(agents, memory: ModeMemory(), preference: .chat)
        #expect(panel.chosen == .harness(claude.harness))
        #expect(panel.readiness == .refused(Refusal(code: .known(.loginNotStored), message: "Create an API key in the Claude Console.")))
        #expect(NewSessionWords.primary(panel.readiness) == nil && !panel.startsAgain)
        let made = panel.start()
        #expect(made == nil && panel.memory == ModeMemory())
        var terminal = NewSession(agents, memory: ModeMemory(), preference: .terminal)
        #expect(terminal.start()?.inside == true, "a terminal, which signs in inside, was refused")
    }

    @Test func aChatPersonWhereNothingChatsIsOfferedNothing() throws {
        let unchatty = try Exchange("workspace-agents-dock").terminalOnly("claude-code").terminalOnly("codex").terminalOnly("antigravity")
        let agents = try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, body: unchatty.body))
        var panel = NewSession(agents, memory: ModeMemory(), preference: .chat)
        #expect(panel.choices.isEmpty && panel.readiness == .nothing && NewSessionWords.primary(panel.readiness) == nil)
        let made = panel.start()
        #expect(made == nil && panel.memory == ModeMemory())
    }

    /// Any harness that chats is offered to a Chat person, whatever its name.
    @Test func aHarnessNoClientHasHeardOfChatsByWhatTheServerSays() throws {
        var tide = Exchange.madeUpOffer("Tide")
        let own: [String: Any] = ["mode": "calm", "label": "Calm", "about": "Asks before anything.", "risky": false]
        tide["forms"] = ["chat"]
        tide["chat"] = ["modes": [own], "mode_default": "calm", "inside": false]
        let agents = try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, body: try Exchange("workspace-agents-dock").offering([tide]).body))
        var panel = NewSession(agents, memory: ModeMemory(), preference: .chat)
        #expect(panel.choices == [.harness("claude-code"), .harness("codex"), .harness("antigravity"), .harness("tide")])
        panel.choose(.harness("tide"))
        #expect(panel.readiness == .start(AgentStart(harness: "tide", display: "Tide", mode: "calm", inside: false, form: .chat, chatModes: agents.offered.last?.chat?.modes)))
        #expect(NewSession(agents, memory: ModeMemory(), preference: .terminal).choices == [.harness("claude-code"), .harness("codex"), .harness("antigravity"), .shell])
    }

    /// Both lists every harness with the forms it opens in as a choice, the form last chosen for it
    /// first, and the Shell; each form starts in its own modes; the Form line reads Chat, Terminal.
    @Test func aPersonOfBothChoosesAFormPerHarnessAndItIsRemembered() throws {
        let agents = try Self.dockWithATerminalOnlyHarness()
        let (claude, codex) = (try #require(agents.offered.first), agents.offered[1])
        var panel = NewSession(agents, memory: ModeMemory(), preference: .both)
        #expect(panel.choices == [.harness(claude.harness), .harness(codex.harness), .harness("antigravity"), .shell])
        #expect(panel.forms(of: claude.harness) == [.terminal, .chat] && panel.forms(of: codex.harness) == [.terminal])
        #expect(NewSessionWords.formsShown(panel.forms(of: claude.harness)) == [.chat, .terminal] && NewSessionWords.formsShown([.terminal]) == [.terminal], "the Form line does not read Chat | Terminal")
        #expect(panel.form(of: claude.harness) == .terminal && panel.modes(of: claude.harness) == claude.modes)
        panel.choose(form: .chat)
        #expect(panel.modes(of: claude.harness).map(\.mode) == ["default", "acceptEdits", "plan"])
        let made = panel.start()
        let chat = try #require(made)
        #expect(chat.form == .chat && panel.memory.forms == [claude.harness: .chat])
        var again = NewSession(agents, memory: panel.memory, preference: .both)
        #expect(again.form(of: claude.harness) == .chat && again.startsAgain)
        again.choose(.harness(codex.harness))
        again.choose(form: .chat)
        #expect(again.form(of: codex.harness) == .terminal, "a form the harness does not open in was chosen")
        let terminal = NewSession(agents, memory: panel.memory, preference: .terminal)
        #expect(terminal.form(of: claude.harness) == .terminal && !terminal.startsAgain, "a chat started again as a terminal")
    }

    @Test func aTerminalPersonsStartsAreTerminalsAndChooseNoForm() throws {
        let agents = try Self.agents("workspace-agents-dock")
        var panel = NewSession(agents, memory: ModeMemory(forms: ["claude-code": .chat]))
        #expect(panel.preference == .terminal && panel.forms(of: "claude-code") == [.terminal])
        let made = panel.start()
        let started = try #require(made)
        #expect(started.form == .terminal && panel.memory.forms == ["claude-code": .chat])
    }

    /// A harness's models and the person's choice among them are kept per harness beside their
    /// starts, through the row's quick item; a memory kept before a chat chose its model holds
    /// none; a choice the harness no longer lists is not the one a new chat opens on.
    @Test func theModelsAHarnessListedAndTheOneChosenAreRememberedPerHarness() throws {
        var memory = try JSONDecoder().decode(ModeMemory.self, from: JSONEncoder().encode(ModeMemory()))
        #expect(memory.models(of: "claude-code") == ModelMemory())
        let before = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(ModeMemory())) as? [String: Any])
        #expect(before["models"] == nil, "a memory that holds no models says none")
        var models = ModelMemory()
        models.list([ChatItem.Model(name: "swift", label: "Swift 2"), ChatItem.Model(name: "deep", label: "deep")])
        models.choose("deep")
        memory.remember(models, of: "claude-code")
        memory.rememberShell()
        let read = try JSONDecoder().decode(ModeMemory.self, from: JSONEncoder().encode(memory))
        #expect(read.atLastHarness.models(of: "claude-code").choice == "deep" && !read.atLastHarness.shellLast && read.shellLast)
        #expect(read.models(of: "another") == ModelMemory())
        models.list([ChatItem.Model(name: "swift", label: "Swift 2")])
        #expect(models.choice == nil)
    }
}
