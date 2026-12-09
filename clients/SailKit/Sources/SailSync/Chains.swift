#if HAS_SQLITE
import Foundation

/// What a task the engine starts is for.
package enum ChainKind: Sendable {
    /// The loop that keeps the stream.
    case loop
    /// The reading of one connection, and the watching of its silence.
    case reader, watchdog
    /// A wait between two connections.
    case backoff
    /// A read, a thread's sends, an owed read.
    case read, send, owed
}

/// One task of the engine's own, as the one place that starts them tells of it.
@MainActor
package final class Chain {
    package let id: Int
    package let kind: ChainKind

    init(id: Int, kind: ChainKind) {
        self.id = id
        self.kind = kind
    }
}

/// Told of every chain of the engine's work as it begins and as it ends, and given each to run around. With the `package init` of
/// ``SailSync`` that takes the waits, the clock and the observer, it is all a test reaches into the engine by. The engine tells
/// none by default.
@MainActor
package protocol ChainObserver: AnyObject {
    func began(_ chain: Chain)
    func ended(_ chain: Chain)
    func around<Value: Sendable>(_ chain: Chain, _ work: @MainActor () async -> Value) async -> Value
}

extension ChainObserver {
    package func began(_: Chain) {}
    package func ended(_: Chain) {}
    package func around<Value: Sendable>(_: Chain, _ work: @MainActor () async -> Value) async -> Value {
        await work()
    }
}
#endif
