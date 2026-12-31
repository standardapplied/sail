import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailSession
import Testing

/// A skill's form (WIRE.md 4zzd AE4): who may do what, what may be saved, what a save sends (only what changed; the Markdown only where
/// touched and not its own bytes), a slug made from a new skill's name and never changed after, a refusal under the part it is about,
/// the version said only where a save made one, and someone else's write noticed and asked about, never silently written over.
@Suite struct SkillFormTests {
    private static let admin = AgentsStanding(admin: true, writes: true)
    private static let member = AgentsStanding(admin: false, writes: true)
    private static let viewer = AgentsStanding(admin: false, writes: false)
    private static let then = Date(timeIntervalSince1970: 1_000_000)

    private static func skill(
        name: String = "Renewal playbook", description: String? = "When a customer is within 60 days", content: String = "# Renewal\r\n\r\nStart from the last two quotes.\n",
        auto: Bool = false, version: Int = 4, at: Date = then, by: String = "Ada Lovelace"
    ) -> Skill {
        Skill(
            id: "skill_1", slug: "renewal-playbook", name: name, description: description, autoAttach: auto, content: content, version: version,
            updatedBy: "fde_ada", updatedByName: by, updatedAt: at
        )
    }

    private static func open(_ skill: Skill = skill(), standing: AgentsStanding = admin, scope: SkillScope = .company) -> SkillForm {
        SkillForm(skill, scope: scope, may: SkillMay(scope, standing: standing))
    }

    /// The copy a change is sent over: the recorded skill's, or theirs a minute on.
    private static func basis(later: TimeInterval = 0) -> SkillBasis {
        SkillBasis(version: 4, updatedAt: then.addingTimeInterval(later))
    }

    // MARK: Who may

    @Test func anAdminMayDoEverythingToACompanySkillAndAMemberOnlyAttachIt() {
        let admin = SkillMay(.company, standing: Self.admin)
        #expect(admin.writes && admin.attaches && admin.everyChannel)
        let member = SkillMay(.company, standing: Self.member)
        #expect(!member.writes && member.attaches && !member.everyChannel)
        let viewer = SkillMay(.company, standing: Self.viewer)
        #expect(!viewer.writes && !viewer.attaches && !viewer.everyChannel)
    }

    @Test func aPersonsOwnSkillIsTheirsToWriteNeverAttachedNorEveryChannels() {
        let own = SkillMay(.personal, standing: Self.member)
        #expect(own.writes && !own.attaches && !own.everyChannel)
        #expect(!SkillMay(.personal, standing: Self.viewer).writes)
        #expect(!SkillMay(.personal, standing: .unread("Not reachable.")).writes, "a standing not read offers nothing")
    }

    @Test func oneWhoMayNotWriteIsNeverOfferedTheCheck() {
        var form = Self.open(standing: Self.member)
        form.name = "Other"
        #expect(form.changed && !form.saves && form.save() == nil)
    }

    // MARK: A new skill

    @Test func aNewSkillsSlugIsMadeFromItsName() {
        #expect(SkillForm.slug(from: "Release Checklist") == "release-checklist")
        #expect(SkillForm.slug(from: "  Standup   Notes!! ") == "standup-notes")
        #expect(SkillForm.slug(from: "Café & Crème 2") == "cafe-creme-2")
        #expect(SkillForm.slug(from: "日本") == "")
        #expect(SkillForm.slug(from: String(repeating: "ab ", count: 40)).count <= 64)
        #expect(!SkillForm.slug(from: String(repeating: "ab ", count: 40)).hasSuffix("-"))
    }

    @Test func aNewSkillNeedsANameASlugAndWhatItSays() {
        var form = SkillForm(new: .company, may: SkillMay(.company, standing: Self.admin))
        #expect(!form.changed && !form.saves && form.invalid?.field == .name)
        form.name = "日本"
        #expect(form.invalid?.field == .slug)
        form.name = "Release Checklist"
        #expect(form.slug == "release-checklist" && form.invalid?.field == .content && form.changed)
        form.touch()
        form.typed("# Release Checklist\n\nVerify CI green before tagging.")
        #expect(form.invalid == nil && form.saves)
    }

