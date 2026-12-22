import AppKit
import Foundation
import SailKitTestSupport
import SailSession
@testable import SailShell
import Testing

/// The thread whose conversation is drawn on screen, which the server is told so it sends no push for it and keeps its words: the one
/// shown, in a window on screen, key or not.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ViewedThreadTests {
    typealias Bench = ChannelsViewTests.Bench

    @Test func aThreadIsLookedAtWhileItsConversationIsDrawnInAWindowOnScreenKeyOrNot() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench)
        var onScreen = false
        bench.view.pane.onScreen = { _ in onScreen }
        bench.view.pane.seen = { _ in false }
        try await ThreadPaneTests.open(bench)
        #expect(bench.view.viewedThread == nil, "a window that is not on screen draws nothing")
        onScreen = true
        #expect(bench.view.viewedThread == Wire.thread, "a window that is not key still draws the words")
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
        bench.view.pane.onScreen = { _ in true }
        try await ThreadPaneTests.open(bench)
        var told = 0
        bench.view.onViewed = { told += 1 }
        bench.view.channelsPanel.onNewThread()
        #expect(bench.view.viewedThread == nil && told > 0, "the app is told the pane's showing changed")
    }

    /// What the layout tells is a change of whether the conversation is drawn, not each pass: a resize that leaves it drawn tells nothing.
    @Test func aResizeThatLeavesTheConversationDrawnTellsNothing() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench)
        bench.view.pane.onScreen = { _ in true }
        try await ThreadPaneTests.open(bench)
        bench.view.layoutSubtreeIfNeeded()
        var told = 0
        bench.view.pane.onViewed = { told += 1 }
        bench.window.setContentSize(NSSize(width: bench.window.frame.width + 40, height: 600))
        bench.view.layoutSubtreeIfNeeded()
        #expect(told == 0 && bench.view.viewedThread == Wire.thread)
    }
}
