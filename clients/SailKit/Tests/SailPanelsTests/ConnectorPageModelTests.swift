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
        #expect(page.tools.count == 20 && Set(page.tools.map(\.id)).count == 20 && page.othersSaid == nil)
        let read = try #require(page.tools.first { $0.id == "gmail.read" })
        #expect(read.title == "Read mail" && read.policy == .auto && read.said == "Without asking" && read.picks == [.auto, .askInbox, .deny])
        let send = try #require(page.tools.first { $0.id == "gmail.send" })
        #expect(send.policy == .deny && send.picks == [.askInbox, .deny], "send always asks: never Without asking")
        let draft = try #require(page.tools.first { $0.id == "gmail.draft" })
        #expect(draft.policy == .askInbox && draft.said == "Asks in Inbox", "a tool that writes, named by no policy, asks")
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

    /// An MCP server tested: a row a tool it found, each saying what it does and what the server would do with it now; a `prefix*`
    /// policy takes the tools it names, and what no policy names runs without asking only where the tool only reads.
    @Test func aTestedMCPServersToolsEachHaveARow() throws {
        func tested(_ policies: [String: String]) throws -> Connector {
            try ConfigurePanelModelTests.read(.testConnector("c", personal: false), "connector-mcp-tested-ok", in: "wire-next") { body in
                var connector = body["connector"] as? [String: Any] ?? [:]
                connector["tool_policies"] = policies
                body["connector"] = connector
            }.connector
        }
        func page(_ connector: Connector) -> ConnectorPageModel {
            ConnectorPageModel(connector.id, read: .read([connector]), personal: .read([]), standing: admin)
        }
        let bare = page(try tested([:]))
        #expect(bare.tools.map(\.title) == ["list_issues", "create_issue"] && bare.othersSaid == ConnectorWords.othersAsk)
        #expect(bare.tools.map(\.detail) == ["Search issues in Linear", "Create a Linear issue"])
        #expect(bare.tools.map(\.policy) == [.askInbox, .askInbox])
        let starred = page(try tested(["*": "deny", "create_*": "auto"]))
        #expect(starred.tools.map(\.id) == ["list_issues", "create_issue", "*", "create_*"] && starred.othersSaid == nil)
        #expect(starred.tools.prefix(2).map(\.policy) == [.deny, .auto], "the longest prefix takes a tool")
        let connector = try tested(["create_issue": "deny"])
        let picked = page(connector).pick("list_issues", to: .auto, writing: false, fresh: nil)
        let policies: [String: Open<ToolPolicy>] = ["create_issue": .known(.deny), "list_issues": .known(.auto)]
        #expect(picked == .send(ConnectorChange(toolPolicies: policies, expectedUpdatedAt: connector.updatedAt)))
    }

    /// `connector`'s page as an admin sees it.
    private func page(_ connector: Connector) -> ConnectorPageModel {
        ConnectorPageModel(connector.id, read: .read([connector]), personal: .read([]), standing: admin)
    }

    private func google(_ policies: [String: String]) throws -> Connector {
        try ConfigurePanelModelTests.read(try .completeOAuth(OAuthCompletion(state: "s", code: "c"), personal: false), "connector-oauth-complete") { $0["tool_policies"] = policies }
    }

    private func tested(_ policies: [String: String], tools: [[String: Any]]? = nil) throws -> Connector {
        try ConfigurePanelModelTests.read(.testConnector("c", personal: false), "connector-mcp-tested-ok", in: "wire-next") { body in
            var connector = body["connector"] as? [String: Any] ?? [:]
            connector["tool_policies"] = policies
            if let tools, var config = connector["config"] as? [String: Any] {
                config["cached_tools"] = tools
                connector["config"] = config
            }
            body["connector"] = connector
        }.connector
    }

    private func http(_ policies: [String: String]) throws -> Connector {
        try ConfigurePanelModelTests.read(try .createConnector(ConnectorCreate(slug: "s", name: "n", provider: .httpAPI), personal: false), "connector-company-created") { $0["tool_policies"] = policies }
    }

    /// What each tool's row says is what the server would do, whatever its provider: a tool named by nothing runs without asking
    /// where it only reads and asks where it writes; `*` and a prefix take the tools they name; and send asks even where it is
    /// let run.
    @Test func everyProvidersToolsSayWhatTheServerWouldDo() throws {
        func said(_ connector: Connector, _ tool: String) -> ToolPolicy? {
            page(connector).tools.first { $0.id == tool }?.policy
        }
        let bare = try google([:])
        #expect(said(bare, "gmail.read") == .auto && said(bare, "sheets.read") == .auto && said(bare, "sheets.write") == .askInbox && said(bare, "gmail.send") == .askInbox)
        let starred = try google(["*": "deny", "gmail.*": "auto", "gmail.draft": "ask_inbox"])
        #expect(said(starred, "sheets.read") == .deny && said(starred, "gmail.search") == .auto && said(starred, "gmail.draft") == .askInbox)
        #expect(said(starred, "gmail.send") == .askInbox, "send always asks, let run or not")
        let denied = try http(["*": "deny"]), run = try http(["*": "auto"]), reads = try http(["*": "deny", Connector.httpRead: "auto"])
        #expect(said(denied, Connector.httpRead) == .deny && said(run, Connector.httpWrite) == .auto && said(reads, Connector.httpRead) == .auto)
    }

    /// Of two tools an MCP server lists under one name the first is the one the server judges by; and a default its policies hold
    /// is what every other tool does, so nothing says they ask.
    @Test func theFirstOfTwoToolsOfANameAndTheDefaultAreWhatTheServerGoesBy() throws {
        let twice = [["name": "sync", "description": "Writes", "read_only": false], ["name": "sync", "description": "Reads", "read_only": true]] as [[String: Any]]
        let doubled = page(try tested([:], tools: twice))
        #expect(doubled.tools.map(\.policy) == [.askInbox])
        let defaulted = page(try tested(["default": "deny"]))
        #expect(defaulted.tools.map(\.policy) == [.deny, .deny, .deny] && defaulted.tools.last?.title == ConnectorWords.everyOtherTool && defaulted.othersSaid == nil)
    }

    /// A policy the server keeps for a custom MCP tool's writes goes before the tool's own name: the row says it, and a pick takes
    /// its place, so what is picked is what the server does.
    @Test func aPolicyOfACustomMcpToolsWritesIsWhatItsRowSaysAndAPickTakesItsPlace() throws {
        let connector = try tested(["list_issues:write": "deny", "list_issues": "auto"])
        let page = page(connector)
        #expect(page.tools.map(\.id) == ["list_issues", "create_issue"] && page.tools.first?.policy == .deny)
        let picked = page.pick("list_issues", to: .askInbox, writing: false, fresh: nil)
        #expect(picked == .send(ConnectorChange(toolPolicies: ["list_issues": .known(.askInbox)], expectedUpdatedAt: connector.updatedAt)))
    }

    /// A pick is judged against the policies as they are now: one a pattern gives already sends nothing, and one that says what the
    /// page showed is still asked where someone else changed the pattern since.
    @Test func aPickIsJudgedByWhatTheServerWouldDoNow() throws {
        let drawn = try google(["gmail.*": "auto"]), page = page(drawn)
        #expect(page.pick("gmail.search", to: .auto, writing: false, fresh: drawn) == nil, "the pattern lets it run already")
        #expect(page.pick("gmail.search", to: .deny, writing: false, fresh: drawn) == .send(ConnectorChange(toolPolicies: ["gmail.*": .known(.auto), "gmail.search": .known(.deny)], expectedUpdatedAt: drawn.updatedAt)))
        let fresh = try google(["gmail.*": "deny"])
        let change = ConnectorChange(toolPolicies: ["gmail.*": .known(.deny), "gmail.search": .known(.auto)], expectedUpdatedAt: fresh.updatedAt)
        #expect(page.pick("gmail.search", to: .auto, writing: false, fresh: fresh) == .asks("Ada Lovelace changed this connector.", change))
        #expect(page.pick("gmail.search", to: .deny, writing: false, fresh: fresh) == nil, "theirs is what was picked")
    }

    /// A pick sends the policies whole with that tool's set; while it goes the row says what was asked, busy; refused, its words.
    @Test func aPickSendsThePoliciesWholeAndShowsWhatItAsked() throws {
        let lapsed = try google()
        let page = ConnectorPageModel(lapsed.id, read: .read([lapsed]), personal: .read([]), standing: admin)
        let picked = page.pick("gmail.draft", to: .deny, writing: false, fresh: lapsed)
        let drafted: [String: Open<ToolPolicy>] = ["gmail.read": .known(.auto), "gmail.send": .known(.deny), "gmail.draft": .known(.deny)]
        #expect(picked == .send(ConnectorChange(toolPolicies: drafted, expectedUpdatedAt: lapsed.updatedAt)))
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
            body["updated_by_name"] = nil
        }
        let other = page.pick("gmail.draft", to: .deny, writing: false, fresh: fresh)
        #expect(other == .send(ConnectorChange(toolPolicies: ["gmail.read": .known(.deny), "gmail.send": .known(.deny), "gmail.draft": .known(.deny)], expectedUpdatedAt: fresh.updatedAt)), "their tightening is kept")
        let same = page.pick("gmail.read", to: .askInbox, writing: false, fresh: fresh)
        #expect(same == .asks("bob changed this connector.", ConnectorChange(toolPolicies: ["gmail.read": .known(.askInbox), "gmail.send": .known(.deny)], expectedUpdatedAt: fresh.updatedAt)))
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
        #expect(page.pick(Connector.httpWrite, to: .askInbox, writing: false, fresh: nil) == .send(ConnectorChange(toolPolicies: [Connector.httpWrite: .known(.askInbox)], expectedUpdatedAt: odd.updatedAt)))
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
