import Foundation
import SailAPI
import SailChat
import SailDesign
import SailTouchChat
import SailTouchLook
import SwiftUI
import Testing
import UIKit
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
        #expect(ChannelPage.skeleton == [TouchSkeletonRow](repeating: .authored, count: 5) && ChannelPage.paging == [.authored, .authored])
        #expect(AcrossFacts.skeleton == [TouchSkeletonRow](repeating: .unmarked, count: SkeletonMeasure.most) && AcrossFacts.paging == [.unmarked, .unmarked])
        #expect(ChatThreadView.skeleton == [.message(lines: 2), .message(lines: 1), .message(lines: 3), .message(lines: 1)])
        #expect(ChatThreadView.skeleton.count <= SkeletonMeasure.most)
    }

    /// A thread row's skeleton stands where the row does: its words start where the row's do, and it is as tall as a row of a title
    /// and its line, at the default type size and at the largest that is not an accessibility one.
    @Test func aThreadRowsSkeletonStandsWhereItsRowWill() throws {
        #expect(TouchSkeletonRow.thread.words == ThreadRowMeasure.words(slot: ChannelRowMeasure.markSlot))
        #expect(TouchSkeletonRow.authored.words == AuthoredRowMeasure.words(mark: AuthoredRowMeasure.mark))
        #expect(ThreadRowMeasure.words(slot: ChannelRowMeasure.markSlot) == Look.Space.xl + StatusGlyph.side + Look.Space.xs + Look.Space.m)
        // A row starting says its line under its title: a row of two lines, the shape the skeleton draws.
        let row = ThreadRowFacts(key: .starting(ClientID()), row: .init(title: "Ship the inbox", time: "9 min", detail: "Starting"))
        let line = ChannelThreadLine(row, in: .recent)
        try #require(line.detail != nil)
        #expect(TouchSkeletonRow.unmarked.words == ThreadRowMeasure.inset)
        for size in [DynamicTypeSize.large, .xxxLarge] {
            let drawn = Self.height(ThreadListRow(line: line).environment(\.dynamicTypeSize, size))
            let skeleton = Self.height(TouchSkeletonRows(rows: [.unmarked]).environment(\.dynamicTypeSize, size))
            #expect(abs(drawn - skeleton) < 0.5, "at \(size) the row stands \(drawn) tall and its skeleton \(skeleton)")
            let authored = Self.height(ChannelRowView(line: line).environment(\.dynamicTypeSize, size))
            let itsSkeleton = Self.height(TouchSkeletonRows(rows: [.authored]).environment(\.dynamicTypeSize, size))
            #expect(abs(authored - itsSkeleton) < 0.5, "at \(size) a channel's row stands \(authored) tall and its skeleton \(itsSkeleton)")
        }
        let head = Self.height(ChannelGroupHead(title: "Recent", count: nil))
        #expect(abs(head - Self.height(TouchSkeletonRows(rows: [.head]))) < 0.5)
    }

    private static func height(_ view: some View) -> Double {
        Double(UIHostingController(rootView: view.frame(width: 390)).sizeThatFits(in: CGSize(width: 390, height: 1_000)).height)
    }

    /// While a thread is first read its page is the conversation's own, its lines' skeleton over the composer, which takes words but
    /// sends none until the thread is held; the same composer then stays as the lines come.
    @Test func aThreadFirstReadStandsOverItsComposerWhichSendsNothingYet() async {
        let session = await session([HangingReads(.thread)])
        let model = ThreadModel(session: session, id: Support.ship)
        model.open()
        let waiting = model.chat(for: nil) { _ in }
        #expect(waiting.waiting && waiting.lines.isEmpty && !waiting.composer.canPost)
        #expect(waiting.composer.placeholder == ThreadWords.compactMessage)
        session.stop()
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
