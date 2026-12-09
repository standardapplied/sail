#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Synchronization

/// Names the code that closes a descriptor it no longer owns. A test run switches it on with
/// `SAIL_DESCRIPTOR_WATCH`; a product run never does, and ``Descriptors`` then closes as ever. Every descriptor the kit makes is
/// recorded with its owner's label and what the kernel says it is; a close finds out whether that
/// number is still the thing that was recorded, and when it is not, it closes nothing and reports
/// both owners with the stack of each.
package final class DescriptorWatch: Sendable {
    /// What a number is to the kernel: enough to tell a connected unix socket from a kqueue, a pipe
    /// or a file that took the number after it was closed.
    struct Identity: Equatable {
        let device: Int
        let node: UInt64
        let kind: UInt32
    }

    private struct Owner {
        let label: String
        let identity: Identity
        let stack: CallStack
    }

    private struct State {
        var open: [Int32: Owner] = [:]
        var closed: [Int32: (label: String, stack: CallStack)] = [:]
        var reports: [String] = []
    }

    /// The watch of this process: made when `SAIL_DESCRIPTOR_WATCH` is set, read once, and nil
    /// otherwise.
    package static let current: DescriptorWatch? = getenv("SAIL_DESCRIPTOR_WATCH") == nil ? nil : DescriptorWatch()

    private let state = Mutex(State())
    private let sink: Mutex<@Sendable (String) -> Void>
    private let look: @Sendable (Int32) -> Identity?

    /// `look` is what the kernel says of a descriptor at one asking: `fstat`, but for the test of
    /// a kernel this machine is not.
    init(look: @escaping @Sendable (Int32) -> Identity? = DescriptorWatch.fstatLook, report: @escaping @Sendable (String) -> Void = { _ in }) {
        self.look = look
        sink = Mutex(report)
    }

    /// Tells `report` of every issue from now on: a test run's failure of the test that is running.
    package func report(to report: @escaping @Sendable (String) -> Void) {
        sink.withLock { $0 = report }
    }

    /// Every issue found so far.
    package var reports: [String] {
        state.withLock { $0.reports }
    }

    package func opened(_ descriptor: Int32, as label: String) {
        guard let identity = identity(of: descriptor) else { return say("descriptor \(descriptor) was made as \(label) but the kernel does not know it") }
        let stack = CallStack.here()
        let before = state.withLock { state in
            state.closed[descriptor] = nil
            return state.open.updateValue(Owner(label: label, identity: identity, stack: stack), forKey: descriptor)
        }
        if let before { say("descriptor \(descriptor) was made as \(label) while \(before.label) still holds it, opened at\n\(before.stack.named)") }
    }

    /// Whether `label` may close `descriptor`: it may when the number is still what was recorded.
    package func closing(_ descriptor: Int32, as label: String) -> Bool {
        let (owner, earlier) = state.withLock { ($0.open[descriptor], $0.closed[descriptor]) }
        guard let owner else {
            say(earlier.map { "descriptor \(descriptor) was closed by \(label) after \($0.label) closed it at\n\($0.stack.named)" }
                ?? "descriptor \(descriptor) was closed by \(label) and the kit never made it")
            return false
        }
        let now = identity(of: descriptor)
        guard now == owner.identity else {
            say("descriptor \(descriptor) was made as \(owner.label), then \(owner.identity), at\n\(owner.stack.named)\nand is now \(now.map { "\($0)" } ?? "closed"), so \(label) did not close it")
            state.withLock { $0.open[descriptor] = nil }
            return false
        }
        let stack = CallStack.here()
        state.withLock { state in
            state.open[descriptor] = nil
            state.closed[descriptor] = (label, stack)
        }
        return true
    }

    package func failedToClose(_ descriptor: Int32, as label: String) {
        say("close of descriptor \(descriptor) by \(label) failed: \(String(cString: strerror(errno)))")
    }

    private func say(_ issue: String) {
        let full = issue + "\nat\n" + CallStack.here().named
        state.withLock { $0.reports.append(full) }
        sink.withLock { $0 }(full)
    }

    /// What `descriptor` is, the same at every asking while it is open. xnu numbers a unix socket
    /// when it is first asked, from a count that starts at 0 with the machine, and reads 0 as not
    /// numbered yet: the one socket a boot hands 0 is numbered again at its next asking and keeps
    /// that number. So a socket numbered 0 is asked once more; a TCP socket's stays 0.
    private func identity(of descriptor: Int32) -> Identity? {
        guard let first = look(descriptor) else { return nil }
        return first.kind == UInt32(S_IFSOCK) && first.node == 0 ? look(descriptor) : first
    }

    static let fstatLook: @Sendable (Int32) -> Identity? = { descriptor in
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { return nil }
        return Identity(device: Int(truncatingIfNeeded: status.st_dev), node: UInt64(status.st_ino), kind: UInt32(truncatingIfNeeded: status.st_mode) & UInt32(truncatingIfNeeded: S_IFMT))
    }
}