    @Test func aNewCompanySkillSendsWhetherEveryChannelTakesItAndAPersonsDoesNot() {
        var company = SkillForm(new: .company, may: SkillMay(.company, standing: Self.admin))
        company.name = " Release Checklist "
        company.description = "Pre-release verification steps."
        company.touch()
        company.typed("# Release Checklist")
        let made = SkillMade(slug: "release-checklist", name: "Release Checklist", description: "Pre-release verification steps.", content: "# Release Checklist", autoAttach: false)
        #expect(company.save() == .create(made) && company.step == .saving && !company.saves)
        var own = SkillForm(new: .personal, may: SkillMay(.personal, standing: Self.member))
        own.name = "Standup Notes"
        own.touch()
        own.typed("x")
        #expect(own.save() == .create(SkillMade(slug: "standup-notes", name: "Standup Notes", description: nil, content: "x", autoAttach: nil)))
    }

    @Test func aNewSkillMadeIsOpenAtItsFirstVersionAndSaysItWasMade() {
        var form = SkillForm(new: .company, may: SkillMay(.company, standing: Self.admin))
        form.name = "Renewal playbook"
        form.touch()
        form.typed("# Renewal\r\n\r\nStart from the last two quotes.\n")
        _ = form.save()
        form.saved(Self.skill(description: nil, version: 1))
        #expect(form.id == "skill_1" && form.step == .editing && !form.changed && form.told == "Made.")
        #expect(form.slug == "renewal-playbook")
    }

    // MARK: Changing an open skill

    @Test func anOpenSkillIsUnchangedUntilTypedAndItsSlugIsItsOwn() {
        var form = Self.open()
        #expect(!form.changed && !form.saves && form.save() == nil)
        form.name = "Renewal playbook v2"
        #expect(form.slug == "renewal-playbook" && form.saves)
    }

    @Test func aChangeSendsOnlyThePartsChanged() {
        var form = Self.open()
        form.name = "Renewals"
        #expect(form.save() == .change(SkillChange(name: "Renewals", basis: Self.basis())))
    }

    @Test func untouchedMarkdownIsNeverSentEvenWhereItsLineBreaksDiffer() {
        var form = Self.open()
        form.description = "Changed"
        #expect(form.save() == .change(SkillChange(description: "Changed", basis: Self.basis())), "the CRLF Markdown nobody touched is not sent")
    }

    @Test func markdownTouchedBackToItsOwnBytesLeavesNothingToSave() {
        var form = Self.open()
        form.touch()
        #expect(form.changed)
        form.typed("# Renewal\r\n\r\nStart from the last two quotes.\n")
        #expect(!form.changed && form.save() == nil)
        form.touch()
        form.returned(to: "# Renewal\r\n\r\nStart from the last two quotes.\n")
        #expect(!form.changed)
    }

    @Test func markdownTouchedAndChangedIsSentWhole() {
        var form = Self.open()
        form.touch()
        form.typed("# Renewal\r\n\r\nStart from the last three quotes.\n")
        #expect(form.save() == .change(SkillChange(content: "# Renewal\r\n\r\nStart from the last three quotes.\n", basis: Self.basis())))
    }

    @Test func markdownTouchedButNotChangedIsNotSentAtASave() {
        var form = Self.open()
        form.name = "Renewals"
        form.touch()
        #expect(form.save() == .change(SkillChange(name: "Renewals", basis: Self.basis())))
    }

    @Test func whetherEveryChannelTakesItIsSentByAnAdminAlone() {
        var form = Self.open()
        form.autoAttach = true
        #expect(form.save() == .change(SkillChange(autoAttach: true, basis: Self.basis())))
        var own = Self.open(standing: Self.member, scope: .personal)
        own.autoAttach = true
        #expect(!own.changed, "a person's own skill is never every channel's")
    }

    @Test func aSaveOfMarkdownSaysItsNewVersionAndOneOfItsLineAloneSaysNone() {
        var form = Self.open()
        form.touch()
        form.typed("new")
        _ = form.save()
        form.saved(Self.skill(content: "new", version: 5))
        #expect(form.told == "Saved as version 5." && !form.changed && form.content == "new")
        form.description = "Other"
        #expect(form.told == nil)
        _ = form.save()
        form.saved(Self.skill(description: "Other", content: "new", version: 5))
        #expect(form.told == nil, "a change of its line alone makes no version")
    }

