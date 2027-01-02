import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailSession
import Testing

private let admin = AgentsStanding(admin: true, writes: true)
private let member = AgentsStanding(admin: false, writes: true)
private let viewer = AgentsStanding(admin: false, writes: false)

private func catalog() throws -> PluginCatalog {
    try ConfigurePanelModelTests.read(.pluginCatalog, "plugins-catalog")
}

private func plugin(_ id: String) throws -> Plugin {
    try #require(try catalog().plugins.first { $0.id == id })
}

private func mcpConnector() throws -> Connector {
    try ConfigurePanelModelTests.read(try .createConnector(ConnectorCreate(slug: "s", name: "n", provider: .customMCP), personal: false), "connector-mcp-created")
}

/// The form of a new or edited HTTP API or MCP server's connector, and the server's OAuth app: what may be chosen, what is valid, what
/// changed, what is sent (only what changed on an edit; a key only where one is typed), and where a refusal lands.
@Suite struct ConnectorFormTests {
    @Test func whoseIsOfferedAsThePersonMay() {
        #expect(ConnectorWhose.offered(standing: admin) == [.company, .channel(nil), .yours])
        #expect(ConnectorWhose.offered(standing: member) == [.yours])
        #expect(ConnectorWhose.offered(standing: viewer).isEmpty && ConnectorWhose.offered(standing: .unread("down")).isEmpty)
        #expect(ConnectorWhose.offered([.known(.person)], standing: admin) == [.yours])
        #expect(ConnectorWhose.channel("c").kind == .channel(nil) && ConnectorWhose.yours.kind == .yours && ConnectorWhose.yours.personal)
        #expect([ConnectorWhose.company, .channel("c"), .yours].map(\.said) == ["Company", "A channel", "Yours"])
    }

    @Test func aSlugIsMadeOnceFromTheName() {
        #expect(ConnectorDraft.slug(of: "Atlassian (Jira & Confluence)") == "atlassian-jira-confluence")
        #expect(ConnectorDraft.slug(of: "  --Ünïcode API 2 -- ") == "n-code-api-2")
        #expect(ConnectorDraft.slug(of: "!!!").isEmpty && ConnectorDraft.slug(of: String(repeating: "a", count: 80)).count == 64)
    }

    /// A preset's `config` is what a new connector starts from; the whole form is sent, its key as typed, whose by its route.
    @Test func aNewConnectorFromAPresetSendsItsWholeForm() throws {
        var draft = ConnectorDraft(new: .httpAPI, preset: try plugin("stripe"), standing: admin)
        #expect(draft.name == "Stripe" && draft.hosts == "api.stripe.com" && draft.header == "Authorization" && draft.scheme == "Bearer")
        #expect(draft.keyHint == "Stripe Restricted API Key (rk_live_... or rk_test_...)" && !draft.keySet)
        #expect(draft.fields == [.name, .hosts, .header, .scheme, .key] && draft.offered == [.company, .channel(nil), .yours])
        draft.key = " rk_test_1 "
        let saving = draft.save()
        let write = try #require(saving)
        let create = ConnectorCreate(
            slug: "stripe", name: "Stripe", provider: .httpAPI, config: ConnectorConfig(allowedHosts: ["api.stripe.com"], authHeader: "Authorization", authScheme: "Bearer"),
            credentials: ["token": "rk_test_1"]
        )
        #expect(write == .create(create, personal: false))
        let twice = draft.save()
        #expect(draft.step == .saving && !draft.saves && twice == nil, "one save at a time")
        draft.unsent()
        #expect(draft.step == .editing && draft.key == " rk_test_1 ", "a save that could not go keeps what was typed")
        _ = draft.save()
        draft.saved(try mcpConnector())
        #expect(draft.step == .editing && draft.key.isEmpty, "the key is forgotten once sent")
        let masked = [String(describing: draft), String(reflecting: draft), String(describing: Mirror(reflecting: draft).children.map(\.value))]
        draft.key = "typed-secret"
        let typedSaid = [String(describing: draft), String(reflecting: draft), String(describing: Mirror(reflecting: draft).children.map(\.value))]
        let leaked = (masked + typedSaid).contains { $0.contains("typed-secret") || $0.contains("rk_test_1") }
        #expect(!leaked, "the form never describes its key")
        _ = draft.save()
        draft.key = "typed-meanwhile"
        draft.saved(try mcpConnector())
        #expect(draft.key == "typed-meanwhile", "a key typed while a save went stays, to be sent next")
    }

