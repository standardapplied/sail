import Foundation
import SailAPI
import SailDesign
import Testing
@testable import SailPhoneChannels
@testable import SailPhoneSession
@testable import SailSession
@testable import SailPhoneSessionDemo

/// How a channel's page and a thread's page wait: on a first visit, with nothing held, each draws its loaded shape as a skeleton of
/// the existing kinds (the rows Working and Unread draw, a conversation's messages); on a second, the store paints it at once, so no
/// skeleton shows and nothing flashes.
@MainActor
struct PageLoadingTests {
    private func session(_ scripts: [any DemoScript] = []) async -> PhoneSession {
        let (session, _) = await Support.session(flaky: Flaky(DemoServer(goldens: Support.goldens, scripts: scripts)))
        return session
    }

    @Test func eachPagesSkeletonIsTheShapeOfWhatTakesItsPlace() {
        #expect(ChannelPage.skeleton == [SkeletonRow](repeating: .page(glyph: true), count: SkeletonMeasure.most))
        #expect(ChannelPage.paging == [.page(glyph: true), .page(glyph: true)])
        #expect(ThreadModel.skeleton == [.message(lines: 2), .message(lines: 1), .message(lines: 3), .message(lines: 1)])
        #expect(ThreadModel.skeleton.count <= SkeletonMeasure.most)
    }

    @Test func aChannelFirstOpenedWaitsInItsSkeletonUntilItsThreadsAreRead() async {
        let session = await session([HangingReads(.channel)])
        session.store.open(channel: Support.app, active: true)
        let page = ChannelPage(session.store.channelScreen(Support.app, now: Date()), name: "app")
        #expect(page.phase == .loading)
        session.stop()
    }

    @Test func aChannelOpenedAgainIsPaintedFromTheStoreAtOnce() async throws {
        let session = await session()
        let store = session.store
        store.open(channel: Support.app, active: true)
        #expect(await Support.eventually { ChannelPage(store.channelScreen(Support.app, now: Date()), name: "app").phase == .rows })
        store.unsort(channel: Support.app)
        let other = try #require(store.me?.channels.first { $0.id != Support.app })
        store.open(channel: other.id, active: true)
        store.open(channel: Support.app, active: true)
        #expect(ChannelPage(store.channelScreen(Support.app, now: Date()), name: "app").phase == .rows, "the second visit waited for a read")
        session.stop()
    }

    @Test func aThreadFirstOpenedWaitsInItsSkeletonUntilItIsRead() async {
        let session = await session([HangingReads(.thread)])
        let model = ThreadModel(session: session, id: Support.ship)
        model.open()
        #expect(model.screen() == nil && model.lack == .reading)
        session.stop()
    }

    @Test func aThreadOpenedAgainIsPaintedFromTheStoreAtOnce() async {
        let session = await session()
        let ship = ThreadModel(session: session, id: Support.ship), release = ThreadModel(session: session, id: Support.release)
        ship.open()
        #expect(await Support.eventually { ship.screen() != nil })
        release.open()
        #expect(await Support.eventually { release.screen() != nil })
        ship.open()
        #expect(ship.screen() != nil, "the second visit waited for a read")
        session.stop()
    }
}