    @Test func markdownTypedWhileASaveIsOnItsWayStaysUnsaved() {
        var form = Self.open()
        form.touch()
        form.typed("first")
        _ = form.save()
        form.touch()
        form.saved(Self.skill(content: "first", version: 5))
        #expect(form.touched && form.changed)
    }

    @Test func theMarkdownsLengthIsSaidNearItsLimitAndPastItNothingIsSaved() {
        var form = Self.open()
        form.touch()
        form.typed(String(repeating: "a", count: 28_000))
        #expect(form.lengthSaid == nil && form.saves)
        form.typed(String(repeating: "é", count: 29_000))
        #expect(form.lengthSaid == "29,000 of 32,000 characters" && form.contentLength == 29_000)
        form.typed(String(repeating: "a", count: 32_001))
        #expect(form.invalid?.field == .content && form.invalid?.words == "32,001 characters: the most is 32,000." && !form.saves)
    }

    // MARK: Refusals

    @Test func aSlugTakenIsSaidUnderTheSlugAndLetGoOnceTheNameChanges() {
        var form = SkillForm(new: .company, may: SkillMay(.company, standing: Self.admin))
        form.name = "Release Checklist"
        form.touch()
        form.typed("x")
        _ = form.save()
        form.refused(.refused(Refusal(code: .known(.conflict), message: "Skill slug 'release-checklist' already exists.")))
        #expect(form.refusal(on: .slug) == FieldProblem("Skill slug 'release-checklist' already exists.") && form.refusal(on: nil) == nil && form.step == .editing)
        form.name = "Release Checklist Two"
        #expect(form.refusal == nil)
    }

    @Test func markdownTooLongForTheServerIsSaidUnderTheSkill() {
        var form = Self.open()
        form.touch()
        form.typed("long")
        _ = form.save()
        form.refused(.refused(Refusal(code: .known(.invalidRequest), message: "content_md exceeds maximum length of 32000 code points.")))
        #expect(form.refusal(on: .content) == FieldProblem("content_md exceeds maximum length of 32000 code points."))
        form.touch()
        #expect(form.refusal == nil)
    }

    @Test func anInvalidRequestWithNoMarkdownSentIsSaidUnderTheBar() {
        var form = Self.open()
        form.name = "Renewals"
        _ = form.save()
        form.refused(.refused(Refusal(code: .known(.invalidRequest), message: "Bad.")))
        #expect(form.refusal(on: nil) == FieldProblem("Bad."))
    }

    @Test func aFieldTheServerNamesIsWhereItsRefusalIsSaid() {
        var form = Self.open()
        form.description = "x"
        _ = form.save()
        form.refused(.refused(Refusal(code: .known(.invalidRequest), message: "Bad.", fieldErrors: [FieldError(field: "description", message: "Too long.")])))
        #expect(form.refusal(on: .description) == FieldProblem("Bad."))
        form.description = "y"
        #expect(form.refusal == nil)
    }

    @Test func notAnAdminIsSaidUnderTheBarWithWhatToDo() {
        var form = Self.open()
        form.name = "x"
        _ = form.save()
        form.refused(.refused(Refusal(code: .known(.forbiddenAdminOnly), message: "Only an admin may manage people.", action: "Ask an admin to do it.")))
        #expect(form.refusal(on: nil) == FieldProblem("Only an admin may manage people. Ask an admin to do it."))
        var made = SkillForm(new: .company, may: SkillMay(.company, standing: Self.admin))
        made.name = "x"
        made.touch()
        made.typed("y")
        _ = made.save()
        made.refused(.unreachable("offline"))
        #expect(made.refusal(on: nil) == FieldProblem("Sail could not reach the server: offline"))
    }

