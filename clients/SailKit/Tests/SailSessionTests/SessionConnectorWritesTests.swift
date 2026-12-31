import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The person's writes to connectors and machines: one at a time an object, each answered to its caller, what it answered held at once
/// in the list it belongs to (a deleted or revoked one out of it), nothing sent before the store asks, and no credential, state, code
/// or token kept by the store.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionConnectorWritesTests {
    private let mcp = "00000000-0000-7000-8000-000000000214"
    private let own = "00000000-0000-7000-8000-000000000217"

    /// The store launched with Connectors shown and both its lists read: the company's (`connectors-list`) and the person's own.
    private func listed() async throws -> (Bench, Int?) {
        let bench = Bench()
        _ = try await bench.launch()
        let token = bench.store.showFoundations([.connectors, .personalConnectors, .runners])
        let reads = try await bench.asked(together: ["GET /v1/connectors", "GET /v1/me/connectors", "GET /v1/runners"])
        reads["GET /v1/connectors"]?.answer(try Wire.answer("connectors-list", seq: 1))
        reads["GET /v1/me/connectors"]?.answer(try Wire.answer("me-connectors", seq: 1))
        reads["GET /v1/runners"]?.answer(try Wire.answer("runners-with-local", seq: 1))
        await bench.until {
            let held = bench.store.foundations
            return held.connectors?.value != nil && held.personalConnectors?.value != nil && held.runners?.value != nil
        }
        return (bench, token)
    }

    private func object(_ body: Data?) throws -> [String: Any] {
        let bytes = try #require(body)
        return try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    private func nothing(seq: Int) -> HTTPResponse {
        HTTPResponse(status: 204, headers: ["seq": String(seq)], body: Data())
    }

    @Test func aMadeConnectorIsHeldInItsListAtOnceAndOneIsMadeAtATime() async throws {
        let (bench, token) = try await listed()
        let create = ConnectorCreate(slug: "linear-mcp", name: "Linear MCP", provider: .customMCP, config: ConnectorConfig(url: "https://mcp.linear.app/sse"))
        let made = Task { await bench.store.createConnector(create, personal: false) }
        let asked = try await bench.asked("POST /v1/connectors")
        #expect(bench.store.writing(connector: ConnectorWrites.new))
        #expect(await bench.store.createConnector(create, personal: false) == nil, "one connector is made at a time")
        asked.answer(try Wire.answer("connector-mcp-created", seq: 2))
        let answer = try #require(await made.value)
        #expect(try answer.get().id == mcp)
        #expect(!bench.store.writing(connector: ConnectorWrites.new))
        #expect(bench.store.foundations.connectors?.value?.map(\.name) == ["Ops Linear", "Company Stripe", "Linear MCP"])
        bench.store.hideFoundations(token)
    }

    @Test func aChangeSendsOnlyWhatChangedAndReplacesWhatWasHeld() async throws {
        let (bench, token) = try await listed()
        #expect(await bench.store.changeConnector(own, ConnectorChange(), personal: true) == nil, "nothing changed is nothing sent")
        let change = ConnectorChange(name: "Bob Personal API", toolPolicies: ["request:read": .known(.auto)])
        let changed = Task { await bench.store.changeConnector(own, change, personal: true) }
        let asked = try await bench.asked("PUT /v1/me/connectors/\(own)")
        #expect(try object(asked.request.body).keys.sorted() == ["name", "tool_policies"])
        asked.answer(try Wire.answer("me-connector-updated", seq: 3) { $0["id"] = "00000000-0000-7000-8000-000000000097" })
        _ = await changed.value
        #expect(bench.store.foundations.personalConnectors?.value?.map(\.name) == ["Bob Personal API"])
        #expect(bench.store.foundations.connectors?.value?.count == 2, "the company's list is not touched by the person's own")
        bench.store.hideFoundations(token)
    }

    @Test func aChangeSomeoneElseGotAheadOfHasTheConnectorsReadAgain() async throws {
        let (bench, token) = try await listed()
        let change = ConnectorChange(name: "Stale Name", expectedUpdatedAt: Date(timeIntervalSince1970: 0))
        let changed = Task { await bench.store.changeConnector(mcp, change, personal: false) }
        let asked = try await bench.asked("PUT /v1/connectors/\(mcp)")
        #expect(try object(asked.request.body)["expected_updated_at"] as? String == "1970-01-01T00:00:00.000Z")
        asked.answer(try Wire.answer("refusal-connector-conflict", in: "wire-next", seq: 2))
        #expect(await bench.floorsWaited(2), "both lists are read again, no closer than the floor")
        bench.clock.advance(by: SessionStore.agentsFloor)
        let reads = try await bench.asked(together: ["GET /v1/connectors", "GET /v1/me/connectors"])
        reads["GET /v1/connectors"]?.answer(try Wire.answer("connectors-list", seq: 2))
        reads["GET /v1/me/connectors"]?.answer(try Wire.answer("me-connectors", seq: 2))
        guard case let .failure(error)? = await changed.value else { Issue.record("not refused"); return }
        #expect(error.moved?.updatedByName == "Ada Lovelace")
        bench.store.hideFoundations(token)
    }

    /// A read of the list the server answered before a write, landing after it, takes nothing the write placed back and is asked
    /// again; one it answered after is held.
    @Test func aReadTakenBeforeAWriteLandingAfterItIsAskedAgain() async throws {
        let (bench, token) = try await listed()
        let stripe = "00000000-0000-7000-8000-000000000095", linear = "00000000-0000-7000-8000-000000000096"
        let named = { bench.store.foundations.connectors?.value?.map(\.name) }
        bench.store.readFoundationsAgain()
        #expect(await bench.floorsWaited(3))
        bench.clock.advance(by: SessionStore.agentsFloor)
        let early = try await bench.asked(together: ["GET /v1/connectors", "GET /v1/me/connectors", "GET /v1/runners"])
        let changed = Task { await bench.store.changeConnector(stripe, ConnectorChange(name: "Stripe"), personal: false) }
        try await bench.asked("PUT /v1/connectors/\(stripe)").answer(try Wire.answer("connector-company-created", seq: 5) { $0["name"] = "Stripe" })
        _ = await changed.value
        let deleted = Task { await bench.store.deleteConnector(linear, personal: false) }
        try await bench.asked("DELETE /v1/connectors/\(linear)").answer(nothing(seq: 6))
        _ = await deleted.value
        #expect(named() == ["Stripe"])
        early["GET /v1/connectors"]?.answer(try Wire.answer("connectors-list", seq: 4))
        #expect(await bench.floorsWaited(1), "asked again, no closer than the floor")
        #expect(named() == ["Stripe"], "a read from before the writes takes neither back")
        bench.clock.advance(by: SessionStore.agentsFloor)
        try await bench.asked("GET /v1/connectors").answer(try Wire.answer("connectors-list", seq: 6))
        await bench.until { named()?.count == 2 }
        bench.store.hideFoundations(token)
    }

    @Test func aDeletedConnectorLeavesItsListAndARefusalIsAnsweredInTheServersWords() async throws {
        let (bench, token) = try await listed()
        let deleted = Task { await bench.store.deleteConnector("00000000-0000-7000-8000-000000000096", personal: false) }
        try await bench.asked("DELETE /v1/connectors/00000000-0000-7000-8000-000000000096").answer(nothing(seq: 4))
        #expect(try #require(await deleted.value).get() == NoContent())
        #expect(bench.store.foundations.connectors?.value?.map(\.name) == ["Company Stripe"])
        let create = ConnectorCreate(slug: "bob-org", name: "Bob Org", provider: .httpAPI)
        let refused = Task { await bench.store.createConnector(create, personal: false) }
        try await bench.asked("POST /v1/connectors").answer(try Wire.answer("refusal-connector-not-admin", seq: 0))
        guard case let .failure(.refused(refusal))? = await refused.value else { Issue.record("not refused"); return }
        #expect(refusal.message == "Only an admin may manage people.")
        #expect(bench.store.foundations.connectors?.value?.count == 1)
        bench.store.hideFoundations(token)
    }

    @Test func aTestHoldsTheConnectorAsItStandsAfter() async throws {
        let (bench, token) = try await listed()
        let stripe = "00000000-0000-7000-8000-000000000095"
        let tested = Task { await bench.store.testConnector(stripe, personal: false) }
        try await bench.asked("POST /v1/connectors/\(stripe):test").answer(try Wire.answer("connector-tested-failed", seq: 7) { body in
            var connector = body["connector"] as? [String: Any] ?? [:]
            connector["id"] = stripe
            body["connector"] = connector
        })
        let answer = try #require(await tested.value).get()
        #expect(!answer.ok && answer.error == "Connector is disabled.")
        #expect(bench.store.foundations.connectors?.value?.first { $0.id == stripe }?.status == .known(.disabled))
        bench.store.hideFoundations(token)
    }

    /// A sign-in's start answers its caller and holds nothing; its end holds the connector it made.
    @Test func aSignInsStartHoldsNothingAndItsEndHoldsTheConnector() async throws {
        let (bench, token) = try await listed()
        let started = Task { await bench.store.startOAuth(.new(.googleWorkspace, slug: "google-main", name: "Company Google Workspace"), personal: false) }
        let start = try await bench.asked("POST /v1/connectors/oauth:start")
        #expect(try object(start.request.body)["native_callback"] as? Bool == true)
        start.answer(try Wire.answer("connector-oauth-start-native", seq: 0))
        let answer = try #require(await started.value).get()
        #expect(answer.expiresAt > Date(timeIntervalSince1970: 0))
        let again = Task { await bench.store.startOAuth(.again("x", provider: .googleWorkspace), personal: false) }
        _ = try await bench.asked("POST /v1/connectors/oauth:start")
        #expect(bench.store.writing(connector: "x"), "a sign-in again is held by the connector it signs in to")
        #expect(await bench.store.completeOAuth(OAuthCompletion(state: "s", code: "c"), personal: false, key: "x") == nil, "one write of it at a time")
        again.cancel()
        let completed = Task { await bench.store.completeOAuth(OAuthCompletion(state: answer.state, code: "c"), personal: false, key: ConnectorWrites.new) }
        try await bench.asked("POST /v1/connectors/oauth:complete").answer(try Wire.answer("connector-oauth-complete", seq: 9))
        _ = await completed.value
        #expect(bench.store.foundations.connectors?.value?.map(\.name) == ["Ops Linear", "Company Stripe", "Company Google Workspace"])
        bench.store.hideFoundations(token)
    }

    @Test func theCatalogAndTheOAuthAppsAreReadAndAnAppSetAndDeletedOneAtATime() async throws {
        let (bench, token) = try await listed()
        let catalog = Task { await bench.store.readCatalog() }
        try await bench.asked("GET /v1/plugins/catalog").answer(try Wire.answer("plugins-catalog", seq: 1))
        #expect(try #require(await catalog.value).get().plugins.count == 13)
        let apps = Task { await bench.store.readOAuthApps() }
        try await bench.asked("GET /v1/connectors/oauth-apps").answer(try Wire.answer("connector-oauth-apps-empty", seq: 1))
        #expect(try #require(await apps.value).get().oauthApps.isEmpty)
        let set = Task { await bench.store.setOAuthApp(.googleWorkspace, OAuthAppChange(clientID: "id", clientSecret: "s")) }
        let put = try await bench.asked("PUT /v1/connectors/oauth-apps/google_workspace")
        #expect(bench.store.writing(connector: ConnectorWrites.app(.googleWorkspace)))
        #expect(await bench.store.deleteOAuthApp(.googleWorkspace) == nil)
        put.answer(try Wire.answer("connector-oauth-app-put", seq: 4))
        #expect(try #require(await set.value).get().hasClientSecret)
        let deleted = Task { await bench.store.deleteOAuthApp(.googleWorkspace) }
        try await bench.asked("DELETE /v1/connectors/oauth-apps/google_workspace").answer(nothing(seq: 14))
        #expect(try #require(await deleted.value).get() == NoContent())
        bench.store.hideFoundations(token)
    }

    @Test func anEnrolledMachineIsHeldWithoutItsTokenAndARevokedOneLeaves() async throws {
        let (bench, token) = try await listed()
        let enrolled = Task { await bench.store.enrollRunner(RunnerEnroll(name: "hetzner-eu-2", kind: .cloud, maxComputers: 16)) }
        let asked = try await bench.asked("POST /v1/runners/enroll")
        #expect(bench.store.writing(runner: RunnerWrites.enrolling))
        #expect(await bench.store.enrollRunner(RunnerEnroll(name: "again", kind: .mac)) == nil, "one machine is enrolled at a time")
        asked.answer(try Wire.answer("runner-enrolled-cloud", seq: 1))
        let answer = try #require(await enrolled.value).get()
        #expect(answer.runnerToken.hasPrefix("sail_run_"))
        #expect(bench.store.foundations.runners?.value?.map(\.name) == ["This server", "hetzner-eu-2"])
        #expect(!String(reflecting: bench.store.foundations).contains(answer.runnerToken), "the token is the caller's alone")
        let revoked = Task { await bench.store.revokeRunner(answer.runner.id) }
        try await bench.asked("DELETE /v1/runners/\(answer.runner.id)").answer(nothing(seq: 3))
        _ = await revoked.value
        #expect(bench.store.foundations.runners?.value?.map(\.name) == ["This server"])
        #expect(!bench.store.writing(runner: answer.runner.id))
        bench.store.hideFoundations(token)
    }

    @Test func nothingIsSentBeforeTheStoreAsks() async {
        let bench = Bench()
        #expect(await bench.store.createConnector(ConnectorCreate(slug: "s", name: "n", provider: .httpAPI), personal: true) == nil)
        let catalog = await bench.store.readCatalog(), apps = await bench.store.readOAuthApps()
        let enrolled = await bench.store.enrollRunner(RunnerEnroll(name: "m", kind: .mac)), revoked = await bench.store.revokeRunner("r")
        #expect(catalog == nil && apps == nil && enrolled == nil && revoked == nil)
        #expect(bench.desk.requests.withLock { $0.isEmpty })
    }

    /// A write that lands while its list is not read yet holds nothing: the list is read whole when a page first shows it.
    @Test func aWriteToAListNotReadYetHoldsNothing() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let made = Task { await bench.store.createConnector(ConnectorCreate(slug: "s", name: "n", provider: .customMCP), personal: false) }
        try await bench.asked("POST /v1/connectors").answer(try Wire.answer("connector-mcp-created", seq: 2))
        _ = await made.value
        let deleted = Task { await bench.store.deleteConnector(self.mcp, personal: false) }
        try await bench.asked("DELETE /v1/connectors/\(mcp)").answer(nothing(seq: 3))
        _ = await deleted.value
        let enrolled = Task { await bench.store.enrollRunner(RunnerEnroll(name: "m", kind: .mac)) }
        try await bench.asked("POST /v1/runners/enroll").answer(try Wire.answer("runner-enrolled-mac", seq: 4))
        _ = await enrolled.value
        let revoked = Task { await bench.store.revokeRunner("r") }
        try await bench.asked("DELETE /v1/runners/r").answer(nothing(seq: 5))
        _ = await revoked.value
        #expect(bench.store.foundations == Foundations())
    }
}
