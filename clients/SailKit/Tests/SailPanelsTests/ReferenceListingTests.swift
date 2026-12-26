import Foundation
import SailAPI
@testable import SailPanels
import SailSession
import Testing

/// The `@` list's things (WIRE.md 4zg) as one pure function of what is held: the groups, their order, how many of each, the typed
/// words marked, the thread itself left out, and each group's waiting, failed and empty states.
@Suite struct ReferenceListingTests {
    private static let instant = Date(timeIntervalSince1970: 1_800_000_000)
    private let thread = "00000000-0000-7000-8000-000000000720"

    private func artifact(_ id: String, _ title: String, kind: Artifact.Kind = .sheet, minutes: Double = 0) -> Artifact {
        Artifact(
            id: id, title: title, kind: .known(kind), mimeType: "application/octet-stream", filename: title.lowercased() + ".bin", contentHash: "ab", sizeBytes: 12,
            scope: .known(.thread), channelID: "c", threadID: thread, ownerID: "fde_1", createdBy: "fde_1", createdAt: Self.instant,
            updatedAt: Self.instant.addingTimeInterval(minutes * 60)
        )
    }

    private func hit(_ id: String, _ title: String, channel: String = "deals") -> SearchArtifact {
        SearchArtifact(
            id: id, title: title, kind: .known(.doc), mimeType: "text/markdown", filename: "f.md", contentHash: "ab", sizeBytes: 3, scope: .known(.channel),
            channelID: "c", channelName: channel, ownerID: "fde_1", createdBy: "fde_1", snippet: title, createdAt: Self.instant, updatedAt: Self.instant
        )
    }

    private func found(_ query: String, threads: [SearchThread] = [], artifacts: [SearchArtifact] = []) -> SearchModel.Results {
        SearchModel.Results(key: SearchModel.Key(query: query, scope: .all, channel: "c"), threads: threads, artifactHits: artifacts)
    }

    private let skills: PageRead<[Skill]> = .read([
        Skill(id: "sk_1", slug: "north-america-tax", name: "North America tax rules", autoAttach: false),
        Skill(id: "sk_2", slug: "release-notes", name: "Release notes", autoAttach: true),
    ])

    @Test func withNothingTypedTheThreadsOwnArtifactsStandNewestFirstAFewOfThem() {
        let held = (0 ..< 5).map { artifact("a\($0)", "Model \($0)") }
        let groups = ReferenceListing.groups(ReferenceFacts(typed: "", thread: thread, threadArtifacts: held, skills: skills))
        #expect(groups.map(\.kind) == [.inThread])
        #expect(groups.first?.options.map(\.ref.id) == ["a0", "a1"])
        #expect(groups.first?.options.map(\.detail) == ["Sheet", "Sheet"])
        #expect(groups.first?.options.map(\.ref) == [0, 1].map { MessageRef(kind: .known(.artifact), id: "a\($0)", label: "Model \($0)") })
    }

    @Test func withNothingTypedTheThreadsArtifactsWaitFailOrStandAside() {
        #expect(ReferenceListing.groups(ReferenceFacts(typed: "", thread: thread)) == [ReferenceGroup(kind: .inThread, state: .loading(ReferenceListing.waiting))])
        let failed = ReferenceListing.groups(ReferenceFacts(typed: "", thread: thread, threadArtifactsFailed: "The server is down."))
        #expect(failed == [ReferenceGroup(kind: .inThread, state: .failed("The server is down."))])
        #expect(ReferenceListing.groups(ReferenceFacts(typed: "", thread: thread, threadArtifacts: [])) == [])
        #expect(ReferenceListing.groups(ReferenceFacts(typed: "", threadArtifacts: [artifact("a", "Model")])) == [], "a new thread has none of its own")
    }

