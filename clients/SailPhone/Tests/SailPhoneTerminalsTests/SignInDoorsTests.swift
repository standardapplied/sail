import Foundation
import Observation
import SailAPI
import SailKitTestSupport
import Testing
@testable import SailPanels
@testable import SailPhoneTerminals
@testable import SailTouchChat

/// The phone's one door to signing in (``SignInDoors``) over the sign-ins the server drives (``GuidedSignIns``, whose own tests are
/// SailKit's): a row reads only whether one is held, and only a harness the server drives is signed in to on a sheet.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SignInDoorsTests {
    private static let codexFlow = "sflow_00000000000000000000000000000003"

    private func model(_ server: GuidedServer) -> GuidedSignIns {
        let client = SailClient(transport: server, token: "t")
        return GuidedSignIns(client: { client }, now: { Date(timeIntervalSince1970: 0) })
    }

    /// A row reads only whether a sign-in is held: typing a code, a read on its way and its answer redraw none.
    @Test func typingACodeOrAskingAboutItRedrawsNoRow() async throws {
        let (bench, _) = await Bench.make([])
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        try await server.answer(.get, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-status"))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.delete, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-cancelled"))
        let doors = SignInDoors(terminals: bench.hub, guided: model(server)) { _ in .known(.deviceCode) }
        let guided = try #require(doors.guided)
        guided.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        guided.start("codex", named: "Codex CLI", thread: nil, host: .app)
        await guided.settle()
        let redrawn = Redrawn()
        withObservationTracking {
            _ = doors.standing(of: "codex", in: nil)
            _ = doors.standing(of: "claude-code", in: nil)
        } onChange: { redrawn.told() }
        guided.type("abc", in: "claude-code")
        guided.tick()
        await guided.settle()
        #expect(redrawn.count == 0)
        guided.leave("codex")
        #expect(redrawn.count == 1, "let go: the row redraws")
        await guided.settle()
    }

    @Test func onlyAHarnessTheServerDrivesIsSignedInToOnASheet() async throws {
        let (bench, _) = await Bench.make([])
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        let flows: [String: Open<CompanyAgent.SignInFlow>] = [
            "claude-code": .known(.pasteCode), "codex": .known(.deviceCode), "agy": .known(.terminal), "future": .unknown("qr_code"),
        ]
        let doors = SignInDoors(terminals: bench.hub, guided: model(server)) { flows[$0] }
        #expect(doors.guides("claude-code") && doors.guides("codex"))
        #expect(!doors.guides("agy") && !doors.guides("future") && !doors.guides("unlisted"))

        doors.signIn(to: "claude-code", named: "Claude Code", thread: nil, host: .app, still: { true }) {}
        #expect(doors.guided?.shown?.harness == "claude-code" && bench.links.signIns.isEmpty, "a sheet, never a terminal")
        #expect(doors.standing(of: "claude-code", in: nil) == .open)
        for harness in ["agy", "future", "unlisted"] {
            doors.signIn(to: harness, named: harness, thread: nil, host: .app, still: { true }) {}
            #expect(await Wait.until { bench.links.signIns.last?.harness == harness }, "a terminal for \(harness)")
        }
        #expect(doors.guided?.flow(of: "agy") == nil && doors.guided?.flow(of: "future") == nil)
        await doors.guided?.settle()
    }
}

/// Counts the times what a row read was told it changed.
@MainActor
final class Redrawn {
    private(set) var count = 0

    nonisolated func told() {
        MainActor.assumeIsolated { count += 1 }
    }
}

