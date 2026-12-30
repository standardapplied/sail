import Foundation

/// Why a web sign-in's page ended with no callback, as the system told it: the person put it away, or anything else, in its words.
public struct WebSignInFailure: Equatable, Sendable {
    public let cancelled: Bool
    public let words: String

    public init(cancelled: Bool, words: String) {
        self.cancelled = cancelled
        self.words = words
    }
}

extension WebSignInEnd {
    /// How a page that ended is told: its callback where it has one; else the system's words, but the person putting it away says
    /// nothing; and one that ended with neither could not be shown.
    public static func ended(callback: URL?, failure: WebSignInFailure?) -> Self {
        if let callback { return .callback(callback) }
        guard let failure else { return .failed(ConnectorWords.signInPageNotShown) }
        return failure.cancelled ? .cancelled : .failed(failure.words)
    }
}

/// The one web sign-in page a presenter shows at a time, whatever shows it (the phone's and the Mac's web authentication session; a
/// test's script): a page shown in place of another ends that one as cancelled; a page's end is heard only while it is the one
/// shown, so an older page's late end never ends a newer one; a page that could not be shown says so; and ``cancel()`` closes the
/// one shown, which ends as cancelled. What closes a page is held only while it shows.
@MainActor
public final class WebSignInWait {
    private var turn = 0
    private var waiting: CheckedContinuation<WebSignInEnd, Never>?
    private var close: (@MainActor () -> Void)?

    public init() {}

    /// Whether a page shows now.
    public var shows: Bool {
        waiting != nil
    }

    /// Shows a page and waits for its end. `open` is given the page's turn, by which its end is told (``ended(_:callback:failure:)``),
    /// and answers what closes it, or nil where it could not be shown.
    public func show(_ open: @MainActor (_ turn: Int) -> (@MainActor () -> Void)?) async -> WebSignInEnd {
        cancel()
        turn += 1
        let mine = turn
        return await withCheckedContinuation { (waiting: CheckedContinuation<WebSignInEnd, Never>) in
            self.waiting = waiting
            guard let close = open(mine) else { return finish(.ended(callback: nil, failure: nil)) }
            if self.waiting != nil, turn == mine { self.close = close }
        }
    }

    /// The page of `turn` ended.
    public func ended(_ turn: Int, callback: URL?, failure: WebSignInFailure?) {
        guard turn == self.turn, waiting != nil else { return }
        finish(.ended(callback: callback, failure: failure))
    }

    /// The page shown is closed, and ends as cancelled.
    public func cancel() {
        let close = close
        finish(.cancelled)
        close?()
    }

    private func finish(_ end: WebSignInEnd) {
        close = nil
        waiting?.resume(returning: end)
        waiting = nil
    }
}
