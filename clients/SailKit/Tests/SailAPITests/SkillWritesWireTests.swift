import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// The recorded writes of skills (WIRE.md 4zzd AE4) as this client makes and reads them: a version made only where the Markdown
/// changed, the versions newest first with who made each, a roll back one past the current, the person's own at their own routes, and
/// each refusal in the server's words.
@Suite struct SkillWritesWireTests {
    private let skill = "00000000-0000-7000-8000-000000000212"
    private let mine = "00000000-0000-7000-8000-000000000213"
    private let channel = "00000000-0000-7000-8000-000000000211"

    private func client(_ name: String) throws -> SailClient {
        SailClient(transport: RecordedServer([try Exchange(name, in: "wire")]), token: "tok")
    }

    private func instant(_ text: String) throws -> Date {
        try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
    }

    @Test func aSkillMadeIsItsFirstVersionWithWhoMadeIt() async throws {
        let made = SkillMade(slug: "release-checklist", name: "Release Checklist", description: "Pre-release verification steps.", content: "# Release Checklist\n\nVerify CI green before tagging.", autoAttach: false)
        let (answer, cursor) = try await client("skill-created").read(try .createSkill(made, in: .company))
        #expect(answer.id == skill && answer.version == 1 && answer.updatedByName == "Ada Lovelace" && !answer.autoAttach)
        #expect(cursor == Cursor(2))
    }

    @Test func aChangeSendsOnlyThePartsNamed() throws {
        let change = SkillChange(content: "words")
        let body = try #require(try Endpoint<Skill>.changeSkill(skill, change, in: .company).request.body)
        #expect(String(decoding: body, as: UTF8.self) == #"{"content_md":"words"}"#)
        #expect(!change.isEmpty && SkillChange().isEmpty)
    }

    @Test func aWriteNamesTheCopyItWasMadeOver() throws {
        let basis = SkillBasis(version: 3, updatedAt: try instant("2026-11-12T10:00:00.001Z"))
        let fields = #""expected_updated_at":"2026-11-12T10:00:00.001Z","expected_version":3"#
        let change = SkillChange(content: "words", basis: basis)
        let changed = try #require(try Endpoint<Skill>.changeSkill(skill, change, in: .company).request.body)
        #expect(String(decoding: changed, as: UTF8.self) == #"{"content_md":"words",\#(fields)}"#)
        let rolled = try #require(try Endpoint<Skill>.rollBackSkill(skill, to: 1, over: basis, in: .company).request.body)
        #expect(String(decoding: rolled, as: UTF8.self) == "{\(fields)}")
    }

    @Test func aChangedSkillIsAnsweredAtItsNewVersion() async throws {
        let change = SkillChange(name: "Release Checklist v2", content: "# Release Checklist\n\nVerify CI green and release notes before tagging.")
        let answer = try await client("skill-updated").send(try .changeSkill(skill, change, in: .company))
        #expect(answer.name == "Release Checklist v2" && answer.version == 2)
    }

    @Test func theVersionsAreNewestFirstWithWhoMadeEachAndWhen() async throws {
        let read = try await client("skill-versions").send(.skillVersions(skill, in: .company))
        #expect(read.versions.map(\.version) == [2, 1])
        let newest = try #require(read.versions.first)
        #expect(newest.skillID == skill && newest.createdBy == "fde_00000000000000000000000000000001" && newest.createdByName == "Ada Lovelace" && newest.name == "Release Checklist v2")
        #expect(newest.createdAt == (try instant("2026-11-11T12:00:00.657Z")) && newest.id == 2)
        #expect(newest.contentSHA256 == "c354b01db2cf1bafcccbe6b8c9d8f28ee73f4166f1ee490821ed7318638d2725")
    }

    @Test func aRollBackIsOnePastTheCurrentVersion() async throws {
        let endpoint = try Endpoint<Skill>.rollBackSkill(skill, to: 1, over: nil, in: .company)
        #expect(endpoint.request.route == "POST /v1/skills/\(skill)/versions/1:rollback" && endpoint.request.body == nil)
        let answer = try await client("skill-rolled-back").send(endpoint)
        #expect(answer.version == 3 && answer.content == "# Release Checklist\n\nVerify CI green before tagging.")
    }

