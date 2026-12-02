import Foundation
import Synchronization

/// Waits a test owns: each `sleep` is held until the test ends it, so no test waits on a clock.
public final class HeldWaits: Sendable {
    private let held = Mutex<[(length: Duration, done: CheckedContinuation<Void, Never>)]>([])

    public init() {}

    public func sleep(_ length: Duration) async {
        await withCheckedContinuation { done in held.withLock { $0.append((length, done)) } }
    }

    /// Ends the oldest wait of `length`, once there is one.
    public func end(_ length: Duration) async {
        while !Task.isCancelled {
            let done = held.withLock { held in held.firstIndex { $0.length == length }.map { held.remove(at: $0).done } }
            if let done { return done.resume() }
            await Task.yield()
        }
    }
}

/// The door stopped in the middle of the next drop, once it holds `bytes` of it: it reads on once
/// told to go. While it is stopped the door answers nothing about its files.
public final class DropPause: Sendable {
    /// A file's size no socket holds whole between a client and the stopped door, so a drop of one
    /// stopped meanwhile has not written its end: the door cannot land it once it reads on.
    public static let unsent = 64 << 20

    private let there = Mutex(false)
    private let going = DispatchSemaphore(value: 0)

    public init(_ door: FakeRunnerDoor, after bytes: Int64 = 1) {
        door.pauseDrop(after: bytes) { [self] in
            there.withLock { $0 = true }
            going.wait()
        }
    }

    public var reached: Bool {
        there.withLock { $0 }
    }

    public func go() {
        going.signal()
    }
}
