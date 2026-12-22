import AppKit
import Foundation
import SailKitTestSupport
import SailSession
@testable import SailShell
import Testing

/// The thread the person looks at, which the server is told so it sends no push for it: the one shown, in the key window, on screen.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ViewedThreadTests {
    typealias Bench = ChannelsViewTests.Bench

    @Test func aThreadIsLookedAtOnlyWhileItIsShownInTheKeyWindowOnScreen() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench)
        var key = false
        bench.view.pane.seen = { _ in key }
        try await ThreadPaneTests.open(bench)
        #expect(bench.view.viewedThread == nil, "a window that is not key looks at nothing")
        key = true
        #expect(bench.view.viewedThread == Wire.thread)
        bench.view.away(true)
        #expect(bench.view.viewedThread == nil, "a window off screen looks at nothing")
        bench.view.away(false)
        #expect(bench.view.viewedThread == Wire.thread)
        bench.view.isHidden = true
        #expect(bench.view.viewedThread == nil)
    }

    @Test func aNewThreadBeingWrittenIsNoThreadLookedAt() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench)
        bench.view.pane.seen = { _ in true }
        try await ThreadPaneTests.open(bench)
        var told = 0
        bench.view.onViewed = { told += 1 }
        bench.view.channelsPanel.onNewThread()
        #expect(bench.view.viewedThread == nil && told > 0, "the app is told the pane's showing changed")
    }
}