    @Test func aChannelsNeedsItsChannelAndYoursGoesUnderMe() throws {
        var draft = ConnectorDraft(new: .httpAPI, preset: try plugin("linear"), standing: admin)
        draft.whose = .channel(nil)
        #expect(!draft.valid)
        draft.whose = .channel("ops")
        guard case let .create(create, personal)? = draft.save() else { Issue.record("not a create"); return }
        #expect(create.channelID == "ops" && create.scope == .channel && !personal)
        #expect(create.config?.authScheme == "", "Linear's scheme, set empty on purpose, is sent as it is")
        var mine = ConnectorDraft(new: .httpAPI, preset: try plugin("github"), standing: member)
        #expect(mine.whose == .yours)
        guard case let .create(own, isMine)? = mine.save() else { Issue.record("not a create"); return }
        #expect(isMine && own.scope == nil && own.config?.defaultHeaders == ["Accept": "application/vnd.github+json"], "what the form does not show is kept")
    }

    @Test func aCustomOneIsNamedByThePersonAndAnMCPServerNeedsAnHTTPSAddress() throws {
        var api = ConnectorDraft(new: .httpAPI, preset: try plugin("custom-http-api"), standing: member)
        #expect(api.name.isEmpty && !api.valid && !api.holdsUnsaved)
        api.name = "Pricing"
        #expect(!api.valid, "an HTTP API needs a host")
        api.hosts = "api.pricing.example, eu.pricing.example\nus.pricing.example"
        #expect(api.valid && api.hostList == ["api.pricing.example", "eu.pricing.example", "us.pricing.example"] && api.holdsUnsaved)
        var mcp = ConnectorDraft(new: .customMCP, preset: try plugin("custom-mcp"), standing: member)
        mcp.name = "Linear MCP"
        #expect(mcp.fields == [.name, .address, .key])
        mcp.address = "http://mcp.example.com"
        #expect(!mcp.valid)
        mcp.address = "https://mcp.example.com/sse"
        guard case let .create(create, _)? = mcp.save() else { Issue.record("not a create"); return }
        #expect(create.config == ConnectorConfig(url: "https://mcp.example.com/sse", authHeader: "Authorization", authScheme: "Bearer") && create.credentials == nil)
        let bare = ConnectorDraft(new: .httpAPI, standing: viewer)
        #expect(ConnectorDraft(new: .httpAPI, standing: admin, home: "c1").whose == .channel("c1") && ConnectorDraft(new: .httpAPI, standing: member, home: "c1").whose == .yours)
        #expect(!bare.allowed && bare.offered.isEmpty)
    }

    /// An edit sends only what changed; a key set is said Set, never shown, and sent only where a new one is typed.
    @Test func anEditSendsOnlyWhatChanged() throws {
        let connector = try mcpConnector()
        var draft = ConnectorDraft(editing: connector, standing: admin)
        #expect(draft.keySet && draft.key.isEmpty && draft.address == "https://mcp.linear.app/sse" && draft.slug == "linear-mcp")
        #expect(!draft.changed && !draft.saves && !draft.holdsUnsaved)
        draft.name = "Linear Issues MCP"
        let renamed = draft.save()
        #expect(renamed == .change(connector.id, ConnectorChange(name: "Linear Issues MCP", expectedUpdatedAt: connector.updatedAt), personal: false))
        var keyed = ConnectorDraft(editing: connector, standing: admin)
        keyed.key = "new-key"
        let rekeyed = keyed.save()
        #expect(rekeyed == .change(connector.id, ConnectorChange(credentials: ["token": "new-key"], expectedUpdatedAt: connector.updatedAt), personal: false))
        var moved = ConnectorDraft(editing: connector, standing: admin)
        moved.address = "https://mcp.linear.app/v2"
        guard case let .change(_, change, _)? = moved.save() else { Issue.record("not a change"); return }
        #expect(change.config?.url == "https://mcp.linear.app/v2" && change.name == nil && change.credentials == nil)
        #expect(!ConnectorDraft(editing: connector, standing: member).allowed, "the company's is an admin's alone")
    }

