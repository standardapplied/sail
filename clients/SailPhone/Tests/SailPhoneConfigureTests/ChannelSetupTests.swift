import Foundation
import SailAPI
import SailPanels
@testable import SailPhoneConfigure
import SailPhoneSession
@testable import SailPhoneSessionDemo
import SailPhoneShell
import SailSession
import SailTouchChat
import Testing

/// A channel's Setup on the demo's server: read as its page shows, kept while a page is over it and let go when it goes; its states,
/// its offers, one write at a time, a refusal in the server's words, and where its rows and offers lead.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ChannelSetupTests {
    private static let channel = DemoCompany.recordedChannel

    private final class Standing {
        var now = AgentsStanding(admin: true, writes: true)
    }

    private struct Rig {
        let session: PhoneSession
        let feed: ChannelSetupFeed
        let standing: Standing

        @MainActor var page: ChannelSetupPage { feed.model.page }
    }

    private func rig(_ mode: DemoChannelSetup.Mode = .full, write: DemoChannelSetup.Write = .ok) async -> Rig {
        let scripts: [any DemoScript] = [DemoChannelSetup(mode: mode, write: write), DemoSkills(), DemoFoundations()]
        let session = PhoneSession(client: SailClient(transport: DemoServer(goldens: Goldens.root, scripts: scripts), token: "demo"))
        session.start()
        await ConfigureTests.until(session) { session.store.me != nil }
        let standing = Standing()
        let feed = ChannelSetupFeed(session: session, channel: Self.channel, standing: { standing.now })
        return Rig(session: session, feed: feed, standing: standing)
    }

    private func shown(_ mode: DemoChannelSetup.Mode = .full, write: DemoChannelSetup.Write = .ok) async -> Rig {
        let rig = await rig(mode, write: write)
        rig.feed.appear()
        await ConfigureTests.until(rig.session) {
            let held = rig.session.store.channelSetups[Self.channel]
            return held?.setup.value != nil && held?.templates.value != nil && rig.session.store.foundations.skills?.value != nil
        }
        return rig
    }

    @Test func itIsHeldWhileThePageIsInThePathAndLetGoWithIt() async {
        let rig = await shown()
        rig.feed.appear()
        rig.feed.disappear(covered: true)
        #expect(rig.session.store.channelSetups[Self.channel] != nil && rig.page.state == .shown, "a page pushed over it keeps it")
        rig.feed.appear()
        rig.feed.disappear(covered: false)
        #expect(rig.session.store.channelSetups.isEmpty)
        rig.feed.appear()
        #expect(rig.session.store.channelSetups[Self.channel] != nil, "shown again, it is read again")
        rig.feed.disappear(covered: false)
    }

    @Test func aFeedReleasedWhileCoveredLetsGo() async {
        let session = await rig().session
        do {
            let feed = ChannelSetupFeed(session: session, channel: Self.channel) { AgentsStanding(admin: true, writes: true) }
            feed.appear()
            feed.disappear(covered: true)
            #expect(session.store.channelSetups[Self.channel] != nil)
        }
        #expect(session.store.channelSetups.isEmpty)
    }

    @Test func fourSectionsAreShownWithWhatMayBeAddedAndOnlyAnAttachedSkillDetaches() async {
        let rig = await shown()
        let page = rig.page
        #expect(page.template.content?.name == "Backend Services" && page.template.offer == ChannelSetupWords.changeTemplate)
        #expect(page.agents.content?.count == 2 && page.agents.offer == ChannelSetupWords.newAgent)
        #expect(page.skills.offer == ChannelSetupWords.attachSkill && page.connectors.offer == ChannelSetupWords.addConnector)
        #expect(page.skills.content?.map(\.detaches) == [true, false])
        #expect(page.connectors.content?.map(\.needsYou) == [false, true])
    }

    @Test func standingChangedIsHeardAndTakesTheOffersAway() async {
        let rig = await shown()
        rig.standing.now = AgentsStanding(admin: false, writes: false)
        rig.feed.model.heard()
        #expect(rig.page.template.offer == nil && rig.page.agents.offer == nil && rig.page.skills.offer == nil && rig.page.connectors.offer == nil)
        #expect(rig.page.skills.content?.contains(where: \.detaches) == false)
        rig.feed.disappear(covered: false)
    }

    @Test func aTemplateAloneLeavesTheOtherSectionsTheirOffers() async {
        let rig = await shown(.template)
        #expect(rig.page.template.content != nil && rig.page.agents == .offer(ChannelSetupWords.newAgent))
        #expect(rig.page.connectors == .offer(ChannelSetupWords.addConnector) && !rig.page.isEmpty)
        rig.feed.disappear(covered: false)
    }

    @Test func openEnvironmentIsOfferedWithATemplateAndWithout() async {
        let full = await shown()
        #expect(ChannelSetupTemplateOffer.under(full.page.template) == [.pick(ChannelSetupWords.changeTemplate), .environment])
        full.feed.disappear(covered: false)
        let bare = await shown(.noTemplate)
        #expect(bare.page.template == .offer(ChannelSetupWords.chooseTemplate) && bare.page.agents.content?.count == 2)
        #expect(ChannelSetupTemplateOffer.under(bare.page.template) == [.pick(ChannelSetupWords.chooseTemplate), .environment])
        bare.standing.now = AgentsStanding(admin: false, writes: false)
        bare.feed.model.heard()
        #expect(bare.page.template == .absent && !bare.page.isEmpty)
        #expect(ChannelSetupTemplateOffer.under(bare.page.template) == [.environment])
        bare.feed.disappear(covered: false)
    }

    @Test func onlyTheStateOfASkillEveryChannelTakesStandsUnderItsDescription() async {
        let rig = await shown()
        let skills = (rig.page.skills.content ?? []).map(ChannelSetupRowWords.init)
        #expect(skills.map(\.note) == [nil, nil])
        #expect(skills.map(\.lines.count) == [1, 2] && skills.last?.lines.last == ChannelSetupWords.everyChannel)
        for row in (rig.page.agents.content ?? []) + (rig.page.connectors.content ?? []) {
            let placed = ChannelSetupRowWords(row)
            #expect(placed.lines == row.lines && placed.note == row.state && row.state != nil)
        }
        rig.feed.disappear(covered: false)
    }

    @Test func nothingToShowOrOfferIsEmpty() async {
        let rig = await rig(.empty)
        rig.standing.now = AgentsStanding(admin: false, writes: false)
        rig.feed.appear()
        await ConfigureTests.until(rig.session) { rig.session.store.channelSetups[Self.channel]?.templates.value != nil }
        #expect(rig.page.isEmpty)
        rig.feed.disappear(covered: false)
    }

    @Test func aSetupNeverAnsweredIsReadingAndOneRefusedSaysWhy() async {
        let loading = await rig(.loading)
        loading.feed.appear()
        #expect(loading.page.state == .reading)
        loading.feed.disappear(covered: false)
        let failed = await rig(.failed)
        failed.feed.appear()
        await ConfigureTests.until(failed.session) { failed.session.store.channelSetups[Self.channel]?.setup.failure != nil }
        #expect(failed.page.state == .failed("The server could not read this channel. Try again in a moment.", mayTryAgain: true))
        failed.feed.disappear(covered: false)
    }

    @Test func aChannelGoneForThePersonSaysSo() async {
        let rig = await rig(.gone)
        rig.feed.appear()
        await ConfigureTests.until(rig.session) { rig.session.store.channelSetups[Self.channel]?.setup.failure != nil }
        #expect(rig.page.state == .gone)
        rig.feed.disappear(covered: false)
    }

    @Test func oneWriteAtATimeAndTheOthersWait() async {
        let rig = await shown(write: .hangs)
        rig.feed.model.assign(template: "data")
        #expect(rig.feed.model.busy == .assign("data"))
        rig.feed.model.attach(skill: "skill_demo_2")
        #expect(rig.feed.model.busy == .assign("data") && rig.session.store.skillWrites.isEmpty)
        rig.feed.disappear(covered: false)
    }

    @Test func onlyAnAttachedSkillIsDetached() async {
        let rig = await shown(write: .hangs)
        let skills = rig.page.skills.content ?? []
        rig.feed.model.detach(skill: skills.first { !$0.detaches }?.id ?? "")
        #expect(rig.feed.model.busy == nil, "one every channel takes stays")
        let attached = skills.first(where: \.detaches)?.id ?? ""
        rig.feed.model.detach(skill: attached)
        #expect(rig.feed.model.busy == .detach(attached))
        rig.feed.disappear(covered: false)
    }

    @Test func aRefusedAssignmentIsSaidInTheServersWords() async {
        let rig = await shown(write: .refused)
        rig.feed.model.assign(template: "data")
        await ConfigureTests.until(rig.session) { rig.feed.model.refusal != nil }
        #expect(rig.feed.model.refusal?.ask == .assign("data") && rig.feed.model.busy == nil)
        #expect(rig.feed.model.refusal?.problem.said == "Only an admin who is a member of this channel builds and edits its template.")
        rig.feed.disappear(covered: false)
    }

    @Test func thePickSheetsListWhatThePageOffers() async {
        let rig = await shown()
        let templates = ChannelSetupPickSheet.options(rig.page.templateChoices)
        #expect(templates.map(\.title) == ["Backend Services", "Data analysis"])
        #expect(ChannelSetupPickSheet.options(rig.page.skillChoices).map(\.choice) == ["skill_demo_5", "skill_demo_3", "skill_demo_2"])
        rig.feed.disappear(covered: false)
    }

    @Test func everyRowAndOfferLeadsToItsPage() async {
        let rig = await rig()
        var led: [PhoneDestination] = []
        rig.feed.leads { led.append($0) }
        let model = rig.feed.model
        model.onAgent("a")
        model.onSkill("s")
        model.onConnector("c")
        model.onNewAgent(Self.channel)
        model.onNewConnector(Self.channel)
        model.onEnvironment(Self.channel)
        #expect(led == [
            .agent("a"), .configure(.skill("s")), .configure(.connector("c")), .newAgent(channel: Self.channel), .configure(.catalog(channel: Self.channel)),
            .environment(Self.channel),
        ])
    }
}
