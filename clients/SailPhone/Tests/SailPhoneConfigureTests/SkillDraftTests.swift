import Foundation
import SailAPI
import SailPanels
@testable import SailPhoneConfigure
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo
import SailSession
import Testing

/// A skill's draft on the demo's server: made from the skill held, kept while it holds changes, a save asked of the store and its
/// answer landed on the form (a new skill opening as the one made), a refusal said on its part, someone else's write noticed while the
/// page is open, and what Configure offers to make by who the person is.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SkillDraftTests {
    private static let admin = AgentsStanding(admin: true, writes: true)

    private func started(_ skills: DemoSkills = DemoSkills()) async -> PhoneSession {
        let server = DemoServer(goldens: Goldens.root, scripts: [skills, DemoFoundations()])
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
        #expect(SkillAdds.scopes(Self.admin) == [.company, .personal])
        #expect(SkillAdds.scopes(AgentsStanding(admin: false, writes: true)) == [.personal])
        #expect(SkillAdds.scopes(AgentsStanding(admin: false, writes: false)).isEmpty)
    }

    @Test func aDraftIsMadeFromTheSkillHeldAndKeptWhileItHoldsChanges() async {
        let session = await started()
        let drafts = SkillDrafts()
        #expect(SkillPage.scope(of: "skill_demo_mine_1", in: session.store) == .personal && SkillPage.scope(of: "nope", in: session.store) == nil)
        #expect(drafts.draft(.open("nope"), session: session, standing: Self.admin) == nil)
        let draft = drafts.draft(.open("skill_demo_2"), session: session, standing: Self.admin)
        #expect(draft?.form.name == "Release notes" && draft?.key == SkillKey(.company, id: "skill_demo_2"))
        let unchanged = drafts.draft(.open("skill_demo_2"), session: session, standing: Self.admin)
        #expect(unchanged !== draft, "a draft with nothing changed is made again from the store")
        unchanged?.form.name = "Changed"
        #expect(drafts.draft(.open("skill_demo_2"), session: session, standing: Self.admin) === unchanged && drafts.kept("skill_demo_2") === unchanged)
        #expect(drafts.keptOrMade(.open("skill_demo_2"), session: session, standing: Self.admin) === unchanged)
        drafts.release(.open("skill_demo_2"))
        #expect(drafts.kept("skill_demo_2") == nil)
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
        #expect(draft.form.refusal(on: .slug) == "Skill slug 'release-checklist' already exists." && session.store.skillWrites.isEmpty)
    }

    @Test func theirWriteWhileThePageIsOpenIsNoticedAndTheEditorKeepsTheWords() async throws {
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
        session.store.write(.rollBack(2), skill: key)
        await ConfigureTests.until(session) { session.store.skillWrites[key]?.underWay == false }
        #expect(session.store.skill(key)?.version == 5)
    }
}
