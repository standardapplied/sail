import SailAPI

extension SessionStore {
    /// The person looks at thread `id` now (nil: at none): the server is told, so it sends no push for that thread while any of their
    /// screens looks at it. Only a change is told, the newest wish alone, and quietly: a failure is not shown, and is asked again
    /// after a short, growing wait, a few times (``FocusLine``), and nothing here delays any screen. A stream that is not open yet is
    /// told once it is.
    ///
    /// The server reads the first focus of a stream as the end of its words for every thread but those focused (WIRE.md section 4s, and
    /// BACKEND-GAPS M6), so a screen that draws a thread's live words must keep that thread focused for as long as it draws them: it
    /// says none only once no thread's conversation is drawn on screen.
    public func focus(thread id: String?) {
        guard focusing.want(id.map { [$0] } ?? []) else { return }
        tellFocus()
    }

    /// A stream opened (`hello`) or over: what the server holds of its focus is no more than it holds of a new one.
    func focusStream(opened stream: String?) {
        focusing.opened(stream)
        tellFocus()
    }

    private func tellFocus() {
        guard asks, let ask = focusing.due() else { return }
        spawn { [self] in
            var taken = false, retryable = true
            do throws(SailError) {
                _ = try await client.send(try .focus(stream: ask.stream, threads: ask.threads))
                taken = true
            } catch {
                // A refusal in words (the stream is gone, or the server will not have it) says asking again will not mend it.
                if case .refused = error { retryable = false } else { retryable = error.mayTryAgain }
            }
            guard !Task.isCancelled else { return }
            switch focusing.answered(ask, taken: taken, retryable: retryable) {
            case .nothing: break
            case .now: tellFocus()
            case let .later(wait):
                try? await sleep(wait)
                guard !Task.isCancelled else { return }
                tellFocus()
            }
        }
    }
}
