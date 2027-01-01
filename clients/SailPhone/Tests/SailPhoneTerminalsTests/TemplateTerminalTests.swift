import Foundation
import SailAPI
import SailPanels
import SailPhoneSession
@testable import SailPhoneSessionDemo
import SailSurface
import SailTerminal
import Testing
@testable import SailPhoneTerminals

/// The terminal into a template being edited, as the hub holds it: asked by the slug, shown once held, refused in the server's words,
/// kept for coming back to, and never started again by itself.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TemplateTerminalTests {
    private static let id = TerminalsHub.templateRow("ml")
    private static let me = "fde_00000000000000000000000000000002"

    @MainActor
    private final class Rig {
        let links = FakeLinks()
        let hub: TerminalsHub
        var shown: [String] = []
        var refused: [String?] = []

        init(_ mode: DemoTemplates.Mode = .full) {
            let server = DemoServer(goldens: DemoTests.goldens, scripts: [DemoTemplates(mode: mode)])
            let client = SailClient(transport: server, token: "demo")
            hub = TerminalsHub(links: links, reach: { Reach(handle: "sam", client: client) }, awayFor: .milliseconds(1), holds: Holds())
        }

        func open(_ slug: String = "ml") {
            hub.openTemplate(slug, named: "Model training", me: TemplateTerminalTests.me, shown: { [weak self] in self?.shown.append($0) }, refused: { [weak self] in self?.refused.append($0) })
        }

        var link: FakeSession? { links.link("tmpl-shell") }
    }

    private static func opened() async throws -> Rig {
        let rig = Rig()
        rig.open()
        try #require(await Wait.until { rig.shown == [id] })
        return rig
    }

    @Test func itIsHeldStartedAndCalledByItsTemplate() async throws {
        let rig = try await Self.opened()
        #expect(rig.links.templates == ["ml"] && rig.hub.entries[Self.id] == .held && rig.link?.calls == ["shown:false", "start"])
        #expect(rig.hub.title(of: Self.id) == "Model training · Editing" && rig.hub.computer(of: Self.id) == "the template")
        #expect(await rig.links.pressed?() == true, "the press that asked it is the first ticket's")
        #expect(await rig.links.pressed?() == false, "and is spent by it")
    }

    @Test func openedAgainItIsTheSessionHeldAndAParkedOneTriesAtOnce() async throws {
        let rig = try await Self.opened()
        rig.open()
        #expect(rig.shown == [Self.id, Self.id] && rig.links.templates == ["ml"])
        rig.link?.phase(is: .parked(reason: "asleep"))
        rig.open()
        #expect(rig.link?.calls.last == "reconnect" && rig.links.templates == ["ml"])
    }

    @Test func oneThatEndedIsAskedAnew() async throws {
        let rig = try await Self.opened()
        let first = rig.link
        first?.phase(is: .ended(.hostRestarted))
        rig.open()
        #expect(await Wait.until { rig.shown.count == 2 })
        #expect(rig.links.templates == ["ml", "ml"] && first?.calls.last == "detach")
    }

    @Test func aRefusalIsToldAndTryAgainAsksAgain() async throws {
        let rig = Rig()
        rig.links.refuse = .refused(Refusal(code: .known(.conflict), message: "This runner offers no terminal over the network.", action: nil))
        rig.open()
        #expect(await Wait.until { !rig.refused.isEmpty })
        #expect(rig.refused == ["This runner offers no terminal over the network."] && rig.shown.isEmpty)
        #expect(rig.hub.entries[Self.id] == .failed("This runner offers no terminal over the network."))
        rig.links.refuse = nil
        rig.hub.retry(Self.id)
        #expect(await Wait.until { rig.hub.entries[Self.id] == .held })
    }

    @Test func pressedTwiceWhileOnItsWayAsksOnceAndTellsTheLater() async throws {
        let rig = Rig()
        rig.links.gated = true
        rig.open()
        var later: [String] = []
        rig.hub.openTemplate("ml", named: "Model training", me: Self.me, shown: { later.append($0) }, refused: { _ in })
        try #require(await Wait.until { rig.links.waits == 1 })
        rig.links.answer(0, nil)
        #expect(await Wait.until { later == [Self.id] })
        #expect(rig.shown.isEmpty && rig.links.templates == ["ml"])
    }

    /// Let go while the app was away, it is opened again by its page without a press: the template is read first.
    @Test func openedByItsPageAloneItIsReadFirstAndAsksNoTicketOfAnEditNotTheirs() async throws {
        let rig = try await Self.opened()
        rig.hub.memoryIsShort()
        #expect(rig.hub.entries[Self.id] == nil)
        rig.hub.show(Self.id, to: UUID())
        #expect(await Wait.until { rig.hub.entries[Self.id] == .held })
        #expect(rig.links.templates == ["ml", "ml"])
        #expect(await rig.links.pressed?() == false, "no press was made")

        let other = Rig()
        other.open("ios")
        try #require(await Wait.until { other.hub.entries[TerminalsHub.templateRow("ios")] == .held })
        other.hub.memoryIsShort()
        other.hub.show(TerminalsHub.templateRow("ios"), to: UUID())
        #expect(await Wait.until { other.hub.entries[TerminalsHub.templateRow("ios")] == .failed(TemplateTickets.notEditing.message) })
        #expect(other.links.templates == ["ios"], "the second was never asked")
    }

    @Test func letGoWhileAwayTheAskerIsToldSoAndSigningOutSaysNothing() async throws {
        let away = Rig()
        away.links.gated = true
        away.open()
        try #require(await Wait.until { away.links.waits == 1 })
        away.hub.memoryIsShort()
        #expect(away.refused.isEmpty, "a warning lets go of no session on its way")
        away.hub.appLeftTheFront()
        #expect(await Wait.until { away.refused == [TerminalsHub.letGoWhileAway] })
        away.links.answer(0, nil)
        #expect(await Wait.until { away.link?.calls == ["detach"] })

        let out = Rig()
        out.links.gated = true
        out.open()
        try #require(await Wait.until { out.links.waits == 1 })
        out.hub.endAll()
        #expect(out.refused == [nil] && out.shown.isEmpty)
        out.links.answer(0, nil)
    }

    @Test func closedTheSessionHeldIsLetGoAndTheNextPressAsksAnew() async throws {
        let rig = try await Self.opened()
        let first = rig.link
        rig.hub.closeTemplate("ml")
        #expect(first?.calls.last == "detach" && rig.hub.entries[Self.id] == nil && rig.hub.link(of: Self.id) == nil)
        rig.hub.closeTemplate("ml")
        rig.open()
        #expect(await Wait.until { rig.shown.count == 2 })
        #expect(rig.links.templates == ["ml", "ml"])
    }

    @Test func closedWhileOnItsWayNothingIsAttachedAndTheAskerIsToldNothing() async throws {
        let rig = Rig()
        rig.links.gated = true
        rig.open()
        try #require(await Wait.until { rig.links.waits == 1 })
        rig.hub.closeTemplate("ml")
        #expect(rig.refused == [nil] && rig.hub.entries[Self.id] == nil)
        rig.links.answer(0, nil)
        #expect(await Wait.until { rig.link?.calls == ["detach"] })
        #expect(rig.shown.isEmpty && rig.hub.entries[Self.id] == nil)
    }

    @Test func aPressWhileItIsOpenedAgainByItselfIsHonoured() async throws {
        let rig = try await Self.opened()
        rig.hub.memoryIsShort()
        rig.links.gated = true
        rig.hub.show(Self.id, to: UUID())
        try #require(await Wait.until { rig.links.waits == 1 })
        rig.open()
        try #require(await Wait.until { rig.links.waits == 2 }, "the press asks in the place of the one without it")
        rig.links.answer(1, nil)
        #expect(await Wait.until { rig.shown.count == 2 })
        #expect(await rig.links.pressed?() == true)
        rig.links.answer(0, nil)
    }

    @Test func signingOutEndsItAndForgetsItsName() async throws {
        let rig = try await Self.opened()
        rig.hub.endAll()
        #expect(rig.link?.calls.last == "detach" && rig.hub.title(of: Self.id) == "Shell" && rig.hub.entries.isEmpty)
    }
}
