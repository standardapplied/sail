import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailSession
import Testing

/// The pages of Configure drawn from the recorded wire: the computers, Cloud then the person's Macs, with how full and whether
/// reached (or draining); the skills, the person's own under Yours above the company's, by name with Auto where every channel takes
/// them, narrowed by what is typed; the integrations and connectors with what each reaches and its state; one skill's page and who
/// changed it; and each page's reading, failed and empty states.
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
            runners[1]["status"] = "rebooting_now"
            body["runners"] = runners
        }
        let live = FoundationPage.computers(.read(told)).sections.flatMap(\.rows)
        #expect(live.map(\.detail) == ["3 of 16 running · linux amd64", "0 of 2 running"])
        #expect(live.map(\.note) == ["Online", "Rebooting now"], "a status this app does not know is said as the server says it")
        #expect(live.map(\.glyph) == [.running, .stopped])
    }

    /// W3: a runner finishing its computers and taking no new one says Draining, held.
    @Test func aDrainingComputerSaysSo() throws {
        let draining = try ConfigurePanelModelTests.read(.runners, "runners-draining").runners
        let rows = FoundationPage.computers(.read(draining)).sections.flatMap(\.rows)
        #expect(rows.map(\.title) == ["cloud-eu-2"])
        #expect(rows.map(\.note) == ["Draining"] && rows.map(\.glyph) == [.paused])
        #expect(rows.map(\.detail) == ["2 of 8 running · linux x86_64"])
    }

    @Test func eachPageSaysItIsReadCouldNotBeOrHoldsNone() throws {
        #expect(FoundationPage.computers(nil).state == .reading)
        let noSkills = try ConfigurePanelModelTests.read(.skills, "skills-empty").skills
        let noneOfMine = try ConfigurePanelModelTests.read(.personalSkills, "me-skills-empty").skills
        #expect(FoundationPage.skills(.reading, personal: .read(noneOfMine)).state == .reading)
        #expect(FoundationPage.skills(.read(noSkills), personal: .reading).state == .reading, "read until both lists are, so it draws whole")
        let failed = SailError.unreachable("down")
        let noIntegrations = try ConfigurePanelModelTests.read(.integrations, "integrations-empty").integrations
        #expect(FoundationPage.integrations(.failed(failed), connectors: .read([])).state == .failed(failed.description, mayTryAgain: failed.mayTryAgain))
        #expect(FoundationPage.integrations(.read(noIntegrations), connectors: .failed(failed)).state == .failed(failed.description, mayTryAgain: failed.mayTryAgain))
        #expect(FoundationPage.integrations(.read(noIntegrations), connectors: nil).state == .reading)
        #expect(FoundationPage.computers(.read(try ConfigurePanelModelTests.read(.runners, "runners-empty").runners)).state == .empty("No computers yet"))
        #expect(FoundationPage.skills(.read(noSkills), personal: .read(noneOfMine)).state == .empty("No skills yet"))
        #expect(FoundationPage.integrations(.read(noIntegrations), connectors: .read([])).state == .empty("No integrations yet"))
    }

    /// One of a page's two lists unread does not hide the other: what was read is listed, the other's failure said quietly under it.
    @Test func aPageShowsTheListThatWasReadAndSaysQuietlyTheOneThatWasNot() throws {
        let company = try ConfigurePanelModelTests.read(.skills, "skills").skills
        let mine = try ConfigurePanelModelTests.read(.personalSkills, "me-skills").skills
        let failed = SailError.unreachable("down")
        let yoursUnread = FoundationPage.skills(.read(company), personal: .failed(failed))
        #expect(yoursUnread.state == .listed && yoursUnread.sections.map(\.title) == ["Company"])
        #expect(yoursUnread.unread == "Sail can’t read your skills. " + failed.description)
        let companyUnread = FoundationPage.skills(.failed(failed), personal: .read(mine))
        #expect(companyUnread.state == .listed && companyUnread.sections.map(\.title) == ["Yours"])
        #expect(companyUnread.unread == "Sail can’t read the company’s skills. " + failed.description)
        #expect(FoundationPage.skills(.failed(failed), personal: .failed(failed)).state == .failed(failed.description, mayTryAgain: failed.mayTryAgain))
        #expect(FoundationPage.skills(.read(company), personal: .read(mine)).unread == nil)
        let connectors = try ConfigurePanelModelTests.read(.connectors, "connectors-list").connectors
        let integrationsUnread = FoundationPage.integrations(.failed(failed), connectors: .read(connectors))
        #expect(integrationsUnread.state == .listed && !integrationsUnread.sections.isEmpty)
        #expect(integrationsUnread.unread == "Sail can’t read the integrations. " + failed.description)
    }

    @Test func skillsAreByNameWithAutoAndNarrowedByWhatIsTyped() throws {
        let recorded = try ConfigurePanelModelTests.read(.skills, "skills").skills
        let made = [
            Skill(id: "s2", slug: "brand-voice", name: "Brand voice", description: "How we write to customers\nand why.", autoAttach: false),
            Skill(id: "s3", slug: "tax", name: "North America tax rules", description: "Sales tax by state", autoAttach: false),
        ]
        let page = FoundationPage.skills(.read(recorded + made), personal: .read([]))
        let rows = try #require(page.sections.first).rows
        #expect(page.sections.map(\.title) == ["Company"], "Yours is drawn only where the person has skills of their own")
        #expect(rows.map(\.title) == ["Brand voice", "North America tax rules", "Release Notes"])
        #expect(rows.map(\.detail) == ["How we write to customers", "Sales tax by state", "Draft user-facing release notes from merged commits."])
        #expect(rows.map(\.note) == [nil, nil, "Auto"])
        #expect(rows.map(\.opens) == [true, true, true])
        let narrowed = FoundationPage.skills(.read(recorded + made), personal: .read([]), query: " TAX ")
        #expect(narrowed.sections.flatMap(\.rows).map(\.id) == ["s3"])
        #expect(narrowed.sections.map(\.count) == [3], "the head still counts every skill")
        #expect(FoundationPage.skills(.read(recorded + made), personal: .read([]), query: "release").sections.flatMap(\.rows).map(\.title) == ["Release Notes"])
        let none = FoundationPage.skills(.read(recorded), personal: .read([]), query: "zebra")
        #expect(none.noMatch == "No skills match “zebra”." && none.sections.flatMap(\.rows).isEmpty)
    }

    @Test func yourOwnSkillsStandAboveTheCompanysAndNarrowAlike() throws {
        let company = try ConfigurePanelModelTests.read(.skills, "skills").skills
        let mine = try ConfigurePanelModelTests.read(.personalSkills, "me-skills").skills
        let page = FoundationPage.skills(.read(company), personal: .read(mine))
        #expect(page.state == .listed)
        #expect(page.sections.map(\.title) == ["Yours", "Company"])
        #expect(page.sections.map(\.count) == [1, 1])
        #expect(page.sections.map { $0.rows.map(\.title) } == [["PR Checklist"], ["Release Notes"]])
        #expect(page.sections.flatMap(\.rows).map(\.opens) == [true, true])
        let narrowed = FoundationPage.skills(.read(company), personal: .read(mine), query: "release")
        #expect(narrowed.sections.map { $0.rows.map(\.title) } == [[], ["Release Notes"]], "each head keeps its count over the rows that match")
        #expect(narrowed.sections.map(\.count) == [1, 1] && narrowed.noMatch == nil)
        let onlyMine = FoundationPage.skills(.read([]), personal: .read(mine))
        #expect(onlyMine.sections.map(\.title) == ["Yours"], "a company of no skills draws no Company head")
        let none = FoundationPage.skills(.read(company), personal: .read(mine), query: "zebra")
        #expect(none.sections.isEmpty && none.noMatch == "No skills match “zebra”.")
    }

    @Test func integrationsSayHowAnAgentReachesThemAndOffWhereNotOn() throws {
        let recorded = try ConfigurePanelModelTests.read(.integrations, "integrations").integrations
        let off = Integration(id: "i2", slug: "docs", name: "Docs search", kind: .known(.mcpHTTP), enabled: false)
        let rows = FoundationPage.integrations(.read(recorded + [off]), connectors: .read([])).sections.flatMap(\.rows)
        #expect(rows.map(\.title) == ["Docs search", "GitHub MCP"])
        #expect(rows.map(\.detail) == ["MCP, over HTTP", "MCP, a command its computer runs"])
        #expect(rows.map(\.note) == ["Off", nil])
        #expect(rows.map(\.opens) == [false, false])
    }

    /// W1: the company's connectors stand with its integrations under Company, by name; a channel's under Channels with its name;
    /// each says what it reaches, and its state only where it is not connected.
    @Test func connectorsStandWithTheIntegrationsAndTheirChannelsApart() throws {
        let integrations = try ConfigurePanelModelTests.read(.integrations, "integrations").integrations
        let connectors = try ConfigurePanelModelTests.read(.connectors, "connectors-list").connectors
        let names = ["00000000-0000-7000-8000-000000000094": "ops"]
        let page = FoundationPage.integrations(.read(integrations), connectors: .read(connectors), channelNames: names)
        #expect(page.state == .listed)
        #expect(page.sections.map(\.title) == ["Company", "Channels"])
        #expect(page.sections.map(\.count) == [2, 1])
        #expect(page.sections.map { $0.rows.map(\.title) } == [["Company Stripe", "GitHub MCP"], ["Ops Linear"]])
        #expect(page.sections.flatMap(\.rows).map(\.detail) == ["An API, over HTTP", "MCP, a command its computer runs", "An API, over HTTP · # ops"])
        #expect(page.sections.flatMap(\.rows).map(\.note) == [nil, nil, nil], "connected says nothing")
        let lapsed = Connector(id: "c9", slug: "mail", name: "Mail", provider: .known(.googleWorkspace), scope: .known(.company), status: .known(.needsReauth))
        let odd = Connector(
            id: "c8", slug: "x", name: "Xylo", provider: .unknown("zapier_hook"), scope: .known(.channel), channelID: "gone", status: .unknown("disabled")
        )
        let named = Connector(id: "c7", slug: "g", name: "Google workspace", provider: .known(.googleWorkspace), scope: .known(.company), status: .known(.connected))
        let rows = FoundationPage.integrations(.read([]), connectors: .read([lapsed, odd, named])).sections.flatMap(\.rows)
        #expect(rows.map(\.title) == ["Google workspace", "Mail", "Xylo"])
        #expect(rows.map(\.detail) == [nil, "Google Workspace", "Zapier hook"], "a name that says what it reaches is not said twice; a channel not known is not said")
        #expect(rows.map(\.note) == [nil, "Sign in again", "Disabled"])
        #expect(FoundationWords.provider(.known(.microsoft365)) == "Microsoft 365" && FoundationWords.provider(.known(.customMCP)) == "MCP, over HTTP")
    }

    @Test func aSkillsPageSaysWhatTheWireGivesOfIt() throws {
        let skills = try ConfigurePanelModelTests.read(.skills, "skills").skills
        let id = try #require(skills.first).id
        let now = try Self.instant.parse("2026-11-11T18:00:00.000Z")
        let page = SkillPageModel(id, read: .read(skills), personal: .read([]), now: now, timeZone: utc)
        #expect(page.state == .shown)
        #expect(page.name == "Release Notes" && page.auto)
        #expect(page.description == "Draft user-facing release notes from merged commits.")
        #expect(page.content == "# Release Notes\n\nSummarize user-visible changes concisely.")
        #expect(page.version == "Version 1 · changed Today at 09:00 by Ada Lovelace", "who changed it last, by name (W4)")
        #expect(SkillPageModel("gone", read: .read(skills), personal: .read([]), now: now).state == .gone)
        #expect(SkillPageModel("gone", read: .read(skills), personal: .reading, now: now).state == .reading, "gone only once both lists are read")
        #expect(SkillPageModel(id, read: .reading, personal: nil, now: now).state == .reading)
        #expect(SkillPageModel(id, read: .read(skills), personal: .reading, now: now).state == .shown, "shown as soon as a list holds it")
        let down = SailError.unreachable("down")
        #expect(SkillPageModel(id, read: .failed(down), personal: .read([]), now: now).state == .failed(down.description, mayTryAgain: true))
    }

    @Test func yourOwnSkillsPageSaysWhoChangedItAndNothingWhereTheServerDoesNot() throws {
        let mine = try ConfigurePanelModelTests.read(.personalSkills, "me-skills").skills
        let id = try #require(mine.first).id
        let now = try Self.instant.parse("2026-11-12T18:00:00.000Z")
        let page = SkillPageModel(id, read: .read([]), personal: .read(mine), now: now, timeZone: utc)
        #expect(page.state == .shown && page.name == "PR Checklist" && !page.auto)
        #expect(page.version == "Version 1 · changed Yesterday at 09:00 by Bob")
        let unnamed = try ConfigurePanelModelTests.read(.personalSkills, "me-skills") { body in
            var skills = body["skills"] as? [[String: Any]] ?? []
            skills[0]["updated_by_name"] = nil
            body["skills"] = skills
        }.skills
        #expect(SkillPageModel(id, read: .read([]), personal: .read(unnamed), now: now, timeZone: utc).version == "Version 1 · changed Yesterday at 09:00")
        #expect(FoundationWords.version(nil, changed: nil, by: "Ada") == "Changed by Ada")
        #expect(FoundationWords.version(2, changed: nil, by: "  ") == "Version 2", "a blank name is no name")
    }
}