    /// A save refused for someone else's write (the recorded `409`): who is said at once and the words stay; once their copy is
    /// read the notice stands, even where they changed another part, and a save over it goes over their copy.
    @Test func aSaveRefusedForTheirWriteSaysWhoAndKeepsTheWordsUntilTheirsIsRead() async throws {
        let conflict = try await Self.conflict()
        var form = Self.open()
        form.name = "Mine"
        _ = form.save()
        form.refused(conflict)
        #expect(form.refusal(on: nil) == FieldProblem("Ada Lovelace changed this skill.") && form.name == "Mine" && form.notice == nil && form.step == .editing)
        form.heard(Self.skill(description: "Theirs", at: Self.then.addingTimeInterval(60)))
        #expect(form.refusal == nil && form.notice?.words == "Ada Lovelace changed this skill." && form.replaces)
        #expect(form.name == "Mine" && form.description == "Theirs")
        #expect(form.save() == .change(SkillChange(name: "Mine", basis: Self.basis(later: 60))))
        form.refused(conflict)
        form.useTheirs()
        #expect(form.name == "Renewal playbook" && !form.changed && form.notice == nil && form.refusal == nil)
    }

    private static func conflict() async throws -> SailError {
        let client = SailClient(transport: RecordedServer([try Exchange("refusal-skill-conflict", in: "wire-next")]), token: "tok")
        do throws(SailError) {
            _ = try await client.send(try .changeSkill("00000000-0000-7000-8000-000000000230", SkillChange(description: "Stale edit"), in: .company))
        } catch {
            return error
        }
        throw GoldenError(reason: "the recorded conflict was answered")
    }

    // MARK: Someone else's write

    @Test func anEarlierReadLandingLateIsIgnored() {
        var form = Self.open()
        form.name = "Mine"
        form.heard(Self.skill(name: "Old", at: Self.then.addingTimeInterval(-60)))
        #expect(form.name == "Mine" && form.notice == nil)
        form.heard(Self.skill(name: "Same time"))
        #expect(form.notice == nil)
    }

    @Test func theirWriteOfPartsThePersonDidNotChangeIsTakenAtOnce() {
        var form = Self.open()
        form.name = "Mine"
        form.heard(Self.skill(description: "Theirs", content: "their words", at: Self.then.addingTimeInterval(60)))
        #expect(form.name == "Mine" && form.description == "Theirs" && form.content == "their words" && form.notice == nil)
        #expect(form.save() == .change(SkillChange(name: "Mine", basis: Self.basis(later: 60))), "nothing they wrote is sent back")
    }

    @Test func theirWriteOfAPartThePersonChangedIsNoticedAndTheirWordsStay() {
        var form = Self.open()
        form.name = "Mine"
        form.heard(Self.skill(name: "Theirs", at: Self.then.addingTimeInterval(60)))
        #expect(form.name == "Mine" && form.replaces)
        #expect(form.notice?.words == "Ada Lovelace changed this skill." && form.notice?.theirs.name == "Theirs")
        #expect(form.save() == .change(SkillChange(name: "Mine", basis: Self.basis(later: 60))), "saved over theirs only once the person said so: the page asks first")
    }

    @Test func theSameChangeOnBothSidesIsNoClash() {
        var form = Self.open()
        form.name = "Renewals"
        form.heard(Self.skill(name: "Renewals", at: Self.then.addingTimeInterval(60)))
        #expect(form.notice == nil && !form.changed)
    }

    @Test func markdownTouchedAndChangedByThemIsAClash() {
        var form = Self.open()
        form.touch()
        form.heard(Self.skill(content: "their words", version: 5, at: Self.then.addingTimeInterval(60), by: ""))
        #expect(form.notice?.words == "Someone changed this skill." && form.touched)
        form.useTheirs()
        #expect(form.content == "their words" && !form.changed && form.notice == nil && form.base.version == 5)
    }

    @Test func whetherEveryChannelTakesItClashesOnlyWhereBothChangedItDifferently() {
        var form = Self.open()
        form.autoAttach = true
        form.heard(Self.skill(auto: true, at: Self.then.addingTimeInterval(60)))
        #expect(form.notice == nil)
        var other = Self.open()
        other.autoAttach = true
        other.heard(Self.skill(description: "x", at: Self.then.addingTimeInterval(60)))
        #expect(other.notice == nil && other.autoAttach)
    }

