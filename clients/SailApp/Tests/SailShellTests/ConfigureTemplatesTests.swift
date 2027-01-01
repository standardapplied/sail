import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailPanels
import SailRenderer
import SailSession
@testable import SailShell
import SailTerminal
import Testing

/// Settings ▸ Templates on the Mac over the store: the list held while the page shows and let go as it goes; a template made by its
/// form, which is not left while its create is on its way and gives way to the new template's page; a refusal said under its field
/// or its row; delete asked first; the change form; each verb of a page as the server takes it, Save on its sheet; and the terminal
/// into a template the person edits. The answers are the server's recorded template altered (``TemplateWire``).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ConfigureTemplatesTests {
    static let listLine = "GET /v1/templates"

    /// Settings open on Templates over a bench's pages, wired as the window wires them.
    @MainActor
    final class Rig {
        let bench: ConfigureTests.Bench
        let settings: SettingsModel
        var configure: ConfigureModel { settings.configure }
        var pages: ConfigurePages { settings.pages }
        var templates: ConfigureTemplates { settings.pages.templates }
        var me: String { bench.store.me?.person.id ?? "" }
        /// The questions taken back unanswered.
        private(set) var withdrawn: [ConfigureAsk] = []
        private(set) var window: NSWindow?

        var rows: [TemplatesListModel.Row] {
            guard case let .listed(rows)? = templates.list?.state else { return [] }
            return rows
        }

        init(admin: Bool = true, at place: ConfigurePlace = ConfigurePlace(.templates)) async throws {
            bench = try await ConfigureTests.Bench(admin: admin)
            settings = SettingsModel(configure: ConfigureModel(defaults: Support.defaults(), asks: bench.pages.asks), pages: bench.pages)
            templates.timeZone = TimeZone(identifier: "UTC") ?? .current
            bench.pages.asks.withdraws = { [weak self] in self?.withdrawn.append($0) }
            settings.use(bench.store, of: "acme uday")
            settings.opened(at: place)
        }

        /// The list answered with `templates`.
        func listed(_ templates: [[String: Any]], seq: Int = 5) async throws {
            try await bench.asked(ConfigureTemplatesTests.listLine).answer(try TemplateWire.list(templates, seq: seq))
            await bench.until { self.templates.list?.state != .reading }
        }

        func answer(_ line: String, _ response: HTTPResponse) async throws {
            try await bench.asked(line).answer(response)
        }

        /// A write answered, the store's floor between two reads of a template passed first.
        func write(_ line: String, _ response: HTTPResponse) async throws {
            let asked = try await bench.asked(line)
            bench.clock.advance(by: .seconds(60))
            asked.answer(response)
        }

        /// A window for Save's sheet, and what it is drawn with.
        func sheets() throws {
            let made = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
            made.isReleasedWhenClosed = false
            window = made
            templates.window = { made }
            try drawn()
        }

        func drawn() throws {
            templates.look = Look.light
            templates.labels = try LabelFont(directory: LookTests.fonts)
            templates.titleFont = try TitleFont(directory: LookTests.fonts)
        }

        /// A terminal machine whose requests are the desk's, and the runner's door its sessions are at.
        func terminals() throws -> FakeRunnerDoor {
            let door = try FakeRunnerDoor(person: "ada"), client = SailClient(transport: bench.desk, token: "tok")
            templates.machine = ThreadMachine(
                signedIn: { ("ada", client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts), reconnectWait: Support.unending
            )
            try drawn()
            return door
        }

        /// The terminal of `web`'s edit, stood by Continue editing and attached.
        func standing(at door: FakeRunnerDoor) async throws -> TemplateVisit {
            templates.perform(.continueEditing)
            let visit = try #require(templates.visit)
            TemplateEditTests.answer(try await bench.asked("POST /v1/templates/web/terminal:ticket"), at: door)
            try #require(await Support.until { visit.terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
            return visit
        }

        func reads(_ line: String) -> Int {
            bench.lines.filter { $0 == line }.count
        }
    }

    static func ready(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> [String: Any] {
        try TemplateWire.object("web", standing: TemplateWire.standing("ready", version: "v4"), change)
    }

    @Test func theListIsHeldWhileThePageShowsAndNewIsOfferedToWhoMayWrite() async throws {
        let rig = try await Rig()
        #expect(rig.templates.list?.state == .reading)
        try await rig.listed([try Self.ready()])
        #expect(rig.rows.map(\.id) == ["web"] && rig.pages.adds(.templates) == NamedTemplateWords.newTemplate)
        #expect(rig.rows.first?.offers == [.makeDefault, .delete])
        rig.configure.choose(.company)
        #expect(rig.templates.list == nil && rig.bench.store.namedTemplates == HeldTemplates())
        let viewer = try await Rig(admin: false)
        try await viewer.listed([try Self.ready()])
        #expect(viewer.pages.adds(.templates) == nil && viewer.rows.first?.offers == [])
    }

    @Test func theFormMakesATemplateAndItsPageTakesItsPlace() async throws {
        let rig = try await Rig()
        try await rig.listed([])
        rig.configure.open(.new)
        #expect(rig.configure.formShown === rig.templates.newForm && rig.templates.list?.form?.isNew == true && rig.templates.newForm.leaving == nil)
        rig.templates.list?.form?.name = "Web"
        rig.templates.list?.form?.slug = "web"
        #expect(rig.templates.newForm.leaving == .unsaved)
        rig.templates.newForm.submit()
        let refused = try await rig.bench.asked("POST /v1/templates")
        rig.configure.choose(.company)
        #expect(rig.configure.chosen == .templates && rig.bench.asked.isEmpty, "not left while its create is on its way")
        refused.answer(try TemplateWire.refused(409, "conflict", "Template 'web' already exists.", fields: [["field": "slug", "message": "Template 'web' already exists."]]))
        await rig.bench.until { rig.templates.list?.form?.underWay == false }
        #expect(rig.templates.list?.form?.problems[.slug]?.said == "Template 'web' already exists." && rig.configure.opened == .new)
        rig.templates.list?.form?.slug = "web-2"
        rig.templates.newForm.submit()
        try await rig.answer("POST /v1/templates", try TemplateWire.answer(try Self.ready { $0["slug"] = "web-2" }, seq: 7, status: 201))
        await rig.bench.until { rig.configure.opened == .row("web-2") }
        #expect(rig.templates.list?.form == nil && rig.templates.page?.slug == "web-2" && rig.pages.title(of: .templates, open: .row("web-2")) == "Web")
        #expect(rig.settings.history.entries.contains(ConfigurePlace(.templates, open: .new)) == false, "a form done is no place")
    }

    @Test func deleteIsAskedFirstAndARefusalStandsOnItsRow() async throws {
        let rig = try await Rig()
        try await rig.listed([try Self.ready()])
        rig.bench.confirms = false
        rig.templates.askDelete("web", named: "Web")
        #expect(rig.bench.asked == [ConfigureTemplates.delete("Web")] && !rig.bench.lines.contains("DELETE /v1/templates/web"))
        rig.bench.confirms = true
        rig.templates.askDelete("web", named: "Web")
        let words = "Template 'web' still backs 1 active sandbox; delete those sandboxes first."
        try await rig.answer("DELETE /v1/templates/web", try TemplateWire.refused(409, "conflict", words))
        await rig.bench.until { rig.rows.first?.refusal != nil }
        #expect(rig.rows.first?.refusal?.problem.said == words)
    }

    @Test func aTemplateDeletedFromItsPageLeadsToTheList() async throws {
        let rig = try await Rig()
        try await rig.listed([try Self.ready()])
        rig.configure.open(.row("web"))
        await rig.bench.until { rig.templates.page?.page.state == .shown }
        rig.templates.perform(.delete)
        try await rig.answer("DELETE /v1/templates/web", try TemplateWire.deleted("web", seq: 9))
        await rig.bench.until { rig.configure.opened == nil }
        #expect(rig.templates.page == nil && rig.configure.chosen == .templates)
    }

    @Test func aChangeIsSavedAndBackFromItIsThePage() async throws {
        let rig = try await Rig()
        try await rig.listed([try Self.ready()])
        rig.configure.open(.row("web"))
        rig.configure.open(.edit("web"))
        await rig.bench.until { rig.templates.page?.form != nil }
        #expect(rig.configure.formShown === rig.templates.changeForm && rig.templates.changeForm.back == .row("web") && rig.templates.changeForm.leaving == nil)
        rig.templates.page?.form?.name = "Website"
        rig.templates.changeForm.submit()
        try await rig.answer("PUT /v1/templates/web", try TemplateWire.answer(try Self.ready { $0["name"] = "Website" }, seq: 8))
        await rig.bench.until { rig.configure.opened == .row("web") }
        #expect(rig.templates.page?.form == nil && rig.templates.page?.page.name == "Website")
    }

    /// The page of `web` shown, standing as `standing` says.
    static func page(_ rig: Rig, _ standing: [String: Any]) async throws {
        try await rig.listed([try TemplateWire.object("web", standing: standing)])
        rig.configure.open(.row("web"))
        try await rig.answer("GET /v1/templates/web", try TemplateWire.answer(try TemplateWire.object("web", standing: standing), seq: 5))
        await rig.bench.until { rig.templates.page?.page.state == .shown }
    }

    @Test func saveAsksItsNoteAndSaysARefusalUnderIt() async throws {
        let rig = try await Rig()
        try rig.sheets()
        try await Self.page(rig, TemplateWire.standing("ready", version: "v4", editing: rig.me))
        #expect(rig.templates.page?.page.offers.contains(.save) == true)
        rig.templates.perform(.save)
        let sheet = try #require(rig.templates.saveSheet)
        #expect(!sheet.confirm.isEnabled)
        sheet.field?.field.stringValue = "Added linters."
        TemplateEdit.noted(sheet)
        Support.press(sheet.confirm)
        #expect(sheet.confirm.busyWord == TemplateWords.saving)
        try await rig.answer("POST /v1/templates/web:save", try TemplateWire.refused(409, "conflict", "Another save is running."))
        await rig.bench.until { sheet.confirm.busyWord == nil }
        #expect(rig.templates.saveSheet === sheet && sheet.field?.error == "Another save is running.")
        sheet.withdraw()
        #expect(rig.templates.saveSheet == nil && rig.templates.page?.refusal == nil)
    }

    @Test func takeOverIsAskedFirstNamingWhoEdits() async throws {
        let rig = try await Rig()
        try await Self.page(rig, TemplateWire.standing("ready", version: "v4", editing: "fde_other"))
        rig.bench.confirms = false
        rig.templates.perform(.takeOver)
        #expect(rig.bench.asked.last?.title == TemplateWords.takeOverTitle && rig.bench.asked.last?.body == TemplateWords.takesOver("Someone", since: "09:00"))
        #expect(!rig.bench.lines.contains("POST /v1/templates/web:take-over"))
    }

    /// A template's page of `web` as another write answers it: `standing`, at `seq`.
    static func web(_ standing: [String: Any], seq: Int, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> HTTPResponse {
        try TemplateWire.answer(try TemplateWire.object("web", standing: standing, change), seq: seq)
    }

    static func stands(version: String = "v4", editing: String? = nil, phase: String = "open") -> [String: Any] {
        TemplateWire.standing("ready", version: version, editing: editing, phase: phase)
    }

    /// Continue editing asks the template's ticket and stands the terminal in the page's place; a discard the server takes brings
    /// the page back, which says so.
    @Test func continueEditingOpensTheTemplatesTerminalAndDiscardBringsThePageBack() async throws {
        let rig = try await Rig(), door = try rig.terminals()
        try await Self.page(rig, Self.stands(editing: rig.me))
        let visit = try await rig.standing(at: door)
        #expect(visit.view.shows?.save == .on && visit.view.shows?.since == TemplateWords.since("09:00"))
        rig.templates.perform(.discard)
        try await rig.write("POST /v1/templates/web:discard", try Self.web(Self.stands(), seq: 9))
        await rig.bench.until { rig.templates.visit == nil }
        #expect(rig.templates.page?.page.offers.contains(.edit) == true)
        #expect(rig.templates.notice == TemplateNotice(title: TemplateWords.discarded, line: TemplateWords.staysAt("v4")))
    }

    @Test func aSaveTakenIsSaidOnceItsEditIsGone() async throws {
        let rig = try await Rig(), door = try rig.terminals()
        try rig.sheets()
        try await Self.page(rig, Self.stands(editing: rig.me))
        _ = try await rig.standing(at: door)
        rig.templates.perform(.save)
        let sheet = try #require(rig.templates.saveSheet)
        sheet.field?.field.stringValue = "Added linters."
        TemplateEdit.noted(sheet)
        Support.press(sheet.confirm)
        try await rig.write("POST /v1/templates/web:save", try Self.web(Self.stands(editing: rig.me, phase: "saving"), seq: 9))
        await rig.bench.until { rig.templates.visit == nil && rig.templates.page?.busy == nil }
        #expect(rig.templates.saveSheet == nil && rig.templates.notice == nil, "the page says it is saving")
        rig.templates.page?.makeDefault()
        try await rig.write("PUT /v1/templates/web", try Self.web(Self.stands(version: "v5"), seq: 11) { $0["is_default"] = true })
        await rig.bench.until { rig.templates.notice != nil }
        #expect(rig.templates.notice == TemplateNotice(title: TemplateWords.savedAs("v5"), line: NamedTemplateWords.newSandboxesStart("v5")))
    }

    @Test func aTerminalTakenOverSaysByWhom() async throws {
        let rig = try await Rig(), door = try rig.terminals()
        try await Self.page(rig, Self.stands(editing: rig.me))
        _ = try await rig.standing(at: door)
        rig.templates.page?.makeDefault()
        try await rig.write("PUT /v1/templates/web", try Self.web(Self.stands(editing: "fde_other"), seq: 9))
        await rig.bench.until { rig.templates.visit == nil }
        #expect(rig.templates.notice == TemplateNotice(title: TemplateWords.tookOver("Someone"), line: TemplateWords.theirsNow("Someone", since: "09:00")))
        rig.templates.perform(.takeOver)
        #expect(rig.templates.notice == nil, "the next ask lets it go")
    }

    @Test func aTerminalWhoseTemplateStopsOrGoesEndsAndSaysSo() async throws {
        let rig = try await Rig(), door = try rig.terminals()
        try await Self.page(rig, Self.stands(editing: rig.me))
        _ = try await rig.standing(at: door)
        rig.templates.page?.makeDefault()
        try await rig.write("PUT /v1/templates/web", try Self.web(Self.stands(editing: rig.me, phase: "stopped"), seq: 9))
        await rig.bench.until { rig.templates.visit == nil }
        #expect(rig.templates.notice == TemplateNotice(title: TemplateWords.stopped))

        let gone = try await Rig(), other = try gone.terminals()
        try await Self.page(gone, Self.stands(editing: gone.me))
        _ = try await gone.standing(at: other)
        gone.templates.page?.delete()
        try await gone.write("DELETE /v1/templates/web", try TemplateWire.deleted("web", seq: 9))
        await gone.bench.until { gone.templates.visit == nil }
        #expect(gone.templates.page?.page.state == .gone && gone.templates.notice == nil, "the page says it is gone")
    }

    /// A press on a stopped template starts it: its terminal stands for that stopped edit, and for no later one.
    @Test func aStoppedEditIsKeptOnlyForTheOnePressedOn() async throws {
        let rig = try await Rig(), door = try rig.terminals()
        try await Self.page(rig, Self.stands(editing: rig.me, phase: "stopped"))
        let visit = try await rig.standing(at: door)
        let pressed = try #require(rig.bench.store.namedTemplates.template("web")?.template?.editing)
        #expect(visit.keeps(pressed))
        #expect(!visit.keeps(.init(by: pressed.by, since: pressed.since.addingTimeInterval(1), phase: .known(.stopped))))
    }

    /// Edit pressed: the terminal stands once the edit the server opens is the person's.
    @Test func editStandsTheTerminalOnceTheEditIsOpen() async throws {
        let rig = try await Rig(), door = try rig.terminals()
        try await Self.page(rig, Self.stands())
        rig.templates.perform(.edit)
        try await rig.write("POST /v1/templates/web:edit", try Self.web(Self.stands(editing: rig.me, phase: "opening"), seq: 9))
        #expect(rig.templates.visit == nil)
        try await rig.answer("GET /v1/templates/web", try Self.web(Self.stands(editing: rig.me), seq: 10))
        await rig.bench.until { rig.templates.visit != nil }
        TemplateEditTests.answer(try await rig.bench.asked("POST /v1/templates/web/terminal:ticket"), at: door)
    }

    @Test func editThenChangeStandsNoTerminalBehindTheForm() async throws {
        let rig = try await Rig()
        _ = try rig.terminals()
        try await Self.page(rig, Self.stands())
        rig.templates.perform(.edit)
        try await rig.write("POST /v1/templates/web:edit", try Self.web(Self.stands(editing: rig.me, phase: "opening"), seq: 9))
        await rig.bench.until { rig.templates.page?.busy == nil }
        rig.configure.open(.edit("web"))
        rig.templates.page?.form?.name = "Website"
        try await rig.answer("GET /v1/templates/web", try Self.web(Self.stands(editing: rig.me), seq: 10))
        await rig.bench.until { rig.bench.store.namedTemplates.template("web")?.template?.editing?.phase == .known(.open) }
        #expect(rig.templates.visit == nil && rig.templates.page?.form?.name == "Website")
        #expect(!rig.bench.lines.contains("POST /v1/templates/web/terminal:ticket"))
    }

    @Test func takeOverConfirmedTakesTheEditFromWhoeverHoldsIt() async throws {
        let rig = try await Rig()
        try await Self.page(rig, Self.stands(editing: "fde_other"))
        rig.templates.perform(.takeOver)
        let asked = try await rig.bench.asked("POST /v1/templates/web:take-over")
        #expect(try ConfigureSkillTests.Rig.body(asked) == ["from": "fde_other"])
    }

    /// Minimised, or closed, Settings keeps what was typed.
    @Test func awayAFormKeepsWhatWasTyped() async throws {
        let rig = try await Rig()
        try await rig.listed([try Self.ready()])
        rig.configure.open(.new)
        rig.templates.list?.form?.name = "Web"
        rig.settings.seen(false)
        rig.settings.seen(true)
        #expect(rig.templates.list?.form?.name == "Web")
        rig.settings.closed()
        rig.settings.opened(at: nil)
        #expect(rig.templates.list?.form?.name == "Web" && rig.configure.opened == .new)

        let change = try await Rig()
        try await Self.page(change, Self.stands())
        change.configure.open(.edit("web"))
        change.templates.page?.form?.name = "Website"
        change.settings.seen(false)
        change.settings.seen(true)
        #expect(change.templates.page?.form?.name == "Website")
        change.settings.closed()
        change.settings.opened(at: nil)
        #expect(change.templates.page?.form?.name == "Website")
    }

    /// A save or a create answered while Settings is away is done with then: no form is begun again, and the store's hold is let
    /// go.
    @Test func aWriteThatLandsAwayEndsItsFormAndLetsGoOfTheStore() async throws {
        let rig = try await Rig()
        try await Self.page(rig, Self.stands())
        rig.configure.open(.edit("web"))
        rig.templates.page?.form?.name = "Website"
        rig.templates.changeForm.submit()
        rig.settings.closed()
        try await rig.write("PUT /v1/templates/web", try Self.web(Self.stands(), seq: 9) { $0["name"] = "Website" })
        await rig.bench.until { rig.configure.opened == .row("web") }
        #expect(rig.templates.page == nil && rig.templates.list == nil && rig.bench.store.namedTemplates == HeldTemplates())
        rig.settings.opened(at: nil)
        #expect(rig.templates.page?.form == nil && rig.configure.opened == .row("web"))

        let made = try await Rig()
        try await made.listed([])
        made.configure.open(.new)
        made.templates.list?.form?.slug = "web"
        made.templates.newForm.submit()
        made.settings.seen(false)
        try await made.write("POST /v1/templates", try TemplateWire.answer(try Self.ready(), seq: 7, status: 201))
        await made.bench.until { made.configure.opened == .row("web") }
        #expect(made.templates.list == nil && made.templates.page == nil && made.bench.store.namedTemplates == HeldTemplates())
    }

    @Test func aSaveSheetWhoseEditIsTakenEndsFromThePage() async throws {
        let rig = try await Rig()
        try rig.sheets()
        try await Self.page(rig, Self.stands(editing: rig.me))
        rig.templates.perform(.save)
        #expect(rig.templates.saveSheet != nil)
        rig.templates.page?.makeDefault()
        try await rig.write("PUT /v1/templates/web", try Self.web(Self.stands(editing: "fde_other"), seq: 9))
        await rig.bench.until { rig.templates.saveSheet == nil }
    }

    @Test func aQuestionAboutWhatNoLongerStandsIsTakenBack() async throws {
        let rig = try await Rig()
        try await Self.page(rig, Self.stands(editing: "fde_other"))
        rig.bench.holdsAnswers = true
        rig.templates.perform(.takeOver)
        let takeOver = try #require(rig.bench.asked.last)
        rig.templates.page?.makeDefault()
        try await rig.write("PUT /v1/templates/web", try Self.web(Self.stands(), seq: 9))
        await rig.bench.until { rig.withdrawn == [takeOver] }

        let discard = try await Rig()
        try await Self.page(discard, Self.stands(editing: discard.me))
        discard.bench.holdsAnswers = true
        discard.templates.perform(.discard)
        discard.templates.page?.makeDefault()
        try await discard.write("PUT /v1/templates/web", try Self.web(Self.stands(), seq: 9))
        await discard.bench.until { discard.withdrawn.map(\.title) == [TemplateWords.discardTitle] }

        let delete = try await Rig()
        try await delete.listed([try Self.ready()])
        delete.bench.holdsAnswers = true
        delete.templates.askDelete("web", named: "Web")
        delete.templates.list?.makeDefault("web")
        try await delete.write("PUT /v1/templates/web", try Self.web(Self.stands(), seq: 9) { $0["is_default"] = true })
        await delete.bench.until { delete.withdrawn == [ConfigureTemplates.delete("Web")] }
    }

    /// A delete the server refused is done with: one deleted later by someone else leaves the person on its page, which says it
    /// is gone.
    @Test func aRefusedDeleteDoesNotSendALaterOnesReaderToTheList() async throws {
        let rig = try await Rig()
        try await Self.page(rig, Self.stands())
        rig.templates.perform(.delete)
        try await rig.write("DELETE /v1/templates/web", try TemplateWire.refused(409, "conflict", "Template 'web' still backs 1 active sandbox."))
        try await rig.answer("GET /v1/templates/web", try TemplateWire.refused(404, "not_found", "Template 'web' was not found."))
        await rig.bench.until { rig.templates.page?.page.state == .gone }
        #expect(rig.configure.opened == .row("web"))
    }

    @Test func theCrumbReadsTheTemplateAgainAndAnotherPersonsSignInReadsNothing() async throws {
        let rig = try await Rig(), door = try rig.terminals()
        try await Self.page(rig, Self.stands(editing: rig.me))
        _ = try await rig.standing(at: door)
        rig.bench.clock.advance(by: .seconds(60))
        rig.templates.leaveVisit()
        #expect(rig.templates.visit == nil && rig.templates.notice == nil)
        #expect(await Support.until { rig.reads("GET /v1/templates/web") == 2 })

        // Left for the list, which still holds the templates: the page let go reads nothing.
        let left = try await Rig(), door2 = try left.terminals()
        try await Self.page(left, Self.stands(editing: left.me))
        _ = try await left.standing(at: door2)
        left.bench.clock.advance(by: .seconds(60))
        let before = left.reads("GET /v1/templates/web")
        left.configure.backToList()
        #expect(left.templates.visit == nil && left.templates.page == nil)
        for _ in 0 ..< 1000 { await Task.yield() }
        #expect(left.reads("GET /v1/templates/web") == before)

        let gone = try await Rig(), other = try gone.terminals()
        try gone.sheets()
        try await Self.page(gone, Self.stands(editing: gone.me))
        _ = try await gone.standing(at: other)
        gone.templates.perform(.save)
        gone.bench.clock.advance(by: .seconds(60))
        let read = gone.reads("GET /v1/templates/web")
        gone.settings.use(nil, of: nil)
        #expect(gone.templates.visit == nil && gone.templates.saveSheet == nil && gone.templates.page == nil && gone.templates.list == nil)
        for _ in 0 ..< 1000 { await Task.yield() }
        #expect(gone.reads("GET /v1/templates/web") == read)
    }

    @Test func aStoreThatAsksNoLongerTakesNoSaveNorDiscard() async throws {
        let rig = try await Rig(), door = try rig.terminals()
        try await Self.page(rig, Self.stands(editing: rig.me))
        let visit = try await rig.standing(at: door)
        #expect(visit.view.shows?.save == .on && visit.view.shows?.discard == .on)
        rig.bench.clock.advance(by: .seconds(60))
        rig.templates.refresh()
        try await rig.answer("GET /v1/templates/web", try Wire.answer("refusal-invalid-bearer-token", in: "http", seq: 0))
        await rig.bench.until { !rig.bench.store.asks }
        #expect(rig.templates.visit === visit && visit.view.shows?.save == .off && visit.view.shows?.discard == .off)
    }

    @Test func aRowMakesItsTemplateTheDefaultAndItsRefusalIsDismissed() async throws {
        let rig = try await Rig()
        try await rig.listed([try Self.ready()])
        rig.templates.list?.makeDefault("web")
        try await rig.write("PUT /v1/templates/web", try TemplateWire.refused(403, "forbidden", "Only an admin sets the default."))
        await rig.bench.until { rig.rows.first?.refusal != nil }
        rig.templates.list?.dismissRefusal("web")
        #expect(rig.rows.first?.refusal == nil)
    }

    /// The form asked for while what the person may do is unread begins once it is read; one they may not have leads back.
    @Test func aFormWaitsForWhatThePersonMayDoAndOneTheyMayNotHaveLeadsBack() async throws {
        let rig = try await Rig()
        try await rig.listed([try Self.ready()])
        rig.pages.standing = { .unread("Sail can’t read what you may do.") }
        rig.pages.standingChanged()
        rig.configure.open(.new)
        #expect(rig.templates.list?.form == nil && rig.configure.opened == .new && rig.pages.adds(.templates) == nil)
        rig.pages.standing = { AgentsStanding(admin: true, writes: true) }
        rig.pages.standingChanged()
        #expect(rig.templates.list?.form != nil)

        let viewer = try await Rig(admin: false)
        try await viewer.listed([try Self.ready()])
        viewer.configure.open(.new)
        #expect(await Support.until { viewer.configure.opened == nil })

        let reader = try await Rig()
        try await Self.page(reader, Self.stands())
        reader.templates.page?.makeDefault()
        try await reader.write("PUT /v1/templates/web", try Self.web(Self.stands(), seq: 9) { $0["may"] = ["change": false, "template": true] })
        await reader.bench.until { reader.templates.page?.page.offers.contains(.change) == false }
        reader.configure.open(.edit("web"))
        #expect(await Support.until { reader.configure.opened == .row("web") })
    }

    @Test func aListThatCannotBeReadOffersNoNewAndRefreshReadsIt() async throws {
        let rig = try await Rig()
        try await rig.answer(Self.listLine, try TemplateWire.refused(503, "unavailable", "The server is restarting."))
        await rig.bench.until { rig.templates.list?.state != .reading }
        #expect(rig.pages.adds(.templates) == nil)
        rig.bench.clock.advance(by: .seconds(60))
        rig.templates.refresh()
        try await rig.listed([try Self.ready()])
        #expect(rig.pages.adds(.templates) == NamedTemplateWords.newTemplate)
    }

    @Test func whatThePersonMayDoIsHeardWithTheirOwnAndTheConnectionsChanges() async throws {
        let rig = try await Rig()
        try await rig.listed([try Self.ready()])
        rig.templates.standing = { AgentsStanding(admin: false, writes: false) }
        rig.pages.told([.me])
        #expect(rig.templates.list?.mayCreate == false)
        rig.templates.standing = { AgentsStanding(admin: true, writes: true) }
        rig.pages.told([.connection])
        #expect(rig.templates.list?.mayCreate == true)
    }

    /// Settings' window forward again reads what Templates shows.
    @Test func comingForwardReadsTheTemplatesAgain() async throws {
        let bench = try await ConfigureTests.Bench()
        let (shell, _) = try await SettingsWindowTests.shell()
        shell.settings.use(bench.store, of: "acme uday")
        bench.store.onChange = { [weak settings = shell.settings] changed in settings?.model.told(changed) }
        shell.settings.show(ConfigurePlace(.templates))
        try await bench.asked(Self.listLine).answer(try TemplateWire.list([], seq: 5))
        #expect(await Support.until { shell.settings.pages.templates.list?.state == .empty })
        bench.clock.advance(by: .seconds(60))
        shell.settings.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: shell.settings.window))
        try await bench.asked(Self.listLine).answer(try TemplateWire.list([try Self.ready()], seq: 6))
        #expect(await Support.until { shell.settings.pages.templates.list?.state != .empty })
    }
}
