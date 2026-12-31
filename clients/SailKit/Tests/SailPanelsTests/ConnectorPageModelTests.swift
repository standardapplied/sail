import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailSession
import Testing

private let admin = AgentsStanding(admin: true, writes: true)
private let member = AgentsStanding(admin: false, writes: true)

/// A connector's page (drawing `ConnectorPage`), the catalog Connectors' "+" opens, and the sign-in a new OAuth connector starts with.
@Suite struct ConnectorPageModelTests {
    private func company() throws -> [Connector] {
        try ConfigurePanelModelTests.read(.connectors, "connectors-list").connectors
    }

    private func mine() throws -> [Connector] {
        try ConfigurePanelModelTests.read(.personalConnectors, "me-connectors").connectors
    }

    private func google(status: String = "needs_reauth") throws -> Connector {
        try ConfigurePanelModelTests.read(try .completeOAuth(OAuthCompletion(state: "s", code: "c"), personal: false), "connector-oauth-complete") { body in
            body["status"] = status
            body["tool_policies"] = ["gmail.read": "auto", "gmail.send": "deny"]
        }
    }

    private func catalog() throws -> PluginCatalog {
        try ConfigurePanelModelTests.read(.pluginCatalog, "plugins-catalog")
    }

    @Test func aLapsedSignInNeedsYouAndOffersSignInAgainToWhoManagesIt() throws {
        let lapsed = try google()
        let page = ConnectorPageModel(lapsed.id, read: .read([lapsed]), personal: .read([]), standing: admin)
        #expect(page.state == .shown && page.title == "Company Google Workspace" && page.whose == "Company connector")
        #expect(page.needsYou && page.signsInAgain && page.manages)
        #expect(page.signedInAs == "ada@standardapplied.com" && page.foot == ConnectorWords.keptOnServerSignIn)
        #expect(page.tools.count == 13 && page.othersSaid == nil)
        let read = try #require(page.tools.first { $0.id == "gmail.read" })
        #expect(read.title == "Read mail" && read.policy == .auto && read.said == "Without asking" && read.picks == [.auto, .askInbox, .deny])
        let send = try #require(page.tools.first { $0.id == "gmail.send" })
        #expect(send.policy == .deny && send.picks == [.askInbox, .deny], "send always asks: never Without asking")
        let draft = try #require(page.tools.first { $0.id == "gmail.draft" })
        #expect(draft.policy == .askInbox && draft.said == "Asks in Inbox", "a tool named by no policy asks: the server fails closed")
        let read0 = ConnectorPageModel(lapsed.id, read: .read([lapsed]), personal: .read([]), standing: member)
        #expect(read0.needsYou && !read0.signsInAgain && !read0.manages, "a member sees it needs someone, with nothing to press")
        let fine = try google(status: "connected")
        #expect(!ConnectorPageModel(fine.id, read: .read([fine]), personal: .read([]), standing: admin).signsInAgain)
    }

    @Test func anHTTPAPIsToolsAreItsReadsAndWritesAndAChannelsSaysWhose() throws {
        let linear = try #require(try company().first { $0.slug == "linear" })
        let page = ConnectorPageModel(linear.id, read: .read(try company()), personal: .read([]), standing: admin, channelNames: [linear.channelID ?? "": "ops"])
        #expect(page.whose == "# ops connector" && page.foot == ConnectorWords.keptOnServerKey && page.signedInAs == nil)
        #expect(page.tools.map(\.title) == ["Read", "Make changes"] && page.tools.map(\.policy) == [.auto, .askInbox])
        #expect(ConnectorPageModel(linear.id, read: .read(try company()), personal: .read([]), standing: admin).whose == "Channel connector")
        let own = try #require(try mine().first)
        let yours = ConnectorPageModel(own.id, read: .read(try company()), personal: .read(try mine()), standing: member)
        #expect(yours.whose == "Your connector" && yours.manages, "the person's own are theirs to manage")
    }