    @Test func thePersonsOwnSkillsAreWrittenAtTheirOwnRoutes() async throws {
        #expect(try Endpoint<Skill>.rollBackSkill(mine, to: 1, over: nil, in: .personal).request.route == "POST /v1/me/skills/\(mine)/versions/1:rollback")
        #expect(Endpoint<NoContent>.deleteSkill(mine, in: .personal).request.route == "DELETE /v1/me/skills/\(mine)")
        #expect(Endpoint<SkillVersions>.skillVersions(mine, in: .personal).request.route == "GET /v1/me/skills/\(mine)/versions")
        let made = SkillMade(slug: "standup-notes", name: "Standup Notes", description: nil, content: "x", autoAttach: nil)
        let body = try #require(try Endpoint<Skill>.createSkill(made, in: .personal).request.body)
        #expect(String(decoding: body, as: UTF8.self) == #"{"content_md":"x","name":"Standup Notes","slug":"standup-notes"}"#)
        let versions = try await client("me-skill-versions").send(.skillVersions(mine, in: .personal))
        #expect(versions.versions.map(\.version) == [2, 1])
    }

    @Test func aSkillIsAttachedToAChannelAndTakenOff() async throws {
        let (attached, cursor) = try await client("channel-skill-attached").read(.attachSkill(skill, channel: channel))
        #expect(attached.id == skill && cursor == Cursor(5))
        #expect(Endpoint<NoContent>.detachSkill(skill, channel: channel).request.route == "DELETE /v1/channels/\(channel)/skills/\(skill)")
        #expect(try await client("channel-skill-detached").send(.detachSkill(skill, channel: channel)) == NoContent())
    }

    @Test func aChannelsAttachedSkillsAreReadToSeeWhetherOneIsThereAlready() async throws {
        let (read, cursor) = try await client("channel-skills").read(.channelSkills(channel))
        #expect(read.skills.map(\.id) == [skill] && cursor == Cursor(5))
        #expect(Endpoint<Skills>.channelSkills(channel).request.route == "GET /v1/channels/\(channel)/skills")
    }

    @Test func copiesOfASkillAreOrderedByWhenTheyWereWrittenElseByVersion() {
        let early = Skill(id: "s", slug: "s", name: "a", autoAttach: false, version: 5, updatedAt: Date(timeIntervalSince1970: 10))
        let late = Skill(id: "s", slug: "s", name: "b", autoAttach: false, version: 4, updatedAt: Date(timeIntervalSince1970: 20))
        #expect(late.written(after: early) && !early.written(after: late) && !late.written(after: late))
        let unstamped = Skill(id: "s", slug: "s", name: "c", autoAttach: false, version: 6)
        #expect(unstamped.written(after: early) && !Skill(id: "s", slug: "s", name: "d", autoAttach: false).written(after: unstamped))
    }

    @Test func aSlugTakenIsAConflictInTheServersWords() async throws {
        let made = SkillMade(slug: "release-checklist", name: "Dup", description: nil, content: "Duplicate skill.", autoAttach: false)
        let message = "Skill slug 'release-checklist' already exists."
        let refusal = Refusal(code: .known(.conflict), message: message, fieldErrors: [FieldError(field: "slug", message: message, remedy: "Try 'release-checklist-2'.")])
        await #expect(throws: SailError.refused(refusal)) {
            _ = try await client("refusal-skill-slug-taken").send(try .createSkill(made, in: .company))
        }
    }

    @Test func aCompanySkillByOneWhoIsNoAdminIsRefusedWithWhatToDo() async throws {
        let made = SkillMade(slug: "bob-company", name: "Bob Company", description: nil, content: "Forbidden.", autoAttach: false)
        let refusal = Refusal(code: .known(.forbiddenAdminOnly), message: "Only an admin may manage people.", action: "Ask an admin to do it.")
        await #expect(throws: SailError.refused(refusal)) {
            _ = try await client("refusal-skill-not-admin").send(try .createSkill(made, in: .company))
        }
    }
}
