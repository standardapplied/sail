#if HAS_SQLITE
import Foundation
import SailAPI
import SailEvents
import SailLocalCopy

/// How one connection ended.
enum Outcome: Equatable, Sendable {
    /// Ask again after a wait: a drop, a clean close, silence, an unreachable or busy server.
    case lost(SailSync.Why, wait: Duration?)
    /// Ask again at once, from what the copy holds: another server answered, or the file reopened.
    case again
    case needsUpdate
    case stopped
}

extension SailSync {
    /// The loop: read what the stream cannot start without, open it, apply it until it ends, wait,
    /// and again. It is one run of `session`, and writes nothing once its task is cancelled: a stop cancels it as it ends the run, and
    /// a start makes the next run only after, so a run that is finishing never writes over the next one.
    func follow(_ session: Session) async {
        while !Task.isCancelled {
            guard await ready() else { return }
            let outcome = await connect(session)
            guard await settle(outcome, session) else { return }
        }
    }

    /// Before a connection is asked for. With no cursor held, the person is read first: the stream opens after what that read is true
    /// at, and what was in flight, asked before it, is asked again (the reads after the hello). What is owed to the server and waits
    /// since the engine started or was interrupted is sent here, once the cursor the stream starts after is known.
    private func ready() async -> Bool {
        if link.cursor == nil, copy.earliestCursor() == nil {
            set(.connecting)
            await perform(.me)
            guard !Task.isCancelled, !link.isOver else { return false }
            interrupt(.startedAfresh)
        }
        if interrupted.sends { resume(.sends) }
        return true
    }

    private func settle(_ outcome: Outcome, _ session: Session) async -> Bool {
        guard !Task.isCancelled else { return false }
        switch outcome {
        case .stopped, .needsUpdate: return false
        case .again:
            set(.connecting)
            return true
        case let .lost(why, asked):
            set(.waiting(why))
            let wait = asked ?? ReconnectWaits.standard.wait(after: link.failed())
            guard await session.wait(book.launch(.backoff) { [sleep] in _ = try? await sleep(wait) }) else { return false }
            set(.connecting)
            return true
        }
    }

    /// Asks for the stream after the cursor held now. What ends the connection from here on, a restart included, is for this one:
    /// a connection that was asked for before it, and answers after, is not used.
    private func connect(_ session: Session) async -> Outcome {
        session.connecting()
        let opened: OpenedStream
        do {
            opened = try await client.open(client.streamRequest(after: link.cursor ?? copy.earliestCursor()))
        } catch {
            return ends(with: error) ? .stopped : .lost(.unreachable, wait: nil)
        }
        if session.lost == .restart { return .again }
        switch opened {
        case let .answered(answer):
            return answer.status == 429 ? .lost(.busy, wait: RetryAfter.duration(answer.headers["retry-after"])) : .lost(.unreachable, wait: nil)
        case let .streaming(stream): return await consume(stream, session)
        }
    }

    private func consume(_ stream: HTTPStream, _ session: Session) async -> Outcome {
        let reading = book.launch(.reader) { [self] in await read(stream, session) }
        session.reading(reading)
        let outcome = await reading.value
        session.finishedReading()
        return outcome
    }

    private func read(_ stream: HTTPStream, _ session: Session) async -> Outcome {
        var parser = EventStreamParser()
        var chunks = stream.body.makeAsyncIterator()
        heard(session)
        watch(session)
        while true {
            guard let bytes = try? await chunks.next() else { return ended(session) }
            heard(session)
            for sent in parser.feed(bytes) {
                if session.lost != nil || Task.isCancelled { return ended(session) }
                if let outcome = take(sent) { return outcome }
            }
            if parser.hasOverflowed { return .lost(.closed, wait: nil) }
        }
    }

    private func ended(_ session: Session) -> Outcome {
        switch session.lost {
        case .silent?: .lost(.silent, wait: nil)
        case .restart?: .again
        case nil: Task.isCancelled ? .stopped : .lost(.closed, wait: nil)
        }
    }

    /// A chunk, a heartbeat included, was heard: 45 seconds from now with none is silence.
    private func heard(_ session: Session) {
        session.hearing(until: uptime() + Self.silence)
    }

    /// One task a connection: it sleeps until the deadline the last chunk set, and goes back to sleep when a
    /// chunk moved it meanwhile.
    private func watch(_ session: Session) {
        session.watching(book.launch(.watchdog) { [self, sleep] in
            while true {
                let left = session.deadline - uptime()
                guard left > .zero else { break }
                guard (try? await sleep(left)) != nil else { return }
            }
            session.silenced()
        })
    }
}
#endif
