import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import SailSession
import Testing

/// The templates' list and one template's page over a store on a played server: what each offers to whom, what each sends, a
/// refusal where it belongs, a lost answer, writes beside each other, and a template no channel uses.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TemplateModelsTests {
    private static let app = "00000000-0000-7000-8000-000000000001"
    private static let list = "GET /v1/templates", people = "GET /v1/people"

    @MainActor
    private final class Rig {
        let desk = StreamDesk(), clock = HeldClock(), changes = WaitQueue<Int>()
        let store: SessionStore
        var standing = AgentsStanding(admin: true, writes: true)
        var listModel: TemplatesListModel!
        var page: TemplatePageModel!
        var created: [String] = []
        private var waiting: [StreamDesk.Asked] = []

        init(page slug: String? = nil) {
            let clock = clock
            store = SessionStore(client: SailClient(transport: desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
            listModel = TemplatesListModel(store: store, standing: { [unowned self] in standing })
            listModel.onCreated = { [weak self] in self?.created.append($0) }
            if let slug { page = TemplatePageModel(store: store, slug: slug, standing: { [unowned self] in standing }) }
            store.onChange = { [weak self, changes] _ in
                self?.listModel.heard()
                self?.page?.heard()
                changes.put(0)
            }
        }

        /// The store launched and both models shown over `templates`.
        func shown(_ templates: [[String: Any]]) async throws {
            store.start()
            try await asked("GET /v1/me").answer(try Wire.answer("me", seq: 1))
            try #require(await desk.opened.next()).write(Wire.hello(), Wire.live(cursor: 1))
            try await until { self.store.connection == .live }
            listModel.start()
            page?.start()
            try await asked(TemplateModelsTests.people).answer(try Wire.answer("people", seq: 5))
            try await asked(TemplateModelsTests.list).answer(try TemplateWire.list(templates, seq: 5))
            try await until { self.store.namedTemplates.list.value != nil && !self.store.namedTemplates.names.isEmpty }
        }

        func asked(_ line: String) async throws -> StreamDesk.Asked {
            if let at = waiting.firstIndex(where: { $0.line == line }) { return waiting.remove(at: at) }
            while true {
                let next = try #require(await desk.asked.next(), "never asked: \(line)")
                if next.line == line { return next }
                waiting.append(next)
            }
        }

        func until(_ condition: () -> Bool) async throws {
            while !condition() { try #require(await changes.next() != nil) }
        }

        func pastFloor() async {
            while let length = await clock.sleeps.next(), length != SessionStore.agentsFloor {}
            clock.advance(by: SessionStore.agentsFloor)
        }

        var rows: [TemplatesListModel.Row] {
            if case let .listed(rows) = listModel.state { rows } else { [] }
        }

        func sent(_ line: String) -> Int {
            desk.requests.withLock { $0.filter { $0 == line }.count }
        }
    }

    private static func ready(_ editing: String? = nil, phase: String = "open", stale: Bool = false) -> [String: Any] {
        TemplateWire.standing("ready", version: "v3", stale: stale, editing: editing, phase: phase)
    }

    /// A template this person (Bob) made, named `name`.
    private static func mine(_ object: inout [String: Any], named name: String) {
        (object["name"], object["changed"]) = (name, ["by": TemplateWire.bob, "at": "2026-11-11T09:00:00.656Z"])
    }

    private static func templates() throws -> [[String: Any]] {
        [
            try TemplateWire.object("backend", standing: ready(), channels: [app], isDefault: true),
            try TemplateWire.object("web", standing: TemplateWire.standing("missing")) { $0["description"] = "" },
        ]
    }

    private static func body(_ asked: StreamDesk.Asked) -> String {
        String(decoding: asked.request.body ?? Data(), as: UTF8.self)
    }

    // MARK: The list

    @Test func eachTemplateSaysWhoUsesItWhereItStandsAndWhatItsRowOffers() async throws {
        let rig = Rig()
        #expect(rig.listModel.state == .reading)
        try await rig.shown(try Self.templates())
        #expect(rig.rows.map(\.id) == ["backend", "web"] && rig.rows.map(\.isDefault) == [true, false])
        #expect(rig.rows.map(\.usedBy) == ["Used by # app", nil] && rig.rows.map(\.standing) == ["Current", "Not built"])
        #expect(rig.rows.map(\.description) == ["Shared Java + Postgres engineering environment.", nil])
        #expect(rig.rows.map(\.offers) == [[], [.makeDefault, .delete]] && rig.listModel.mayCreate)
        rig.standing = AgentsStanding(admin: false, writes: true)
        rig.listModel.heard()
        #expect(rig.rows.map(\.offers) == [[], [.delete]])
        rig.standing = AgentsStanding(admin: true, writes: false)
        rig.listModel.heard()
        #expect(rig.rows.allSatisfy { $0.offers.isEmpty } && !rig.listModel.mayCreate)
        rig.listModel.delete("web")
        rig.listModel.beginCreating()
        #expect(rig.store.namedTemplateWrites.isEmpty && rig.listModel.form == nil)
    }

    @Test func aMemberWhoMayNotChangeOneIsOfferedNoDeleteAndAnEmptyCompanySaysSo() async throws {
        let rig = Rig()
        rig.standing = AgentsStanding(admin: false, writes: true)
        try await rig.shown([try TemplateWire.object("web") { $0["may"] = ["change": false, "template": false] }])
        #expect(rig.rows.map(\.offers) == [[]])
        let empty = Rig()
        try await empty.shown([])
        #expect(empty.listModel.state == .empty)
    }

    /// The default and one a channel uses are refused for certain, so neither offers Delete.
    @Test func neitherTheDefaultNorATemplateInUseOffersDelete() async throws {
        let rig = Rig()
        try await rig.shown([
            try TemplateWire.object("backend", isDefault: true), try TemplateWire.object("ops", channels: [Self.app]), try TemplateWire.object("web"),
        ])
        #expect(rig.rows.map { $0.offers.contains(.delete) } == [false, false, true])
        rig.listModel.delete("backend")
        rig.listModel.delete("ops")
        #expect(rig.store.namedTemplateWrites.isEmpty)
    }

    /// What else holds a template only the server knows; another row's write goes meanwhile.
    @Test func aRefusedDeleteIsSaidOnItsRowAndHoldsNoOtherBack() async throws {
        let rig = Rig(), held = "Template 'data' is referenced by 1 thread; cannot delete a template still selected on threads."
        try await rig.shown(try Self.templates() + [try TemplateWire.object("data")])
        rig.listModel.delete("data")
        rig.listModel.delete("data")
        rig.listModel.makeDefault("web")
        #expect(rig.rows.map(\.busy) == [nil, .delete, .makeDefault])
        try await rig.asked("DELETE /v1/templates/data").answer(try TemplateWire.refused(409, "conflict", held))
        try await rig.until { rig.rows.contains { $0.refusal != nil } }
        #expect(rig.rows.first { $0.id == "data" }?.refusal?.problem.said == held)
        #expect(rig.rows.map(\.busy) == [nil, nil, .makeDefault] && rig.sent("DELETE /v1/templates/data") == 1)
        rig.listModel.dismissRefusal("data")
        #expect(rig.rows.allSatisfy { $0.refusal == nil })
        try await rig.asked("PUT /v1/templates/web").answer(try TemplateWire.answer(try TemplateWire.object("web", isDefault: true), seq: 8))
        try await rig.until { rig.rows.first?.id == "web" }
        #expect(rig.rows.map(\.isDefault) == [true, false, false] && rig.store.namedTemplateWrites.isEmpty)
    }

    @Test func aDeleteWhoseAnswerWasLostIsUnsaidOnceItIsSeenGone() async throws {
        let rig = Rig()
        try await rig.shown(try Self.templates())
        rig.listModel.delete("web")
        try await rig.asked("DELETE /v1/templates/web").reply(.failure(.unreachable("cut")))
        try await rig.until { rig.rows.last?.refusal != nil }
        #expect(rig.rows.last?.refusal?.problem.said == NamedTemplateWords.unconfirmed)
        try await rig.asked("GET /v1/templates/web").answer(try TemplateWire.refused(404, "not_found", "Template 'web' was not found."))
        try await rig.until { rig.rows.map(\.id) == ["backend"] }
    }

    @Test func aNewTemplateIsRefusedUnderItsFieldThenCreatedAndOpened() async throws {
        let rig = Rig()
        try await rig.shown([])
        rig.listModel.beginCreating()
        #expect(rig.listModel.leaving == nil)
        rig.listModel.form?.slug = "web"
        #expect(rig.listModel.leaving == .unsaved)
        rig.listModel.create()
        rig.listModel.create()
        let first = try await rig.asked("POST /v1/templates")
        #expect(Self.body(first) == #"{"computer":{"cpu":4,"disk":"50GB","memory":"8GB"},"repositories":[],"slug":"web"}"#)
        first.answer(try TemplateWire.refused(409, "conflict", "Template 'web' already exists.", fields: [
            ["field": "slug", "message": "Template 'web' already exists.", "remedy": "Try 'web-2'."],
        ]))
        try await rig.until { rig.listModel.form?.underWay == false }
        #expect(rig.listModel.form?.problems[.slug] == FieldProblem("Template 'web' already exists.", remedy: "Try 'web-2'."))
        rig.listModel.form?.slug = "web-2"
        rig.listModel.create()
        try await rig.asked("POST /v1/templates").answer(try TemplateWire.answer(try TemplateWire.object("web-2"), seq: 7, status: 201))
        try await rig.until { rig.listModel.created == "web-2" }
        #expect(rig.listModel.form == nil && rig.created == ["web-2"] && rig.rows.map(\.id) == ["web-2"])
    }

    @Test func aCreateWhoseAnswerWasLostIsMadeOnceTheReadShowsIt() async throws {
        let rig = Rig()
        try await rig.shown([])
        rig.listModel.beginCreating()
        rig.listModel.form?.slug = "web"
        rig.listModel.create()
        try await rig.asked("POST /v1/templates").reply(.failure(.unreachable("cut")))
        try await rig.until { rig.listModel.form?.underWay == false }
        #expect(rig.listModel.form?.fields.refused.isEmpty == false && rig.listModel.created == nil)
        try await rig.asked("GET /v1/templates/web").answer(try TemplateWire.answer(try TemplateWire.object("web") { Self.mine(&$0, named: "web") }, seq: 7))
        try await rig.until { rig.listModel.created == "web" }
        #expect(rig.listModel.form == nil && rig.created == ["web"])
    }

    // MARK: The page

    @Test func thePageSaysWhatItIsAndOffersWhatTheServerWouldTake() async throws {
        let rig = Rig(page: "backend")
        #expect(rig.page.page.state == .reading)
        try await rig.shown(try Self.templates())
        let page = rig.page.page
        #expect(page.state == .shown && page.name == "Backend Services" && page.isDefault && page.usedBy == "Used by # app")
        #expect(page.standing == "Current" && page.lines == ["New sandboxes start from v3."] && page.version?.title == "v3")
        #expect(page.repositories.map(\.title) == ["github.com/acme/backend"] && page.size != nil && page.note == nil && page.refreshNote == nil)
        #expect(page.offers == [.edit, .change])
        rig.standing = AgentsStanding(admin: true, writes: false)
        rig.page.heard()
        #expect(rig.page.page.offers.isEmpty)
    }

    @Test func aTemplateNotThereIsGone() async throws {
        let rig = Rig(page: "nope")
        try await rig.shown(try Self.templates())
        #expect(rig.page.page.state == .gone && rig.page.page.name == nil)
    }

    /// Nothing tells of a build of a template no channel uses: the write reads it again, and so does Refresh.
    @Test func aBuildNoChannelTellsOfIsSeenByReadingItAgain() async throws {
        let rig = Rig(page: "web")
        try await rig.shown(try Self.templates())
        #expect(rig.page.page.offers == [.build, .change, .makeDefault, .delete])
        rig.page.build()
        rig.page.delete()
        rig.page.build()
        #expect(rig.page.busy == .ask(.build))
        let building = try TemplateWire.object("web", standing: TemplateWire.standing("building"))
        try await rig.asked("POST /v1/templates/web:build").answer(try TemplateWire.answer(building, seq: 5, status: 202))
        try await rig.until { rig.page.busy == nil }
        #expect(rig.page.page.standing == "Building" && rig.page.page.refreshNote == NamedTemplateWords.refreshToSee && rig.page.refusal == nil)
        try await rig.asked("GET /v1/templates/web").answer(try TemplateWire.answer(building, seq: 5))
        let pull = Task { await rig.page.refresh() }
        await rig.pastFloor()
        try await rig.asked("GET /v1/templates/web").answer(try TemplateWire.answer(try TemplateWire.object("web", standing: Self.ready()), seq: 5))
        await pull.awaited
        #expect(rig.page.page.standing == "Current" && rig.page.page.refreshNote == nil)
        #expect(rig.sent("POST /v1/templates/web:build") == 1 && rig.sent("DELETE /v1/templates/web") == 0)
    }

    @Test func anEditIsBegunSavedWithANoteAndARefusalSaid() async throws {
        let rig = Rig(page: "backend")
        try await rig.shown(try Self.templates())
        rig.page.save(note: "Early.")
        rig.page.edit()
        let mine = try TemplateWire.object("backend", standing: Self.ready(TemplateWire.bob), channels: [Self.app], isDefault: true)
        try await rig.asked("POST /v1/templates/backend:edit").answer(try TemplateWire.answer(mine, seq: 6, status: 202))
        try await rig.until { rig.page.page.offers.contains(.save) }
        #expect(rig.page.page.standing == "Being edited" && rig.page.page.lines.first?.hasPrefix("You have been editing this template since") == true)
        #expect(Array(rig.page.page.offers.prefix(3)) == [.continueEditing, .save, .discard] && rig.sent("POST /v1/templates/backend:save") == 0)
        rig.page.save(note: "  ")
        #expect(rig.page.refusal?.problem.said == "Say what changed." && rig.page.busy == nil)
        rig.page.save(note: "Linters.")
        let save = try await rig.asked("POST /v1/templates/backend:save")
        #expect(Self.body(save) == #"{"note":"Linters."}"# && rig.page.refusal == nil)
        save.answer(try TemplateWire.refused(403, "forbidden", "Only the person who opened this edit saves or discards it: take it over first."))
        try await rig.until { rig.page.refusal != nil }
        #expect(rig.page.refusal?.act == .ask(.save(note: "Linters.")))
        #expect(rig.page.refusal?.problem.said == "Only the person who opened this edit saves or discards it: take it over first.")
    }

    @Test func someoneElsesEditIsNamedAndTakenFromThem() async throws {
        let rig = Rig(page: "web")
        try await rig.shown([try TemplateWire.object("web", standing: Self.ready(TemplateWire.ada))])
        #expect(rig.page.page.lines.first?.hasPrefix("Ada Lovelace has been editing this template since") == true)
        #expect(rig.page.page.offers.first == .takeOver && !rig.page.page.offers.contains(.save))
        rig.page.discard()
        rig.page.takeOver()
        let asked = try await rig.asked("POST /v1/templates/web:take-over")
        #expect(Self.body(asked) == #"{"from":"\#(TemplateWire.ada)"}"# && rig.sent("POST /v1/templates/web:discard") == 0)
        asked.reply(.failure(.unreachable("cut")))
        try await rig.until { rig.page.refusal != nil }
        #expect(rig.page.refusal?.problem.said == NamedTemplateWords.unconfirmed)
        try await rig.asked("GET /v1/templates/web").answer(
            try TemplateWire.answer(try TemplateWire.object("web", standing: Self.ready(TemplateWire.bob)), seq: 6)
        )
        try await rig.until { rig.page.page.offers.contains(.save) }
        #expect(rig.page.refusal == nil, "seen done after all")
    }

    @Test func aChangeIsRefusedUnderItsFieldFoundStaleStartedOverAndSaved() async throws {
        let rig = Rig(page: "web")
        try await rig.shown(try Self.templates())
        rig.page.beginChanging()
        #expect(rig.page.leaving == nil)
        rig.page.form?.fields.typeURL("nope", row: 0)
        #expect(rig.page.leaving == .unsaved)
        rig.page.submit()
        rig.page.submit()
        let first = try await rig.asked("PUT /v1/templates/web")
        #expect(first.request.headers["If-Match"] == "6514c668f00d")
        first.answer(try TemplateWire.refused(422, "invalid_request", "No.", fields: [["field": "repositories[0].url", "message": "Not a URL."]]))
        try await rig.until { rig.page.form?.underWay == false }
        #expect(rig.page.form?.fields.urlsRefused[0] == FieldProblem("Not a URL.") && rig.page.refusal == nil)
        try await rig.asked("GET /v1/templates/web").answer(try TemplateWire.answer(try TemplateWire.object("web"), seq: 5))
        rig.page.submit()
        try await rig.asked("PUT /v1/templates/web").answer(try TemplateWire.refused(412, "precondition_failed", "The Environment changed since you read it."))
        try await rig.asked("GET /v1/templates/web").answer(
            try TemplateWire.answer(try TemplateWire.object("web") { ($0["tag"], $0["name"]) = ("newer", "Theirs") }, seq: 6)
        )
        try await rig.until { rig.page.form?.theirs != nil }
        var resent = try #require(rig.page.form)
        _ = resent.send()
        resent.startOver()
        #expect(resent.underWay && resent.name != "Theirs", "nothing is started over while a send is on its way")
        rig.page.startOver()
        #expect(rig.page.form?.name == "Theirs" && rig.page.leaving == nil)
        rig.page.form?.name = "Web"
        rig.page.submit()
        let named = try await rig.asked("PUT /v1/templates/web")
        #expect(Self.body(named) == #"{"name":"Web"}"# && named.request.headers["If-Match"] == nil)
        named.answer(try TemplateWire.answer(try TemplateWire.object("web") { $0["name"] = "Web" }, seq: 7))
        try await rig.until { rig.page.form == nil }
        #expect(rig.page.page.name == "Web")
    }

    @Test func aDeletedTemplatesPageSaysToLeaveAndAStoppedPageActsOnNothing() async throws {
        let rig = Rig(page: "web")
        try await rig.shown(try Self.templates())
        rig.page.delete()
        try await rig.asked("DELETE /v1/templates/web").answer(try TemplateWire.deleted("web", seq: 9))
        try await rig.until { rig.page.page.state == .gone }
        let left = Rig(page: "web")
        try await left.shown(try Self.templates())
        left.page.build()
        left.page.stop()
        left.listModel.stop()
        try await left.asked("POST /v1/templates/web:build").answer(try TemplateWire.answer(try TemplateWire.object("web"), seq: 9))
        try await left.until { left.store.namedTemplateWrites.isEmpty }
        #expect(left.store.namedTemplates == HeldTemplates() && left.page.refusal == nil)
    }

    // MARK: A create with no answer, sent again

    private static let taken = [["field": "slug", "message": "Template 'web' already exists."]]

    /// A list whose create of `web` had no answer and was sent again, which the server refused as taken.
    private func takenAfterALostCreate() async throws -> Rig {
        let rig = Rig()
        try await rig.shown([])
        rig.listModel.beginCreating()
        rig.listModel.form?.slug = "web"
        rig.listModel.create()
        try await rig.asked("POST /v1/templates").reply(.failure(.unreachable("cut")))
        try await rig.until { rig.listModel.form?.underWay == false }
        let early = try await rig.asked("GET /v1/templates/web")
        rig.listModel.create()
        try await rig.asked("POST /v1/templates").answer(
            try TemplateWire.refused(409, "conflict", "Template 'web' already exists.", fields: Self.taken)
        )
        try await rig.until { rig.listModel.form?.underWay == false }
        #expect(rig.listModel.form?.problems.isEmpty == true && rig.listModel.form?.fields.refused == [NamedTemplateWords.unconfirmed])
        early.reply(.failure(.unreachable("cut")))
        await rig.pastFloor()
        return rig
    }

    @Test func aSlugTakenByTheLostCreateItselfIsTheTemplateMade() async throws {
        let rig = try await takenAfterALostCreate()
        try await rig.asked("GET /v1/templates/web").answer(try TemplateWire.answer(try TemplateWire.object("web") { Self.mine(&$0, named: "web") }, seq: 8))
        try await rig.until { rig.listModel.created == "web" }
        #expect(rig.listModel.form == nil && rig.created == ["web"])
    }

    @Test func aSlugTakenBySomeoneElseIsSaidOnceTheReadShowsWhose() async throws {
        let rig = try await takenAfterALostCreate()
        try await rig.asked("GET /v1/templates/web").answer(try TemplateWire.answer(try TemplateWire.object("web"), seq: 8))
        try await rig.until { rig.listModel.form?.problems[.slug] != nil }
        #expect(rig.listModel.created == nil && rig.listModel.form?.problems[.slug]?.said == "Template 'web' already exists.")
    }

    // MARK: A template gone

    /// Deleted from the list, another window or by another person, the page says it the one way.
    @Test func aTemplateDeletedElsewhereLeavesItsPageGoneWithNoForm() async throws {
        let rig = Rig(page: "web")
        try await rig.shown(try Self.templates())
        rig.page.beginChanging()
        rig.listModel.delete("web")
        try await rig.asked("DELETE /v1/templates/web").answer(try TemplateWire.deleted("web", seq: 9))
        try await rig.until { rig.page.page.state == .gone }
        #expect(rig.page.form == nil && rig.page.refusal == nil && rig.page.leaving == nil)
    }

    // MARK: A form on its way

    @Test func aFormOnItsWayIsNotCancelledAndSaysItsFailureAtTheServersAddress() async throws {
        let rig = Rig()
        try await rig.shown(try Self.templates())
        let page = TemplatePageModel(store: rig.store, slug: "web", standing: { rig.standing }, address: { "main.acme.dev" })
        rig.page = page
        page.start()
        try await rig.asked("GET /v1/templates/web").reply(.failure(.unreachable("cut")))
        page.beginChanging()
        page.form?.name = "Website"
        page.submit()
        page.cancelChanging()
        page.beginChanging()
        #expect(page.form?.underWay == true && page.form?.name == "Website")
        try await rig.asked("PUT /v1/templates/web").reply(.failure(.unreachable("cut")))
        try await rig.until { page.form?.underWay == false }
        #expect(page.form?.fields.refused == ["Sail cannot reach the server at main.acme.dev."])
        page.cancelChanging()
        #expect(page.form == nil)
        rig.listModel.beginCreating()
        rig.listModel.form?.slug = "ops"
        rig.listModel.create()
        rig.listModel.cancelCreating()
        rig.listModel.beginCreating()
        #expect(rig.listModel.form?.slug == "ops" && rig.listModel.form?.underWay == true)
    }

    @Test func aSaveThePageCannotSendIsNotLeftUnderWay() async throws {
        let rig = Rig(page: "web")
        try await rig.shown(try Self.templates())
        rig.page.beginChanging()
        rig.page.form?.name = "Website"
        rig.store.onChange = { _ in }
        rig.store.write(template: "web", .delete, asker: .list)
        rig.page.submit()
        #expect(rig.page.form?.underWay == false && rig.page.form?.saves == true)
    }

    // MARK: Seen done

    @Test(arguments: ["saving", "discarding"]) func aSaveOrDiscardSeenUnderWayOnTheServerIsUnsaid(_ phase: String) async throws {
        let rig = Rig(page: "web")
        try await rig.shown([try TemplateWire.object("web", standing: Self.ready(TemplateWire.bob))])
        if phase == "saving" { rig.page.save(note: "Linters.") } else { rig.page.discard() }
        try await rig.asked("POST /v1/templates/web:\(phase == "saving" ? "save" : "discard")").reply(.failure(.unreachable("cut")))
        try await rig.until { rig.page.refusal?.unconfirmed == true }
        try await rig.asked("GET /v1/templates/web").answer(
            try TemplateWire.answer(try TemplateWire.object("web", standing: Self.ready(TemplateWire.bob, phase: phase)), seq: 6)
        )
        try await rig.until { rig.page.refusal == nil }
    }

    // MARK: Words

    @Test func aRefusalSaysItsFixOnceAndASignInSaysSo() {
        let refusal = Refusal(code: .known(.conflict), message: "Not now.", action: "Try later.")
        #expect(NamedTemplateWords.refusal(.refused(.refused(refusal))) == FieldProblem("Not now.", remedy: "Try later."))
        #expect(NamedTemplateWords.refusal(.refused(.signIn(.signedOut))) == FieldProblem("You are signed out of the server."))
    }

    @Test func aRowAndAPageAgreeWhereTheServerBuildsNone() async throws {
        let rig = Rig(page: "web")
        try await rig.shown([try TemplateWire.object("web", standing: TemplateWire.standing("unavailable"))])
        #expect(rig.rows.first?.standing == rig.page.page.standing && rig.page.page.standing == "Not built")
        #expect(rig.page.page.glyph == nil, "Not built is said in its words alone")
        let missing = Rig(page: "web")
        try await missing.shown([try TemplateWire.object("web", standing: TemplateWire.standing("missing"))])
        #expect(missing.page.page.standing == "Not built" && missing.page.page.glyph == nil)
    }

    // MARK: Screens that come and go

    /// A page that left a write and shows again before it lands says how it went.
    @Test func aPageShownAgainClaimsTheWriteItLeft() async throws {
        let rig = Rig(page: "web")
        try await rig.shown(try Self.templates())
        rig.page.build()
        rig.page.stop()
        rig.page.start()
        #expect(rig.page.busy == .ask(.build))
        try await rig.asked("POST /v1/templates/web:build").answer(try TemplateWire.refused(409, "conflict", "Not now."))
        try await rig.until { rig.page.refusal != nil }
        #expect(rig.page.refusal?.problem.said == "Not now." && rig.store.namedTemplateWrites.isEmpty)
    }

    @Test func aWriteWhoseAskingPageLeftIsSaidByTheOtherPageOfTheTemplate() async throws {
        let rig = Rig(page: "web")
        try await rig.shown(try Self.templates())
        let other = TemplatePageModel(store: rig.store, slug: "web", standing: { rig.standing })
        let told = rig.store.onChange
        rig.store.onChange = { told($0); other.heard() }
        other.start()
        other.beginChanging()
        rig.page.beginChanging()
        rig.page.form?.name = "Website"
        rig.page.submit()
        rig.page.stop()
        try await rig.asked("PUT /v1/templates/web").answer(try TemplateWire.refused(409, "conflict", "Not now."))
        try await rig.until { other.refusal != nil }
        #expect(other.refusal?.problem.said == "Not now." && other.form?.underWay == false && rig.store.namedTemplateWrites.isEmpty)
    }
}