    @Test func anMCPServersToolsAreThoseItsPoliciesNameAndTheRestAskSaid() throws {
        let mcp = try ConfigurePanelModelTests.read(try .createConnector(ConnectorCreate(slug: "s", name: "n", provider: .customMCP), personal: false), "connector-mcp-created")
        let page = ConnectorPageModel(mcp.id, read: .read([mcp]), personal: .read([]), standing: admin)
        #expect(page.tools.map(\.id) == ["create_*", "list_*"] && page.othersSaid == ConnectorWords.othersAsk)
        let starred = try ConfigurePanelModelTests.read(try .createConnector(ConnectorCreate(slug: "s", name: "n", provider: .customMCP), personal: false), "connector-mcp-created") {
            $0["tool_policies"] = ["*": "deny"]
        }
        let all = ConnectorPageModel(starred.id, read: .read([starred]), personal: .read([]), standing: admin)
        #expect(all.othersSaid == nil && all.tools.map(\.title) == ["Every other tool"])
    }

    /// A pick sends the policies whole with that tool's set; while it goes the row says what was asked, busy; refused, its words.
    @Test func aPickSendsThePoliciesWholeAndShowsWhatItAsked() throws {
        let lapsed = try google()
        let page = ConnectorPageModel(lapsed.id, read: .read([lapsed]), personal: .read([]), standing: admin)
        let picked = page.pick("gmail.draft", to: .deny, writing: false, fresh: lapsed)
        #expect(picked == .send(ConnectorChange(toolPolicies: ["gmail.read": .known(.auto), "gmail.send": .known(.deny), "gmail.draft": .known(.deny)])))
        #expect(page.pick("gmail.read", to: .auto, writing: false, fresh: nil) == nil, "what it holds already sends nothing")
        #expect(page.pick("gmail.send", to: .auto, writing: false, fresh: nil) == nil, "nor what it may not be")
        #expect(page.pick("gmail.draft", to: .deny, writing: true, fresh: nil) == nil, "nor while a write is on its way")
        #expect(ConnectorPageModel(lapsed.id, read: .read([lapsed]), personal: .read([]), standing: member).pick("gmail.draft", to: .deny, writing: false, fresh: nil) == nil)
        let going = ConnectorPageModel(lapsed.id, read: .read([lapsed]), personal: .read([]), standing: admin, policyWrite: ToolPolicyWrite(tool: "gmail.draft", policy: .deny))
        let row = try #require(going.tools.first { $0.id == "gmail.draft" })
        #expect(row.busy && row.policy == .deny && row.refusal == nil)
        let refused = ConnectorPageModel(
            lapsed.id, read: .read([lapsed]), personal: .read([]), standing: admin, policyWrite: ToolPolicyWrite(tool: "gmail.draft", policy: .deny, refusal: "No.")
        )
        let back = try #require(refused.tools.first { $0.id == "gmail.draft" })
        #expect(!back.busy && back.policy == .askInbox && back.refusal == "No.", "refused, it says what it holds, and why")
    }

    /// Someone else changed the policies after the page was drawn: a pick of another tool is sent over their whole fresh map, so
    /// theirs is kept; a pick of the same tool they changed says who changed it and asks first.
    @Test func aPickAfterSomeoneElsesChangeKeepsTheirsAndAsksBeforeReplacingTheSameTool() throws {
        let drawn = try google()
        let page = ConnectorPageModel(drawn.id, read: .read([drawn]), personal: .read([]), standing: admin)
        let fresh = try ConfigurePanelModelTests.read(try .completeOAuth(OAuthCompletion(state: "s", code: "c"), personal: false), "connector-oauth-complete") { body in
            body["status"] = "needs_reauth"
            body["tool_policies"] = ["gmail.read": "deny", "gmail.send": "deny"]
            body["updated_at"] = "2026-11-11T13:00:00.000Z"
            body["updated_by"] = "bob"
        }
        let other = page.pick("gmail.draft", to: .deny, writing: false, fresh: fresh)
        #expect(other == .send(ConnectorChange(toolPolicies: ["gmail.read": .known(.deny), "gmail.send": .known(.deny), "gmail.draft": .known(.deny)])), "their tightening is kept")
        let same = page.pick("gmail.read", to: .askInbox, writing: false, fresh: fresh)
        #expect(same == .asks("bob changed this connector.", ConnectorChange(toolPolicies: ["gmail.read": .known(.askInbox), "gmail.send": .known(.deny)])))
        #expect(ConnectorWords.changedBy(nil) == "Someone changed this connector.")
    }