    /// A key typed on an edit goes under the connector's own credential's name.
    @Test func aKeyIsSentUnderTheConnectorsOwnCredential() throws {
        let held = try mcpConnector()
        let renamed = Connector(
            id: held.id, slug: held.slug, name: held.name, provider: held.provider, scope: held.scope, status: held.status, config: held.config,
            credentialKeys: ["api_key"], updatedAt: held.updatedAt
        )
        var draft = ConnectorDraft(editing: renamed, standing: admin)
        draft.key = "k"
        let sent = draft.save()
        #expect(sent == .change(held.id, ConnectorChange(credentials: ["api_key": "k"], expectedUpdatedAt: held.updatedAt), personal: false))
    }

    /// Someone else's change read while the form holds one: what the person did not touch takes it, who wrote it is said, and a save
    /// asks before going over it.
    @Test func someoneElsesChangeIsTakenOrSaidBeforeItIsReplaced() throws {
        let held = try mcpConnector()
        func changed(name: String, url: String) -> Connector {
            Connector(
                id: held.id, slug: held.slug, name: name, provider: held.provider, scope: held.scope, status: held.status,
                config: ConnectorConfig(url: url, authHeader: "Authorization", authScheme: "Bearer"), credentialKeys: held.credentialKeys,
                updatedAt: Date(timeIntervalSince1970: 2_000_000_000), updatedBy: "bob"
            )
        }
        var draft = ConnectorDraft(editing: held, standing: admin)
        draft.name = "Mine"
        draft.arrived(changed(name: held.name, url: "https://theirs.example/sse"))
        #expect(draft.notice?.words == "bob changed this connector." && draft.address == "https://theirs.example/sse" && draft.name == "Mine", "their address taken, my name kept")
        let sent = draft.save(replacing: draft.notice)
        #expect(sent == .change(held.id, ConnectorChange(name: "Mine", expectedUpdatedAt: Date(timeIntervalSince1970: 2_000_000_000)), personal: false), "their address is not sent back")
        draft.saved(changed(name: "Mine", url: "https://theirs.example/sse"))
        #expect(draft.notice == nil && !draft.changed, "saved over theirs, there is nothing to replace")
        var clash = ConnectorDraft(editing: held, standing: admin)
        clash.address = "https://mine.example/sse"
        clash.arrived(changed(name: held.name, url: "https://theirs.example/sse"))
        #expect(clash.notice?.words == "bob changed this connector." && clash.address == "https://mine.example/sse")
        let held0 = clash.save()
        #expect(held0 == nil, "not without the person's word")
        let replaced = clash.save(replacing: clash.notice)
        guard case let .change(_, change, _)? = replaced else { Issue.record("not sent"); return }
        #expect(change.config?.url == "https://mine.example/sse")
        var agreed = ConnectorDraft(editing: held, standing: admin)
        agreed.address = "https://theirs.example/sse"
        agreed.arrived(changed(name: held.name, url: "https://theirs.example/sse"))
        #expect(agreed.notice == nil && !agreed.changed, "the same change on both sides leaves nothing to save")
        var same = ConnectorDraft(editing: held, standing: admin)
        same.arrived(held)
        #expect(same.notice == nil && !same.changed, "the same read changes nothing")
    }