    @Test func nothingIsHeardWhileASaveIsOnItsWayNorOfAnotherSkill() {
        var form = Self.open()
        form.name = "Mine"
        _ = form.save()
        form.heard(Self.skill(name: "Theirs", at: Self.then.addingTimeInterval(60)))
        #expect(form.notice == nil)
        var other = Self.open()
        other.heard(Skill(id: "skill_2", slug: "x", name: "x", autoAttach: false, updatedAt: Self.then.addingTimeInterval(60)))
        #expect(other.name == "Renewal playbook")
    }

    @Test func aSecondWriteOfTheirsWhileNoticedIsToldAgain() {
        var form = Self.open()
        form.name = "Mine"
        form.heard(Self.skill(name: "Theirs", at: Self.then.addingTimeInterval(60)))
        form.heard(Self.skill(name: "Theirs", description: "More", at: Self.then.addingTimeInterval(120), by: "Bob"))
        #expect(form.notice?.who == "Bob" && form.description == "More" && form.name == "Mine")
    }

    @Test func aSaveOverTheirsClearsTheNotice() {
        var form = Self.open()
        form.name = "Mine"
        form.heard(Self.skill(name: "Theirs", at: Self.then.addingTimeInterval(60)))
        _ = form.save()
        form.saved(Self.skill(name: "Mine", at: Self.then.addingTimeInterval(90)))
        #expect(form.notice == nil && !form.changed)
    }

    @Test func versionsSayWhichIsNewerWhereNoTimeIsGiven() {
        var form = SkillForm(Skill(id: "skill_1", slug: "s", name: "A", autoAttach: false, version: 1), scope: .company, may: SkillMay(.company, standing: Self.admin))
        form.heard(Skill(id: "skill_1", slug: "s", name: "B", autoAttach: false, version: 1))
        #expect(form.name == "A")
        form.heard(Skill(id: "skill_1", slug: "s", name: "B", autoAttach: false, version: 2))
        #expect(form.name == "B")
    }

    @Test func aWriteOfThePersonsOwnFromAnotherDeviceIsToldAsTheirs() {
        var form = Self.open()
        form.me = Myself(id: "fde_ada")
        form.name = "Mine"
        form.heard(Self.skill(name: "Elsewhere", at: Self.then.addingTimeInterval(60)))
        #expect(form.notice?.mine == true && form.notice?.words == "You changed this skill on another device.")
    }

    /// The server names who wrote a company skill by handle and a person's own by id (the recorded `409`, `skills`, `me-skills`):
    /// either is the person.
    @Test func thePersonIsKnownByTheirIDAndByTheirHandle() async throws {
        var refused = Self.open()
        refused.me = Myself(id: "fde_00000000000000000000000000000001", handle: "ada")
        refused.name = "Mine"
        _ = refused.save()
        refused.refused(try await Self.conflict())
        #expect(refused.refusal(on: nil) == FieldProblem("You changed this skill on another device."))
        let company = try #require(try ConfigurePanelModelTests.read(.skills, "skills").skills.first)
        let own = try #require(try ConfigurePanelModelTests.read(.personalSkills, "me-skills").skills.first)
        let ada = Myself(id: "fde_00000000000000000000000000000001", handle: "ada"), bob = Myself(id: "fde_00000000000000000000000000000002", handle: "bob")
        #expect(ada.wrote(company.updatedBy) && !bob.wrote(company.updatedBy) && bob.wrote(own.updatedBy) && !ada.wrote(own.updatedBy))
        #expect(!Myself().wrote(nil) && !Myself().wrote("ada"), "one the sign-in does not name wrote nothing")
        let standing = AgentsStanding(Whoami(fde: "ada", role: .known(.admin), capabilities: [.known(.write)]))
        #expect(standing.handle == "ada" && AgentsStanding(nil).handle == nil)
    }

    /// A `409` that names no one, as where the server does not know their name.
    @Test func aRefusalThatNamesNoOneSaysSomeone() throws {
        var form = Self.open()
        form.name = "Mine"
        _ = form.save()
        form.refused(.refused(Refusal(code: .known(.conflict), message: "Moved.", moved: RowMoved(updatedBy: "fde_gone", updatedAt: Self.then))))
        #expect(form.refusal(on: nil) == FieldProblem("Someone changed this skill."))
    }

