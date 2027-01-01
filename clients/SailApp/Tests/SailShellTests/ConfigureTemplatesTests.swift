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

        var rows: [TemplatesListModel.Row] {
            guard case let .listed(rows)? = templates.list?.state else { return [] }
            return rows
        }

        init(admin: Bool = true, at place: ConfigurePlace = ConfigurePlace(.templates)) async throws {
            bench = try await ConfigureTests.Bench(admin: admin)
            settings = SettingsModel(configure: ConfigureModel(defaults: Support.defaults(), asks: bench.pages.asks), pages: bench.pages)
            templates.timeZone = TimeZone(identifier: "UTC") ?? .current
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
        await rig.bench.until { rig.templates.page?.page.state == .shown }
    }

    @Test func saveAsksItsNoteAndSaysARefusalUnderIt() async throws {
        let rig = try await Rig()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        rig.templates.window = { window }
        rig.templates.look = Look.light
        rig.templates.labels = try LabelFont(directory: LookTests.fonts)
        rig.templates.titleFont = try TitleFont(directory: LookTests.fonts)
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
        #expect(rig.bench.asked.last?.title == TemplateWords.takeOverTitle && rig.bench.asked.last?.body.contains("09:00") == true)
        #expect(!rig.bench.lines.contains("POST /v1/templates/web:take-over"))
    }

    /// Continue editing asks the template's ticket and stands the terminal in the page's place; a discard the server takes brings
    /// the page back.
    @Test func continueEditingOpensTheTemplatesTerminalAndDiscardBringsThePageBack() async throws {
        let rig = try await Rig(), door = try FakeRunnerDoor(person: "ada")
        let client = SailClient(transport: rig.bench.desk, token: "tok")
        rig.templates.machine = ThreadMachine(
            signedIn: { ("ada", client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts), reconnectWait: Support.unending
        )
        rig.templates.look = Look.light
        rig.templates.labels = try LabelFont(directory: LookTests.fonts)
        rig.templates.titleFont = try TitleFont(directory: LookTests.fonts)
        try await Self.page(rig, TemplateWire.standing("ready", version: "v4", editing: rig.me))
        rig.templates.perform(.continueEditing)
        let visit = try #require(rig.templates.visit)
        TemplateEditTests.answer(try await rig.bench.asked("POST /v1/templates/web/terminal:ticket"), at: door)
        try #require(await Support.until { visit.terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
        #expect(visit.view.shows?.save == .on && visit.view.shows?.since == TemplateWords.since("09:00"))
        rig.templates.perform(.discard)
        try await rig.answer("POST /v1/templates/web:discard", try TemplateWire.answer(try Self.ready(), seq: 9))
        await rig.bench.until { rig.templates.visit == nil }
        #expect(rig.templates.page?.page.offers.contains(.edit) == true)
    }
}