    /// A save refused for someone else's write (the recorded `409`): who is said, the typed words stay, a save asks first, and Use
    /// theirs takes the connector as read since, whole.
    @Test func aSaveRefusedForTheirWriteSaysWhoAndKeepsWhatWasTyped() async throws {
        let held = try mcpConnector()
        var draft = ConnectorDraft(editing: held, standing: admin)
        draft.name = "Mine"
        draft.key = "typed"
        _ = draft.save()
        draft.refused(try await recordedConflict())
        #expect(draft.notice?.words == "Ada Lovelace changed this connector." && draft.refusal == nil && draft.step == .editing)
        #expect(draft.name == "Mine" && draft.key == "typed" && draft.save() == nil, "kept, and not replaced without the person's word")
        let fresh = Connector(
            id: held.id, slug: held.slug, name: "Theirs", provider: held.provider, scope: held.scope, status: held.status, config: held.config,
            credentialKeys: held.credentialKeys, updatedAt: Date(timeIntervalSince1970: 2_000_000_000), updatedBy: "fde_00000000000000000000000000000001"
        )
        draft.arrived(fresh)
        #expect(draft.notice?.words == "Ada Lovelace changed this connector." && draft.name == "Mine", "named as the refusal named them")
        var theirs = draft
        theirs.useTheirs()
        #expect(theirs.name == "Theirs" && theirs.key.isEmpty && theirs.notice == nil && !theirs.changed)
        guard case let .change(_, change, _)? = draft.save(replacing: draft.notice) else { Issue.record("not sent"); return }
        #expect(change.name == "Mine" && change.expectedUpdatedAt == fresh.updatedAt)
    }

    /// `held` as someone else left it `later` seconds on: at `url`, its key maybe another one, which nothing read says.
    private func theirs(_ held: Connector, later: TimeInterval = 60, url: String? = nil, by: String = "bob") -> Connector {
        var config = held.config
        if let url { config.url = url }
        return Connector(
            id: held.id, slug: held.slug, name: held.name, provider: held.provider, scope: held.scope, status: held.status, config: config,
            credentialKeys: held.credentialKeys, updatedAt: held.updatedAt?.addingTimeInterval(later), updatedBy: by
        )
    }

    /// A key typed is a change too: their write told while one is typed is said, though nothing read says what they changed, and a
    /// key is never sent to an address the person was not told of.
    @Test func theirWriteWhileAKeyIsTypedIsSaidBeforeTheKeyGoes() throws {
        let held = try mcpConnector()
        var rotated = ConnectorDraft(editing: held, standing: admin)
        rotated.key = "typed"
        rotated.arrived(theirs(held))
        #expect(rotated.notice != nil && rotated.key == "typed" && rotated.save() == nil, "their key is not replaced unsaid")
        var moved = ConnectorDraft(editing: held, standing: admin)
        moved.key = "typed"
        moved.arrived(theirs(held, url: "https://theirs.example/sse"))
        #expect(moved.notice != nil && moved.address == "https://theirs.example/sse" && moved.save() == nil, "not sent to their address unsaid")
        var clean = ConnectorDraft(editing: held, standing: admin)
        clean.arrived(theirs(held, url: "https://theirs.example/sse"))
        #expect(clean.notice == nil && !clean.changed && clean.address == "https://theirs.example/sse", "a form with nothing typed takes theirs")
    }