    @Test func thePersonsOwnRollBackBecomesTheBaseAndIsToldToNoOne() {
        var form = Self.open()
        form.name = "Mine"
        form.rebased(Self.skill(description: "Rolled", content: "rolled", version: 5, at: Self.then.addingTimeInterval(60)))
        #expect(form.notice == nil && form.name == "Mine" && form.description == "Rolled" && form.content == "rolled" && form.base.version == 5)
        form.rebased(Self.skill(content: "old", at: Self.then))
        #expect(form.content == "rolled", "an earlier copy is ignored")
        var saving = Self.open()
        saving.name = "x"
        _ = saving.save()
        saving.rebased(Self.skill(content: "rolled", at: Self.then.addingTimeInterval(60)))
        #expect(saving.content != "rolled", "nothing is rebased while a save is on its way")
    }

    @Test func aSheetSetsOnlyWhatWasTypedAndNoticesAPartThatMovedWhileItWasUp() {
        var form = Self.open()
        form.set(.name, to: "Renewal playbook", openedOn: "Renewal playbook")
        #expect(!form.changed, "Done with nothing typed changes nothing")
        form.set(.description, to: "Mine", openedOn: "When a customer is within 60 days")
        #expect(form.description == "Mine" && form.notice == nil)
        var moved = Self.open()
        moved.heard(Self.skill(name: "Theirs", at: Self.then.addingTimeInterval(60)))
        #expect(moved.name == "Theirs" && moved.notice == nil)
        moved.set(.name, to: "Mine", openedOn: "Renewal playbook")
        #expect(moved.name == "Mine" && moved.replaces && moved.notice?.theirs.name == "Theirs")
    }

    @Test func aSkillDeletedWhileOpenOffersNoSaveAndKeepsTheWords() {
        var form = Self.open()
        form.name = "Mine"
        form.deleted()
        #expect(form.gone && !form.saves && form.name == "Mine" && form.save() == nil)
        var new = SkillForm(new: .company, may: SkillMay(.company, standing: Self.admin))
        new.deleted()
        #expect(!new.gone, "a skill not made yet is never deleted")
    }

    @Test func blankMarkdownTypedIntoAnOpenSkillIsNotSaved() {
        var form = Self.open()
        form.touch()
        form.typed("  \n")
        #expect(form.invalid?.field == .content && !form.saves)
    }

    @Test func anInvalidRequestThatDoesNotNameTheMarkdownIsSaidUnderTheBarEvenWhereMarkdownWasSent() {
        var form = Self.open()
        form.touch()
        form.typed("new")
        _ = form.save()
        form.refused(.refused(Refusal(code: .known(.invalidRequest), message: "name exceeds maximum length.")))
        #expect(form.refusal(on: nil) == FieldProblem("name exceeds maximum length.") && form.refusal(on: .content) == nil)
    }

    // MARK: Words

    @Test func theBarSaysWhoseSkillAndItsVersion() {
        #expect(SkillFormWords.kind(.company, version: 4) == "Company skill · version 4")
        #expect(SkillFormWords.kind(.personal, version: nil) == "Your skill")
        #expect(SkillFormWords.replaceAsk("Ada") == "Replace Ada’s change?" && SkillFormWords.replaceAsk(nil) == "Replace their change?")
        #expect(SkillFormWords.rollBackNote(current: 4) == "Its name, line and text become version 5.")
        #expect(SkillFormWords.rollBackNote(current: nil) == "Its name, line and text become the newest version.")
        #expect(SkillFormWords.deleteNote(.company, everyChannel: true) == "Every channel loses it. This can’t be undone.")
        #expect(SkillFormWords.deleteNote(.company, everyChannel: false).hasPrefix("Every channel it is attached to"))
        #expect(SkillFormWords.deleteNote(.personal, everyChannel: false).hasPrefix("Your agents"))
        #expect(SkillFormWords.attached("deals") == "Attached to # deals" && FoundationWords.channel("deals") == "# deals")
        #expect(SkillFormWords.deleteAsk("Tax") == "Delete Tax?" && SkillFormWords.version(3) == "Version 3" && SkillFormWords.rollBackAsk(2) == "Roll back to version 2?")
    }
}
