import Foundation
import Observation
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
import SailPanels
import SailSession
@testable import SailShell
import Synchronization
import Testing

/// Configure ▸ Connectors' writes on the Mac, with no window and no browser: the catalog, a connector's page with its test, its
/// tools' picks, Delete and Sign in again, a new connector's sign-in and its form, an edit that hears someone else's change, and a
/// provider's OAuth app; each write sent once to the store it was asked of and answered only to the page that asked it, whatever
/// happened meanwhile (the page left, another person signed in, a sign-in put away). The answers are the server's recorded ones; the
/// provider's page is a script over the one wait the real presenter uses; every key and secret here is made up.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ConfigureConnectorTests {
    typealias Bench = ConfigureTests.Bench

    static let stripe = "00000000-0000-7000-8000-000000000095", linear = "00000000-0000-7000-8000-000000000096"
    static let own = "00000000-0000-7000-8000-000000000097", google = "00000000-0000-7000-8000-000000000216"
    static let key = "made-up-key-0000", secret = "made-up-secret-0000"
    /// The states the recorded sign-ins start with: a new connector's, and a connector's signed in to again.
    static let newState = "oauth_state_000000000000000000000001", againState = "oauth_state_000000000000000000000002"
    /// Ten minutes before the recorded sign-in's state ends.
    static let now = (try? Date("2026-11-11T12:00:00.656Z", strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? Date()

    /// A provider's page as a test shows it: nothing, over the wait the real presenter shows its session through.
    @MainActor
    final class Presenter: WebSignInPresenter {
        let wait = WebSignInWait()
        let shown = WaitQueue<Int>()
        var pages: [URL] = []
        var shared: [Bool] = []
        var closed = 0

        func present(_ page: URL, callbackScheme _: String, sharesBrowser: Bool) async -> WebSignInEnd {
            pages.append(page)
            shared.append(sharesBrowser)
            return await wait.show { (turn: Int) -> (@MainActor () -> Void)? in
                self.shown.put(turn)
                return { self.closed += 1 }
            }
        }

        func cancel() {
            wait.cancel()
        }
    }

    /// Configure over a bench's store, wired as the window wires it: what was asked first and the answer given, where Connectors
    /// sent the window, and the provider's page.
    @MainActor
    final class Desk {
        let bench: Bench
        let configure = ConfigureModel(defaults: Support.defaults())
        let presenter = Presenter()
        var asked: [ConfigureAsk] = []
        /// What a question is answered at once; nil, it is held for the test to answer.
        var confirms: Bool? = true
        var answers: [@MainActor (Bool) -> Void] = []
        var went: [ConfigureOpened?] = []
        private var rereads = 0

        var connectors: ConfigureConnectors {
            bench.pages.connectors
        }

        init(admin: Bool = true, member: Bool = false) async throws {
            bench = try await Bench(admin: admin)
            let pages = bench.pages, configure = configure
            if member { pages.standing = { AgentsStanding(admin: false, writes: true) } }
            configure.form = { pages.form(of: $0, $1) }
            configure.onChoose = { page in pages.show(page, open: configure.opened) }
            let asks: @MainActor (ConfigureAsk, @escaping @MainActor (Bool) -> Void) -> Bool = { [weak self] ask, answer in
                guard let self else { return false }
                asked.append(ask)
                if let confirms { answer(confirms) } else { answers.append(answer) }
                return true
            }
            configure.asks.shows = asks
            pages.asks.shows = asks
            pages.connectors.goes = { [weak self] from, to in
                self?.went.append(to)
                configure.moves(on: .connectors, from: from, to: to)
            }
            pages.connectors.presenter = presenter
            pages.connectors.now = { ConfigureConnectorTests.now }
        }

        /// Connectors chosen and its two lists read, the company's as `change` leaves them.
        func list(_ change: @escaping (inout [[String: Any]]) -> Void = { _ in }) async throws {
            configure.choose(.connectors)
            try await lists(change)
            await bench.until { self.bench.pages.foundation?.state == .listed }
        }

        /// The two lists' reads answered, each read's later than the last's, the company's as `change` leaves them, the person's own
        /// named `own` where it is given.
        func lists(_ change: @escaping (inout [[String: Any]]) -> Void = { _ in }, own: String? = nil) async throws {
            try await bench.answer("GET /v1/connectors", "connectors-list", seq: 1 + rereads) { body in
                var list = body["connectors"] as? [[String: Any]] ?? []
                change(&list)
                body["connectors"] = list
            }
            try await bench.answer("GET /v1/me/connectors", "me-connectors", seq: 1 + rereads) { body in
                guard let own, var list = body["connectors"] as? [[String: Any]], !list.isEmpty else { return }
                list[0]["name"] = own
                body["connectors"] = list
            }
        }

        /// The lists read again, as when the stream says they changed, and both answers held: the company's as `change` leaves
        /// them, the person's own renamed by which read it is, so the test knows that read landed too.
        func reread(_ change: @escaping (inout [[String: Any]]) -> Void) async throws {
            rereads += 1
            let name = "Bob GitHub \(rereads)"
            bench.store.readFoundationsAgain()
            bench.clock.advance(by: SessionStore.agentsFloor)
            try await lists(change, own: name)
            await bench.until { self.bench.store.foundations.personalConnectors?.value?.first?.name == name }
        }

        /// The lists read again as a save refused for someone else's write has them, no closer than the floor, and both answered.
        func rereadAfterRefusal(_ change: @escaping (inout [[String: Any]]) -> Void) async throws {
            var waited = 0
            while waited < 2, let length = await bench.clock.sleeps.next() {
                if length == SessionStore.agentsFloor { waited += 1 }
            }
            bench.clock.advance(by: SessionStore.agentsFloor)
            rereads += 1
            try await lists(change)
        }

        /// The catalog opened from the list and read.
        func catalog() async throws {
            try await open(.new)
        }

        /// `opened`, a page drawn from the catalog, opened and the catalog's read answered.
        func open(_ opened: ConfigureOpened) async throws {
            configure.open(opened)
            try await bench.answer("GET /v1/plugins/catalog", "plugins-catalog")
            await connectors.readingCatalog?.value
        }

        func sent(_ line: String) -> Int {
            bench.lines.filter { $0 == line }.count
        }
    }

    /// The recorded Google Workspace connector, its sign-in lapsed.
    static func lapsed() throws -> [String: Any] {
        var body = try #require(try JSONSerialization.jsonObject(with: try Wire.answer("connector-oauth-complete", seq: 1).body) as? [String: Any])
        body["status"] = "needs_reauth"
        return body
    }

    /// The address a provider's page sends the person back to, for the sign-in started with `state`.
    static func callback(_ state: String) -> URL {
        URL(string: "sail://oauth/callback?state=\(state)&code=auth-code-0001") ?? URL(fileURLWithPath: "/")
    }

    static func body(_ asked: StreamDesk.Asked) throws -> [String: Any] {
        try #require(asked.request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
    }

    /// The row of `list` whose id is `id`, as `change` leaves it.
    static func change(_ list: inout [[String: Any]], _ id: String, _ change: (inout [String: Any]) -> Void) {
        guard let at = list.firstIndex(where: { $0["id"] as? String == id }) else { return }
        change(&list[at])
    }

    /// The recorded answer `name` to a test, as one of connector `id`.
    static func tested(_ name: String, seq: Int, of id: String) throws -> HTTPResponse {
        try Wire.answer(name, seq: seq) { body in
            var connector = body["connector"] as? [String: Any] ?? [:]
            connector["id"] = id
            body["connector"] = connector
        }
    }

    static func refusal(seq: Int, fields: [[String: String]] = []) throws -> HTTPResponse {
        try Wire.answer("refusal-connector-not-admin", seq: seq) { body in
            var error = body["error"] as? [String: Any] ?? [:]
            error["field_errors"] = fields
            body["error"] = error
        }
    }

    /// Connectors offers to add one to whoever may add somewhere (an admin anywhere, a member their own, a viewer nowhere), every
    /// row opens its page, and Connectors opens each of its places while no other page opens them.
    @Test func theListOffersAddingToWhoeverMayAndEveryRowOpensItsPage() async throws {
        let desk = try await Desk()
        try await desk.list()
        let page = try #require(desk.bench.pages.foundation)
        #expect(desk.connectors.adds && desk.bench.pages.adds(.connectors) == ConnectorWords.addConnector)
        #expect(page.sections.flatMap(\.rows).allSatisfy(\.opens) && page.sections.map(\.title) == ["Yours", "Company", "Channels"])
        let places: [ConfigureOpened] = [.row("k"), .new, .adding("github"), .edit("k"), .setup(.googleWorkspace)]
        #expect(places.allSatisfy { ConfigurePage.connectors.opens($0) } && !ConfigurePage.skills.opens(.adding("github")) && !ConfigurePage.compute.opens(.setup(.googleWorkspace)))
        #expect(places.map(\.id) == ["k", nil, nil, "k", nil])
        desk.configure.open(.row(Self.stripe))
        #expect(desk.configure.opened == .row(Self.stripe) && desk.connectors.connector?.title == "Company Stripe")
        #expect(desk.bench.pages.title(of: .connectors, open: .row(Self.stripe)) == "Company Stripe" && desk.bench.pages.title(of: .connectors, open: .new) == ConnectorWords.addConnector)
        #expect(desk.bench.pages.title(of: .connectors, open: .edit(Self.stripe)) == ConnectorWords.editing("Company Stripe"))
        #expect(desk.bench.pages.title(of: .connectors, open: .setup(.googleWorkspace)) == ConnectorWords.oauthApp(of: FoundationWords.provider(.known(.googleWorkspace))))
        let member = try await Desk(admin: false, member: true)
        try await member.list()
        #expect(member.connectors.adds, "a member adds their own")
        let viewer = try await Desk(admin: false)
        try await viewer.list()
        #expect(!viewer.connectors.adds && viewer.bench.pages.adds(.connectors) == nil)
    }

    /// The catalog is read as its page shows, in the kit's three groups, one whose OAuth app is not set up saying so; shown again it
    /// is read again with what was read kept meanwhile, and kept where that read fails; a first read that fails says why.
    @Test func theCatalogIsReadAsItShowsAndKeptWhileItIsReadAgain() async throws {
        let desk = try await Desk()
        try await desk.list()
        desk.configure.open(.new)
        #expect(desk.connectors.catalog == .reading && desk.connectors.offers == nil)
        try await desk.bench.answer("GET /v1/plugins/catalog", "plugins-catalog")
        await desk.connectors.readingCatalog?.value
        let offers = try #require(desk.connectors.offers)
        #expect(offers.sections.map(\.title) == [ConnectorWords.signsIn, ConnectorWords.withKey, ConnectorWords.yourOwn])
        #expect(offers.sections.first?.rows.map(\.note) == [nil, ConnectorWords.notSetUp])
        desk.configure.backToList()
        desk.configure.open(.new)
        #expect(desk.connectors.offers == offers, "kept while it is read again")
        try await desk.bench.asked("GET /v1/plugins/catalog").answer(try Self.refusal(seq: 2))
        await desk.connectors.readingCatalog?.value
        #expect(desk.connectors.offers == offers && desk.sent("GET /v1/plugins/catalog") == 2, "a later read's failure leaves what was read")
        let other = try await Desk(admin: false, member: true)
        try await other.list()
        other.configure.open(.new)
        try await other.bench.asked("GET /v1/plugins/catalog").answer(try Self.refusal(seq: 2))
        await other.connectors.readingCatalog?.value
        guard case let .failed(words, _) = other.connectors.catalog else { Issue.record("not failed"); return }
        #expect(!words.isEmpty && other.connectors.offers == nil)
    }

    /// A connector's page says what the kit says of it; Test the connection is sent once at a time and its answer said in place,
    /// working or not, the connector as the test left it; a test answered after its page was left says nothing anywhere; one who
    /// does not manage it tests and deletes nothing.
    @Test func aConnectorIsTestedFromItsPageAndTheAnswerSaidInPlace() async throws {
        let desk = try await Desk(), connectors = desk.connectors
        try await desk.list()
        desk.configure.open(.row(Self.stripe))
        let page = try #require(connectors.connector)
        #expect(page.state == .shown && page.whose == ConnectorWords.companyConnector && page.manages && page.facts.map(\.title) == [ConnectorWords.status, ConnectorWords.kind, ConnectorWords.hosts])
        #expect(page.tools.map(\.policy) == [.auto, .askInbox] && desk.configure.formShown == nil)
        let line = "POST /v1/connectors/\(Self.stripe):test"
        connectors.runTest()
        connectors.runTest()
        var sent = try await desk.bench.asked(line)
        #expect(connectors.connector?.test == .testing && connectors.writing)
        sent.answer(try Self.tested("connector-tested-ok", seq: 2, of: Self.stripe))
        await connectors.testing?.value
        guard case .worked = connectors.connector?.test else { Issue.record("not said to work"); return }
        #expect(!connectors.writing && desk.sent(line) == 1, "one at a time")
        connectors.runTest()
        sent = try await desk.bench.asked(line)
        sent.answer(try Self.tested("connector-tested-failed", seq: 3, of: Self.stripe))
        await connectors.testing?.value
        #expect(connectors.connector?.test == .failed("Connector is disabled.") && connectors.connector?.facts.first?.value == FoundationWords.disabled)
        connectors.runTest()
        sent = try await desk.bench.asked(line)
        let left = try #require(connectors.testing)
        desk.configure.open(.row(Self.linear))
        #expect(connectors.connector?.title == "Ops Linear" && connectors.connector?.test == .idle && connectors.connector?.whose == ConnectorWords.channelConnector(nil))
        connectors.runTest()
        let other = try await desk.bench.asked("POST /v1/connectors/\(Self.linear):test")
        sent.answer(try Self.tested("connector-tested-ok", seq: 4, of: Self.stripe))
        await left.value
        #expect(connectors.connector?.test == .testing, "the answer to a test of the page left is no answer to this page's")
        other.answer(try Self.tested("connector-tested-failed", seq: 5, of: Self.linear))
        await connectors.testing?.value
        #expect(connectors.connector?.test == .failed("Connector is disabled."))
        desk.configure.open(.row(Self.stripe))
        #expect(connectors.connector?.test == .idle, "a test of the page left is said nowhere")
        let viewer = try await Desk(admin: false)
        try await viewer.list()
        viewer.configure.open(.row(Self.stripe))
        #expect(viewer.connectors.connector?.state == .shown && viewer.connectors.connector?.manages == false)
        viewer.connectors.runTest()
        viewer.connectors.askDelete()
        viewer.connectors.pick(Connector.httpWrite, to: .auto)
        #expect(viewer.asked.isEmpty && viewer.connectors.connector?.test == .idle && !viewer.bench.lines.contains { $0.hasPrefix("POST") || $0.hasPrefix("DELETE") || $0.hasPrefix("PUT") })
    }

    /// Delete is asked first on a sheet whose purpose is to destroy; kept, nothing is sent; refused, the server's words stand on the
    /// page; deleted, its list shows and holds it no longer. One at a time.
    @Test func aConnectorIsDeletedFromItsPageAskedFirst() async throws {
        let desk = try await Desk(), connectors = desk.connectors
        try await desk.list()
        desk.configure.open(.row(Self.stripe))
        let line = "DELETE /v1/connectors/\(Self.stripe)"
        desk.confirms = false
        connectors.askDelete()
        #expect(desk.asked == [ConfigureAsk(title: ConnectorWords.deleteAsk, body: ConnectorWords.deleteSaid, confirm: ConnectorWords.delete, weight: .destroys)])
        #expect(!connectors.deleting && desk.sent(line) == 0, "kept: nothing is sent")
        desk.confirms = true
        connectors.askDelete()
        connectors.askDelete()
        #expect(connectors.deleting && desk.asked.count == 2, "one at a time: not asked again while it is on its way")
        try await desk.bench.asked(line).answer(try Self.refusal(seq: 2))
        await connectors.remove.sending?.value
        #expect(connectors.refusal?.isEmpty == false && !connectors.deleting && desk.configure.opened == .row(Self.stripe) && desk.went.isEmpty)
        connectors.askDelete()
        #expect(connectors.refusal == nil, "asked again: what was said of the last one goes")
        try await desk.bench.asked(line).answer(HTTPResponse(status: 204, headers: ["seq": "3"], body: Data()))
        await connectors.remove.sending?.value
        #expect(desk.configure.opened == nil && desk.went == [nil] && desk.sent(line) == 2)
        #expect(desk.bench.store.foundations.connectors?.value?.contains { $0.id == Self.stripe } == false)
    }

    /// A tool's pick is sent at once, the policies whole with that tool's set, busy in place; refused, the server's words stand
    /// under its row; where someone else changed that tool since its menu opened the person is asked first, and kept, nothing is sent.
    @Test func aToolsPickIsSentAtOnceAndAsksBeforeItReplacesSomeoneElsesChange() async throws {
        let desk = try await Desk(), connectors = desk.connectors
        try await desk.list()
        desk.configure.open(.row(Self.stripe))
        let line = "PUT /v1/connectors/\(Self.stripe)"
        connectors.picks()
        connectors.pick(Connector.httpWrite, to: .auto)
        connectors.pick(Connector.httpWrite, to: .deny)
        var sent = try await desk.bench.asked(line)
        #expect(try Self.body(sent)["tool_policies"] as? [String: String] == [Connector.httpWrite: "auto"])
        #expect(connectors.connector?.tools.last?.busy == true && connectors.connector?.tools.last?.policy == .auto)
        sent.answer(try Self.refusal(seq: 2))
        await connectors.picking?.value
        #expect(connectors.connector?.tools.last?.refusal?.isEmpty == false && connectors.connector?.tools.last?.policy == .askInbox && desk.sent(line) == 1)
        connectors.picks()
        try await desk.reread { list in
            Self.change(&list, Self.stripe) { row in
                row["tool_policies"] = [Connector.httpWrite: "deny"]
                row["updated_by"] = "bob"
                row["updated_by_name"] = nil
            }
        }
        await desk.bench.until { connectors.connector?.tools.last?.policy == .deny }
        desk.confirms = false
        connectors.pick(Connector.httpWrite, to: .auto)
        #expect(desk.asked == [ConfigureAsk(title: ConnectorWords.replaceAsk, body: "bob changed this connector. " + ConnectorWords.replaceSaid, confirm: ConnectorWords.replace, weight: .discards)])
        #expect(desk.sent(line) == 1, "kept: their change stands")
        connectors.picks()
        connectors.pick(Connector.httpWrite, to: .auto)
        sent = try await desk.bench.asked(line)
        sent.answer(try Wire.answer("connector-company-created", seq: 3) { $0["tool_policies"] = [Connector.httpWrite: "auto"] })
        await connectors.picking?.value
        #expect(connectors.connector?.tools.last?.policy == .auto && connectors.connector?.tools.last?.busy == false && desk.asked.count == 1)
    }

    /// A pick refused for someone else's write, which the server names by handle alone, says who under its row, which says what the
    /// tool still holds; their change read, it is picked again over theirs.
    @Test func aPickSomeoneElseGotAheadOfSaysWhoUnderItsRow() async throws {
        let desk = try await Desk(), connectors = desk.connectors, line = "PUT /v1/connectors/\(Self.stripe)"
        try await desk.list()
        desk.configure.open(.row(Self.stripe))
        connectors.picks()
        connectors.pick(Connector.httpWrite, to: .auto)
        try await desk.bench.asked(line).answer(try Wire.answer("refusal-connector-conflict", in: "wire-next", seq: 2) {
            $0["updated_by"] = "ada"
            $0["updated_by_name"] = nil
        })
        await connectors.picking?.value
        let row = connectors.connector?.tools.last
        #expect(row?.refusal == "ada changed this connector." && row?.policy == .askInbox && row?.busy == false)
        try await desk.rereadAfterRefusal { list in
            Self.change(&list, Self.stripe) { row in row.merge(["tool_policies": [Connector.httpRead: "deny"], "updated_at": "2026-11-12T10:00:00.001Z"]) { $1 } }
        }
        await desk.bench.until { connectors.connector?.tools.first?.policy == .deny }
        connectors.pick(Connector.httpWrite, to: .auto)
        let sent = try Self.body(try await desk.bench.asked(line))
        #expect(sent["tool_policies"] as? [String: String] == [Connector.httpRead: "deny", Connector.httpWrite: "auto"])
        #expect(sent["expected_updated_at"] as? String == "2026-11-12T10:00:00.001Z" && desk.asked.isEmpty)
    }

    /// A new connector's form shows exactly its provider's fields; untouched it is left with nothing asked, with something typed
    /// only once the person says so; its save is sent once, whose it is and its key with it, the form busy and not left meanwhile;
    /// made, its page shows and the form holds nothing. The key typed is in nothing the form says of itself.
    @Test func aConnectorIsMadeFromItsFormOnceAndItsPageShows() async throws {
        let desk = try await Desk(), form = desk.connectors.form
        try await desk.list()
        try await desk.catalog()
        desk.configure.open(.adding("github"))
        #expect(desk.configure.formShown === form && form.place == .adding("github") && form.draft?.fields == [.name, .hosts, .header, .scheme, .key])
        #expect(form.draft?.name == "GitHub" && form.draft?.offered == [.company, .channel(nil), .yours] && form.leaving == nil && !form.busy)
        desk.configure.backToList()
        #expect(desk.configure.opened == nil && desk.asked.isEmpty && form.draft == nil, "nothing typed: left at once, and let go")
        desk.configure.open(.adding("github"))
        form.draft?.name = "Ops GitHub"
        form.draft?.key = Self.key
        form.draft?.whose = .channel(nil)
        form.submit()
        #expect(form.sending == nil, "a channel's with no channel chosen: nothing is sent")
        form.draft?.whose = .channel(Wire.channel)
        desk.confirms = false
        desk.configure.backToList()
        #expect(desk.asked == [ConfigureAsk(.unsaved)] && desk.configure.opened == .adding("github") && form.draft?.name == "Ops GitHub", "kept: what was typed stands")
        #expect(!String(describing: form.draft).contains(Self.key) && !String(reflecting: form.draft).contains(Self.key))
        form.submit()
        form.submit()
        let sent = try await desk.bench.asked("POST /v1/connectors")
        let body = try Self.body(sent)
        #expect(body["slug"] as? String == "ops-github" && body["name"] as? String == "Ops GitHub" && body["provider"] as? String == "http_api")
        #expect(body["channel_id"] as? String == Wire.channel && body["credentials"] as? [String: String] == ["token": Self.key] && form.busy)
        desk.configure.choose(.skills)
        desk.configure.backToList()
        #expect(desk.configure.chosen == .connectors && desk.configure.opened == .adding("github") && desk.asked.count == 1, "not left while its save is under way")
        sent.answer(try Wire.answer("connector-company-created", seq: 2))
        await form.sending?.value
        #expect(desk.configure.opened == .row(Self.stripe) && form.draft == nil && form.place == nil && desk.sent("POST /v1/connectors") == 1)
        #expect(desk.connectors.connector?.state == .shown && desk.went == [.row(Self.stripe)] && desk.asked.count == 1)
    }

    /// A refusal that names a field of the form stands under that field until it is typed in again, any other over the form; what
    /// was typed, the key too, stays to be sent again. A member's connector is their own, made through their own door.
    @Test func aRefusedSaveSaysWhyWhereItBelongsAndKeepsWhatWasTyped() async throws {
        let desk = try await Desk(), form = desk.connectors.form
        try await desk.list()
        try await desk.catalog()
        desk.configure.open(.adding("custom-http-api"))
        #expect(form.draft?.name.isEmpty == true && form.draft?.saves == false)
        form.draft?.name = "Pricing"
        form.draft?.hosts = "pricing.internal"
        form.draft?.key = Self.key
        form.submit()
        try await desk.bench.asked("POST /v1/connectors").answer(try Self.refusal(seq: 2, fields: [
            ["field": "config.allowed_hosts", "message": "pricing.internal is not a public host.", "remedy": "Use a public host."], ["field": "plan", "message": "This plan holds no more connectors."],
        ]))
        await form.sending?.value
        #expect(form.draft?.refusals == [.hosts: FieldProblem("pricing.internal is not a public host.", remedy: "Use a public host.")] && form.draft?.refusal == FieldProblem("This plan holds no more connectors."))
        #expect(!form.busy && form.draft?.key == Self.key && form.draft?.name == "Pricing" && desk.configure.opened == .adding("custom-http-api") && desk.went.isEmpty)
        form.draft?.hosts = "api.pricing.example"
        #expect(form.draft?.refusals.isEmpty == true)
        form.submit()
        try await desk.bench.asked("POST /v1/connectors").answer(try Self.refusal(seq: 3))
        await form.sending?.value
        #expect(form.draft?.refusal?.said.isEmpty == false && form.draft?.refusals.isEmpty == true && form.leaving == .unsaved)
        let member = try await Desk(admin: false, member: true), own = member.connectors.form
        try await member.list()
        try await member.catalog()
        member.configure.open(.adding("custom-mcp"))
        #expect(own.draft?.fields == [.name, .address, .key] && own.draft?.offered == [.yours] && own.draft?.asksWhose == false)
        own.draft?.name = "Notes"
        own.draft?.address = "https://mcp.example.com/sse"
        own.submit()
        let sent = try await member.bench.asked("POST /v1/me/connectors")
        #expect(try Self.body(sent)["credentials"] == nil, "no key typed: none is sent")
        sent.answer(try Wire.answer("connector-personal-created", seq: 2))
        await own.sending?.value
        #expect(member.configure.opened == .row(Self.own))
    }

    /// An edit says a key is set and never shows it, and sends only what changed. Someone else's change heard while the form holds one
    /// is taken in where the person typed nothing, and said: a save then asks before it goes over theirs, and kept, nothing is sent.
    @Test func anEditSendsOnlyWhatChangedAndHearsSomeoneElsesChange() async throws {
        let desk = try await Desk(), form = desk.connectors.form
        try await desk.list()
        desk.configure.open(.row(Self.stripe))
        desk.configure.open(.edit(Self.stripe))
        let line = "PUT /v1/connectors/\(Self.stripe)"
        #expect(desk.configure.formShown === form && form.reads == .shown && form.draft?.keySet == true && form.draft?.key.isEmpty == true && form.draft?.asksWhose == false)
        #expect(form.draft?.saves == false && form.leaving == nil)
        form.draft?.name = "Stripe"
        form.submit()
        var sent = try await desk.bench.asked(line)
        #expect(try Self.body(sent).keys.sorted() == ["expected_updated_at", "name"])
        sent.answer(try Wire.answer("connector-company-created", seq: 2) { body in
            body["name"] = "Stripe"
            body["updated_at"] = "2026-11-12T09:00:00.656Z"
        })
        await form.sending?.value
        #expect(desk.configure.opened == .row(Self.stripe) && desk.connectors.connector?.title == "Stripe" && form.draft == nil && desk.asked.isEmpty)
        desk.configure.open(.edit(Self.stripe))
        form.draft?.hosts = "api.stripe.com, files.stripe.com"
        try await desk.reread { list in
            Self.change(&list, Self.stripe) { row in
                row["name"] = "Stripe (EU)"
                row["updated_at"] = "2026-11-13T09:00:00.656Z"
                row["updated_by"] = "bob"
                row["updated_by_name"] = nil
            }
        }
        await desk.bench.until { form.draft?.name == "Stripe (EU)" }
        #expect(form.draft?.notice?.words == "bob changed this connector." && form.draft?.hosts == "api.stripe.com, files.stripe.com", "their name is taken in; the hosts typed stand")
        try await desk.reread { list in
            Self.change(&list, Self.stripe) { row in
                row["name"] = "Stripe (EU)"
                row["config"] = ["allowed_hosts": ["api.stripe.com", "eu.stripe.com"], "auth_header": "Authorization", "auth_scheme": "Bearer"]
                row["updated_at"] = "2026-11-14T09:00:00.656Z"
                row["updated_by"] = "bob"
                row["updated_by_name"] = nil
            }
        }
        await desk.bench.until { form.draft?.editing?.config.allowedHosts?.count == 2 }
        #expect(form.draft?.notice?.words == "bob changed this connector." && form.draft?.hosts == "api.stripe.com, files.stripe.com")
        desk.confirms = false
        form.submit()
        #expect(desk.asked == [ConfigureAsk(title: ConnectorWords.replaceAsk, body: "bob changed this connector. " + ConnectorWords.replaceSaid, confirm: ConnectorWords.replace, weight: .discards)])
        #expect(desk.sent(line) == 1 && !form.busy, "kept: nothing is sent")
        desk.confirms = true
        form.submit()
        sent = try await desk.bench.asked(line)
        let config = try #require(try Self.body(sent)["config"] as? [String: Any])
        #expect(config["allowed_hosts"] as? [String] == ["api.stripe.com", "files.stripe.com"])
        desk.configure.open(.edit("no-such-connector"))
        #expect(desk.configure.opened == .edit(Self.stripe), "not left while its save is under way")
    }

    /// Someone who is not the person signed in (the desk signs in as Ada, whom the recorded refusal names), as a write names them.
    static let grace: [String: Any] = ["updated_by": "fde_00000000000000000000000000000003", "updated_by_name": "Grace Hopper"]

    /// A save refused for someone else's write says who and keeps what was typed; Use theirs, asked first, takes theirs.
    @Test func aSaveRefusedForSomeoneElsesWriteSaysWhoAndOffersTheirs() async throws {
        let desk = try await Desk(), form = desk.connectors.form
        try await desk.list()
        desk.configure.open(.edit(Self.stripe))
        form.draft?.name = "Mine"
        form.submit()
        let sent = try await desk.bench.asked("PUT /v1/connectors/\(Self.stripe)")
        #expect(try Self.body(sent)["expected_updated_at"] != nil)
        sent.answer(try Wire.answer("refusal-connector-conflict", in: "wire-next", seq: 2) { $0.merge(Self.grace) { $1 } })
        await form.sending?.value
        #expect(form.draft?.notice?.words == "Grace Hopper changed this connector." && form.draft?.name == "Mine" && desk.configure.opened == .edit(Self.stripe))
        try await desk.rereadAfterRefusal { list in
            Self.change(&list, Self.stripe) { row in
                row.merge(["name": "Theirs", "updated_at": "2026-11-12T10:00:00.001Z"]) { $1 }
                row.merge(Self.grace) { $1 }
            }
        }
        await desk.bench.until { form.draft?.usesTheirs == true }
        #expect(form.draft?.notice?.words == "Grace Hopper changed this connector." && form.draft?.name == "Mine")
        desk.confirms = false
        form.askUseTheirs()
        #expect(desk.asked.map(\.body) == [ConnectorWords.useTheirsNote] && form.draft?.name == "Mine")
        desk.confirms = true
        form.askUseTheirs()
        #expect(form.draft?.name == "Theirs" && form.draft?.notice == nil && form.leaving == nil)
    }

    /// One press after a refusal is enough: confirmed before their copy is read, Replace goes over the write the refusal told of.
    /// Until it is read there is nothing of theirs to use.
    @Test func replaceRightAfterARefusalGoesOverTheWriteItToldOf() async throws {
        let desk = try await Desk(), form = desk.connectors.form, line = "PUT /v1/connectors/\(Self.stripe)"
        try await desk.list()
        desk.configure.open(.edit(Self.stripe))
        form.draft?.name = "Mine"
        form.submit()
        try await desk.bench.asked(line).answer(try Wire.answer("refusal-connector-conflict", in: "wire-next", seq: 2))
        await form.sending?.value
        form.askUseTheirs()
        #expect(desk.asked.isEmpty && form.draft?.name == "Mine", "the copy held is not theirs")
        form.submit()
        let sent = try await desk.bench.asked(line)
        #expect(try Self.body(sent)["expected_updated_at"] as? String == "2026-11-12T10:00:00.001Z" && desk.asked.count == 1)
    }

    /// Replace says yes to the change it named: where another person's was read while it was asked, theirs is asked about in turn.
    @Test func replaceIsAskedAgainWhereAnotherPersonsChangeWasReadMeanwhile() async throws {
        let desk = try await Desk(), form = desk.connectors.form, line = "PUT /v1/connectors/\(Self.stripe)"
        func changed(by: String, at: String) async throws {
            try await desk.reread { list in
                Self.change(&list, Self.stripe) { row in
                    row.merge(["name": "By " + by, "updated_by": by, "updated_at": at]) { $1 }
                    row["updated_by_name"] = nil
                }
            }
        }
        try await desk.list()
        desk.configure.open(.edit(Self.stripe))
        form.draft?.name = "Mine"
        try await changed(by: "grace", at: "2026-11-13T09:00:00.656Z")
        await desk.bench.until { form.draft?.notice != nil }
        desk.confirms = nil
        form.submit()
        try await changed(by: "bob", at: "2026-11-14T09:00:00.656Z")
        try #require(desk.answers.count == 1)
        desk.answers[0](true)
        #expect(desk.sent(line) == 0 && desk.asked.map(\.body).map { $0.prefix(5) } == ["grace", "bob c"], "their change moved: asked again")
        try #require(desk.answers.count == 2)
        desk.answers[1](true)
        let sent = try await desk.bench.asked(line)
        #expect(try Self.body(sent)["expected_updated_at"] as? String == "2026-11-14T09:00:00.656Z")
    }

    /// A connector deleted by someone else while its form is open says it is gone, and its form offers nothing to save.
    @Test func aConnectorDeletedWhileItIsEditedIsGone() async throws {
        let desk = try await Desk(), form = desk.connectors.form
        try await desk.list()
        desk.configure.open(.edit("no-such-connector"))
        #expect(form.reads == .gone && form.draft == nil && form.leaving == nil)
        form.submit()
        #expect(form.sending == nil)
        desk.configure.open(.edit(Self.linear))
        #expect(form.reads == .shown && form.draft?.name == "Ops Linear")
        try await desk.reread { list in list.removeAll { $0["id"] as? String == Self.linear } }
        await desk.bench.until { form.reads == .gone }
        #expect(desk.connectors.connector == nil)
    }

    /// Sign in again on a lapsed connector's page: started at the server for that connector, the provider's page shown privately
    /// (the company's), the callback's code sent, and the connector connected as the store holds it. Put away, nothing is said and
    /// nothing is sent; a refusal is said in the server's words where the button is; one at a time.
    @Test func aLapsedConnectorIsSignedInToAgainFromItsPage() async throws {
        let desk = try await Desk(), connectors = desk.connectors
        let lapsed = try Self.lapsed()
        try await desk.list { $0.append(lapsed) }
        desk.configure.open(.row(Self.google))
        #expect(connectors.connector?.needsYou == true && connectors.connector?.signsInAgain == true && connectors.stage == .idle)
        connectors.signInAgain()
        connectors.signInAgain()
        var start = try await desk.bench.asked("POST /v1/connectors/oauth:start")
        let asked = try Self.body(start)
        #expect(asked["connector_id"] as? String == Self.google && asked["native_callback"] as? Bool == true && connectors.stage == .starting)
        start.answer(try Wire.answer("connector-oauth-reauth-start-native", seq: 2))
        _ = try #require(await desk.presenter.shown.next())
        #expect(connectors.stage == .inBrowser && desk.presenter.shared == [false] && desk.presenter.pages.first?.host == "accounts.google.com")
        connectors.cancelSignIn()
        await connectors.signingIn?.value
        #expect(connectors.stage == .idle && desk.presenter.closed == 1 && desk.sent("POST /v1/connectors/oauth:complete") == 0, "put away: nothing is said, nothing is sent")
        connectors.signInAgain()
        start = try await desk.bench.asked("POST /v1/connectors/oauth:start")
        start.answer(try Wire.answer("refusal-connector-oauth-not-configured", seq: 3))
        await connectors.signingIn?.value
        guard case let .refused(words) = connectors.stage else { Issue.record("not refused"); return }
        #expect(!words.isEmpty && desk.presenter.pages.count == 1)
        connectors.signInAgain()
        start = try await desk.bench.asked("POST /v1/connectors/oauth:start")
        #expect(connectors.stage == .starting, "started again: what was said of the last one goes")
        start.answer(try Wire.answer("connector-oauth-reauth-start-native", seq: 4))
        var turn = try #require(await desk.presenter.shown.next())
        desk.presenter.wait.ended(turn, callback: Self.callback(Self.newState), failure: nil)
        await connectors.signingIn?.value
        #expect(connectors.stage == .idle && desk.sent("POST /v1/connectors/oauth:complete") == 0, "a callback for another sign-in's state is dropped, and sent nowhere")
        connectors.signInAgain()
        try await desk.bench.asked("POST /v1/connectors/oauth:start").answer(try Wire.answer("connector-oauth-reauth-start-native", seq: 5))
        turn = try #require(await desk.presenter.shown.next())
        desk.presenter.wait.ended(turn, callback: Self.callback(Self.againState), failure: nil)
        let complete = try await desk.bench.asked("POST /v1/connectors/oauth:complete")
        #expect(try Self.body(complete) as? [String: String] == ["state": Self.againState, "code": "auth-code-0001"] && connectors.stage == .finishing)
        complete.answer(try Wire.answer("connector-oauth-complete", seq: 6))
        await connectors.signingIn?.value
        #expect(connectors.connector?.needsYou == false && connectors.stage == .idle && desk.configure.opened == .row(Self.google) && desk.went.isEmpty)
        #expect(desk.sent("POST /v1/connectors/oauth:start") == 4 && desk.sent("POST /v1/connectors/oauth:complete") == 1)
    }

    /// A sign-in still starting as its page is left is put away: its answer opens no page. One in the provider's page goes on while
    /// another page shows, said on no page but its own and holding off any other; signed in, the connector is connected in the list.
    @Test func aSignInWhosePageIsLeftIsPutAwayWhileStartingAndGoesOnInTheBrowser() async throws {
        let desk = try await Desk(), connectors = desk.connectors
        let lapsed = try Self.lapsed()
        try await desk.list { $0.append(lapsed) }
        desk.configure.open(.row(Self.google))
        connectors.signInAgain()
        var start = try await desk.bench.asked("POST /v1/connectors/oauth:start")
        desk.configure.backToList()
        #expect(connectors.stage == .idle && connectors.signIn?.stage == .idle)
        start.answer(try Wire.answer("connector-oauth-reauth-start-native", seq: 2))
        await desk.bench.until { !desk.bench.store.writing(connector: Self.google) }
        desk.presenter.cancel()
        await connectors.signingIn?.value
        #expect(desk.presenter.pages.isEmpty, "put away while starting: no page opens")
        desk.configure.open(.row(Self.google))
        connectors.signInAgain()
        start = try await desk.bench.asked("POST /v1/connectors/oauth:start")
        start.answer(try Wire.answer("connector-oauth-reauth-start-native", seq: 3))
        let turn = try #require(await desk.presenter.shown.next())
        desk.configure.open(.row(Self.stripe))
        #expect(connectors.stage == .idle && connectors.signIn?.stage == .inBrowser && connectors.signsInElsewhere && desk.presenter.closed == 0)
        desk.configure.open(.row(Self.google))
        #expect(connectors.stage == .inBrowser && !connectors.signsInElsewhere, "back on its page, it is said there again")
        desk.configure.backToList()
        desk.presenter.wait.ended(turn, callback: Self.callback(Self.againState), failure: nil)
        try await desk.bench.asked("POST /v1/connectors/oauth:complete").answer(try Wire.answer("connector-oauth-complete", seq: 4))
        await connectors.signingIn?.value
        #expect(desk.configure.opened == nil && desk.went.isEmpty && connectors.signIn?.stage == .idle)
        #expect(desk.bench.store.foundations.connectors?.value?.first { $0.id == Self.google }?.status == .known(.connected))
    }

    /// A new OAuth connector's page is no form: whose it will be, and its sign-in, which names the new connector and its channel
    /// and ends on the connector's page. One whose OAuth app is not set up starts nothing and sends an admin to set it up; set, the
    /// page it was set up from shows again and reads the catalog again.
    @Test func aNewOAuthConnectorSignsInAndOneNotSetUpIsSetUpFirst() async throws {
        let desk = try await Desk(), connectors = desk.connectors
        try await desk.list()
        try await desk.catalog()
        try await desk.open(.adding("google-workspace"))
        var setup = try #require(connectors.setup)
        #expect(setup.configured && setup.starts && setup.offered == [.company, .channel(nil), .yours] && desk.configure.formShown == nil && connectors.form.draft == nil)
        connectors.setup?.whose = .channel(nil)
        connectors.signInNew()
        #expect(connectors.stage == .idle && desk.sent("POST /v1/connectors/oauth:start") == 0, "a channel's with no channel chosen: nothing starts")
        connectors.setup?.whose = .channel(Wire.channel)
        connectors.signInNew()
        let start = try await desk.bench.asked("POST /v1/connectors/oauth:start")
        let asked = try Self.body(start)
        #expect(asked["channel_id"] as? String == Wire.channel && asked["slug"] as? String == "google-workspace" && asked["provider"] as? String == "google_workspace")
        start.answer(try Wire.answer("connector-oauth-start-native", seq: 2))
        let turn = try #require(await desk.presenter.shown.next())
        desk.presenter.wait.ended(turn, callback: Self.callback(Self.newState), failure: nil)
        try await desk.bench.asked("POST /v1/connectors/oauth:complete").answer(try Wire.answer("connector-oauth-complete", seq: 3))
        await connectors.signingIn?.value
        #expect(desk.configure.opened == .row(Self.google) && desk.went == [.row(Self.google)] && connectors.connector?.state == .shown && connectors.stage == .idle)
        try await desk.open(.adding("microsoft-365"))
        setup = try #require(connectors.setup)
        #expect(!setup.configured && !setup.starts && setup.setsUp && setup.notSetUpSaid?.isEmpty == false)
        connectors.signInNew()
        #expect(desk.sent("POST /v1/connectors/oauth:start") == 1)
        let page = try #require(connectors.setsUp())
        #expect(page == .setup(.microsoft365))
        desk.configure.open(page)
        let app = connectors.app
        #expect(desk.configure.formShown === app)
        try await desk.bench.answer("GET /v1/connectors/oauth-apps", "connector-oauth-apps-empty")
        await app.reading?.value
        #expect(app.draft?.step == .editing && app.draft?.secretSet == false && app.draft?.deletes == false && app.leaving == nil)
        app.draft?.clientID = "made-up-client-id"
        app.draft?.secret = Self.secret
        #expect(app.leaving == .unsaved && !String(describing: app.draft).contains(Self.secret) && !String(reflecting: app.draft).contains(Self.secret))
        app.submit()
        app.submit()
        let put = try await desk.bench.asked("PUT /v1/connectors/oauth-apps/microsoft_365")
        #expect(try Self.body(put) as? [String: String] == ["client_id": "made-up-client-id", "client_secret": Self.secret] && app.busy)
        desk.configure.backToList()
        #expect(desk.configure.opened == page, "not left while its save is under way")
        let reads = desk.sent("GET /v1/plugins/catalog")
        put.answer(try Wire.answer("connector-oauth-app-put", seq: 4) { $0["provider"] = "microsoft_365" })
        await app.sending?.value
        #expect(desk.configure.opened == .adding("microsoft-365") && app.draft == nil && desk.sent("PUT /v1/connectors/oauth-apps/microsoft_365") == 1)
        _ = try await desk.bench.asked("GET /v1/plugins/catalog")
        #expect(desk.sent("GET /v1/plugins/catalog") == reads + 1, "shown again, the catalog is read again, to say it is set up")
        let member = try await Desk(admin: false, member: true)
        try await member.list()
        try await member.catalog()
        member.configure.open(.adding("microsoft-365"))
        #expect(member.connectors.setup?.setsUp == false && member.connectors.setsUp() == nil && member.connectors.setup?.offered == [.yours])
    }

    /// Whose a new signed-in connector will be, once chosen, is kept while its page is away: the window hidden, and Set it up and
    /// back. Another plugin's page starts from what it offers first.
    @Test func whoseANewConnectorWillBeIsKeptWhileItsPageIsAway() async throws {
        let desk = try await Desk(), connectors = desk.connectors, pages = desk.bench.pages
        try await desk.list()
        try await desk.catalog()
        desk.configure.open(.adding("microsoft-365"))
        connectors.setup?.whose = .yours
        pages.show(nil)
        pages.show(.connectors, open: desk.configure.opened)
        #expect(connectors.setup?.whose == .yours, "hidden and back")
        desk.configure.open(try #require(connectors.setsUp()))
        #expect(desk.configure.formShown === connectors.app)
        desk.configure.open(.adding("microsoft-365"))
        #expect(connectors.setup?.whose == .yours && connectors.setup?.plugin.id == "microsoft-365", "Set it up, and back")
        desk.configure.open(.adding("google-workspace"))
        #expect(connectors.setup?.whose == .company && connectors.setup?.plugin.id == "google-workspace", "another plugin's is its own")
    }

    /// A sign-in that ends while another new connector's page shows lets go only of its own plugin's setup: the page shown keeps
    /// its setup and whose the person chose there, and the window stays on it.
    @Test func aSignInsEndLeavesAnotherPluginsPageAsItWas() async throws {
        let desk = try await Desk(), connectors = desk.connectors
        try await desk.list()
        try await desk.open(.adding("google-workspace"))
        connectors.signInNew()
        try await desk.bench.asked("POST /v1/connectors/oauth:start").answer(try Wire.answer("connector-oauth-start-native", seq: 2))
        let turn = try #require(await desk.presenter.shown.next())
        try await desk.open(.adding("microsoft-365"))
        connectors.setup?.whose = .yours
        desk.presenter.wait.ended(turn, callback: Self.callback(Self.newState), failure: nil)
        try await desk.bench.asked("POST /v1/connectors/oauth:complete").answer(try Wire.answer("connector-oauth-complete", seq: 3))
        await connectors.signingIn?.value
        #expect(connectors.setup?.plugin.id == "microsoft-365" && connectors.setup?.whose == .yours, "the page shown keeps its setup and what was chosen on it")
        #expect(desk.configure.opened == .adding("microsoft-365") && desk.went == [.row(Self.google)], "the window stays where the person is")
    }

    /// A channel chosen for a new signed-in connector is kept while the person is in it, and let go once they no longer are: the
    /// page asks for a channel again.
    @Test func aChosenChannelThePersonHasLeftIsLetGo() async throws {
        let desk = try await Desk(), connectors = desk.connectors, pages = desk.bench.pages
        try await desk.list()
        try await desk.open(.adding("google-workspace"))
        let held = connectors.channels()
        let left = try #require(held.first).id
        connectors.setup?.whose = .channel(left)
        pages.show(nil)
        pages.show(.connectors, open: desk.configure.opened)
        #expect(connectors.setup?.whose == .channel(left), "still in it: kept")
        connectors.channels = { held.filter { $0.id != left } }
        pages.show(nil)
        pages.show(.connectors, open: desk.configure.opened)
        #expect(connectors.setup?.whose == .channel(nil), "left it: let go")
    }

    /// A delete refused after its page was left is said on that page when it shows again, on no other, and let go only once its
    /// own page showed it and is left.
    @Test func aDeleteRefusedWhileItsPageIsAwayIsSaidOnceItShowsAgain() async throws {
        let desk = try await Desk(), connectors = desk.connectors
        try await desk.list()
        desk.configure.open(.row(Self.stripe))
        connectors.askDelete()
        let sent = try await desk.bench.asked("DELETE /v1/connectors/\(Self.stripe)")
        let removing = try #require(connectors.remove.sending)
        desk.configure.open(.row(Self.linear))
        sent.answer(try Self.refusal(seq: 2))
        await removing.value
        #expect(connectors.refusal == nil, "said on no other page")
        desk.configure.backToList()
        desk.configure.open(.row(Self.stripe))
        #expect(connectors.refusal?.isEmpty == false, "said once its page shows again")
        desk.configure.backToList()
        desk.configure.open(.row(Self.stripe))
        #expect(connectors.refusal == nil, "its page showed it: left, it is let go")
    }

    /// While one connector's delete is under way another's may not be asked, the model says so and tells who reads it once it ends.
    @Test func aDeleteUnderWayHoldsOffEveryOtherDelete() async throws {
        let desk = try await Desk(), connectors = desk.connectors
        try await desk.list()
        desk.configure.open(.row(Self.stripe))
        #expect(!connectors.remove.busy)
        connectors.askDelete()
        let sent = try await desk.bench.asked("DELETE /v1/connectors/\(Self.stripe)")
        desk.configure.open(.row(Self.linear))
        #expect(connectors.remove.busy && !connectors.deleting, "another's page: its Delete is held off, and says nothing is being deleted")
        connectors.askDelete()
        #expect(desk.asked.count == 1, "one at a time")
        let told = Mutex(false)
        withObservationTracking {
            _ = connectors.remove.busy
        } onChange: {
            told.withLock { $0 = true }
        }
        let removing = try #require(connectors.remove.sending)
        sent.answer(try Self.refusal(seq: 2))
        await removing.value
        #expect(!connectors.remove.busy && told.withLock { $0 }, "ended: who reads it is told")
    }

    /// A sign-in the provider's page refused while its own page was away is said on that page once it shows again, and let go
    /// only once it was: the person back from the browser reads why.
    @Test func aSignInRefusedWhileItsPageIsAwayIsSaidOnceItShowsAgain() async throws {
        let desk = try await Desk(), connectors = desk.connectors, pages = desk.bench.pages
        let lapsed = try Self.lapsed()
        try await desk.list { $0.append(lapsed) }
        desk.configure.open(.row(Self.google))
        connectors.signInAgain()
        try await desk.bench.asked("POST /v1/connectors/oauth:start").answer(try Wire.answer("connector-oauth-reauth-start-native", seq: 2))
        let turn = try #require(await desk.presenter.shown.next())
        pages.show(nil)
        desk.presenter.wait.ended(turn, callback: nil, failure: WebSignInFailure(cancelled: false, words: "The page could not be shown."))
        await connectors.signingIn?.value
        guard case .refused? = connectors.signIn?.stage else { Issue.record("not refused"); return }
        pages.show(.connectors, open: desk.configure.opened)
        guard case let .refused(words) = connectors.stage else { Issue.record("the refusal was let go before its page showed it"); return }
        #expect(!words.isEmpty)
        desk.configure.backToList()
        desk.configure.open(.row(Self.google))
        #expect(connectors.stage == .idle, "its page showed it: left, it is let go")
    }

    /// The catalog is read once at a time: shown again, and again, while its read is out, it is asked once more only when that
    /// read answers, however many times it was shown meanwhile.
    @Test func theCatalogIsReadOnceAtATime() async throws {
        let desk = try await Desk(), connectors = desk.connectors
        try await desk.list()
        desk.configure.open(.new)
        desk.configure.open(.adding("github"))
        desk.configure.open(.new)
        let first = try await desk.bench.asked("GET /v1/plugins/catalog")
        first.answer(try Wire.answer("plugins-catalog", seq: 1))
        try await desk.bench.answer("GET /v1/plugins/catalog", "plugins-catalog")
        #expect(await Support.until { connectors.readingCatalog == nil }, "a read of the catalog is still waiting for an answer: more were asked than one, then one more")
        #expect(desk.sent("GET /v1/plugins/catalog") == 2 && connectors.offers != nil, "shown three times while one read was out: one read, then one more")
    }

    /// Escape, Cancel and the crumb leave a connector's edit for the connector's page, where it was opened from.
    @Test func escapeFromAnEditGoesBackToTheConnectorsPage() async throws {
        let desk = try await Desk()
        try await desk.list()
        desk.configure.open(.row(Self.stripe))
        desk.configure.open(.edit(Self.stripe))
        #expect(desk.configure.formShown === desk.connectors.form)
        let surface = ConfigureSurface(shell: ShellModel(defaults: Support.defaults()), configure: desk.configure, pages: desk.bench.pages, mono: MonoFaces(try LabelFont(directory: LookTests.fonts)))
        ConfigureHost(rootView: surface).cancelOperation(nil)
        #expect(desk.configure.opened == .row(Self.stripe))
    }

    /// A provider's OAuth app is read as its page shows, its secret said set and never shown; a refused save says why and keeps what
    /// was typed; Delete is asked first on a sheet whose purpose is to destroy, and deleted, the page stands empty. One who may not
    /// read the apps is told why, in the server's words.
    @Test func anOAuthAppIsReadSavedAndDeletedAskedFirst() async throws {
        let desk = try await Desk(), app = desk.connectors.app
        try await desk.list()
        desk.configure.open(.setup(.googleWorkspace))
        #expect(app.draft?.step == .reading && desk.configure.formShown === app && !app.busy)
        try await desk.bench.answer("GET /v1/connectors/oauth-apps", "connector-oauth-apps")
        await app.reading?.value
        #expect(app.draft?.clientID == "sail-google-client-id" && app.draft?.secretSet == true && app.draft?.secret.isEmpty == true && app.draft?.saves == false)
        app.draft?.secret = Self.secret
        app.submit()
        try await desk.bench.asked("PUT /v1/connectors/oauth-apps/google_workspace").answer(try Self.refusal(seq: 2))
        await app.sending?.value
        #expect(app.draft?.refusal?.said.isEmpty == false && app.draft?.secret == Self.secret && desk.configure.opened == .setup(.googleWorkspace) && desk.went.isEmpty)
        app.draft?.secret = ""
        desk.confirms = false
        app.askDelete()
        #expect(desk.asked == [ConfigureAsk(title: ConnectorWords.deleteAppAsk, body: ConnectorWords.deleteAppSaid, confirm: ConnectorWords.deleteApp, weight: .destroys)])
        #expect(desk.sent("DELETE /v1/connectors/oauth-apps/google_workspace") == 0 && !app.busy)
        desk.confirms = true
        app.askDelete()
        #expect(app.busy && app.draft?.step == .deleting)
        app.askDelete()
        try await desk.bench.asked("DELETE /v1/connectors/oauth-apps/google_workspace").answer(HTTPResponse(status: 204, headers: ["seq": "3"], body: Data()))
        await app.sending?.value
        #expect(app.draft?.app == nil && app.draft?.clientID.isEmpty == true && app.draft?.deletes == false && desk.asked.count == 2)
        #expect(desk.configure.opened == .setup(.googleWorkspace) && desk.sent("DELETE /v1/connectors/oauth-apps/google_workspace") == 1)
        desk.configure.backToList()
        desk.configure.open(.setup(.googleWorkspace))
        let stale = try await desk.bench.asked("GET /v1/connectors/oauth-apps"), first = try #require(app.reading)
        desk.configure.backToList()
        desk.configure.open(.setup(.microsoft365))
        stale.answer(try Wire.answer("connector-oauth-apps", seq: 4))
        await first.value
        #expect(app.draft?.provider == .microsoft365 && app.draft?.step == .reading, "the answer to a read of the page left is no answer to this page's")
        try await desk.bench.answer("GET /v1/connectors/oauth-apps", "connector-oauth-apps")
        await app.reading?.value
        #expect(app.draft?.step == .editing && app.draft?.app == nil && app.draft?.clientID.isEmpty == true)
        let member = try await Desk(admin: false, member: true)
        try await member.list()
        member.configure.open(.setup(.googleWorkspace))
        try await member.bench.asked("GET /v1/connectors/oauth-apps").answer(try Self.refusal(seq: 2))
        await member.connectors.app.reading?.value
        #expect(member.connectors.app.draft?.unread?.isEmpty == false && member.connectors.app.draft?.allowed == false)
        member.connectors.app.submit()
        member.connectors.app.askDelete()
        #expect(member.asked.isEmpty && member.connectors.app.sending == nil)
    }

    /// Another person signing in while a save, a test, a delete or a sign-in is on its way holds nothing of it: no form, no page,
    /// no words, nowhere gone to; the provider's page is closed, and its code, should it still come, is sent to no one.
    @Test func anotherSignInMidWriteHoldsNothingOfIt() async throws {
        let desk = try await Desk(), connectors = desk.connectors, form = connectors.form
        let lapsed = try Self.lapsed()
        try await desk.list { $0.append(lapsed) }
        try await desk.catalog()
        desk.configure.open(.adding("custom-http-api"))
        form.draft?.name = "Pricing"
        form.draft?.hosts = "api.pricing.example"
        form.draft?.key = Self.key
        form.submit()
        let made = try await desk.bench.asked("POST /v1/connectors")
        let saving = try #require(form.sending)
        let another = SessionStore(client: SailClient(transport: StreamDesk(), token: "another"))
        desk.bench.pages.use(another)
        made.answer(try Wire.answer("connector-company-created", seq: 2))
        await saving.value
        #expect(form.draft == nil && form.place == nil && !form.busy && desk.went.isEmpty)
        desk.bench.pages.use(desk.bench.store)
        desk.configure.closeOpened()
        desk.bench.pages.show(.connectors, open: .row(Self.google))
        #expect(connectors.connector?.signsInAgain == true)
        connectors.signInAgain()
        try await desk.bench.asked("POST /v1/connectors/oauth:start").answer(try Wire.answer("connector-oauth-reauth-start-native", seq: 3))
        let turn = try #require(await desk.presenter.shown.next())
        connectors.askDelete()
        let deleted = try await desk.bench.asked("DELETE /v1/connectors/\(Self.google)")
        let signingIn = try #require(connectors.signingIn), removing = try #require(connectors.remove.sending)
        desk.bench.pages.use(another)
        #expect(desk.presenter.closed == 1 && connectors.signIn == nil && connectors.stage == .idle && !connectors.deleting, "the provider's page is closed")
        desk.presenter.wait.ended(turn, callback: Self.callback(Self.againState), failure: nil)
        deleted.answer(HTTPResponse(status: 204, headers: ["seq": "4"], body: Data()))
        await signingIn.value
        await removing.value
        #expect(desk.sent("POST /v1/connectors/oauth:complete") == 0 && desk.went.isEmpty && connectors.refusal == nil && connectors.connector?.connector == nil)
    }
}