    /// A save refused for a write not read yet: Replace at once goes over the write the refusal told of, a key with the address it was
    /// typed under; there is nothing of theirs to use until it is read; and once read it is the same change, asked over already.
    @Test func untilTheirsIsReadReplaceGoesOverWhatTheRefusalToldOfAndUseTheirsWaits() throws {
        let held = try mcpConnector(), fresh = theirs(held, url: "https://theirs.example/sse", by: "ada")
        let at = try #require(fresh.updatedAt)
        var draft = ConnectorDraft(editing: held, standing: admin)
        draft.key = "typed"
        _ = draft.save()
        draft.refused(Self.conflict(RowMoved(updatedBy: "ada", updatedByName: "Ada Lovelace", updatedAt: at)))
        let told = try #require(draft.notice)
        #expect(!draft.usesTheirs)
        draft.useTheirs()
        #expect(draft.key == "typed" && draft.notice == told, "the copy held is not theirs")
        var now = draft
        let sent = now.save(replacing: told)
        let blind = ConnectorChange(config: held.config, credentials: ["token": "typed"], expectedUpdatedAt: at)
        #expect(sent == .change(held.id, blind, personal: false), "never sent to an address the person has not seen")
        draft.arrived(fresh)
        #expect(draft.notice == told && draft.usesTheirs && draft.address == "https://theirs.example/sse")
        let seen = draft.save(replacing: told)
        #expect(seen == .change(held.id, ConnectorChange(credentials: ["token": "typed"], expectedUpdatedAt: at), personal: false))
    }

    /// Replace says yes to one change: another read since is not it, and nothing is sent.
    @Test func replaceGoesOverOnlyTheChangeItWasAskedOver() throws {
        let held = try mcpConnector()
        var draft = ConnectorDraft(editing: held, standing: admin)
        draft.name = "Mine"
        draft.arrived(theirs(held, by: "ada"))
        let asked = try #require(draft.notice)
        draft.arrived(theirs(held, later: 120))
        #expect(draft.save(replacing: asked) == nil && draft.step == .editing && draft.notice?.words == "bob changed this connector.")
        #expect(draft.save(replacing: draft.notice) != nil)
        draft.unsent()
        #expect(draft.notice != nil, "a save that could not go is asked again")
    }

