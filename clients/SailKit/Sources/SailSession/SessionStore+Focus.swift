import SailAPI

extension SessionStore {
    /// The person looks at thread `id` now (nil: at none, as the window left or the app went to the background): the server is told, so
    /// it sends no push for that thread while any of their screens looks at it. Only a change is told, the newest wish alone, and
    /// quietly: a failure is not shown and not asked again until the wish changes or the stream is opened again, and nothing here
    /// delays any screen. A stream that is not open yet is told once it is.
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
            var taken = false
            do throws(SailError) {
                _ = try await client.send(try .focus(stream: ask.stream, threads: ask.threads))
                taken = true
            } catch {}
            guard !Task.isCancelled else { return }
            if focusing.answered(ask, taken: taken) { tellFocus() }
        }
    }
}