    /// A word a newer server sent is said as it came, and the person may still choose the default explicitly.
    @Test func aPolicyThisAppDoesNotKnowIsSaidAndTheDefaultMayBeChosen() throws {
        let odd = try ConfigurePanelModelTests.read(try .createConnector(ConnectorCreate(slug: "s", name: "n", provider: .httpAPI), personal: false), "connector-company-created") {
            $0["tool_policies"] = ["request:write": "ask_owner"]
        }
        let page = ConnectorPageModel(odd.id, read: .read([odd]), personal: .read([]), standing: admin)
        let row = try #require(page.tools.first { $0.id == Connector.httpWrite })
        #expect(row.policy == nil && row.said == "Ask owner")
        #expect(page.pick(Connector.httpWrite, to: .askInbox, writing: false, fresh: nil) == .send(ConnectorChange(toolPolicies: [Connector.httpWrite: .known(.askInbox)])))
    }

    @Test func itIsReadFailedOrGoneAsItsListsAre() throws {
        #expect(ConnectorPageModel("x", read: nil, personal: .read([]), standing: admin).state == .reading)
        let failed = SailError.unreachable("down")
        #expect(ConnectorPageModel("x", read: .failed(failed), personal: .read([]), standing: admin).state == .failed(failed.description, mayTryAgain: failed.mayTryAgain))
        #expect(ConnectorPageModel("x", read: .read(try company()), personal: .read([]), standing: admin).state == .gone)
        let gone = ConnectorPageModel("x", read: .read([]), personal: .read([]), standing: admin)
        #expect(gone.tools.isEmpty && gone.foot == nil && !gone.manages && gone.title.isEmpty)
    }

    @Test func aTestSaysWhatItFoundOrTheServersWordsInPlace() throws {
        let ok = try ConfigurePanelModelTests.read(.testConnector("c", personal: false), "connector-tested-ok")
        let failed = try ConfigurePanelModelTests.read(.testConnector("c", personal: false), "connector-tested-failed")
        #expect(ConnectorTestState.landed(.success(ok)) == .worked("It works. 1 tool found."))
        #expect(ConnectorTestState.landed(.success(failed)) == .failed("Connector is disabled."))
        #expect(ConnectorTestState.landed(.failure(.unreachable("down"))) == .failed(SailError.unreachable("down").description))
        let mute = ConnectorTest(ok: false, error: " ", toolsDiscovered: 0, checkedAt: ok.checkedAt, connector: ok.connector)
        #expect(ConnectorTestState.landed(.success(mute)) == .failed("The test failed."), "no words from the server: no status code either")
        #expect(ConnectorWords.worked(tools: 0) == "It works." && ConnectorWords.worked(tools: 4) == "It works. 4 tools found.")
        let stripe = try #require(try company().first { $0.slug == "stripe" })
        let page = ConnectorPageModel(stripe.id, read: .read(try company()), personal: .read([]), standing: member, test: .testing)
        #expect(page.test == .idle, "one who does not manage it is offered no test")
    }