    /// A read landing while a save is on its way may be of that save: it waits for the answer, and is said only where the save did
    /// not take.
    @Test func whatIsReadWhileASaveIsOnItsWayWaitsForItsAnswer() throws {
        let held = try mcpConnector(), fresh = theirs(held)
        var draft = ConnectorDraft(editing: held, standing: admin)
        draft.name = "Mine"
        _ = draft.save()
        draft.arrived(fresh)
        #expect(draft.notice == nil && draft.editing == held)
        var refused = draft
        refused.refused(Self.conflict(RowMoved(updatedBy: "bob", updatedAt: try #require(fresh.updatedAt))))
        #expect(refused.notice?.words == "bob changed this connector." && refused.editing == fresh && refused.usesTheirs && refused.name == "Mine")
        draft.saved(theirs(held, later: 120))
        #expect(draft.notice == nil && draft.editing?.updatedAt == held.updatedAt?.addingTimeInterval(120))
    }

    private static func conflict(_ moved: RowMoved) -> SailError {
        .refused(Refusal(code: .known(.conflict), message: "Updated since.", moved: moved))
    }

    /// The person's own write from another device is told as theirs, read or refused for (the recorded `409`, by Ada).
    @Test func thePersonsOwnWriteFromAnotherDeviceIsToldAsTheirs() async throws {
        let held = try mcpConnector(), conflict = try await recordedConflict()
        var draft = ConnectorDraft(editing: held, standing: admin)
        draft.me = Myself(id: "fde_00000000000000000000000000000001", handle: "ada")
        draft.name = "Mine"
        var read = draft
        read.arrived(theirs(held, by: "ada"))
        #expect(read.notice?.words == "You changed this connector on another device.")
        _ = draft.save()
        draft.refused(conflict)
        #expect(draft.notice?.words == "You changed this connector on another device." && draft.notice?.mine == true)
        #expect(ConnectorWords.refusal(conflict, to: draft.me) == ConnectorWords.changedElsewhere && ConnectorWords.refusal(conflict) == "Ada Lovelace changed this connector.")
    }

    /// A `409` that gives no name says the handle it names them by, as a read of the connector does: the same change, asked over once.
    @Test func aRefusalWithNoNameSaysTheHandle() throws {
        let held = try mcpConnector(), fresh = theirs(held)
        var draft = ConnectorDraft(editing: held, standing: admin)
        draft.name = "Mine"
        _ = draft.save()
        let conflict = Self.conflict(RowMoved(updatedBy: "bob", updatedAt: try #require(fresh.updatedAt)))
        draft.refused(conflict)
        let told = draft.notice
        #expect(told?.words == "bob changed this connector." && ConnectorWords.refusal(conflict) == told?.words)
        draft.arrived(fresh)
        #expect(draft.notice == told)
    }

    /// The recorded `409` of a connector's save.
    private func recordedConflict() async throws -> SailError {
        let client = SailClient(transport: RecordedServer([try Exchange("refusal-connector-conflict", in: "wire-next")]), token: "tok")
        do throws(SailError) {
            _ = try await client.send(try .changeConnector("00000000-0000-7000-8000-000000000225", ConnectorChange(name: "Stale Name"), personal: false))
        } catch {
            return error
        }
        throw GoldenError(reason: "the recorded conflict was answered")
    }

    /// A read from before the person's own write, landing after it, is no one's change.
    @Test func anEarlierCopyLandingLateIsIgnored() throws {
        let held = try mcpConnector()
        var draft = ConnectorDraft(editing: held, standing: admin)
        draft.name = "Mine"
        draft.arrived(theirs(held, later: -60, url: "https://old.example/sse"))
        #expect(draft.notice == nil && draft.address == held.config.url && draft.editing?.updatedAt == held.updatedAt)
    }

    /// The tools a test found go back with a change of the header, leave with a change of address, and are no one's change.
    @Test func theToolsATestFoundGoBackAsReadAndAreNobodysChange() throws {
        let tested = try ConfigurePanelModelTests.read(.testConnector("c", personal: false), "connector-mcp-tested-ok", in: "wire-next").connector
        var draft = ConnectorDraft(editing: tested, standing: admin)
        #expect(!draft.changed)
        draft.header = "X-Key"
        let found = Connector(
            id: tested.id, slug: tested.slug, name: tested.name, provider: tested.provider, scope: tested.scope, status: tested.status,
            config: ConnectorConfig(url: tested.config.url, authHeader: "Authorization", authScheme: "Bearer"), credentialKeys: tested.credentialKeys,
            updatedAt: tested.updatedAt
        )
        var retested = draft
        retested.arrived(found)
        #expect(retested.notice == nil, "a test's tools are not someone's change")
        guard case let .change(_, kept, _)? = draft.save() else { Issue.record("not sent"); return }
        #expect(kept.config?.cachedTools == tested.config.cachedTools)
        var moved = ConnectorDraft(editing: tested, standing: admin)
        moved.address = "https://other.example/mcp"
        guard case let .change(_, change, _)? = moved.save() else { Issue.record("not sent"); return }
        #expect(change.config?.url == "https://other.example/mcp" && change.config?.cachedTools == nil)
    }

    @Test func anOAuthConnectorIsEditedByItsNameAlone() throws {
        let google = try ConfigurePanelModelTests.read(try .completeOAuth(OAuthCompletion(state: "s", code: "c"), personal: false), "connector-oauth-complete")
        var draft = ConnectorDraft(editing: google, standing: admin)
        #expect(draft.fields == [.name] && draft.valid)
        draft.name = "Google"
        let renamed = draft.save()
        #expect(renamed == .change(google.id, ConnectorChange(name: "Google", expectedUpdatedAt: google.updatedAt), personal: false))
    }

    /// A refusal lands on the field it names, by its last part; one naming no field of the form, or none, is said under it.
    @Test func aRefusalLandsOnItsField() throws {
        var draft = ConnectorDraft(new: .httpAPI, preset: try plugin("stripe"), standing: admin)
        _ = draft.save()
        let fields = [FieldError(field: "config.allowed_hosts", message: "Not a public host."), FieldError(field: "slug", message: "Taken.")]
        draft.refused(.refused(Refusal(code: .known(.invalidRequest), message: "Invalid.", fieldErrors: fields)))
        #expect(draft.refusals == [.hosts: FieldProblem("Not a public host."), .slug: FieldProblem("Taken.")] && draft.refusal == nil && draft.step == .editing)
        draft.hosts = "api.stripe.com, files.stripe.com"
        #expect(draft.refusals == [.slug: FieldProblem("Taken.")], "typing in a field lets its refusal go")
        draft.name = "Stripe two"
        #expect(draft.refusals.isEmpty, "the name makes the slug")
        _ = draft.save()
        draft.refused(.refused(Refusal(code: .known(.invalidRequest), message: "Invalid.", fieldErrors: [FieldError(field: "weird", message: "Odd.")])))
        #expect(draft.refusal == FieldProblem("Odd.") && draft.refusals.isEmpty)
        _ = draft.save()
        draft.refused(.refused(Refusal(code: .known(.forbiddenAdminOnly), message: "Only an admin may manage people.")))
        #expect(draft.refusal == FieldProblem("Only an admin may manage people."))
        _ = draft.save()
        draft.refused(.refused(Refusal(code: .known(.invalidRequest), message: "Whole.", fieldErrors: [FieldError(field: "url", message: "Bad address.")])))
        #expect(draft.refusals == [.address: FieldProblem("Bad address.")] && draft.refusal == nil)
        #expect(["auth_header": ConnectorDraft.Field.header, "auth_scheme": .scheme, "credentials.token": .key, "channel_id": .channel, "name": .name].allSatisfy { ConnectorDraftFieldProbe.field($0.key) == $0.value })
    }

    @Test func theOAuthAppIsSetWithItsSecretWriteOnly() throws {
        var draft = OAuthAppDraft(provider: .googleWorkspace, standing: admin)
        #expect(draft.step == .reading && !draft.saves && !draft.holdsUnsaved)
        draft.read(.success(try ConfigurePanelModelTests.read(.oauthApps, "connector-oauth-apps")))
        #expect(draft.clientID == "sail-google-client-id" && draft.secretSet && draft.secret.isEmpty && draft.redirect == "https://sail.example.com")
        draft.redirect = " "
        #expect(draft.redirectRefusal == "Enter the address" && !draft.valid, "an address held is never blanked silently")
        draft.redirect = "https://sail.example.com"
        #expect(draft.redirectRefusal == nil)
        #expect(!draft.changed && draft.deletes)
        draft.secret = "new-secret"
        let set = draft.save()
        #expect(set == OAuthAppChange(clientID: "sail-google-client-id", clientSecret: "new-secret", redirectBaseURL: "https://sail.example.com"))
        draft.saved(.failure(.refused(Refusal(code: .known(.invalidRequest), message: "No."))))
        #expect(draft.refusal == FieldProblem("No.") && draft.step == .editing && draft.secret == "new-secret")
        _ = draft.save()
        draft.unsent()
        #expect(draft.step == .editing && draft.secret == "new-secret")
        draft.unsent()
        #expect(draft.step == .editing)
        draft.secret = "newer"
        #expect(draft.refusal == nil)
        let reflected = [String(describing: draft), String(reflecting: draft), String(describing: Mirror(reflecting: draft).children.map(\.value))]
        let leaked = reflected.contains { $0.contains("newer") }
        #expect(!leaked, "the form never describes its secret")
        _ = draft.save()
        draft.saved(.success(try ConfigurePanelModelTests.read(try .setOAuthApp(.googleWorkspace, OAuthAppChange(clientID: "x")), "connector-oauth-app-put")))
        #expect(draft.secret.isEmpty && draft.step == .editing && !draft.changed)
        let first = draft.delete(), second = draft.delete()
        #expect(first && draft.step == .deleting && !second)
        draft.deleted(.success(NoContent()))
        #expect(draft.app == nil && draft.clientID.isEmpty && !draft.deletes)
    }

    @Test func aNewOAuthAppNeedsItsSecretAndOnlyAnAdminSetsOne() throws {
        var draft = OAuthAppDraft(provider: .microsoft365, standing: admin)
        draft.read(.success(try ConfigurePanelModelTests.read(.oauthApps, "connector-oauth-apps")))
        #expect(draft.app == nil && !draft.deletes, "Google's app is not Microsoft's")
        draft.clientID = "ms-client"
        #expect(!draft.valid)
        draft.secret = "s"
        let set = draft.save()
        #expect(set == OAuthAppChange(clientID: "ms-client", clientSecret: "s"))
        draft.deleted(.failure(.unreachable("down")))
        #expect(draft.refusal == FieldProblem(SailError.unreachable("down").description))
        var unread = OAuthAppDraft(provider: .googleWorkspace, standing: member)
        unread.read(.failure(.refused(Refusal(code: .known(.forbiddenAdminOnly), message: "Only an admin may manage people."))))
        #expect(unread.unread == "Only an admin may manage people." && !unread.allowed)
    }

    @Test func aNewFormHoldsOnlyWhatThePersonTypedAndAWriteOnlyFieldSaysSetNeverItsValue() throws {
        let catalog: PluginCatalog = try ConfigurePanelModelTests.read(.pluginCatalog, "plugins-catalog")
        let github = try #require(catalog.plugins.first { $0.id == "github" }), mcp = try #require(catalog.plugins.first { $0.id == "custom-mcp" })
        var preset = ConnectorDraft(new: .httpAPI, preset: github, standing: admin)
        #expect(preset.name == "GitHub" && !preset.holdsUnsaved && preset.asksWhose, "a preset's own name and hosts are not the person's to lose")
        #expect(preset.keyPrompt == github.credentialHint)
        preset.scheme = "token"
        #expect(preset.holdsUnsaved)
        var server = ConnectorDraft(new: .customMCP, preset: mcp, standing: AgentsStanding(admin: false, writes: true))
        #expect(!server.holdsUnsaved && !server.asksWhose, "the person's own alone: whose is not asked")
        let google = try #require(catalog.plugins.first { $0.id == "google-workspace" })
        #expect(ConnectorSignInSetup(google, in: catalog, standing: admin).asksWhose && !ConnectorSignInSetup(google, in: catalog, standing: member).asksWhose)
        let companyOnly = Plugin(
            id: "company-only", name: "Company only", description: "", category: google.category, provider: google.provider, oauth: true,
            supportedScopes: [.known(.company)]
        )
        var one = ConnectorSignInSetup(companyOnly, in: catalog, standing: admin)
        #expect(one.offered == [.company] && !one.asksWhose, "one choice that names no channel: nothing is asked")
        one.whose = .channel(nil)
        #expect(one.asksWhose, "a channel's asks which")
        server.address = "https://mcp.example.com/sse"
        #expect(server.holdsUnsaved, "an address typed is something to lose")
        let stripe = try #require(try ConfigurePanelModelTests.read(.connectors, "connectors-list").connectors.first { $0.slug == "stripe" })
        let edit = ConnectorDraft(editing: stripe, standing: admin)
        #expect(edit.keyPrompt == "Set. Type a new key to replace it" && !edit.asksWhose && !edit.holdsUnsaved)
        var app = OAuthAppDraft(provider: .googleWorkspace, standing: admin)
        #expect(app.secretPrompt == ConnectorWords.secretPrompt)
        app.read(.success(try ConfigurePanelModelTests.read(.oauthApps, "connector-oauth-apps")))
        #expect(app.secretPrompt == "Set. Type a new secret to replace it")
    }
}

/// The draft's field naming, reached through its refusal (the mapping is internal).
private enum ConnectorDraftFieldProbe {
    static func field(_ named: String) -> ConnectorDraft.Field? {
        var draft = ConnectorDraft(new: .customMCP, standing: AgentsStanding(admin: true, writes: true))
        draft.name = "n"
        draft.address = "https://x.example"
        _ = draft.save()
        draft.refused(.refused(Refusal(code: .known(.invalidRequest), message: "m", fieldErrors: [FieldError(field: named, message: "x")])))
        return draft.refusals.keys.first
    }
}
