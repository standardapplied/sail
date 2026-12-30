import Foundation
import SailKitTestSupport
import SailPanels
import Testing

/// A page as a test shows it: nothing but how many times it was closed.
@MainActor
private final class Page {
    var closed = 0
}

/// The one web sign-in page a presenter shows at a time (the phone's and the Mac's), with no web authentication session: how a
/// page's end is told, that only the page shown is heard, that a page shown in place of another ends that one, and what cancelling
/// closes.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct WebSignInWaitTests {
    private let callback = URL(string: "sail://oauth/callback?state=s&code=c") ?? URL(fileURLWithPath: "/")

    /// Shows a page on `wait`, telling `turns` its turn once it is up; the end it waits for is the task's.
    private func show(on wait: WebSignInWait, _ page: Page, turns: WaitQueue<Int>, opens: Bool = true) -> Task<WebSignInEnd, Never> {
        Task {
            await wait.show { (turn: Int) -> (@MainActor () -> Void)? in
                turns.put(turn)
                guard opens else { return nil }
                return { page.closed += 1 }
            }
        }
    }

    @Test func aPagesEndIsItsCallbackItsFailureInWordsOrNothingWhenPutAway() {
        #expect(WebSignInEnd.ended(callback: callback, failure: nil) == .callback(callback))
        #expect(WebSignInEnd.ended(callback: callback, failure: WebSignInFailure(cancelled: true, words: "x")) == .callback(callback), "a callback wins")
        #expect(WebSignInEnd.ended(callback: nil, failure: WebSignInFailure(cancelled: true, words: "The person cancelled.")) == .cancelled)
        #expect(WebSignInEnd.ended(callback: nil, failure: WebSignInFailure(cancelled: false, words: "No network.")) == .failed("No network."))
        #expect(WebSignInEnd.ended(callback: nil, failure: nil) == .failed(ConnectorWords.signInPageNotShown))
    }

    @Test func thePageShownEndsWithWhatItsSessionTold() async throws {
        let wait = WebSignInWait(), page = Page(), turns = WaitQueue<Int>()
        let shown = show(on: wait, page, turns: turns)
        let turn = try #require(await turns.next())
        #expect(wait.shows)
        wait.ended(turn, callback: callback, failure: nil)
        #expect(await shown.value == .callback(callback) && !wait.shows && page.closed == 0, "a page that ended by itself is not closed again")
        wait.ended(turn, callback: nil, failure: WebSignInFailure(cancelled: false, words: "late"))
        wait.cancel()
        #expect(page.closed == 0, "nothing shows: nothing is closed")
    }

    @Test func anOlderPagesLateEndNeverEndsANewerOne() async throws {
        let wait = WebSignInWait(), first = Page(), second = Page(), turns = WaitQueue<Int>()
        let one = show(on: wait, first, turns: turns)
        let firstTurn = try #require(await turns.next())
        let two = show(on: wait, second, turns: turns)
        let secondTurn = try #require(await turns.next())
        #expect(await one.value == .cancelled && first.closed == 1, "a page shown in its place closes it, and it ends as cancelled")
        wait.ended(firstTurn, callback: nil, failure: WebSignInFailure(cancelled: true, words: "cancelled"))
        #expect(wait.shows && second.closed == 0, "the first page's own end, heard late, is no one's")
        wait.ended(secondTurn, callback: callback, failure: nil)
        #expect(await two.value == .callback(callback))
    }

    @Test func cancellingClosesThePageShownWhichEndsAsCancelled() async throws {
        let wait = WebSignInWait(), page = Page(), turns = WaitQueue<Int>()
        let shown = show(on: wait, page, turns: turns)
        let turn = try #require(await turns.next())
        wait.cancel()
        #expect(await shown.value == .cancelled && page.closed == 1)
        wait.ended(turn, callback: callback, failure: nil)
        wait.cancel()
        #expect(page.closed == 1 && !wait.shows, "closed once, and its late callback is dropped")
    }

    @Test func aPageThatCouldNotBeShownSaysSo() async throws {
        let wait = WebSignInWait(), turns = WaitQueue<Int>()
        let shown = show(on: wait, Page(), turns: turns, opens: false)
        #expect(await shown.value == .failed(ConnectorWords.signInPageNotShown) && !wait.shows)
    }
}
