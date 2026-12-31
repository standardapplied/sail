import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import SailSession
import Testing

/// A channel's Setup drawn from the recorded wire (WIRE.md 4zzd AE7): each section's facts in words, a section with nothing in it only
/// its offer or absent, and nothing offered that the server would refuse.
@Suite struct ChannelSetupPageTests {
    private static let ops = "00000000-0000-7000-8000-000000000197"
    private static let runbook = "00000000-0000-7000-8000-000000000208", style = "00000000-0000-7000-8000-000000000209"
    private static let admin = AgentsStanding(admin: true, writes: true), member = AgentsStanding(admin: false, writes: true)
    private static let viewer = AgentsStanding(admin: false, writes: false)

    private static func setup(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> ChannelSetup {
        try ConfigurePanelModelTests.read(.setup(channel: ops), "channel-setup", in: "wire-next", change)
    }

    private static func environment(_ body: inout [String: Any], _ change: (inout [String: Any]) -> Void) {
        var environment = body["environment"] as? [String: Any] ?? [:]
        change(&environment)
        body["environment"] = environment
    }

    private static func facts(_ setup: ChannelSetup, standing: AgentsStanding = admin) throws -> ChannelSetupFacts {
        var facts = ChannelSetupFacts()
        facts.setup = .read(setup)
        facts.templates = .read([
            SandboxTemplate(slug: "ops-box", name: "Ops Box", description: "", may: .init(change: true)),
            SandboxTemplate(slug: "backend", name: "Backend Services", description: "Java and Postgres.\nMore.", may: .init(change: true)),
            SandboxTemplate(slug: "locked", name: "Locked", may: .init(change: false)),
        ])
        facts.skills = .read([
            Skill(id: runbook, slug: "incident-runbook", name: "Incident Runbook", autoAttach: false),
            Skill(id: style, slug: "company-style", name: "Company Style", autoAttach: true),
            Skill(id: "s2", slug: "tone", name: "Tone", description: "How we write.", autoAttach: false),
            Skill(id: "s1", slug: "pricing", name: "Pricing", autoAttach: false),
        ])
        facts.standing = standing
        facts.channelNames = [ops: "ops"]
        facts.now = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-11T18:00:00.000Z")
        facts.calendar = calendar
        return facts
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }()

    @Test func theTemplateSaysItsNameWhereItStandsAndWhatASandboxGetsOfIt() throws {
        let page = ChannelSetupPage(try Self.facts(try Self.setup()))
        let template = try #require(page.template.content)
        #expect(page.state == .shown && template.name == "Ops Box")
        #expect(template.state == FoundationWords.noTemplates && template.stateSaid == EnvironmentWords.unavailable)
        #expect(template.repositories == [EnvironmentPageModel.Row(title: "github.com/acme/ops", detail: "ops")])
        #expect(template.size == EnvironmentPageModel.Row(title: "2 cores · 4 GB memory", detail: "30 GB disk") && template.sizeNotes.isEmpty)
        #expect(page.template.offer == "Change template")
        #expect(page.templateChoices == [
            .init(id: "backend", title: "Backend Services", detail: "Java and Postgres.", chosen: false),
            .init(id: "ops-box", title: "Ops Box", detail: nil, chosen: true),
        ], "one the person may not change is refused by the server, so it is not offered")
    }

    @Test func aTemplateIsNamedByItsSlugUntilTheTemplatesAreReadAndNotAtAllWhereNoneIsNamed() throws {
        var facts = try Self.facts(try Self.setup())
        facts.templates = .reading
        let unread = ChannelSetupPage(facts)
        #expect(unread.template.content?.name == "ops-box" && unread.template.offer == nil && unread.unread.isEmpty)
        let unnamed = ChannelSetupPage(try Self.facts(try Self.setup { $0["template"] = nil }))
        #expect(unnamed.template.content != nil && unnamed.template.content?.name == nil)
    }

    @Test func aBuildSaysWhoStartedItByName() throws {
        let recorded = try #require(try Goldens.object("wire/stream-environment-changed-building.json")["data"] as? [String: Any])
        var facts = try Self.facts(try Self.setup { body in
            Self.environment(&body) { $0["template"] = (recorded["object"] as? [String: Any])?["template"] }
        })
        let by = try #require(facts.setup?.value?.environment.template?.build?.by)
        facts.names = [by: "Ada"]
        let template = try #require(ChannelSetupPage(facts).template.content)
        #expect(template.state == "Building" && template.stateSaid?.contains("started by Ada at") == true)
    }

    @Test func eachAgentSaysWhatWakesItAndWhetherItIsOn() throws {
        var facts = try Self.facts(try Self.setup { body in
            var agents = body["agents"] as? [[String: Any]] ?? []
            agents[0]["enabled"] = false
            body["agents"] = Array(agents.reversed())
        })
        let page = ChannelSetupPage(facts)
        let rows = try #require(page.agents.content)
        #expect(rows.map(\.title) == ["Bob Ops", "Ops Morning Triage"] && page.agents.offer == "New agent")
        #expect(rows.map(\.state) == ["Paused", "On"] && rows[0].lines.isEmpty)
        #expect(rows[1].lines == [
            "Weekdays at 08:30", "Fridays at 18:00 UTC · off", "When a task moves to in review in # ops", "When its webhook is called",
            "When mentioned in a thread",
        ])
        #expect(rows[0].said == "Bob Ops, Paused" && rows.allSatisfy { !$0.detaches && !$0.needsYou })
        facts.companyHeld = true
        #expect(ChannelSetupPage(facts).agents.content?.map(\.state) == ["Paused", "Paused with the company"])
    }

    @Test func aCronNoWordsCanSayIsShownAsItIsAndMarkedOff() {
        #expect(ScheduleWords.Line.cron("5 4 1 * *", zone: "UTC", off: true).said == "5 4 1 * * UTC · off")
        #expect(ScheduleWords.Line.cron("5 4 1 * *", zone: nil, off: false).said == "5 4 1 * *")
    }

    @Test func theSkillsAttachedComeFirstAndEveryChannelsAreMarkedAndStay() throws {
        let page = ChannelSetupPage(try Self.facts(try Self.setup()))
        #expect(page.skills.content == [
            .init(id: Self.runbook, title: "Incident Runbook", lines: ["Escalation checklist."], detaches: true),
            .init(id: Self.style, title: "Company Style", lines: ["Auto-attached writing style."], state: "Every channel takes it"),
        ])
        #expect(page.skills.offer == "Attach a skill" && page.skillChoices.map(\.title) == ["Pricing", "Tone"])
        #expect(page.skillChoices.map(\.detail) == [nil, "How we write."])
        let both = ChannelSetupPage(try Self.facts(try Self.setup { $0["skills"] = $0["auto_attached_skills"] }))
        #expect(both.skills.content?.map(\.id) == [Self.style] && both.skills.content?.first?.detaches == false, "one that is both is said once")
    }

    @Test func aSkillAnotherWriteIsOnItsWayToIsNeitherAttachedNorDetached() throws {
        var facts = try Self.facts(try Self.setup())
        facts.written = [Self.runbook, "s1"]
        let page = ChannelSetupPage(facts)
        #expect(page.skills.content?.contains(where: \.detaches) == false && page.skillChoices.map(\.id) == ["s2"])
    }

    @Test func eachConnectorSaysWhatItReachesAndWhereItStands() throws {
        let page = ChannelSetupPage(try Self.facts(try Self.setup()))
        #expect(page.connectors == .shown([
            .init(id: "00000000-0000-7000-8000-000000000210", title: "Ops PagerDuty", lines: ["An API, over HTTP"], state: "Connected"),
        ], offer: "Add a connector"))
        let lapsed = ChannelSetupPage(try Self.facts(try Self.setup { body in
            var connectors = body["connectors"] as? [[String: Any]] ?? []
            connectors[0]["status"] = "needs_reauth"
            body["connectors"] = connectors
        }))
        #expect(lapsed.connectors.content?.first?.state == "Needs you" && lapsed.connectors.content?.first?.needsYou == true)
    }

    private static func bare(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> ChannelSetup {
        try setup { body in
            for list in ["agents", "skills", "auto_attached_skills", "connectors"] { body[list] = [Any]() }
            body["template"] = nil
            environment(&body) { environment in
                environment["set_up"] = false
                environment["may"] = ["change": false, "set_up": true, "template": false]
                for part in ["template", "computer"] { environment[part] = nil }
                environment["repositories"] = [Any]()
                change(&environment)
            }
        }
    }

    @Test func aSectionWithNothingInItIsItsOfferAloneOrAbsent() throws {
        let admin = ChannelSetupPage(try Self.facts(try Self.bare()))
        #expect(admin.template == .offer("Choose a template") && admin.agents == .offer("New agent"))
        #expect(admin.skills == .offer("Attach a skill") && admin.connectors == .offer("Add a connector") && !admin.isEmpty)
        let viewer = ChannelSetupPage(try Self.facts(try Self.bare(), standing: Self.viewer))
        #expect(viewer.template == .absent && viewer.agents == .absent && viewer.skills == .absent && viewer.connectors == .absent && viewer.isEmpty)
        #expect(!ChannelSetupPage(ChannelSetupFacts()).isEmpty, "a page being read is not an empty one")
    }

    /// The server asks who assigns a template that they may configure it and the one the channel has, if any (`assignChannel`); whether
    /// the channel could be set up by its own name is no part of it.
    @Test func aTemplateIsOfferedExactlyWhereTheServerTakesIt() throws {
        let offer = { (setUp: Bool, may: [String: Bool]?) in
            let made = setUp ? try Self.setup { body in Self.environment(&body) { $0["may"] = may } } : try Self.bare { $0["may"] = may }
            return ChannelSetupPage(try Self.facts(made, standing: Self.member)).template.offer
        }
        for may in [["change": false, "set_up": false, "template": false], ["change": false, "set_up": true, "template": false], nil] {
            #expect(try offer(false, may) == "Choose a template", "a channel with no template asks for the target's alone")
            #expect(try offer(true, may) == nil, "one with a template asks for its own too")
        }
        #expect(try offer(true, ["change": true, "set_up": false, "template": false]) == "Change template")
        var locked = try Self.facts(try Self.bare(), standing: Self.member)
        locked.templates = .read([SandboxTemplate(slug: "locked", name: "Locked", may: .init(change: false))])
        #expect(ChannelSetupPage(locked).template.offer == nil)
    }

    @Test func onlyWhatThePersonMayDoIsOffered() throws {
        let member = ChannelSetupPage(try Self.facts(try Self.setup(), standing: Self.member))
        #expect(member.connectors.offer == nil && member.agents.offer != nil && member.skills.offer != nil && member.template.offer != nil)
        let kept = ChannelSetupPage(try Self.facts(try Self.setup { body in
            Self.environment(&body) { $0["may"] = ["change": false, "set_up": false, "template": true] }
        }))
        #expect(kept.template.offer == nil && kept.templateChoices.isEmpty && kept.template.content != nil)
        for standing in [Self.viewer, .unread("Down.")] {
            let page = ChannelSetupPage(try Self.facts(try Self.setup(), standing: standing))
            #expect(page.template.offer == nil && page.agents.offer == nil && page.skills.offer == nil && page.connectors.offer == nil)
            #expect(page.templateChoices.isEmpty && page.skillChoices.isEmpty && page.skills.content?.contains(where: \.detaches) == false)
            #expect(page.standingUnread == standing.unreadSaid)
        }
    }

    @Test func listsThatCouldNotBeReadAreSaidToWhoWouldChooseFromThem() throws {
        var facts = try Self.facts(try Self.setup())
        (facts.templates, facts.skills) = (.failed(.unreachable("down")), .failed(.unreachable("down")))
        let down = SailError.unreachable("down").description
        #expect(ChannelSetupPage(facts).unread == ["Sail can’t read the company’s templates. " + down, "Sail can’t read the company’s skills. " + down])
        facts.standing = Self.viewer
        #expect(ChannelSetupPage(facts).unread.isEmpty)
    }

    @Test func theStateIsReadingFailedOrGoneBeforeAnythingIsShown() {
        var facts = ChannelSetupFacts()
        #expect(ChannelSetupPage(facts).state == .reading)
        facts.setup = .failed(.unreachable("down"))
        #expect(ChannelSetupPage(facts).state == .failed(SailError.unreachable("down").description, mayTryAgain: true))
        facts.setup = .failed(.refused(Refusal(code: .known(.notFound), message: "Channel not found.")))
        let gone = ChannelSetupPage(facts)
        #expect(gone.state == .gone && gone.template == .absent && !gone.isEmpty)
    }
}