    @Test func typedTheGroupsStandInOrderAFewOfEachTheThreadItselfLeftOut() {
        let threads = [
            SearchThread(id: thread, channelID: "c", channelName: "deals", title: "Northwind renewal", snippet: "Northwind renewal"),
            SearchThread(id: "t2", channelID: "c", channelName: "deals", title: "Northwind onboarding", snippet: "Northwind onboarding"),
        ]
        let hits = ["h1", "h2", "h3"].map { hit($0, "Northwind \($0)") }
        let facts = ReferenceFacts(
            typed: "north", thread: thread, threadArtifacts: [artifact("own", "Northwind Q4 board model"), artifact("other", "Budget")],
            search: found("north", threads: threads, artifacts: hits), searchCurrent: true, skills: skills,
            files: .found([ReferenceFile(path: "docs/northwind/pricing.md", changed: true), ReferenceFile(path: "src/App.swift")])
        )
        let groups = ReferenceListing.groups(facts)
        #expect(groups.map(\.kind) == [.artifacts, .threads, .files, .skills])
        #expect(groups.map { $0.options.map(\.ref.id) } == [["own", "h1", "h2"], ["t2"], ["docs/northwind/pricing.md"], ["sk_1"]])
        let artifacts = groups.first?.options ?? []
        #expect(artifacts.map(\.detail) == ["Sheet", "Doc · # deals", "Doc · # deals"])
        let marked = artifacts.first.map { option in option.marks.map { String(option.title[$0]) } }
        #expect(marked == ["North"])
        #expect(groups[2].options.map(\.title) == ["pricing.md"] && groups[2].options.map(\.detail) == ["docs/northwind"])
        #expect(groups[2].options.map(\.note) == [ReferenceWords.changed])
        #expect(groups[3].options.map(\.detail) == [ReferenceWords.companySkill])
    }

    @Test func underTwoCharactersNothingIsSearchedAndTheSkillsAreMatchedHere() {
        let facts = ReferenceFacts(typed: "r", thread: thread, threadArtifacts: [artifact("own", "Rollout")], searching: false, skills: skills)
        let groups = ReferenceListing.groups(facts)
        #expect(groups.map(\.kind) == [.artifacts, .skills])
        #expect(groups.map { $0.options.map(\.ref.id) } == [["own"], ["sk_1", "sk_2"]])
    }

