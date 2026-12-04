import Foundation
import SailAPI
import SailWorkbench
import Testing

/// What New Session shows of the agents route's answer, on the Mac and on the phone alike: the
/// harnesses where they list; a refusal in the server's sentence, with the Shell only where the
/// workspace is another person's; a failure as it is said of the control plane; the answer that
/// read the sign-ins over the quick one only while the quick one is still what is shown; and a
/// person's starts kept for them alone.
@Suite(.timeLimit(.minutes(1))) struct NewSessionContentTests {
    static let uday = WorkspacesModel.Person(handle: "uday", admin: true, confirmed: true, controlPlane: "sail.example")

    @Test func harnessesThatListAreOffered() throws {
        let agents = try NewSessionTests.agents("workspace-agents-dock")
        let memory = ModeMemory(modes: [agents.offered[0].harness: agents.offered[0].modes.last?.mode ?? ""])
        let content = NewSession.Content(NewSession.Answer(.success(agents), at: "sail.example"), memory: memory, preference: .both)
        #expect(content == .offered(NewSession(agents, memory: memory, preference: .both)))
    }

    @Test func anotherPersonsWorkspaceIsRefusedAndStillOpensAsAShell() throws {
        let agents = try NewSessionTests.agents("workspace-agents-not-yours")
        let refusal = try #require(agents.refusal)
        let content = NewSession.Content(.agents(agents), memory: ModeMemory())
        #expect(content == .refused(sentence: refusal.message, remedy: "Open a shell in it, or start the agent in a workspace of your own.", shell: true))
    }

    @Test func aWorkspaceWhoseOwnerIsGoneIsRefusedWithNoShell() throws {
        let agents = try NewSessionTests.agents("workspace-agents-owner-gone")
        let refusal = try #require(agents.refusal)
        let content = NewSession.Content(.agents(agents), memory: ModeMemory())
        #expect(content == .refused(sentence: refusal.message, remedy: NewSessionWords.remedy(refusal), shell: false))
    }

    @Test func aRefusedRouteSaysTheServersSentenceAndItsRemedy() throws {
        let refusal = try #require(try NewSessionTests.agents("workspace-agents-not-yours").refusal)
        let answer = NewSession.Answer(.failure(.refused(refusal)), at: "sail.example")
        #expect(answer == .failed(refusal.message, remedy: "Open a shell in it, or start the agent in a workspace of your own."))
        #expect(NewSession.Content(answer, memory: ModeMemory()) == .refused(sentence: refusal.message, remedy: "Open a shell in it, or start the agent in a workspace of your own.", shell: false))
    }

    @Test func aRouteThatDidNotAnswerSaysSoOfTheControlPlane() {
        let error = SailError.unreachable("timed out")
        let answer = NewSession.Answer(.failure(error), at: "sail.example")
        #expect(answer == .failed(error.said(at: "sail.example"), remedy: nil))
    }

    @Test func theFullAnswerReplacesTheQuickOneKeepingThePersonsChoices() throws {
        let quick = try NewSessionTests.agents("workspace-agents-dock-quick"), full = try NewSessionTests.agents("workspace-agents-dock-signed-in")
        var panel = NewSession(quick, memory: ModeMemory())
        panel.choose(.shell)
        let read = NewSession.Content.offered(panel).reading(full, over: quick, preference: .terminal)
        #expect(read == .offered(panel.reading(full)))
        guard case let .offered(shown)? = read else { return }
        #expect(shown.chosen == .shell && shown.agents == full)
    }

    @Test func aFullAnswerThatRefusesIsSaidInThePanelsPlace() throws {
        let quick = try NewSessionTests.agents("workspace-agents-dock-quick"), full = try NewSessionTests.agents("workspace-agents-not-yours")
        let read = NewSession.Content.offered(NewSession(quick, memory: ModeMemory())).reading(full, over: quick, preference: .terminal)
        #expect(read == NewSession.Content(.agents(full), memory: ModeMemory()))
    }

    @Test func aFullAnswerForAnotherPressOrOverARefusalChangesNothing() throws {
        let quick = try NewSessionTests.agents("workspace-agents-dock-quick"), full = try NewSessionTests.agents("workspace-agents-dock-signed-in")
        let newer = NewSession.Content.offered(NewSession(try NewSessionTests.agents("workspace-agents"), memory: ModeMemory()))
        #expect(newer.reading(full, over: quick, preference: .terminal) == nil)
        #expect(NewSession.Content.refused(sentence: "no", remedy: nil, shell: false).reading(full, over: quick, preference: .terminal) == nil)
    }

    @Test func signInListsItsOwnSignInThenTheKeyWhereOneIsStored() throws {
        let keyed = try #require(try NewSessionTests.agents("workspace-agents-dock").offered.first { $0.login != nil })
        let listed = NewSessionWords.ways(keyed)
        #expect(listed.map(\.way) == [.signIn, .key])
        #expect(listed.map(\.name) == [keyed.signIn?.name, NewSessionWords.key(keyed)])
        let keyless = try #require(try NewSessionTests.agents("workspace-agents-dock-no-login").offered.first { $0.login == nil && $0.signIn != nil })
        #expect(NewSessionWords.ways(keyless).map(\.way) == [.signIn])
    }

    @Test func aPersonsStartsAreKeptForThemOnTheirControlPlaneAlone() throws {
        let suite = "new-session-content-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var memory = ModeMemory()
        memory.rememberShell()
        memory.store(in: defaults, for: Self.uday)
        let ana = WorkspacesModel.Person(handle: "ana", admin: false, confirmed: true, controlPlane: "sail.example")
        let elsewhere = WorkspacesModel.Person(handle: "uday", admin: true, confirmed: true, controlPlane: "other.example")
        #expect(ModeMemory.stored(in: defaults, for: Self.uday) == memory && memory != ModeMemory())
        #expect(ModeMemory.stored(in: defaults, for: ana) == ModeMemory() && ModeMemory.stored(in: defaults, for: elsewhere) == ModeMemory())
        defaults.set(Data("not a memory".utf8), forKey: ModeMemory.key(for: Self.uday))
        #expect(ModeMemory.stored(in: defaults, for: Self.uday) == ModeMemory())
    }
}
