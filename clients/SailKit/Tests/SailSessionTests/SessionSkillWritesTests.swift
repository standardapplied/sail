import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The person's writes of skills (WIRE.md 4zzd AE4): one a skill at a time; what each answers placed among the skills held (a skill
/// made added, one changed or rolled back in place, one deleted taken out), never by reading every list again; a refusal kept in the
/// server's words until the page lets it go; never sent again by the store; and a skill's versions read for its history, only the last
/// read asked kept.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionSkillWritesTests {
    private let skill = "00000000-0000-7000-8000-000000000212"
    private let mine = "00000000-0000-7000-8000-000000000213"
    private let channel = "00000000-0000-7000-8000-000000000211"
    private let skillsLine = "GET /v1/skills", mineLine = "GET /v1/me/skills"

    /// The store launched with Skills shown and both lists read: the company's holding the recorded skill as at version 1.
    private func shown() async throws -> Bench {
        let bench = Bench()
        _ = try await bench.launch()
        _ = bench.store.showFoundations([.skills, .personalSkills])
        let reads = try await bench.asked(together: [skillsLine, mineLine])
        reads[skillsLine]?.answer(try Wire.answer("skills", seq: 1))
        reads[mineLine]?.answer(try Wire.answer("me-skills", seq: 1))
        await bench.until { bench.store.foundations.skills?.value != nil && bench.store.foundations.personalSkills?.value != nil }
        return bench
    }

    private func made() -> SkillMade {
        SkillMade(slug: "release-checklist", name: "Release Checklist", description: "Pre-release verification steps.", content: "# Release Checklist\n\nVerify CI green before tagging.", autoAttach: false)
    }

    private func done(_ bench: Bench, _ key: SkillKey) async -> Skill? {
        await bench.until { bench.store.skillWrites[key]?.underWay == false }
        if case let .done(answered)? = bench.store.skillWrites[key]?.outcome { return answered }
        return nil
    }

    @Test func aSkillMadeIsAddedToThoseHeldAndItsAnswerIsThePagesToActOn() async throws {
        let bench = try await shown()
        let key = SkillKey(.company, id: nil)
        bench.store.write(.create(made()), skill: key)
        #expect(bench.store.skillWrites[key]?.underWay == true)
        bench.store.write(.create(made()), skill: key)
        let asked = try await bench.asked("POST /v1/skills")
        #expect(try object(asked.request.body)["slug"] as? String == "release-checklist")
        asked.answer(try Wire.answer("skill-created", seq: 2))
        let answered = await done(bench, key)
        #expect(answered?.id == skill && answered?.version == 1)
        #expect(bench.store.foundations.skills?.value?.map(\.name) == ["Release Notes", "Release Checklist"])
        #expect(bench.store.skill(SkillKey(.company, id: skill))?.name == "Release Checklist")
        #expect(bench.desk.gets.filter { $0 == skillsLine }.count == 1, "no list is read again for a write's answer")
        bench.store.letGo(skillWrite: key)
        #expect(bench.store.skillWrites.isEmpty)
    }

    @Test func aWriteWhileAnotherOfTheSameSkillIsOnItsWaySendsNothing() async throws {
        let bench = try await shown()
        let key = SkillKey(.company, id: skill)
        bench.store.write(.change(SkillChange(name: "A")), skill: key)
        bench.store.write(.change(SkillChange(name: "B")), skill: key)
        bench.store.letGo(skillWrite: key)
        #expect(bench.store.skillWrites[key]?.kind == .change(SkillChange(name: "A")), "a write on its way is never let go")
        let asked = try await bench.asked("PUT /v1/skills/\(skill)")
        asked.answer(try Wire.answer("skill-updated", seq: 3))
        _ = await done(bench, key)
        #expect(bench.desk.asked.count == 0)
    }

    @Test func aChangeOrARollBackIsPlacedOverTheSkillHeldAndItsVersionsReadAgain() async throws {
        let bench = try await shown()
        let key = SkillKey(.company, id: skill)
        bench.store.write(.create(made()), skill: SkillKey(.company, id: nil))
        try await bench.asked("POST /v1/skills").answer(try Wire.answer("skill-created", seq: 2))
        _ = await done(bench, SkillKey(.company, id: nil))
        bench.store.readSkillVersions(key)
        #expect(bench.store.skillVersions[key]?.read == .reading)
        try await bench.asked("GET /v1/skills/\(skill)/versions").answer(try Wire.answer("skill-versions", seq: 3))
        await bench.until { bench.store.skillVersions[key]?.read.value != nil }
        bench.store.write(.change(SkillChange(name: "Release Checklist v2")), skill: key)
        try await bench.asked("PUT /v1/skills/\(skill)").answer(try Wire.answer("skill-updated", seq: 3))
        #expect(await done(bench, key)?.version == 2)
        #expect(bench.store.skill(key)?.name == "Release Checklist v2" && bench.store.foundations.skills?.value?.count == 2)
        #expect(bench.store.skillVersions[key]?.read.value?.map(\.version) == [2, 1], "what was read is kept while it is read again")
        try await bench.asked("GET /v1/skills/\(skill)/versions").answer(try Wire.answer("skill-versions", seq: 4))
        bench.store.letGo(skillWrite: key)
        bench.store.write(.rollBack(1, over: SkillBasis(version: 2, updatedAt: nil)), skill: key)
        let rolled = try await bench.asked("POST /v1/skills/\(skill)/versions/1:rollback")
        #expect(try object(rolled.request.body)["expected_version"] as? Int == 2)
        rolled.answer(try Wire.answer("skill-rolled-back", seq: 4))
        #expect(await done(bench, key)?.version == 3 && bench.store.skill(key)?.version == 3)
        try await bench.asked("GET /v1/skills/\(skill)/versions").answer(try Wire.answer("skill-versions", seq: 5))
    }

    @Test func aWriteSomeoneElseGotAheadOfHasTheSkillsReadAgain() async throws {
        let bench = try await shown()
        let key = SkillKey(.company, id: skill)
        bench.store.write(.change(SkillChange(description: "Stale edit", basis: SkillBasis(version: 1, updatedAt: nil))), skill: key)
        try await bench.asked("PUT /v1/skills/\(skill)").answer(try Wire.answer("refusal-skill-conflict", in: "wire-next", seq: 4))
        #expect(await bench.floorsWaited(2), "both kinds of skill are read again, no closer than the floor")
        bench.clock.advance(by: SessionStore.agentsFloor)
        let reads = try await bench.asked(together: [skillsLine, mineLine])
        reads[skillsLine]?.answer(try Wire.answer("skills", seq: 4))
        reads[mineLine]?.answer(try Wire.answer("me-skills", seq: 4))
        await bench.until { bench.store.skillWrites[key]?.underWay == false }
        guard case let .failed(error)? = bench.store.skillWrites[key]?.outcome else {
            Issue.record("a refusal is a failure")
            return
        }
        #expect(error.moved?.updatedByName == "Ada Lovelace")
    }

    @Test func aSkillDeletedIsTakenOutOfThoseHeld() async throws {
        let bench = try await shown()
        let key = SkillKey(.personal, id: "00000000-0000-7000-8000-000000000163")
        bench.store.write(.delete, skill: key)
        try await bench.asked("DELETE /v1/me/skills/00000000-0000-7000-8000-000000000163").answer(HTTPResponse(status: 204, headers: ["seq": "11"], body: Data()))
        #expect(await done(bench, key) == nil)
        #expect(bench.store.foundations.personalSkills?.value?.isEmpty == true)
    }

    @Test func aSkillIsAttachedToAChannelAndTakenOffWithNothingHeldChanged() async throws {
        let bench = try await shown()
        let key = SkillKey(.company, id: skill)
        bench.store.write(.attach(channel: channel), skill: key)
        try await bench.asked("GET /v1/channels/\(channel)/skills").answer(try Wire.answer("channel-skills", seq: 4) { $0["skills"] = [] })
        try await bench.asked("PUT /v1/channels/\(channel)/skills/\(skill)").answer(try Wire.answer("channel-skill-attached", seq: 5))
        #expect(await done(bench, key)?.id == skill)
        #expect(bench.store.foundations.skills?.value?.map(\.name) == ["Release Notes"], "an attach changes no skill held")
        bench.store.letGo(skillWrite: key)
        bench.store.write(.detach(channel: channel), skill: key)
        try await bench.asked("DELETE /v1/channels/\(channel)/skills/\(skill)").answer(HTTPResponse(status: 204, headers: ["seq": "6"], body: Data()))
        #expect(await done(bench, key) == nil)
    }

    /// A company skill held lists the person's channels it is attached to (WIRE.md 4zze AH1): an attach and a detach that took are
    /// listed on it at once, by the channel's name as the person holds it; a change's answer, which lists no channels, keeps them.
    @Test func anAttachIsListedOnTheSkillHeldAndAChangesAnswerKeepsItsChannels() async throws {
        let bench = try await shown()
        let held = "00000000-0000-7000-8000-000000000057", key = SkillKey(.company, id: held), app = channelID
        #expect(bench.store.skill(key)?.channels == [], "the recorded skill is attached to none")
        bench.store.write(.attach(channel: app), skill: key)
        try await bench.asked("GET /v1/channels/\(app)/skills").answer(try Wire.answer("channel-skills", seq: 4) { $0["skills"] = [] })
        try await bench.asked("PUT /v1/channels/\(app)/skills/\(held)").answer(try Wire.answer("channel-skill-attached", seq: 5) { $0["id"] = held })
        _ = await done(bench, key)
        #expect(bench.store.skill(key)?.channels == [SkillChannel(id: app, name: "app")] && bench.store.skill(key)?.name == "Release Notes")
        bench.store.letGo(skillWrite: key)
        bench.store.write(.change(SkillChange(name: "Release Notes v2")), skill: key)
        try await bench.asked("PUT /v1/skills/\(held)").answer(try Wire.answer("skill-updated", seq: 6) { $0["id"] = held })
        #expect(await done(bench, key)?.channels == nil, "the answer itself lists none")
        #expect(bench.store.skill(key)?.channels == [SkillChannel(id: app, name: "app")] && bench.store.skill(key)?.version == 2)
        bench.store.letGo(skillWrite: key)
        bench.store.write(.detach(channel: app), skill: key)
        try await bench.asked("DELETE /v1/channels/\(app)/skills/\(held)").answer(HTTPResponse(status: 204, headers: ["seq": "7"], body: Data()))
        _ = await done(bench, key)
        #expect(bench.store.skill(key)?.channels == [])
    }

    /// The server answers an attach of a skill attached already as if it made it: the channel's skills are read first, and one there
    /// already is said so with nothing sent, so no Undo can take away an attachment someone else made.
    @Test func anAttachOfASkillTheChannelHoldsAlreadySendsNothing() async throws {
        let bench = try await shown()
        let key = SkillKey(.company, id: skill)
        bench.store.write(.attach(channel: channel), skill: key)
        try await bench.asked("GET /v1/channels/\(channel)/skills").answer(try Wire.answer("channel-skills", seq: 5))
        await bench.until { bench.store.skillWrites[key]?.underWay == false }
        #expect(bench.store.skillWrites[key]?.outcome == .already)
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "no PUT is sent")
    }

    /// A read of someone else's later write that lands while a save is on its way is kept over the save's answer: the answer still goes
    /// to the page that asked, and the form then hears the later copy.
    @Test func aSavesAnswerOlderThanTheCopyHeldDoesNotReplaceIt() async throws {
        let bench = try await shown()
        let id = "00000000-0000-7000-8000-000000000057"
        let key = SkillKey(.company, id: id)
        bench.store.write(.change(SkillChange(name: "Mine")), skill: key)
        let asked = try await bench.asked("PUT /v1/skills/\(id)")
        let theirs = Skill(id: id, slug: "release-notes", name: "Theirs", autoAttach: true, version: 2, updatedAt: Date(timeIntervalSince1970: 2_000_000_000))
        bench.store.foundations.skills = .read([theirs])
        asked.answer(try Wire.answer("skill-updated", seq: 3) { $0["id"] = id; $0["name"] = "Mine" })
        #expect(await done(bench, key)?.name == "Mine")
        #expect(bench.store.skill(key)?.name == "Theirs", "the later copy held stays")
    }

    @Test func aRefusalIsKeptInTheServersWordsAndNeverSentAgainByTheStore() async throws {
        let bench = try await shown()
        let key = SkillKey(.company, id: nil)
        bench.store.write(.create(made()), skill: key)
        try await bench.asked("POST /v1/skills").answer(try Wire.answer("refusal-skill-slug-taken", seq: 0))
        await bench.until { bench.store.skillWrites[key]?.underWay == false }
        guard case let .failed(error)? = bench.store.skillWrites[key]?.outcome else {
            Issue.record("a refusal is a failure")
            return
        }
        #expect(error.description == "Skill slug 'release-checklist' already exists.")
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0)
        bench.store.write(.create(made()), skill: key)
        #expect(bench.store.skillWrites[key]?.underWay == true, "another write takes a failed one's place")
        try await bench.asked("POST /v1/skills").answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        await bench.until { bench.store.skillWrites[key]?.underWay == false }
    }

    @Test func aWriteThatNamesTheWrongSkillOrComesBeforeTheStoreAsksSendsNothing() async throws {
        let idle = Bench()
        idle.store.write(.delete, skill: SkillKey(.company, id: skill))
        idle.store.readSkillVersions(SkillKey(.company, id: skill))
        #expect(idle.store.skillWrites.isEmpty && idle.store.skillVersions.isEmpty)
        let bench = try await shown()
        bench.store.write(.delete, skill: SkillKey(.company, id: nil))
        bench.store.write(.create(made()), skill: SkillKey(.company, id: skill))
        bench.store.readSkillVersions(SkillKey(.company, id: nil))
        #expect(bench.store.skillWrites.isEmpty && bench.store.skillVersions.isEmpty && bench.store.skill(SkillKey(.company, id: nil)) == nil)
        bench.store.letGo(skillWrite: SkillKey(.company, id: skill))
    }

    @Test func versionsThatFailAreSaidOnlyWhereNoneWereReadAndOnlyTheLastReadIsKept() async throws {
        let bench = try await shown()
        let key = SkillKey(.personal, id: mine)
        let line = "GET /v1/me/skills/\(mine)/versions"
        bench.store.readSkillVersions(key)
        try await bench.asked(line).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        await bench.until { bench.store.skillVersions[key]?.read.failure != nil }
        bench.store.readSkillVersions(key)
        #expect(bench.store.skillVersions[key]?.read == .reading)
        let first = try await bench.asked(line)
        bench.store.readSkillVersions(key)
        let second = try await bench.asked(line)
        first.answer(try Wire.answer("me-skill-versions", seq: 9) { $0["versions"] = [] })
        second.answer(try Wire.answer("me-skill-versions", seq: 9))
        await bench.until { bench.store.skillVersions[key]?.read.value?.count == 2 }
        bench.store.readSkillVersions(key)
        try await bench.asked(line).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.skillVersions[key]?.read.value?.map(\.version) == [2, 1], "a failure keeps what was read")
    }

    @Test func aStoreStoppedLetsGoOfItsSkillWritesAndVersions() async throws {
        let bench = try await shown()
        bench.store.readSkillVersions(SkillKey(.company, id: skill))
        bench.store.write(.delete, skill: SkillKey(.company, id: skill))
        bench.store.stop()
        #expect(bench.store.skillWrites.isEmpty && bench.store.skillVersions.isEmpty)
    }
}
