import Foundation
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
import SailPanels
import SailSession
@testable import SailShell
import Testing

/// Configure ▸ Skills' writes on the Mac, with no window: whoever may make a skill is offered it and its form makes one; a skill is
/// changed by only what the person changed; a refusal is said on the part it is about and what was typed stays; someone else's
/// change heard while a form is open is told and a save asks before it replaces theirs, against the change as it then stands; a
/// skill deleted meanwhile may not be saved; a skill is deleted, rolled back, attached and taken off from its page, each asked of
/// the store the person was looking at; and an answer that lands after another sign-in, or while Configure is not shown, is drawn
/// only where it belongs. The answers are the server's recorded ones.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ConfigureSkillTests {
    typealias Bench = ConfigureTests.Bench

    /// The recorded company skill, the person's own, the person's two channels, and the lines the skills are read by.
    static let company = "00000000-0000-7000-8000-000000000057", mine = "00000000-0000-7000-8000-000000000163"
    static let acme = "00000000-0000-7000-8000-000000000085", beta = "00000000-0000-7000-8000-000000000090"
    static let skillsLine = "GET /v1/skills", mineLine = "GET /v1/me/skills"

    /// Configure on Skills over a bench, wired as the window wires it, the recorded skills read; what was asked, and what the
    /// form and the page told.
    @MainActor
    final class Rig {
        let bench: Bench
        let configure = ConfigureModel(defaults: Support.defaults())
        var asked: [ConfigureAsk] = []
        var answers: [@MainActor (Bool) -> Void] = []
        /// What a question is answered at once; nil, it is held for the test to answer.
        var confirms: Bool? = true
        var saved: [String] = [], deleted: [String] = []
        private var rereads = 0

        var skills: ConfigureSkills { bench.pages.skills }
        var editor: SkillEditor { bench.pages.skills.editor }
        var store: SessionStore { bench.store }

        /// `member`: the person writes and is no admin. `skill`: what the recorded company skill is changed by before it is read.
        init(admin: Bool = true, member: Bool = false, skill change: ([String: Any]) -> [String: Any] = { $0 }) async throws {
            bench = try await Bench(admin: admin)
            let pages = bench.pages, configure = configure
            if member { pages.standing = { AgentsStanding(admin: false, writes: true) } }
            let asks: @MainActor (ConfigureAsk, @escaping @MainActor (Bool) -> Void) -> Bool = { [weak self] ask, answer in
                guard let self else { return false }
                asked.append(ask)
                if let confirms { answer(confirms) } else { answers.append(answer) }
                return true
            }
            configure.asks.shows = asks
            pages.asks.shows = asks
            configure.form = { [pages] in pages.form(of: $0, $1) }
            configure.onChoose = { [pages, unowned configure] page in pages.show(page, open: configure.opened) }
            pages.skills.onDeleted = { [weak self, unowned configure] id in
                self?.deleted.append(id)
                if configure.chosen == .skills, configure.opened == .row(id) { configure.backToList() }
            }
            pages.skills.editor.onSaved = { [weak self, pages, unowned configure] id in
                self?.saved.append(id)
                if configure.chosen == .skills, configure.formShown === pages.skills.editor { configure.finish(showing: .row(id)) }
            }
            configure.choose(.skills)
            try await bench.answer(ConfigureSkillTests.skillsLine, "skills") { Self.change(&$0, change) }
            try await bench.answer(ConfigureSkillTests.mineLine, "me-skills")
            await bench.until { pages.foundation?.state == .listed }
        }

        static func change(_ body: inout [String: Any], _ change: ([String: Any]) -> [String: Any]) {
            body["skills"] = (body["skills"] as? [[String: Any]] ?? []).map(change)
        }

        /// The skills read again, as the stream's word that one changed has them read, the company's answered as `change` leaves
        /// it, or with none where it is nil. It returns once the person's own, read beside them, are held again, so the next read
        /// asked finds neither on its way; what the company's answer changes is the test's to wait for.
        func reread(_ change: (([String: Any]) -> [String: Any])?) async throws {
            bench.pages.readAgain()
            var waited = 0
            while waited < 2, let length = await bench.clock.sleeps.next() {
                if length == SessionStore.agentsFloor { waited += 1 }
            }
            bench.clock.advance(by: SessionStore.agentsFloor)
            if let change {
                try await bench.answer(ConfigureSkillTests.skillsLine, "skills") { Self.change(&$0, change) }
            } else {
                try await bench.answer(ConfigureSkillTests.skillsLine, "skills-empty")
            }
            rereads += 1
            let mark = "Read \(rereads)"
            try await bench.answer(ConfigureSkillTests.mineLine, "me-skills") { body in Self.change(&body) { $0.merging(["description": mark]) { $1 } } }
            await bench.until { self.store.foundations.personalSkills?.value?.first?.description == mark }
        }

        /// A request's body as the server would read it.
        static func body(_ asked: StreamDesk.Asked) throws -> NSDictionary {
            try #require(asked.request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary })
        }

        /// The recorded answer `name`, about the company skill here, as `change` leaves it.
        static func answer(_ name: String, seq: Int = 2, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> HTTPResponse {
            try Wire.answer(name, seq: seq) {
                if $0["id"] != nil { $0["id"] = ConfigureSkillTests.company }
                change(&$0)
            }
        }
    }

    /// Someone else's later write of the company skill: its Markdown, at version 2, by Grace.
    static func theirs(_ text: String, version: Int = 2, at: String = "2026-11-12T10:00:00.250Z") -> ([String: Any]) -> [String: Any] {
        { skill in
            skill.merging(["content_md": text, "version": version, "updated_at": at, "updated_by": "grace", "updated_by_name": "Grace Hopper"]) { $1 }
        }
    }

    /// An admin is offered a new skill, the company's or their own; a member one of their own; a viewer none. The form sends
    /// nothing until it may be saved, then what was typed once, busy and not left meanwhile; made, the form is let go and the new
    /// skill's page shows, the skill listed at once.
    @Test func whoMayMakeASkillIsOfferedItAndItsFormMakesOne() async throws {
        let rig = try await Rig(), configure = rig.configure, editor = rig.editor
        #expect(rig.skills.makes && rig.bench.pages.adds(.skills) == SkillFormWords.newSkill)
        configure.open(.new)
        #expect(configure.formShown === editor && editor.makes == [.company, .personal] && editor.form?.scope == .company)
        #expect(editor.leaving == nil && !editor.busy && rig.bench.pages.title(of: .skills, open: .new) == SkillFormWords.newSkill)
        editor.submit()
        #expect(!editor.busy && !rig.bench.lines.contains("POST /v1/skills"), "nothing typed: nothing is sent")
        editor.name = "Release Checklist"
        editor.summary = "Pre-release verification steps."
        editor.text = "# Release Checklist\n\nVerify CI green before tagging."
        editor.everyChannel = true
        editor.scope = .personal
        #expect(editor.form?.scope == .personal && editor.name == "Release Checklist" && editor.text.hasPrefix("# Release") && !editor.everyChannel, "a person's own is never every channel's")
        editor.scope = .company
        #expect(editor.form?.slug == "release-checklist" && editor.form?.saves == true && editor.leaving == .unsaved)
        editor.submit()
        editor.submit()
        let sent = try await rig.bench.asked("POST /v1/skills")
        #expect(try Rig.body(sent) == ["slug": "release-checklist", "name": "Release Checklist", "description": "Pre-release verification steps.", "content_md": "# Release Checklist\n\nVerify CI green before tagging.", "auto_attach": false])
        #expect(editor.busy)
        configure.backToList()
        configure.choose(.company)
        #expect(configure.chosen == .skills && configure.opened == .new && rig.asked.isEmpty, "not left while its save is on its way")
        sent.answer(try Wire.answer("skill-created", seq: 2))
        await rig.bench.until { !rig.saved.isEmpty }
        let made = "00000000-0000-7000-8000-000000000212"
        #expect(rig.saved == [made] && configure.opened == .row(made) && editor.form == nil && configure.formShown == nil && rig.asked.isEmpty)
        #expect(rig.bench.pages.skill?.name == "Release Checklist" && rig.skills.acts?.writes == true, "the skill made is listed as the store hears of it")
        #expect(rig.bench.lines.filter { $0 == "POST /v1/skills" }.count == 1 && rig.store.skillWrites.isEmpty, "sent once, and let go")
        configure.open(.new)
        #expect(editor.name.isEmpty && editor.text.isEmpty && editor.leaving == nil, "the form opens empty next time")
    }

    /// A member makes only a skill of their own, sent to their own skills; a viewer is offered nothing and their form sends nothing.
    @Test func aMemberMakesOnlyTheirOwnAndAViewerNone() async throws {
        let rig = try await Rig(admin: false, member: true), editor = rig.editor
        #expect(rig.bench.pages.adds(.skills) == SkillFormWords.newSkill)
        rig.configure.open(.new)
        #expect(editor.makes == [.personal] && editor.form?.scope == .personal && editor.form?.may.everyChannel == false)
        editor.scope = .company
        #expect(editor.form?.scope == .personal, "a kind they may not make is not chosen")
        editor.name = "Standup Notes"
        editor.text = "# Standup\n\nYesterday / Today / Blockers."
        editor.submit()
        let sent = try await rig.bench.asked("POST /v1/me/skills")
        #expect(try Rig.body(sent) == ["slug": "standup-notes", "name": "Standup Notes", "content_md": "# Standup\n\nYesterday / Today / Blockers."])
        sent.answer(try Wire.answer("me-skill-created", seq: 2))
        await rig.bench.until { !rig.saved.isEmpty }
        #expect(rig.store.foundations.personalSkills?.value?.count == 2 && rig.skills.acts?.scope == .personal && rig.skills.acts?.channels == nil)
        let viewer = try await Rig(admin: false)
        #expect(!viewer.skills.makes && viewer.bench.pages.adds(.skills) == nil)
        viewer.configure.open(.new)
        #expect(viewer.editor.form == nil && viewer.editor.leaving == nil)
        viewer.editor.name = "Mine"
        viewer.editor.submit()
        #expect(!viewer.editor.busy && !viewer.bench.lines.contains { $0.hasPrefix("POST") })
    }

    /// A refusal is said on the part the server names (a slug taken under the name, Markdown too long under the text), any other
    /// over the form; what was typed stays to be sent again, and typing in the part lets its refusal go.
    @Test func aRefusedSaveSaysWhyOnItsPartAndKeepsWhatWasTyped() async throws {
        let rig = try await Rig(), editor = rig.editor
        rig.configure.open(.new)
        editor.name = "Release Checklist"
        editor.text = "Verify."
        editor.submit()
        try await rig.bench.answer("POST /v1/skills", "refusal-skill-slug-taken")
        await rig.bench.until { !editor.busy }
        var form = try #require(editor.form)
        #expect(form.refusal(on: .slug)?.said.isEmpty == false && form.refusal(on: nil) == nil && form.refusal(on: .content) == nil)
        #expect(editor.name == "Release Checklist" && editor.text == "Verify." && editor.leaving == .unsaved && rig.saved.isEmpty && rig.configure.opened == .new)
        #expect(rig.store.skillWrites.isEmpty, "the refused save is let go")
        editor.name = "Release Checklist 2"
        #expect(editor.form?.refusal(on: .slug) == nil)
        editor.submit()
        try await rig.bench.answer("POST /v1/skills", "refusal-skill-content-too-large")
        await rig.bench.until { !editor.busy }
        form = try #require(editor.form)
        #expect(form.refusal(on: .content)?.said.isEmpty == false && form.refusal(on: nil) == nil)
        editor.text = "Verify twice."
        #expect(editor.form?.refusal(on: .content) == nil)
        editor.submit()
        try await rig.bench.answer("POST /v1/skills", "refusal-skill-not-admin")
        await rig.bench.until { !editor.busy }
        #expect(editor.form?.refusal(on: nil)?.said.isEmpty == false && editor.text == "Verify twice." && editor.form?.saves == true)
    }

    /// An open skill's form sends only what the person changed; saved, the skill's page shows it as it now is. Words typed back
    /// to the skill's own leave nothing to save, and nothing to lose.
    @Test func aSkillIsChangedByOnlyWhatThePersonChanged() async throws {
        let rig = try await Rig(), editor = rig.editor, id = Self.company
        rig.configure.open(.row(id))
        rig.configure.open(.edit(id))
        #expect(rig.configure.formShown === editor && editor.name == "Release Notes" && editor.everyChannel && editor.leaving == nil && editor.form?.saves == false)
        #expect(rig.bench.pages.title(of: .skills, open: .edit(id)) == SkillFormWords.editing("Release Notes"))
        let own = editor.text
        editor.text = own + "\nMore."
        #expect(editor.leaving == .unsaved)
        editor.text = own
        #expect(editor.leaving == nil && editor.form?.saves == false, "its own words again: nothing to save")
        editor.name = "Release Notes v2"
        editor.submit()
        let sent = try await rig.bench.asked("PUT /v1/skills/\(id)")
        #expect(try Rig.body(sent) == ["name": "Release Notes v2", "expected_version": 1, "expected_updated_at": "2026-11-11T09:00:00.656Z"] && editor.busy)
        sent.answer(try Rig.answer("skill-updated") { $0["name"] = "Release Notes v2" })
        await rig.bench.until { !rig.saved.isEmpty }
        #expect(rig.saved == [id] && rig.configure.opened == .row(id) && editor.form == nil && rig.bench.pages.skill?.name == "Release Notes v2")
        #expect(rig.store.skillWrites.isEmpty && rig.asked.isEmpty)
    }

    /// Someone else's change heard while the form is open: what the person did not change takes it at once; where both changed
    /// the text the person's words stay, the form says who, and their version is there to read. Save then asks before it replaces
    /// theirs: kept, nothing is sent; confirmed against a change that moved again meanwhile, it is asked again, never sent unseen.
    @Test func aSaveOverSomeoneElsesChangeAsksFirstAgainstTheChangeAsItStands() async throws {
        let rig = try await Rig(), editor = rig.editor, id = Self.company
        rig.configure.open(.edit(id))
        editor.text = "# Release Notes\n\nMine."
        try await rig.reread { Self.theirs("# Release Notes\n\nTheirs.")($0).merging(["name": "Release Notes (Grace)"]) { $1 } }
        await rig.bench.until { editor.form?.notice != nil }
        let notice = try #require(editor.form?.notice)
        #expect(notice.who == "Grace Hopper" && notice.theirs.content == "# Release Notes\n\nTheirs." && editor.text == "# Release Notes\n\nMine.")
        #expect(editor.name == "Release Notes (Grace)", "the name the person did not change is theirs at once")
        editor.chosen = .theirs
        #expect(editor.shows == .theirs)
        rig.confirms = nil
        editor.submit()
        #expect(rig.asked == [ConfigureAsk(title: SkillFormWords.replaceAsk("Grace Hopper"), body: SkillFormWords.replaceNote, confirm: SkillFormWords.replace, weight: .discards)])
        try #require(rig.answers.count == 1)
        rig.answers[0](false)
        #expect(!editor.busy && !rig.bench.lines.contains { $0.hasPrefix("PUT") }, "kept: nothing is sent")
        editor.submit()
        try await rig.reread(Self.theirs("# Release Notes\n\nTheirs, again.", version: 3, at: "2026-11-12T10:00:01.500Z"))
        await rig.bench.until { editor.form?.notice?.theirs.version == 3 }
        try #require(rig.answers.count == 2)
        rig.answers[1](true)
        #expect(rig.asked.count == 3 && !editor.busy && !rig.bench.lines.contains { $0.hasPrefix("PUT") }, "their change moved: asked again")
        try #require(rig.answers.count == 3)
        rig.answers[2](true)
        let sent = try await rig.bench.asked("PUT /v1/skills/\(id)")
        #expect(try Rig.body(sent) == ["content_md": "# Release Notes\n\nMine.", "expected_version": 3, "expected_updated_at": "2026-11-12T10:00:01.500Z"] && editor.busy)
        sent.answer(try Rig.answer("skill-updated") { $0.merge(["content_md": "# Release Notes\n\nMine.", "version": 4, "updated_at": "2026-11-12T10:00:02.000Z"]) { $1 } })
        await rig.bench.until { !rig.saved.isEmpty }
        #expect(rig.bench.pages.skill?.content == "# Release Notes\n\nMine." && rig.configure.opened == .row(id))
    }

    /// Their change is read while the save is on its way, before the server refuses the save for it: the save did not take, so the
    /// form stays with every word typed, and says who wrote.
    @Test func aSaveRefusedAfterTheirChangeWasReadKeepsTheFormAndItsWords() async throws {
        let rig = try await Rig(), editor = rig.editor, id = Self.company
        rig.configure.open(.edit(id))
        editor.text = "# Release Notes\n\nMine."
        editor.submit()
        let sent = try await rig.bench.asked("PUT /v1/skills/\(id)")
        try await rig.reread(Self.theirs("# Release Notes\n\nTheirs."))
        await rig.bench.until { rig.store.skill(SkillKey(.company, id: id))?.version == 2 }
        sent.answer(try Wire.answer("refusal-skill-conflict", in: "wire-next", seq: 4))
        await rig.bench.until { !editor.busy }
        #expect(rig.saved.isEmpty && rig.configure.opened == .edit(id) && editor.text == "# Release Notes\n\nMine." && editor.leaving == .unsaved)
        #expect(editor.form?.notice?.words == "Grace Hopper changed this skill." && rig.store.skillWrites.isEmpty)
    }

    /// Use theirs is asked first; confirmed, the person's changes go for the skill as it now is, nothing is left to lose, and the
    /// form shows its own text again.
    @Test func useTheirsLetsThePersonsChangesGoAskedFirst() async throws {
        let rig = try await Rig(), editor = rig.editor
        rig.configure.open(.edit(Self.company))
        editor.text = "Mine."
        editor.askUseTheirs()
        #expect(rig.asked.isEmpty, "no one's change is told: nothing to use")
        try await rig.reread(Self.theirs("Theirs."))
        await rig.bench.until { editor.form?.notice != nil }
        editor.chosen = .theirs
        rig.confirms = false
        editor.askUseTheirs()
        #expect(rig.asked.count == 1 && rig.asked[0].weight == .discards && editor.text == "Mine.")
        rig.confirms = true
        editor.askUseTheirs()
        #expect(editor.text == "Theirs." && editor.form?.notice == nil && editor.leaving == nil && editor.shows == .raw)
    }

    /// A skill deleted on the server while its form is open may not be saved; what the person typed stays, to copy.
    @Test func aSkillDeletedWhileItsFormIsOpenMayNotBeSaved() async throws {
        let rig = try await Rig(), editor = rig.editor
        rig.configure.open(.edit(Self.company))
        editor.text = "Mine."
        try await rig.reread(nil)
        await rig.bench.until { editor.form?.gone == true }
        #expect(editor.form?.saves == false && editor.text == "Mine." && editor.leaving == .unsaved)
        editor.submit()
        #expect(!editor.busy && !rig.bench.lines.contains { $0.hasPrefix("PUT") })
        rig.confirms = true
        rig.configure.backToList()
        #expect(rig.configure.opened == nil && editor.form == nil && rig.asked.count == 1, "left once the person says so")
    }

    /// A save answered after another person signed in draws nothing: no form, nothing told saved. A question still up when the
    /// store changed sends nothing to either store.
    @Test func anAnswerAfterAnotherSignInTouchesNothing() async throws {
        let rig = try await Rig(), editor = rig.editor, id = Self.company
        rig.configure.open(.edit(id))
        editor.name = "Renamed"
        editor.submit()
        let sent = try await rig.bench.asked("PUT /v1/skills/\(id)")
        let other = SessionStore(client: SailClient(transport: StreamDesk(), token: "another"))
        rig.configure.closeOpened()
        rig.bench.pages.use(other)
        #expect(editor.form == nil && !editor.busy)
        sent.answer(try Rig.answer("skill-updated"))
        await rig.bench.until { rig.store.skillWrites[SkillKey(.company, id: id)]?.underWay == false }
        #expect(editor.form == nil && rig.saved.isEmpty && rig.skills.acts == nil && rig.configure.opened == nil)

        let asking = try await Rig()
        asking.configure.open(.row(id))
        await asking.bench.until { asking.skills.acts != nil }
        asking.confirms = nil
        asking.skills.askDelete()
        try #require(asking.answers.count == 1)
        asking.bench.pages.use(SessionStore(client: SailClient(transport: StreamDesk(), token: "another")))
        asking.answers[0](true)
        #expect(asking.store.skillWrites.isEmpty && !asking.bench.lines.contains { $0.hasPrefix("DELETE") } && asking.deleted.isEmpty)
    }

    /// Configure left while a save is on its way keeps the form as it was; its answer, landed meanwhile, is acted on as Configure
    /// shows again: the form is let go and the skill's page shows.
    @Test func aSaveAnsweredWhileConfigureIsNotShownIsActedOnAsItShowsAgain() async throws {
        let rig = try await Rig(), editor = rig.editor, id = Self.company, pages = rig.bench.pages
        rig.configure.open(.edit(id))
        editor.name = "Renamed"
        editor.submit()
        let sent = try await rig.bench.asked("PUT /v1/skills/\(id)")
        pages.show(nil)
        sent.answer(try Rig.answer("skill-updated") { $0["name"] = "Renamed" })
        await rig.bench.until { rig.store.skillWrites[SkillKey(.company, id: id)]?.underWay == false }
        #expect(editor.busy && rig.saved.isEmpty && rig.configure.opened == .edit(id), "not shown: nothing is drawn")
        pages.show(.skills, open: rig.configure.opened)
        #expect(rig.saved == [id] && rig.configure.opened == .row(id) && editor.form == nil && rig.store.skillWrites.isEmpty && pages.skill?.name == "Renamed")
    }

    /// A show asked from inside a show (a save acted on as its page takes its hold again sends the window elsewhere) leaves every
    /// page told what shows now, not what the outer show was asked.
    @Test func aShowAskedFromInsideAShowLeavesEveryPageToldWhatShowsNow() async throws {
        let rig = try await Rig(), editor = rig.editor, id = Self.company, pages = rig.bench.pages
        rig.configure.open(.edit(id))
        editor.name = "Renamed"
        editor.submit()
        let sent = try await rig.bench.asked("PUT /v1/skills/\(id)")
        pages.show(nil)
        sent.answer(try Rig.answer("skill-updated") { $0["name"] = "Renamed" })
        await rig.bench.until { rig.store.skillWrites[SkillKey(.company, id: id)]?.underWay == false }
        editor.onSaved = { [pages] _ in pages.show(.connectors, open: .new) }
        pages.show(.skills, open: .edit(id))
        #expect(pages.shown?.page == .connectors && pages.shown?.open == .new && pages.connectors.shown == .new && pages.skill == nil)
    }

    /// Escape leaves a skill's edit for the skill's page, as its Cancel and its crumb do; a new skill's form for the list.
    @Test func escapeFromAnEditGoesBackToTheSkillsPage() async throws {
        let rig = try await Rig(), id = Self.company
        let surface = ConfigureSurface(shell: ShellModel(defaults: Support.defaults()), configure: rig.configure, pages: rig.bench.pages, mono: MonoFaces(try LabelFont(directory: LookTests.fonts)))
        let host = ConfigureHost(rootView: surface)
        rig.configure.open(.edit(id))
        host.cancelOperation(nil)
        #expect(rig.configure.opened == .row(id))
        rig.configure.open(.new)
        host.cancelOperation(nil)
        #expect(rig.configure.opened == nil)
        rig.configure.open(.edit("not-read"))
        #expect(rig.editor.form == nil)
        host.cancelOperation(nil)
        #expect(rig.configure.opened == .row("not-read"), "an edit not yet read is left for its row's page too")
    }

    /// An admin deletes a skill from its page, asked first on a sheet whose purpose is to destroy, in words that say which
    /// channels lose it; kept, nothing is sent; refused, the server's words stand on its page and the write is let go; deleted,
    /// its page goes back to the list and the skill leaves it. Who may not write it is offered nothing and asked nothing.
    @Test func aSkillIsDeletedFromItsPageAskedFirst() async throws {
        let rig = try await Rig(), skills = rig.skills, id = Self.company
        rig.configure.open(.row(id))
        await rig.bench.until { skills.acts != nil }
        let acts = try #require(skills.acts)
        #expect(acts.writes && acts.kind == SkillFormWords.kind(.company, version: nil) && !acts.deleting && !acts.waits && acts.refusal == nil)
        rig.confirms = false
        skills.askDelete()
        #expect(rig.asked == [ConfigureAsk(title: SkillFormWords.deleteAsk("Release Notes"), body: SkillFormWords.deleteNote(.company, everyChannel: true), confirm: SkillFormWords.delete, weight: .destroys)])
        #expect(rig.store.skillWrites.isEmpty && !rig.bench.lines.contains { $0.hasPrefix("DELETE") }, "kept: nothing is sent")
        rig.confirms = true
        skills.askDelete()
        let refused = try await rig.bench.asked("DELETE /v1/skills/\(id)")
        #expect(skills.acts?.deleting == true && skills.acts?.waits == true)
        skills.askDelete()
        #expect(rig.asked.count == 2, "one at a time")
        refused.answer(try Wire.answer("refusal-skill-not-admin", seq: 2))
        await rig.bench.until { skills.acts?.deleting == false }
        #expect(skills.acts?.refusal?.hasPrefix(SkillFormWords.deleteFailed) == true && rig.deleted.isEmpty && rig.store.skillWrites.isEmpty)
        skills.askDelete()
        #expect(skills.acts?.refusal == nil, "asked again: the last refusal is let go")
        try await rig.bench.asked("DELETE /v1/skills/\(id)").answer(HTTPResponse(status: 204, headers: ["seq": "3"], body: Data()))
        await rig.bench.until { !rig.deleted.isEmpty }
        #expect(rig.deleted == [id] && rig.configure.opened == nil && skills.acts == nil && rig.store.skillWrites.isEmpty)
        #expect(rig.store.foundations.skills?.value?.contains { $0.id == id } == false)

        let member = try await Rig(admin: false, member: true)
        member.configure.open(.row(id))
        await member.bench.until { member.skills.acts != nil }
        #expect(member.skills.acts?.writes == false)
        member.skills.askDelete()
        #expect(member.asked.isEmpty && member.store.skillWrites.isEmpty)
        member.configure.open(.row(Self.mine))
        #expect(member.skills.acts?.writes == true && member.skills.acts?.kind == SkillFormWords.kind(.personal, version: nil), "their own is theirs to change")
    }

    /// A skill's page lists its versions newest first, each with who made it and when, the current one marked; each opens what
    /// it said. A version that is not the current one is rolled back to, asked first in words that say which version it becomes:
    /// refused, the server's words stand on the version's page; rolled back, the skill's page shows again and its history is
    /// Someone who is not the person signed in (the rig signs in as Ada, whom the recorded answers name), as a version names them.
    static let grace: [String: Any] = ["created_by": "fde_00000000000000000000000000000003", "created_by_name": "Grace Hopper"]

    /// read again. Who may not write the skill is offered no roll back.
    @Test func aSkillsHistoryOpensEachVersionAndRollsBackAskedFirst() async throws {
        let current: ([String: Any]) -> [String: Any] = { $0.merging(["version": 2, "updated_at": "2026-11-11T12:00:00.657Z"]) { $1 } }
        let rig = try await Rig(skill: current), skills = rig.skills, id = Self.company
        rig.configure.open(.row(id))
        #expect(skills.acts?.history.state == .reading)
        try await rig.bench.answer("GET /v1/skills/\(id)/versions", "skill-versions") { body in
            guard var versions = body["versions"] as? [[String: Any]], versions.count == 2 else { return }
            versions[1].merge(Self.grace) { $1 }
            body["versions"] = versions
        }
        await rig.bench.until { skills.acts?.history.state == .listed }
        let history = try #require(skills.acts?.history)
        #expect(history.rows.map(\.id) == [2, 1] && history.rows.map(\.current) == [true, false])
        #expect(history.rows.map { $0.detail.hasPrefix("You") } == [true, false], "the person's own is said as theirs")
        #expect(history.rows.last?.detail.hasPrefix("Grace Hopper") == true, "who made another's, by name")
        skills.open(version: 7)
        #expect(skills.version == nil, "no such version")
        skills.open(version: 2)
        #expect(skills.version?.page?.rollsBack == false && skills.version?.skill == "Release Notes", "the current version is not rolled back to")
        skills.askRollBack()
        #expect(rig.asked.isEmpty)
        #expect(skills.closeVersion() && skills.version == nil && !skills.closeVersion())
        skills.open(version: 1)
        let page = try #require(skills.version?.page)
        #expect(page.rollsBack && page.name == "Release Checklist" && page.text.hasSuffix("before tagging.") && skills.version?.rolling == false)
        rig.confirms = false
        skills.askRollBack()
        #expect(rig.asked == [ConfigureAsk(title: "Roll back to version 1?", body: SkillFormWords.rollBackNote(current: 2), confirm: SkillFormWords.rollBack)])
        #expect(rig.store.skillWrites.isEmpty)
        rig.confirms = true
        skills.askRollBack()
        let line = "POST /v1/skills/\(id)/versions/1:rollback"
        let refused = try await rig.bench.asked(line)
        #expect(skills.version?.rolling == true)
        refused.answer(try Wire.answer("refusal-skill-not-admin", seq: 2))
        await rig.bench.until { skills.version?.rolling == false }
        #expect(skills.version?.refusal?.isEmpty == false && skills.version?.number == 1 && rig.store.skillWrites.isEmpty)
        skills.askRollBack()
        try await rig.bench.asked(line).answer(try Rig.answer("skill-rolled-back", seq: 3) { $0.merge(["version": 3, "updated_at": "2026-11-11T12:00:00.900Z"]) { $1 } })
        await rig.bench.until { skills.version == nil }
        #expect(rig.bench.pages.skill?.content?.hasSuffix("before tagging.") == true && skills.acts?.refusal == nil && rig.store.skillWrites.isEmpty)
        #expect(await rig.bench.desk.asked.next()?.line == "GET /v1/skills/\(id)/versions", "its history is read again")

        let member = try await Rig(admin: false, member: true, skill: current)
        member.configure.open(.row(id))
        try await member.bench.answer("GET /v1/skills/\(id)/versions", "skill-versions")
        await member.bench.until { member.skills.acts?.history.state == .listed }
        member.skills.open(version: 1)
        #expect(member.skills.version?.page?.rollsBack == false)
        member.skills.askRollBack()
        #expect(member.asked.isEmpty && member.store.skillWrites.isEmpty)
    }

    /// A roll back refused for someone else's write says who on the version's page, rolls nothing back, and may be asked again.
    @Test func aRollBackSomeoneElseGotAheadOfSaysWhoAndRollsNothingBack() async throws {
        let rig = try await Rig { $0.merging(["version": 2, "updated_at": "2026-11-11T12:00:00.657Z"]) { $1 } }, skills = rig.skills, id = Self.company
        rig.configure.open(.row(id))
        try await rig.bench.answer("GET /v1/skills/\(id)/versions", "skill-versions")
        await rig.bench.until { skills.acts?.history.state == .listed }
        skills.open(version: 1)
        let text = rig.bench.pages.skill?.content
        skills.askRollBack()
        let sent = try await rig.bench.asked("POST /v1/skills/\(id)/versions/1:rollback")
        #expect(try Rig.body(sent) == ["expected_version": 2, "expected_updated_at": "2026-11-11T12:00:00.657Z"])
        sent.answer(try Wire.answer("refusal-skill-conflict", in: "wire-next", seq: 4) { $0.merge(["updated_by": Self.grace["created_by"] ?? "", "updated_by_name": "Grace Hopper"]) { $1 } })
        await rig.bench.until { skills.version?.rolling == false }
        #expect(skills.version?.refusal == "Grace Hopper changed this skill." && skills.version?.number == 1 && rig.store.skillWrites.isEmpty)
        #expect(rig.bench.pages.skill?.content == text && skills.version?.waits == false)
    }

    /// A company skill not every channel takes lists the person's channels it is attached to and offers the others; attached, the
    /// channel is listed at once and no longer offered; taken off, it is offered again; refused, the server's words stand on the
    /// page. One every channel takes, and a person's own, draw no channels; a member may attach though they may not edit; a viewer
    /// sees the channels and may do nothing.
    @Test func aSkillIsAttachedToAChannelAndTakenOffFromItsPage() async throws {
        let byHand: ([String: Any]) -> [String: Any] = { $0.merging(["auto_attach": false, "channels": [["id": Self.acme, "name": "acme"]]]) { $1 } }
        let rig = try await Rig(admin: false, member: true, skill: byHand), skills = rig.skills, id = Self.company
        rig.configure.open(.row(id))
        await rig.bench.until { skills.acts != nil }
        var channels = try #require(skills.acts?.channels)
        #expect(channels.rows.map(\.title) == ["# acme"] && channels.offered.map(\.id) == [Self.beta] && channels.attaches && skills.acts?.writes == false)
        skills.attach(Self.acme)
        skills.attach("no-such-channel")
        #expect(rig.store.skillWrites.isEmpty, "only a channel offered is attached")
        skills.attach(Self.beta)
        #expect(skills.acts?.channels?.attaching == true && skills.acts?.waits == true)
        try await rig.bench.answer("GET /v1/channels/\(Self.beta)/skills", "skills-empty")
        try await rig.bench.asked("PUT /v1/channels/\(Self.beta)/skills/\(id)").answer(try Rig.answer("channel-skill-attached"))
        await rig.bench.until { skills.acts?.waits == false }
        channels = try #require(skills.acts?.channels)
        #expect(channels.rows.map(\.title) == ["# acme", "# beta"] && channels.offered.isEmpty && !channels.attaching && rig.store.skillWrites.isEmpty)
        skills.detach(Self.acme)
        #expect(skills.acts?.channels?.rows.first?.detaching == true)
        try await rig.bench.asked("DELETE /v1/channels/\(Self.acme)/skills/\(id)").answer(try Wire.answer("refusal-skill-not-admin", seq: 3))
        await rig.bench.until { skills.acts?.waits == false }
        #expect(skills.acts?.refusal?.isEmpty == false && skills.acts?.channels?.rows.count == 2)
        skills.detach(Self.acme)
        try await rig.bench.asked("DELETE /v1/channels/\(Self.acme)/skills/\(id)").answer(HTTPResponse(status: 204, headers: ["seq": "4"], body: Data()))
        await rig.bench.until { skills.acts?.waits == false }
        channels = try #require(skills.acts?.channels)
        #expect(channels.rows.map(\.title) == ["# beta"] && channels.offered.map(\.title) == ["# acme"] && skills.acts?.refusal == nil)
        rig.configure.open(.row(Self.mine))
        #expect(skills.acts?.channels == nil, "a person's own skill is attached to no channel")

        let auto = try await Rig()
        auto.configure.open(.row(id))
        await auto.bench.until { auto.skills.acts != nil }
        #expect(auto.skills.acts?.channels == nil && auto.bench.pages.skill?.auto == true, "every channel takes it: its page says so in a line")
        let viewer = try await Rig(admin: false, skill: byHand)
        viewer.configure.open(.row(id))
        await viewer.bench.until { viewer.skills.acts != nil }
        #expect(viewer.skills.acts?.channels?.attaches == false && viewer.skills.acts?.channels?.offered.isEmpty == true)
        viewer.skills.detach(Self.acme)
        #expect(viewer.store.skillWrites.isEmpty)
    }

    /// A refusal is said by whoever asked the write, whichever of them the store tells first: a channel's setup open beside Settings
    /// says that of its own detach, not the skill's page there; and the skill's page that of its own, not the setup.
    @Test(arguments: [true, false]) func aRefusalIsSaidWhereItsWriteWasAsked(settingsFirst: Bool) async throws {
        let rig = try await Rig { $0.merging(["auto_attach": false, "channels": [["id": Self.acme, "name": "acme"]]]) { $1 } }
        let store = rig.store, settings = store.onChange
        let setup = ChannelSetupModel(store: store, channel: Self.acme, standing: { AgentsStanding(admin: true, writes: true) })
        store.onChange = { changed in
            if !settingsFirst { setup.heard() }
            settings(changed)
            if settingsFirst { setup.heard() }
        }
        rig.configure.open(.row(Self.company))
        setup.start()
        try await rig.bench.asked("GET /v1/channels/\(Self.acme)/setup").answer(try Wire.answer("channel-setup", in: "wire-next", seq: 1) { body in
            body["channel_id"] = Self.acme
            body["skills"] = (body["skills"] as? [[String: Any]] ?? []).map { $0.merging(["id": Self.company]) { $1 } }
        })
        await rig.bench.until { setup.page.skills.content?.contains { $0.id == Self.company && $0.detaches } == true && rig.skills.acts != nil }
        let refused = { try await rig.bench.asked("DELETE /v1/channels/\(Self.acme)/skills/\(Self.company)").answer(try Wire.answer("refusal-environment-not-yours", seq: 0)) }
        setup.detach(skill: Self.company)
        #expect(setup.busy == .detach(Self.company) && rig.skills.acts?.waits == true)
        try await refused()
        await rig.bench.until { store.skillWrites.isEmpty }
        #expect(setup.refusal?.ask == .detach(Self.company) && rig.skills.acts?.refusal == nil)
        setup.dismissRefusal()
        rig.skills.detach(Self.acme)
        #expect(setup.busy == .detach(Self.company))
        try await refused()
        await rig.bench.until { store.skillWrites.isEmpty }
        #expect(setup.refusal == nil && rig.skills.acts?.refusal != nil)
    }
}
