import Foundation

/// What the composer offers: Send while no turn is open, Queue while one is; Stop while one is, then stopping until it closes.
public struct Composer: Equatable, Sendable {
    public enum Verb: Equatable, Sendable { case send, queue }
    public enum Stop: Equatable, Sendable { case stop, stopping }

    public let verb: Verb?
    public let stop: Stop?

    public init(verb: Verb?, stop: Stop?) {
        self.verb = verb
        self.stop = stop
    }
}
