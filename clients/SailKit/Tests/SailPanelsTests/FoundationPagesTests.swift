import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailSession
import Testing

/// The pages of Configure drawn from the recorded wire: the computers, Cloud then the person's Macs, with how full and whether
/// reached; the skills by name with Auto where every channel takes them, narrowed by what is typed; the integrations with how an
/// agent reaches each; one skill's page; and each page's reading, failed and empty states.
@Suite struct FoundationPagesTests {
    private static let instant = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private let utc = TimeZone(identifier: "UTC") ?? .current

    private func runners(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> [CompanyRunner] {
        try ConfigurePanelModelTests.read(.runners, "runners", change).runners
    }

    @Test func computersAreTheCloudsThenYourMacsEachWithHowFullAndWhetherReached() throws {
        let page = FoundationPage.computers(.read(try runners()))
        #expect(page.state == .listed)
        #expect(page.sections.map(\.title) == ["Cloud", "Your Macs"])
        #expect(page.sections.map(\.count) == [1, 1])
        let rows = page.sections.flatMap(\.rows)
        #expect(rows.map(\.title) == ["cloud-eu-1", "ada-macbook"])
        #expect(rows.map(\.detail) == ["0 of 16 running", "0 of 2 running"], "a system not reported yet is not said")
        #expect(rows.map(\.note) == ["Offline", "Offline"])
        #expect(rows.map(\.glyph) == [.ready, .ready])
        let told = try runners { body in
            var runners = body["runners"] as? [[String: Any]] ?? []
            runners[0].merge(["status": "online", "os": "linux", "arch": "amd64", "active_computers": 3]) { $1 }
            runners[1]["status"] = "draining"
            body["runners"] = runners
        }
        let live = FoundationPage.computers(.read(told)).sections.flatMap(\.rows)
        #expect(live.map(\.detail) == ["3 of 16 running · linux amd64", "0 of 2 running"])
        #expect(live.map(\.note) == ["Online", "Draining"], "a status this app does not know is said as the server says it")
        #expect(live.map(\.glyph) == [.running, .stopped])
    }

    @Test func eachPageSaysItIsReadCouldNotBeOrHoldsNone() throws {
        #expect(FoundationPage.computers(nil).state == .reading)
        #expect(FoundationPage.skills(.reading).state == .reading)
        let failed = SailError.unreachable("down")
        #expect(FoundationPage.integrations(.failed(failed)).state == .failed(failed.description, mayTryAgain: failed.mayTryAgain))
        #expect(FoundationPage.computers(.read(try ConfigurePanelModelTests.read(.runners, "runners-empty").runners)).state == .empty("No computers yet"))
        #expect(FoundationPage.skills(.read(try ConfigurePanelModelTests.read(.skills, "skills-empty").skills)).state == .empty("No skills yet"))
        #expect(FoundationPage.integrations(.read(try ConfigurePanelModelTests.read(.integrations, "integrations-empty").integrations)).state == .empty("No integrations yet"))
    }

    @Test func skillsAreByNameWithAutoAndNarrowedByWhatIsTyped() throws {
        let recorded = try ConfigurePanelModelTests.read(.skills, "skills").skills
        let made = [
            Skill(id: "s2", slug: "brand-voice", name: "Brand voice", description: "How we write to customers\nand why.", autoAttach: false),
            Skill(id: "s3", slug: "tax", name: "North America tax rules", description: "Sales tax by state", autoAttach: false),
        ]
        let page = FoundationPage.skills(.read(recorded + made))
        let rows = try #require(page.sections.first).rows
        #expect(page.sections.map(\.title) == ["Company"])
        #expect(rows.map(\.title) == ["Brand voice", "North America tax rules", "Release Notes"])
        #expect(rows.map(\.detail) == ["How we write to customers", "Sales tax by state", "Draft user-facing release notes from merged commits."])
        #expect(rows.map(\.note) == [nil, nil, "Auto"])
        #expect(rows.map(\.opens) == [true, true, true])
        let narrowed = FoundationPage.skills(.read(recorded + made), query: " TAX ")
        #expect(narrowed.sections.flatMap(\.rows).map(\.id) == ["s3"])
        #expect(narrowed.sections.map(\.count) == [3], "the head still counts every skill")
        #expect(FoundationPage.skills(.read(recorded + made), query: "release").sections.flatMap(\.rows).map(\.title) == ["Release Notes"])
        let none = FoundationPage.skills(.read(recorded), query: "zebra")
        #expect(none.noMatch == "No skills match “zebra”." && none.sections.flatMap(\.rows).isEmpty)
    }

    @Test func integrationsSayHowAnAgentReachesThemAndOffWhereNotOn() throws {
        let recorded = try ConfigurePanelModelTests.read(.integrations, "integrations").integrations
        let off = Integration(id: "i2", slug: "docs", name: "Docs search", kind: .known(.mcpHTTP), enabled: false)
        let rows = FoundationPage.integrations(.read(recorded + [off])).sections.flatMap(\.rows)
        #expect(rows.map(\.title) == ["Docs search", "GitHub MCP"])
        #expect(rows.map(\.detail) == ["MCP, over HTTP", "MCP, a command its computer runs"])
        #expect(rows.map(\.note) == ["Off", nil])
        #expect(rows.map(\.opens) == [false, false])
    }

    @Test func aSkillsPageSaysWhatTheWireGivesOfIt() throws {
        let skills = try ConfigurePanelModelTests.read(.skills, "skills").skills
        let id = try #require(skills.first).id
        let now = try Self.instant.parse("2026-11-11T18:00:00.000Z")
        let page = SkillPageModel(id, read: .read(skills), now: now, timeZone: utc)
        #expect(page.state == .shown)
        #expect(page.name == "Release Notes" && page.auto)
        #expect(page.description == "Draft user-facing release notes from merged commits.")
        #expect(page.content == "# Release Notes\n\nSummarize user-visible changes concisely.")
        #expect(page.version == "Version 1 · changed Today at 09:00")
        #expect(SkillPageModel("gone", read: .read(skills), now: now).state == .gone)
        #expect(SkillPageModel(id, read: .reading, now: now).state == .reading)
        #expect(SkillPageModel(id, read: .failed(.unreachable("down")), now: now).state == .failed(SailError.unreachable("down").description, mayTryAgain: true))
    }
}
