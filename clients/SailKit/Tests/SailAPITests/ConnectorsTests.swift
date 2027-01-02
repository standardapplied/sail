import Foundation
import SailAPI
import SailKitTestSupport
import Testing

private func served(_ name: String) throws -> SailClient {
    SailClient(transport: RecordedServer([try Exchange(name, in: "wire")]), token: "tok")
}

/// Connectors, their catalog, the server's OAuth apps, a native sign-in and the machines (WIRE.md 4o, 4x, 4y, 4zza, AE5, AE6), as the
/// server records them: what each says, which route each takes, and that a credential is never in what any of them describes.
@Suite struct ConnectorsTests {
    @Test func theRoutesAreTheRecordedOnesThePersonsOwnUnderMe() throws {
        let start = try Endpoint.startOAuth(.new(.googleWorkspace), personal: true).request.route
        let complete = try Endpoint.completeOAuth(OAuthCompletion(state: "s", code: "c"), personal: true).request.route
        let routes = [
            Endpoint.personalConnectors.request.route, Endpoint.testConnector("c1", personal: true).request.route, start, complete,
            Endpoint.deleteConnector("c1", personal: true).request.route, Endpoint.pluginCatalog.request.route, Endpoint.oauthApps.request.route,
            Endpoint.revokeRunner("r1").request.route,
        ]
        #expect(routes == [
            "GET /v1/me/connectors", "POST /v1/me/connectors/c1:test", "POST /v1/me/connectors/oauth:start", "POST /v1/me/connectors/oauth:complete",
            "DELETE /v1/me/connectors/c1", "GET /v1/plugins/catalog", "GET /v1/connectors/oauth-apps", "DELETE /v1/runners/r1",
        ])
    }

    @Test func aSignedInConnectorSaysWhoAndWhatItMayDo() async throws {
        let made = try await served("connector-oauth-complete").send(try .completeOAuth(OAuthCompletion(state: "s", code: "c"), personal: false))
        #expect(made.accountEmail == "ada@standardapplied.com")
        #expect(made.provider == .known(.googleWorkspace) && made.status == .known(.connected) && made.credentialKeys == ["access_token", "expires_at", "refresh_token"])
        let mcp = try await served("connector-mcp-created").send(try .createConnector(ConnectorCreate(slug: "x", name: "x", provider: .customMCP), personal: false))
        #expect(mcp.toolPolicies == ["create_*": .known(.askInbox), "list_*": .known(.auto)])
        #expect(mcp.config == ConnectorConfig(url: "https://mcp.linear.app/sse", authHeader: "Authorization", authScheme: "Bearer"))
    }

    @Test func aFailedTestSaysTheServersWordsAndATurnedOffConnector() async throws {
        let failed = try await served("connector-tested-failed").send(.testConnector("00000000-0000-7000-8000-000000000215", personal: false))
        #expect(!failed.ok && failed.error == "Connector is disabled." && failed.toolsDiscovered == 0)
        #expect(failed.connector.status == .known(.disabled) && failed.connector.lastError == "Connector is disabled.")
        let passed = try await served("connector-tested-ok").send(.testConnector("00000000-0000-7000-8000-000000000215", personal: false))
        #expect(passed.ok && passed.error == nil && passed.toolsDiscovered == 1)
    }

    @Test func theCatalogSaysWhichOAuthAppsAreSetUpAndWhatEachStartsFrom() async throws {
        let catalog = try await served("plugins-catalog").send(.pluginCatalog)
        #expect(catalog.oauthAppsConfigured == [.known(.googleWorkspace)])
        let microsoft = try #require(catalog.plugins.first { $0.id == "microsoft-365" })
        #expect(microsoft.oauth && microsoft.oauthConfigured == false && microsoft.supportedScopes == [.known(.company), .known(.channel), .known(.person)])
        let github = try #require(catalog.plugins.first { $0.id == "github" })
        #expect(github.defaultConfig.allowedHosts == ["api.github.com"] && github.defaultConfig.defaultHeaders == ["Accept": "application/vnd.github+json"])
        #expect(github.credentialHint == "Fine-grained or classic GitHub Personal Access Token")
    }

    @Test func theOAuthAppsSayWhetherASecretIsSetNeverIt() async throws {
        let apps = try await served("connector-oauth-apps").send(.oauthApps)
        #expect(apps.oauthApps == [OAuthApp(
            provider: .known(.googleWorkspace), clientID: "sail-google-client-id", hasClientSecret: true, redirectBaseURL: "https://sail.example.com",
            updatedAt: try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-11T09:00:00.656Z"),
            updatedBy: "fde_00000000000000000000000000000001", updatedByName: "Ada Lovelace"
        )])
        #expect(try await served("connector-oauth-apps-empty").send(.oauthApps).oauthApps.isEmpty)
    }

    /// A tool no policy names runs without asking where it reads and asks in the Inbox where it writes.
    @Test func aToolNamedNowhereRunsWhereItReadsAndAsksWhereItWrites() {
        let http = Connector(id: "h", slug: "h", name: "H", provider: .known(.httpAPI), scope: .known(.company), status: .known(.connected))
        let google = Connector(id: "g", slug: "g", name: "G", provider: .known(.googleWorkspace), scope: .known(.person), status: .known(.connected))
        #expect(http.policy(of: Connector.httpRequest, reads: true) == .known(.auto) && http.policy(of: Connector.httpRequest, reads: false) == .known(.askInbox))
        #expect(Connector.effectKey(of: Connector.httpRequest, reads: true) == Connector.httpRead && Connector.effectKey(of: Connector.httpRequest, reads: false) == Connector.httpWrite)
        #expect(google.personal && !http.personal)
        #expect(Connector.Provider.allCases.filter(\.signsIn) == [.googleWorkspace, .microsoft365])
    }

    @Test func noCredentialIsEverInWhatADescriptionSays() async throws {
        let started = try await served("connector-oauth-start-native").send(try .startOAuth(.new(.googleWorkspace), personal: false))
        let enrolled = try await served("runner-enrolled-mac").send(try .enrollRunner(RunnerEnroll(name: "m", kind: .mac)))
        let said = [
            String(describing: started), String(reflecting: started), String(describing: enrolled), String(reflecting: enrolled),
            String(describing: OAuthCompletion(state: started.state, code: "code-1")), String(reflecting: OAuthCompletion(state: started.state, code: "code-1")),
            String(describing: OAuthAppChange(clientID: "id", clientSecret: "secret-1")), String(reflecting: OAuthAppChange(clientID: "id", clientSecret: "secret-1")),
            String(describing: ConnectorCreate(slug: "s", name: "n", provider: .httpAPI, credentials: ["token": "secret-2"])),
            String(reflecting: ConnectorChange(credentials: ["token": "secret-2"])),
        ]
        let secrets = [started.state, started.authorizeURL, enrolled.runnerToken, "code-1", "secret-1", "secret-2"]
        #expect(said.allSatisfy { line in secrets.allSatisfy { !line.contains($0) } })
        #expect(String(describing: ConnectorChange(name: "n", credentials: ["token": "t"])) == "a change of name, credentials")
        #expect(ConnectorChange().isEmpty && !ConnectorChange(name: "n").isEmpty && ConnectorConfig().isEmpty)
    }

    @Test func theServerItselfIsFirstClassAndAMacSaysWhose() async throws {
        let local = try #require(try await served("runners-with-local").send(.runners).runners.first)
        #expect(local.isLocal && local.kind == .known(.local) && local.name == "This server" && local.maxComputers == 16)
        let mac = try await served("runner-enrolled-mac").send(try .enrollRunner(RunnerEnroll(name: "m", kind: .mac)))
        #expect(!mac.runner.isLocal && mac.runner.ownerID == "fde_00000000000000000000000000000002" && mac.connectURL == "wss://sail.example.com/v1/runner/connect")
        #expect(CompanyRunner(id: "x", name: "x", kind: .unknown("x"), status: .known(.online), activeComputers: 0, maxComputers: 1, local: true).isLocal)
    }
}