    @Test func aFirstSearchWaitsAsSkeletonRowsAndALaterOneKeepsWhatTheLastFound() {
        let waiting = ReferenceListing.groups(ReferenceFacts(typed: "north", thread: thread, threadArtifacts: [], searching: true, skills: .reading))
        #expect(waiting == [
            ReferenceGroup(kind: .artifacts, state: .loading(ReferenceListing.waiting)), ReferenceGroup(kind: .threads, state: .loading(1)),
            ReferenceGroup(kind: .skills, state: .loading(1)),
        ])
        let kept = ReferenceListing.groups(ReferenceFacts(
            typed: "northw", thread: thread, threadArtifacts: [], search: found("north", artifacts: [hit("h1", "Northwind plan")]), searching: true, skills: .read([])
        ))
        #expect(kept.map(\.kind) == [.artifacts] && kept.first?.options.map(\.ref.id) == ["h1"])
    }

    @Test func aFailedSearchSaysSoOnceAndLeavesTheRestStanding() {
        let facts = ReferenceFacts(
            typed: "north", thread: thread, threadArtifacts: [artifact("own", "Northwind model")], searchFailed: "Search is not available.", skills: skills
        )
        let groups = ReferenceListing.groups(facts)
        #expect(groups.map(\.kind) == [.artifacts, .search, .skills])
        #expect(groups[1].state == .failed("Search is not available."))
        let skillsFailed = ReferenceListing.groups(ReferenceFacts(typed: "no", search: found("no"), skills: .failed(.unreachable("gone"))))
        #expect(skillsFailed.map(\.kind) == [.skills])
        #expect(skillsFailed.first.map { if case .failed = $0.state { true } else { false } } == true)
    }

    /// W2: the person's own skills, where offered, stand before the company's, said as theirs; one of a slug the company has too is
    /// left out, as the company's wins that slug (WIRE.md 4x); each is sent by its id.
    @Test func yourOwnSkillsAreOfferedFirstAndTheCompanysWinASlug() throws {
        let mine: PageRead<[Skill]> = .read([
            Skill(id: "me_1", slug: "release-notes", name: "Release notes (mine)", autoAttach: false),
            Skill(id: "me_2", slug: "release-checklist", name: "Release checklist", autoAttach: false),
        ])
        let facts = ReferenceFacts(typed: "release", search: found("release"), skills: skills, personalSkills: mine)
        let group = try #require(ReferenceListing.groups(facts).first { $0.kind == .skills })
        #expect(group.options.map(\.title) == ["Release checklist", "Release notes"])
        #expect(group.options.map(\.detail) == ["Your skill", "Company skill"])
        #expect(group.options.map(\.ref) == [
            MessageRef(kind: .known(.skill), id: "me_2", label: "Release checklist"), MessageRef(kind: .known(.skill), id: "sk_2", label: "Release notes"),
        ])
        let unoffered = ReferenceFacts(typed: "release", search: found("release"), skills: skills)
        #expect(ReferenceListing.groups(unoffered).first { $0.kind == .skills }?.options.map(\.ref.id) == ["sk_2"], "not offered, none of the person's")
        var reading = facts
        reading.personalSkills = .reading
        #expect(ReferenceListing.groups(reading).first { $0.kind == .skills }?.state == .loading(1))
        var failed = facts
        failed.personalSkills = .failed(.unreachable("gone"))
        #expect(ReferenceListing.groups(failed).first { $0.kind == .skills }?.options.map(\.ref.id) == ["sk_2"], "the person's own unread, the company's still offered")
        var companyFailed = facts
        companyFailed.skills = .failed(.unreachable("gone"))
        #expect(ReferenceListing.groups(companyFailed).first { $0.kind == .skills }?.options.map(\.ref.id) == ["me_1", "me_2"], "and the person's, the company's unread")
        failed.skills = .failed(.unreachable("down"))
        #expect(ReferenceListing.groups(failed).first { $0.kind == .skills }?.state == .failed(SailError.unreachable("down").description), "both unread is said")
    }

    @Test func theFilesAreOfferedOnlyAsThePageSays() {
        let base = ReferenceFacts(typed: "pri", search: found("pri"), skills: .read([]))
        var stopped = base
        stopped.files = .stopped(starting: false)
        #expect(ReferenceListing.groups(stopped) == [ReferenceGroup(kind: .files, state: .startComputer(starting: false))])
        #expect(ReferenceListing.groups(base) == [], "a person who is not the owner is offered no files")
        var reading = base
        reading.files = .reading
        #expect(ReferenceListing.groups(reading) == [ReferenceGroup(kind: .files, state: .loading(ReferenceListing.waiting))])
    }

    @Test func oncePastTheMostAMessageRefersToNothingMoreIsOffered() {
        let facts = ReferenceFacts(typed: "", thread: thread, threadArtifacts: [artifact("a", "Model")], held: MessageRef.most)
        #expect(ReferenceListing.isFull(facts) && ReferenceListing.groups(facts) == [])
        #expect(!ReferenceListing.isFull(ReferenceFacts(typed: "", held: MessageRef.most - 1)))
    }

    @Test func aLabelIsOneLineAndNoLongerThanTheServerTakes() {
        #expect(ReferenceListing.label("Two\nlines") == "Two lines")
        #expect(ReferenceListing.label(String(repeating: "x", count: 400)).count == MessageRef.longestLabel)
    }

    /// The server counts a label's 160 in UTF-16 units and refuses any control character in it (`MessageRefs.cleanLabel`): a label
    /// is cut between characters to fit, every control a space, its ends trimmed.
    @Test func aLabelFitsTheServersCountAndHoldsNoControlCharacter() {
        let faces = ReferenceListing.label(String(repeating: "😀", count: 100))
        #expect(faces.utf16.count == MessageRef.longestLabel && faces == String(repeating: "😀", count: 80))
        let uneven = ReferenceListing.label("x" + String(repeating: "😀", count: 80))
        #expect(uneven == "x" + String(repeating: "😀", count: 79), "a character is never cut in two")
        let families = ReferenceListing.label(String(repeating: "👨‍👩‍👧", count: 21))
        #expect(families == String(repeating: "👨‍👩‍👧", count: 20) && families.utf16.count == MessageRef.longestLabel)
        #expect(ReferenceListing.label("Q1\tmodel\u{7}v2\u{85}final\u{2028}draft") == "Q1 model v2 final draft")
        #expect(ReferenceListing.label("\t pricing.md \r\n") == "pricing.md")
        #expect(ReferenceListing.label(" \n\t ") == "", "a blank label the server drops, keeping the reference")
        #expect(ReferenceListing.label(String(repeating: "a", count: 159) + " b") == String(repeating: "a", count: 159), "no space left at a cut")
    }
}
