import Foundation
import SailAPI
import SailPanels
@testable import SailPhoneConfigure
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo
import SailSession
@testable import SailTouchEditor
import SailTouchLook
import Testing
import UIKit

/// A skill's draft on the demo's server: made from the skill held, kept while it holds changes, a save asked of the store and its
/// answer landed on the form (a new skill opening as the one made), a refusal said on its part, someone else's write noticed while the
/// page is open, and what Configure offers to make by who the person is.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SkillDraftTests {
    private static let admin = AgentsStanding(admin: true, writes: true)

    /// A change of a skill refused as someone else's write got ahead of it (the recorded `409`), once the test says so.
    private struct HeldRefusal: DemoScript {
        private let said = AsyncStream<Void>.makeStream()

        func answer() {
            said.continuation.finish()
        }

        func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
            guard request.method == .put else { return nil }
            for await _ in said.stream {}
            return try? goldens.exchange("refusal-skill-conflict", in: "wire-next").response
        }
    }

    private func started(_ skills: DemoSkills = DemoSkills(), before: (any DemoScript)? = nil) async -> PhoneSession {
        let server = DemoServer(goldens: Goldens.root, scripts: [before, skills, DemoFoundations()].compactMap(\.self))
        let session = PhoneSession(client: SailClient(transport: server, token: "demo"))
        session.start()
        await ConfigureTests.until(session) { session.store.me != nil }
        _ = session.store.showFoundations([.skills, .personalSkills])
        await ConfigureTests.until(session) { session.store.foundations.skills?.value != nil && session.store.foundations.personalSkills?.value != nil }
        return session
    }

    @Test func aPagesKeyNamesItsSkillOrANewOneOfAScope() {
        #expect(SkillPage.open("skill_demo_2").key == "skill_demo_2" && SkillPage(key: "skill_demo_2") == .open("skill_demo_2"))
        #expect(SkillPage.new(.personal).key == "new:personal" && SkillPage(key: "new:company") == .new(.company))
        #expect(SkillPage(key: "new:other") == .open("new:other"))
        #expect(SkillTextKey.theirsOf(SkillTextKey.theirs("s1")) == "s1" && SkillTextKey.theirsOf("s1") == nil)
    }

    @Test func configureOffersToMakeWhatThePersonMay() {
        #expect(SkillWriting.makes(Self.admin) == [.company, .personal])
        #expect(SkillWriting.makes(AgentsStanding(admin: false, writes: true)) == [.personal])
        #expect(SkillWriting.makes(AgentsStanding(admin: false, writes: false)).isEmpty)
    }

    @Test func aDraftIsMadeFromTheSkillHeldAndKeptWhileItHoldsChanges() async {
        let session = await started()
        let drafts = SkillDrafts()
        #expect(SkillWriting.scope(of: "skill_demo_mine_1", in: session.store) == .personal && SkillWriting.scope(of: "nope", in: session.store) == nil)
        #expect(drafts.draft(.open("nope"), session: session, standing: Self.admin) == nil)
        let draft = drafts.draft(.open("skill_demo_2"), session: session, standing: Self.admin)
        #expect(draft?.form.name == "Release notes" && draft?.key == SkillKey(.company, id: "skill_demo_2"))
        let unchanged = drafts.draft(.open("skill_demo_2"), session: session, standing: Self.admin)
        #expect(unchanged !== draft, "a draft with nothing changed is made again from the store")
        unchanged?.form.name = "Changed"
        #expect(drafts.draft(.open("skill_demo_2"), session: session, standing: Self.admin) === unchanged && drafts.kept("skill_demo_2", session: session) === unchanged)
        #expect(drafts.keptOrMade(.open("skill_demo_2"), session: session, standing: Self.admin) === unchanged)
        drafts.release(.open("skill_demo_2"))
        #expect(drafts.kept("skill_demo_2", session: session) == nil)
        let made = drafts.keptOrMade(.open("skill_demo_2"), session: session, standing: Self.admin)
        #expect(made != nil && drafts.keptOrMade(.open("skill_demo_2"), session: session, standing: Self.admin) === made)
    }

    @Test func aChangeSavedLandsOnTheFormWithItsNewVersion() async throws {
        let session = await started()
        let draft = try #require(SkillDrafts().draft(.open("skill_demo_2"), session: session, standing: Self.admin))
        draft.form.touch()
        draft.form.typed("# Release notes\n\nNewest first, linked.")
        #expect(draft.saves)
        draft.save()
        #expect(draft.form.step == .saving && !draft.saves)
        await ConfigureTests.until(session) { draft.form.step == .editing }
        #expect(draft.form.told == "Saved as version 3." && !draft.form.changed && session.store.skillWrites.isEmpty)
        #expect(session.store.skill(draft.key)?.content == "# Release notes\n\nNewest first, linked.")
    }

    @Test func aNewSkillMadeOpensAsTheSkillMade() async throws {
        let session = await started()
        let draft = try #require(SkillDrafts().draft(.new(.personal), session: session, standing: Self.admin))
        draft.form.name = "Weekly review"
        draft.form.touch()
        draft.form.typed("# Weekly review")
        draft.save()
        await ConfigureTests.until(session) { draft.form.id != nil }
        #expect(draft.key == SkillKey(.personal, id: "skill_demo_mine_new") && draft.form.told == "Made." && draft.form.slug == "weekly-review")
        #expect(session.store.foundations.personalSkills?.value?.contains { $0.id == "skill_demo_mine_new" } == true)
    }

    @Test func aSlugTakenIsSaidUnderTheSlug() async throws {
        let session = await started(DemoSkills(save: .slugTaken))
        let draft = try #require(SkillDrafts().draft(.new(.company), session: session, standing: Self.admin))
        draft.form.name = "Release Checklist"
        draft.form.touch()
        draft.form.typed("x")
        draft.save()
        await ConfigureTests.until(session) { draft.form.step == .editing }
        #expect(draft.form.refusal(on: .slug) == FieldProblem("Skill slug 'release-checklist' already exists.", remedy: "Try 'release-checklist-2'.") && session.store.skillWrites.isEmpty)
    }

    @Test func theirWriteWhileThePageIsOpenIsNoticedAndUntouchedMarkdownTakesTheirs() async throws {
        let session = await started(DemoSkills(theirs: true))
        let draft = try #require(SkillDrafts().draft(.open(DemoSkills.changed), session: session, standing: Self.admin))
        draft.form.name = "My release notes"
        session.store.readFoundationsAgain()
        await ConfigureTests.until(session) { draft.form.notice != nil }
        #expect(draft.form.notice?.words == "Ada Lovelace changed this skill." && draft.form.name == "My release notes")
        #expect(draft.form.content.hasSuffix("Link each to its pull request."), "the Markdown the person did not touch takes theirs")
        draft.useTheirs()
        #expect(draft.form.name == "Release notes for customers" && !draft.form.changed)
    }

    /// Ada's change is read while the save is on its way, before the server refuses the save for it: it is felt as refused, never as
    /// done, and the words typed stay.
    @Test func aSaveRefusedAfterTheirChangeWasReadIsFeltRefusedAndKeepsTheWords() async throws {
        let refusal = HeldRefusal()
        let session = await started(DemoSkills(theirs: true), before: refusal)
        let draft = try #require(SkillDrafts().draft(.open(DemoSkills.changed), session: session, standing: Self.admin))
        draft.form.name = "My release notes"
        draft.save()
        let going = draft.write
        await ConfigureTests.until(session) { session.store.skill(draft.key)?.version == 3 }
        refusal.answer()
        await ConfigureTests.until(session) { draft.form.step == .editing }
        #expect(ConfigureWrite.refused(going, draft.write) && !ConfigureWrite.took(going, draft.write))
        #expect(draft.form.name == "My release notes" && draft.form.changed && draft.form.notice?.words == "Ada Lovelace changed this skill.")
    }

    /// Use theirs is let go while a save is on its way.
    @Test func theirsIsNotTakenWhileASaveIsOnItsWay() async throws {
        let session = await started(DemoSkills(save: .hangs, theirs: true))
        let draft = try #require(SkillDrafts().draft(.open(DemoSkills.changed), session: session, standing: Self.admin))
        draft.form.name = "My release notes"
        session.store.readFoundationsAgain()
        await ConfigureTests.until(session) { draft.form.notice != nil }
        draft.save()
        draft.useTheirs()
        #expect(draft.form.step == .saving && draft.form.name == "My release notes" && draft.form.notice != nil)
    }

    @Test func noSaveIsAskedWhileAnotherWriteOfTheSkillIsOnItsWay() async throws {
        let session = await started(DemoSkills(save: .hangs))
        let draft = try #require(SkillDrafts().draft(.open("skill_demo_3"), session: session, standing: Self.admin))
        session.store.write(.delete, skill: draft.key)
        draft.form.name = "Other"
        #expect(!draft.saves)
        draft.save()
        #expect(draft.form.step == .editing)
    }

    @Test func theDemosVersionsAreNewestFirstAndARollBackIsOnePastTheCurrent() async {
        let session = await started()
        let key = SkillKey(.company, id: "skill_demo_1")
        session.store.readSkillVersions(key)
        await ConfigureTests.until(session) { session.store.skillVersions[key]?.read.value != nil }
        #expect(session.store.skillVersions[key]?.read.value?.map(\.version) == [4, 3, 2, 1])
        session.store.write(.rollBack(2, over: nil), skill: key)
        await ConfigureTests.until(session) { session.store.skillWrites[key]?.underWay == false }
        #expect(session.store.skill(key)?.version == 5)
    }

    /// An editor really open on the text, in a window as the text page holds it.
    private func editor(_ words: String) async -> MarkdownEditing {
        let editing = MarkdownEditing(mode: .rich)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.addSubview(editing.view)
        editing.view.frame = window.bounds
        window.makeKeyAndVisible()
        await editing.open(words, dress: MarkdownDress(look: .light, traits: UITraitCollection(userInterfaceStyle: .light)))
        return editing
    }

    /// The person opened the text and went back untouched; Ada saves new words: the editor is opened again on hers, so a keystroke and a
    /// save never send the old words back over them.
    @Test func anOpenEditorThePersonDidNotTouchIsOpenedAgainOnTheirWords() async throws {
        let session = await started(DemoSkills(theirs: true))
        let draft = try #require(SkillDrafts().draft(.open(DemoSkills.changed), session: session, standing: Self.admin))
        draft.editing = await editor(draft.form.content)
        session.store.readFoundationsAgain()
        await ConfigureTests.until(session) { draft.form.base.version == 3 }
        await draft.reopening?.value
        #expect(draft.editing?.text.hasSuffix("Link each to its pull request.") == true)
        #expect(draft.form.notice == nil && !draft.form.touched)
    }

    @Test func anEditorThePersonTouchedKeepsTheirWordsAndTheirWriteIsNoticed() async throws {
        let session = await started(DemoSkills(theirs: true))
        let draft = try #require(SkillDrafts().draft(.open(DemoSkills.changed), session: session, standing: Self.admin))
        let editing = await editor(draft.form.content)
        draft.editing = editing
        draft.form.touch()
        session.store.readFoundationsAgain()
        await ConfigureTests.until(session) { draft.form.notice != nil }
        #expect(draft.reopening == nil && editing.text == "# Release notes\n\nSummarise user-visible changes, newest first.")
    }

    /// A save's answer lands on an editor left untouched since: it holds the words saved.
    @Test func aSavesAnswerReopensAnUntouchedEditorOnTheWordsSaved() async throws {
        let session = await started()
        let draft = try #require(SkillDrafts().draft(.open("skill_demo_3"), session: session, standing: Self.admin))
        draft.editing = await editor("stale")
        draft.form.name = "Tax"
        draft.save()
        await ConfigureTests.until(session) { draft.form.step == .editing }
        await draft.reopening?.value
        #expect(draft.editing?.text == draft.form.content)
    }

    @Test func aSheetOpenWhileTheirWriteLandsTellsTheirChangeInsteadOfOverwritingIt() async throws {
        let session = await started(DemoSkills(theirs: true))
        let draft = try #require(SkillDrafts().draft(.open(DemoSkills.changed), session: session, standing: Self.admin))
        let opened = draft.form.name
        session.store.readFoundationsAgain()
        await ConfigureTests.until(session) { draft.form.base.version == 3 }
        #expect(draft.form.name == "Release notes for customers")
        draft.form.set(.name, to: "Mine", openedOn: opened)
        #expect(draft.form.name == "Mine" && draft.form.replaces)
    }

    @Test func thePersonsOwnRollBackWithTheDraftOpenBecomesItsBaseUntold() async throws {
        let session = await started()
        let draft = try #require(SkillDrafts().draft(.open("skill_demo_1"), session: session, standing: Self.admin))
        draft.form.name = "Mine"
        session.store.write(.rollBack(2, over: nil), skill: draft.key)
        await ConfigureTests.until(session) { draft.form.base.version == 5 }
        #expect(draft.form.notice == nil && draft.form.name == "Mine")
    }

    @Test func aSkillDeletedWhileItsPageIsOpenIsSaidAndCannotBeSaved() async throws {
        let session = await started(DemoSkills(deletes: true))
        let draft = try #require(SkillDrafts().draft(.open(DemoSkills.changed), session: session, standing: Self.admin))
        draft.form.name = "Mine"
        session.store.readFoundationsAgain()
        await ConfigureTests.until(session) { draft.form.gone }
        #expect(!draft.saves && draft.form.name == "Mine")
    }

    @Test func aDeleteOfThePersonsOwnIsNotToldAsSomeoneElses() async throws {
        let session = await started()
        let draft = try #require(SkillDrafts().draft(.open("skill_demo_3"), session: session, standing: Self.admin))
        session.store.write(.delete, skill: draft.key)
        await ConfigureTests.until(session) { session.store.skillWrites[draft.key]?.underWay == false }
        #expect(!draft.form.gone)
    }

    @Test func anAttachOfASkillAChannelHoldsAlreadyOffersNothingToUndo() async throws {
        let session = await started(DemoSkills(attached: true))
        let key = SkillKey(.company, id: "skill_demo_2")
        session.store.write(.attach(channel: DemoCompany.recordedChannel), skill: key)
        await ConfigureTests.until(session) { session.store.skillWrites[key]?.underWay == false }
        #expect(session.store.skillWrites[key]?.outcome == .already)
    }

    @Test func draftsNeverOutliveTheirSession() async throws {
        let first = await started()
        let drafts = SkillDrafts()
        let made = try #require(drafts.draft(.new(.company), session: first, standing: Self.admin))
        made.form.name = "Ada's secret plan"
        let second = await started()
        let other = try #require(drafts.keptOrMade(.new(.company), session: second, standing: Self.admin))
        #expect(other !== made && other.form.name.isEmpty)
        #expect(drafts.kept("new:company", session: first)?.form.name.isEmpty != false, "going back lets the second session's go too")
    }
}