    @Test func theCatalogOffersWhatThePersonMayAddInThreeParts() throws {
        let model = ConnectorCatalogModel(try catalog(), standing: admin)
        #expect(model.sections.map(\.title) == ["Sign in", "With a key", "Your own"])
        #expect(model.sections.first?.rows.map(\.title) == ["Google Workspace", "Microsoft 365"])
        #expect(model.sections.first?.rows.map(\.note) == [nil, "Not set up"])
        #expect(model.sections.last?.rows.map(\.id) == ["custom-mcp", "custom-http-api"])
        #expect(model.sections.map(\.rows.count) == [2, 9, 2])
        #expect(ConnectorCatalogModel(try catalog(), standing: AgentsStanding(admin: false, writes: false)).sections.isEmpty)
    }

    @Test func aSignInSaysPlainlyWhenItsAppIsNotSetUpAndWhoMaySetIt() throws {
        let catalog = try catalog()
        let microsoft = try #require(catalog.plugins.first { $0.id == "microsoft-365" })
        let forAdmin = ConnectorSignInSetup(microsoft, in: catalog, standing: admin)
        #expect(!forAdmin.configured && forAdmin.setsUp && !forAdmin.starts && forAdmin.start == nil)
        #expect(forAdmin.notSetUpSaid == "Microsoft 365 is not set up on this server yet.")
        #expect(ConnectorSignInSetup(microsoft, in: catalog, standing: admin, home: "c1").whose == .channel("c1") && forAdmin.whose == .company)
        #expect(ConnectorSignInSetup(microsoft, in: catalog, standing: member, home: "c1").whose == .yours, "one who may make no channel's starts as theirs")
        let forMember = ConnectorSignInSetup(microsoft, in: catalog, standing: member)
        #expect(!forMember.setsUp && forMember.notSetUpSaid == "Microsoft 365 is not set up on this server yet. Ask an admin to set it up.")
        let google = try #require(catalog.plugins.first { $0.id == "google-workspace" })
        var setup = ConnectorSignInSetup(google, in: catalog, standing: admin)
        #expect(setup.offered == [.company, .channel(nil), .yours] && setup.whose == .company && setup.notSetUpSaid == nil)
        #expect(setup.start == .new(.googleWorkspace, slug: "google-workspace", name: "Google Workspace"))
        setup.whose = .channel(nil)
        #expect(!setup.starts)
        setup.whose = .channel("ops")
        #expect(setup.start == .new(.googleWorkspace, slug: "google-workspace", name: "Google Workspace", channel: "ops"))
        let github = try #require(catalog.plugins.first { $0.id == "github" })
        #expect(ConnectorCatalogModel.configured(github, in: catalog) && !ConnectorSignInSetup(github, in: catalog, standing: admin).starts, "no OAuth, no sign-in")
    }

    @Test func aConnectorsFactsAreItsStateWhatItReachesAndNothingOfItsCredential() throws {
        let stripe = try #require(try ConfigurePanelModelTests.read(.connectors, "connectors-list").connectors.first { $0.slug == "stripe" })
        let page = ConnectorPageModel(stripe.id, read: .read([stripe]), personal: .read([]), standing: admin)
        #expect(page.facts.map(\.title) == [ConnectorWords.status, ConnectorWords.kind, ConnectorWords.hosts])
        #expect(page.facts.map(\.value) == [ConnectorWords.connected, FoundationWords.httpAPI, "api.stripe.com"])
        let google: Connector = try ConfigurePanelModelTests.read(try .completeOAuth(OAuthCompletion(state: "s", code: "c"), personal: false), "connector-oauth-complete") { $0["status"] = "needs_reauth" }
        let lapsed = ConnectorPageModel(google.id, read: .read([google]), personal: .read([]), standing: admin)
        #expect(lapsed.needsYou && lapsed.facts.map(\.title) == [ConnectorWords.kind, ConnectorWords.signedInAs], "that it needs the person is said over its facts")
        #expect(ConnectorPageModel("gone", read: .read([]), personal: .read([]), standing: admin).facts.isEmpty)
        #expect(!page.facts.contains { $0.value.contains("token") }, "the name its key is kept under is no fact of its page")
    }
}
