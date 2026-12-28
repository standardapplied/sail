import Foundation
import SailAPI
import SailPanels
import SailSession
import Testing

/// A skill's history and one of its versions (WIRE.md 4x): newest first whatever order they come in, who made each by name where the
/// app holds one ("You" for the person), the current one marked and never offered to roll back to, the roll back asked in words that
/// say the version it becomes, and nothing offered to one who may not write the skill.
@Suite struct SkillHistoryTests {
    private static let now = Date(timeIntervalSince1970: 2_000_000)
    private static let authors = SkillAuthors(me: "fde_me", names: ["fde_ada": "Ada Lovelace", "fde_blank": ""])

    private static func version(_ number: Int, by: String, ago: Double, description: String? = "Line") -> SkillVersion {
        SkillVersion(
            skillID: "skill_1", version: number, name: "Playbook \(number)", description: description, content: "# v\(number)", contentSHA256: "h\(number)",
            createdBy: by, createdAt: now.addingTimeInterval(-ago)
        )
    }

    @Test func versionsAreNewestFirstWithWhoMadeEachAndWhen() {
        let read = PageRead<[SkillVersion]>.read([Self.version(1, by: "fde_ada", ago: 86_400 * 3), Self.version(3, by: "fde_me", ago: 60), Self.version(2, by: "fde_bob", ago: 7200)])
        let history = SkillHistory(read, current: 3, authors: Self.authors, now: Self.now)
        #expect(history.state == .listed)
        #expect(history.rows.map(\.id) == [3, 2, 1] && history.rows.map(\.current) == [true, false, false])
        #expect(history.rows.map(\.title) == ["Version 3", "Version 2", "Version 1"])
        #expect(history.rows.map(\.detail) == ["You · 1 min ago", "2 h ago", "Ada Lovelace · 3 d ago"])
    }

    @Test func aHistoryReadOrUnreadSaysSo() {
        #expect(SkillHistory(nil, current: 1, authors: Self.authors, now: Self.now).state == .reading)
        #expect(SkillHistory(.reading, current: 1, authors: Self.authors, now: Self.now).rows.isEmpty)
        let failed = SkillHistory(.failed(.unreachable("offline")), current: 1, authors: Self.authors, now: Self.now)
        #expect(failed.state == .failed("Sail could not reach the server: offline", mayTryAgain: true))
    }

    @Test func aVersionOpensItsTextAndOffersARollBackToOneWhoMayWriteIt() {
        let may = SkillMay(.company, standing: AgentsStanding(admin: true, writes: true))
        let page = SkillVersionPage(Self.version(2, by: "fde_blank", ago: 30, description: ""), current: 4, may: may, authors: Self.authors, now: Self.now)
        #expect(page.title == "Version 2" && page.detail == "30 s ago" && page.name == "Playbook 2" && page.description == nil && page.text == "# v2")
        #expect(page.rollsBack && page.number == 2)
        #expect(page.ask == "Roll back to version 2?" && page.note == "Its name, line and text become version 5.")
        let current = SkillVersionPage(Self.version(4, by: "fde_ada", ago: 30), current: 4, may: may, authors: Self.authors, now: Self.now)
        #expect(!current.rollsBack && current.description == "Line")
        let member = SkillMay(.company, standing: AgentsStanding(admin: false, writes: true))
        #expect(!SkillVersionPage(Self.version(2, by: "fde_ada", ago: 30), current: 4, may: member, authors: Self.authors, now: Self.now).rollsBack)
    }
}
